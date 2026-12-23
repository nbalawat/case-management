#!/usr/bin/env python3
"""Run this project's checks on this machine, in Docker. No GitHub Actions involved.

    python3 checks/run.py quick            the small check: run it before merging any pull request
    python3 checks/run.py full             the full suite: weekly and before every release
    python3 checks/run.py full --only backend-services kind-app
    python3 checks/run.py --list           what each stage checks

Everything runs in this project's own Compose project (`caseforge-checks`): a toolbox image with every tool at a
pinned version, and the services the tests need. Nothing is installed on the machine and no port is published on
it. Caches live in `.checks/cache/` and results in `.checks/results/<time>-<suite>/` (summary.md, summary.json and
one log per stage), both inside the project folder. After each run the project's containers, networks, volumes, kind
clusters and the images a stage built are removed; the toolbox image is kept so the next run starts quickly. Nothing
that belongs to another project is ever stopped or removed.

Only the standard library, and Python 3.9 or later (macOS's own python3).
"""
from __future__ import annotations

import argparse
import fcntl
import json
import os
import re
import subprocess
import sys
import time
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
COMPOSE = ["docker", "compose", "-f", str(ROOT / "checks" / "compose.yml")]
SHARED_COMPOSE = [*COMPOSE, "-f", str(ROOT / "checks" / "compose.shared.yml")]
PROJECT = "caseforge-checks"
# Services the Mac already runs for every project (network `shared-services`). A stage that needs one uses the shared
# one when it is up, through names only these tests use, and starts its own when it is not. The rest stay this
# project's own: the Postgres tests create and drop databases and roles, which needs a superuser; the graph tests need
# a database of their own to drop graphs in; the Temporal tests would leave namespaces behind on a server that is
# already near its memory limit.
SHARED_NETWORK = "shared-services"
SHARED = {"kafka": ("shared-services-kafka-1", "CHECKS_KAFKA", "shared-kafka:9092"),
          "opensearch": ("shared-services-opensearch-1", "CHECKS_OPENSEARCH", "shared-opensearch:9200")}
ALL_PROFILES = ["--profile", "toolbox", "--profile", "services", "--profile", "temporal"]
OWN_IMAGES = ["caseforge-checks-app:local", "caseforge-checks-flink:local"]
OWN_KIND_PREFIX = "caseforge-checks-"


@dataclass(frozen=True)
class Stage:
    name: str
    what: str
    suites: tuple[str, ...]
    services: tuple[str, ...] = field(default=())  # started before the stage and removed after it


SERVICES = ("postgres", "graph", "kafka", "opensearch", "temporal", "openbao", "azurite", "fakegcs")
STAGES = [
    Stage("migrations", "every model change has a migration; the migrations form one line", ("quick", "full")),
    Stage("backend-quick", "backend tests that do not drive the whole seeded app over HTTP", ("quick",)),
    Stage("frontend", "frontend lint, unit tests and build", ("quick", "full")),
    Stage("compose", "the demo Compose file is valid with every profile", ("quick", "full")),
    Stage("helm-render", "the app chart renders in every deployment mode and refuses what it must", ("quick", "full")),
    Stage("backend-sqlite", "the whole backend suite on SQLite", ("full",)),
    Stage("backend-temporal", "the whole suite with case workflows on a real Temporal", ("full",), ("temporal",)),
    Stage("backend-services", "the backend on Postgres, Kafka, OpenSearch, AGE, Temporal, OpenBao, Azurite, fake GCS", ("full",), SERVICES),
    Stage("image", "the app image builds and starts as a non-root user", ("full",)),
    Stage("flink-image", "the Flink image builds with the name-matching function", ("full",)),
    Stage("infra-opentofu", "OpenTofu format, stamp contract, validate, mocked tests", ("full",)),
    Stage("infra-cloud-machine", "cloud machine command: ShellCheck and unit tests on Python 3.9 and 3.12", ("full",)),
    Stage("infra-tflint", "TFLint with the AWS, Azure and Google rulesets", ("full",)),
    Stage("infra-checkov", "Checkov security scan of the IaC", ("full",)),
    Stage("charts-strict", "every chart: lint, render, strict schemas, Trivy HIGH/CRITICAL", ("full",)),
    Stage("kind-app", "app chart installs and upgrades on kind under enforced policies", ("full",)),
    Stage("kind-data", "data chart (Strimzi Kafka, OpenSearch operator) becomes ready on kind", ("full",)),
]


def sh(cmd: list[str], **kw) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, cwd=ROOT, text=True, **kw)


def out(cmd: list[str]) -> str:
    r = sh(cmd, capture_output=True)
    return r.stdout.strip() if r.returncode == 0 else ""


def git_state() -> dict:
    return {"commit": out(["git", "rev-parse", "HEAD"]), "branch": out(["git", "rev-parse", "--abbrev-ref", "HEAD"]),
            "uncommitted_changes": bool(out(["git", "status", "--porcelain"]))}


def _gib(text: str) -> float:
    m = re.match(r"([\d.]+)\s*([KMGT]?i?B)", text.strip())
    if not m:
        return 0.0
    scale = {"B": 1 / 2**30, "KiB": 1 / 2**20, "KB": 1 / 2**20, "MiB": 1 / 2**10, "MB": 1 / 2**10, "GiB": 1, "GB": 1, "TiB": 1024, "TB": 1024}
    return float(m.group(1)) * scale.get(m.group(2), 0)


def others_memory() -> tuple[float, list[str]]:
    """Memory that other projects' running containers use now, and their names. Read only."""
    rows = out(["docker", "stats", "--no-stream", "--format", "{{.Name}}\t{{.MemUsage}}"]).splitlines()
    total, names = 0.0, []
    for row in rows:
        name, _, usage = row.partition("\t")
        if name.startswith(PROJECT) or name.startswith(OWN_KIND_PREFIX):
            continue
        total += _gib(usage.split("/")[0])
        names.append(name)
    return total, names


def compose(*args: str, log=None) -> int:
    return sh([*COMPOSE, *args], stdout=log, stderr=subprocess.STDOUT if log else None).returncode


def shared_running() -> set[str]:
    """Which of SHARED are up and on the shared network now. Read only."""
    if not out(["docker", "network", "inspect", "--format", "{{.Name}}", SHARED_NETWORK]):
        return set()
    up = out(["docker", "ps", "--filter", f"network={SHARED_NETWORK}", "--format", "{{.Names}}"]).split()
    return {service for service, (container, _, _) in SHARED.items() if container in up}


def clean_up(log) -> None:
    """Remove only what this project made: its Compose project, its kind clusters, the images its stages built."""
    clusters = [c for c in out(["docker", "ps", "-a", "--filter", "label=io.x-k8s.kind.cluster", "--format", "{{.Label \"io.x-k8s.kind.cluster\"}}"]).split()
                if c.startswith(OWN_KIND_PREFIX)]
    for c in sorted(set(clusters)):
        compose(*ALL_PROFILES, "run", "--rm", "--no-deps", "toolbox", "kind", "delete", "cluster", "--name", c, log=log)
    leftovers = out(["docker", "ps", "-aq", "--filter", "label=io.caseforge.checks=run"]).split()
    if leftovers:
        sh(["docker", "rm", "-f", *leftovers], stdout=log, stderr=subprocess.STDOUT)
    compose(*ALL_PROFILES, "down", "--volumes", "--remove-orphans", log=log)
    for image in OWN_IMAGES:
        if out(["docker", "image", "inspect", "--format", "{{.Id}}", image]):
            sh(["docker", "image", "rm", image], stdout=log, stderr=subprocess.STDOUT)


def run_stage(stage: Stage, results: Path, container_results: str, shared: set[str] = frozenset()) -> dict:
    log_path = results / f"{stage.name}.log"
    started = time.monotonic()
    borrowed = [x for x in stage.services if x in shared]
    own = [x for x in stage.services if x not in shared]
    env = [arg for x in borrowed for arg in ("-e", f"{SHARED[x][1]}={SHARED[x][2]}")]
    toolbox = SHARED_COMPOSE if borrowed else COMPOSE
    with log_path.open("w") as log:
        rc = 0
        if stage.services:
            print(f"Own services: {', '.join(own) or 'none'}. Shared services: {', '.join(borrowed) or 'none'}.", file=log, flush=True)
        if own:
            rc = compose("--profile", "services", "up", "-d", "--wait", *own, log=log)
        if rc == 0:
            rc = sh([*toolbox, "--profile", "toolbox", "run", "--rm", "--no-deps", "-T", "-e", f"CHECKS_RESULTS={container_results}", *env,
                     "toolbox", "bash", f"checks/stages/{stage.name}.sh"], stdout=log, stderr=subprocess.STDOUT).returncode
        if own:
            compose("--profile", "services", "rm", "--stop", "--force", "--volumes", *own, log=log)
    seconds = round(time.monotonic() - started)
    text = log_path.read_text(errors="replace")
    tail = text.strip().splitlines()[-1:] or [""]
    return {"stage": stage.name, "what": stage.what, "passed": rc == 0, "seconds": seconds, "log": log_path.name, "last_line": tail[0][:200],
            "tests": test_counts(text)}


def test_counts(log: str) -> str:
    """pytest's and vitest's own totals from a stage's log, so a pass that skipped tests says so."""
    found = []
    for line in log.splitlines():
        line = re.sub(r"\x1b\[[0-9;]*m", "", line)
        if re.search(r"\d+ (passed|failed)", line) and (" in " in line or "Tests" in line):
            found.append(line.strip(" =").split(" in ")[0])
        elif re.match(r"Ran \d+ tests?", line):
            found.append(line.split(" in ")[0])
        elif re.match(r"(OK|FAILED)( \(.*\))?$", line.strip()) and found and found[-1].startswith("Ran "):
            found[-1] += f" {line.strip()}"  # unittest: "Ran 54 tests" then "OK (skipped=2)"
    return "; ".join(found[-3:])


def write_summary(results: Path, suite: str, meta: dict, rows: list[dict]) -> bool:
    passed = all(r["passed"] for r in rows)
    meta = {**meta, "suite": suite, "passed": passed, "finished_at": datetime.now(timezone.utc).isoformat(timespec="seconds"), "stages": rows}
    (results / "summary.json").write_text(json.dumps(meta, indent=2) + "\n")
    lines = [f"# {suite.title()} check: {'PASSED' if passed else 'FAILED'}", "",
             f"Commit `{meta['commit'][:12]}` on `{meta['branch']}`" + (" (with uncommitted changes)" if meta["uncommitted_changes"] else ""),
             f"Started {meta['started_at']}, finished {meta['finished_at']}.", "",
             "| Stage | Result | Time | Tests | What it checks |", "|---|---|---|---|---|"]
    for r in rows:
        lines.append(f"| {r['stage']} | {'pass' if r['passed'] else '**FAIL**'} | {r['seconds'] // 60}m{r['seconds'] % 60:02d}s | {r['tests'] or '-'} | {r['what']} |")
    failed = [r for r in rows if not r["passed"]]
    if failed:
        lines += ["", "## Failures", ""] + [f"- **{r['stage']}**: see `{r['log']}`. Last line: `{r['last_line']}`" for r in failed]
    (results / "summary.md").write_text("\n".join(lines) + "\n")
    return passed


def main(argv: list[str]) -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0], formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("suite", nargs="?", choices=["quick", "full"])
    p.add_argument("--only", nargs="+", metavar="STAGE", help="run only these stages of the suite")
    p.add_argument("--list", action="store_true", help="list the stages and exit")
    p.add_argument("--fail-fast", action="store_true", help="stop at the first failing stage")
    p.add_argument("--rebuild", action="store_true", help="build the toolbox image again (after a tool version changes)")
    p.add_argument("--force", action="store_true", help="run the full suite even if other projects are using a lot of Docker memory")
    p.add_argument("--max-other-gib", type=float, default=float(os.getenv("CHECKS_MAX_OTHER_GIB", "0")) or None,
                   help="the full suite waits for you if other projects' containers use more than this "
                        "(default: Docker's memory less 10.5 GiB, which the full suite needs at its peak)")
    p.add_argument("--own-services", action="store_true", help="start this project's own Kafka and OpenSearch even if the Mac's shared ones are up")
    a = p.parse_args(argv)
    if a.list:
        for s in STAGES:
            print(f"{s.name:20} {'/'.join(s.suites):11} {s.what}")
        return 0
    if not a.suite:
        p.error("say which suite: quick or full")
    stages = [s for s in STAGES if a.suite in s.suites]
    if a.only:
        unknown = set(a.only) - {s.name for s in STAGES}
        if unknown:
            p.error(f"unknown stages: {', '.join(sorted(unknown))} (see --list)")
        stages = [s for s in STAGES if s.name in a.only]

    if sh(["docker", "info"], capture_output=True).returncode != 0:
        print("Docker is not running. Start Docker Desktop and try again.")
        return 2
    if a.max_other_gib is None:
        total = _gib(out(["docker", "info", "--format", "{{.MemTotal}}"]) + "B")
        a.max_other_gib = max(total - 10.5, 2.0)
    if a.suite == "full" and not a.force:
        used, names = others_memory()
        if used > a.max_other_gib:
            print(f"Other projects' containers are using {used:.1f} GiB of Docker's memory ({', '.join(names[:8])}).\n"
                  f"The full suite needs several GiB of its own, so it is not starting now. Run it when they are idle, or\n"
                  f"pass --force. Nothing of theirs has been touched.")
            return 3

    state = ROOT / ".checks"
    (state / "cache" / "node_modules").mkdir(parents=True, exist_ok=True)
    lock = (state / "lock").open("w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print("Another check of this project is already running in this folder.")
        return 4

    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    results = state / "results" / f"{stamp}-{a.suite}"
    results.mkdir(parents=True)
    latest = state / "results" / f"latest-{a.suite}"
    if latest.is_symlink() or latest.exists():
        latest.unlink()
    latest.symlink_to(results.name)
    meta = {**git_state(), "started_at": datetime.now(timezone.utc).isoformat(timespec="seconds")}
    print(f"{a.suite} check of {meta['commit'][:12]} ({meta['branch']}): {len(stages)} stages. Results: {results.relative_to(ROOT)}")

    rows: list[dict] = []
    shared = set() if a.own_services else shared_running()
    with (results / "setup.log").open("w") as log:
        build = ["--profile", "toolbox", "build", *(["--no-cache"] if a.rebuild else []), "toolbox"]
        if compose(*build, log=log) != 0:
            print(f"The toolbox image did not build; see {results / 'setup.log'}")
            return 5
    try:
        for stage in stages:
            print(f"  {stage.name:20} ", end="", flush=True)
            row = run_stage(stage, results, f"/work/.checks/results/{results.name}", shared)
            rows.append(row)
            print(f"{'pass' if row['passed'] else 'FAIL'}  {row['seconds'] // 60}m{row['seconds'] % 60:02d}s", flush=True)
            if a.fail_fast and not row["passed"]:
                break
    except KeyboardInterrupt:
        print("\nInterrupted; cleaning up.")
        rows.append({"stage": stage.name, "what": stage.what, "passed": False, "seconds": 0, "log": f"{stage.name}.log",
                     "last_line": "interrupted before it finished", "tests": ""})
    finally:
        with (results / "cleanup.log").open("w") as log:
            clean_up(log)
    passed = write_summary(results, a.suite, meta, rows) and len(rows) == len(stages)
    print(f"{'PASSED' if passed else 'FAILED'}. Summary: {(results / 'summary.md').relative_to(ROOT)}")
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

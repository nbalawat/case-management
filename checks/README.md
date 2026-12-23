# Checks, on the Mac Mini

All tests and checks run here, in Docker, on the Mac Mini. No GitHub Actions run them.

| | Command | When |
|---|---|---|
| Small check | `make check` (or `python3 checks/run.py quick`) | Before merging any pull request, on the merged commit |
| Full suite | `make check-full` (or `python3 checks/run.py full`) | Weekly, before every release, and before merging anything risky |

`python3 checks/run.py --list` shows every stage. To run some of them, use `--only`, for example
`python3 checks/run.py full --only backend-services kind-app`.

## Where things live

- **Folder:** `/Users/naveenbalawat/development/case-management`. Everything stays inside it.
- **Caches:** `.checks/cache/` holds the Linux virtualenv, uv, npm, OpenTofu plugins, Trivy and `node_modules`. They
  are separate from anything the Mac itself uses.
- **Results:** `.checks/results/<time>-<suite>/` holds `summary.md`, `summary.json` and one log per stage.
  `.checks/results/latest-quick` and `latest-full` point to the newest run of each suite.

## How it stays out of the way of other projects

- **Nothing installed on the Mac:** it only needs Docker Desktop and the Mac's own `python3`. Every tool runs inside
  the toolbox image (`checks/toolbox.Dockerfile`, pinned versions), which is built on the first run.
- **Own names:** the Compose project is `caseforge-checks`, and kind clusters are named `caseforge-checks-*`.
  Images are `caseforge-checks-*:local`.
- **No ports on the Mac:** checks reach their services by name on the project's own Docker network, so 5432, 8000
  and every other port stay free for other projects.
- **Shared services:** `backend-services` uses the Mac's shared Kafka and OpenSearch when they are running, and starts
  its own when they are not, or with `--own-services`.
  - Tests use topics, consumer groups and indices named `cft` plus ten random hex digits, and remove them afterwards.
    `checks/sweep_shared.py` removes what an interrupted run left. It touches no other names.
  - Postgres stays separate: its tests create and drop databases and roles, which needs a superuser.
  - Apache AGE stays separate: its tests drop graphs, and the project's role cannot create a database for them.
  - Temporal stays separate: its tests would leave namespaces behind, and the shared server is near its memory limit.
  - The shared versions are newer (Kafka 4.4, OpenSearch 3.10) than the ones in `checks/compose.yml` and
    `docker-compose.yml` (3.9.1 and 2.19.1). Run with `--own-services` before a release to cover those too.
- **Cleanup after every run, pass or fail:**
  - What is removed: the project's containers, networks and volumes, its kind clusters, and the images a stage built.
  - What is kept: the toolbox image, so the next run starts fast.
  - Nothing that belongs to another project is stopped or removed.
- **Memory:** Docker Desktop has 16 GB, shared by every project.
  - The full suite does not start while other projects' containers use more than 6 GiB. Change the limit with
    `--max-other-gib`, or skip the check with `--force`.
  - Service-backed stages start their services only for that stage.
  - The two kind clusters run one after the other, never together.
- **One run at a time** in this folder (a lock file).

## Stages

Each stage is one script in `checks/stages/` and runs inside the toolbox with the repository at `/work`.

- **Small check:**
  - `migrations`
  - `backend-quick`: every backend test that does not use the seeded-app `client` fixture. Tests that use it are
    marked `app` automatically and run in the full suite.
  - `frontend`
  - `compose`
  - `helm-render`
- **Full suite:** all of the above except `backend-quick`, plus:
  - `backend-sqlite`
  - `backend-temporal`
  - `backend-services` (Postgres, Kafka, OpenSearch, Apache AGE, Temporal, OpenBao, Azurite, fake GCS)
  - `image`
  - `flink-image`
  - `infra-opentofu`
  - `infra-cloud-machine`
  - `infra-tflint`
  - `infra-checkov`
  - `charts-strict` (kubeconform strict against CRD schemas, then Trivy)
  - `kind-app`
  - `kind-data`

After a tool version changes in `checks/toolbox.Dockerfile`, run once with `--rebuild`.

## Tests that no stage runs yet

These tests were skipped on GitHub Actions too. Each one needs a stack that the checks do not start yet:

- `test_cdc.py` needs a Debezium Connect worker with the outbox connector registered.
- `test_flink.py` needs a running Flink cluster.
- The goAML tests in `test_filing_schemas.py` need the goAML schema files (`scripts/fetch-goaml-schema.sh`,
  `TEST_GOAML_SCHEMA_DIR`).

The summary's Tests column gives pytest's skipped count, so a pass never hides skips.

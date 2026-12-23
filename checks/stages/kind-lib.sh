# Shared by the kind stages. The toolbox joins kind's Docker network and talks to the cluster by its internal address,
# so no port is published on the Mac.
step() { echo; echo "== $*"; }

kind_up() {
  local cluster="$1"
  export KUBECONFIG="/tmp/kubeconfig-$cluster"
  trap 'rc=$?; [ $rc -ne 0 ] && { diagnostics || true; }; kind_down "'"$cluster"'"; exit $rc' EXIT
  kind delete cluster --name "$cluster" > /dev/null 2>&1 || true
  kind create cluster --name "$cluster" --wait 5m
  # A hard cap, so the cluster cannot take memory from other projects' containers.
  if [ -n "${CHECKS_KIND_MEMORY:-}" ]; then
    docker update --memory "$CHECKS_KIND_MEMORY" --memory-swap "$CHECKS_KIND_MEMORY" "$cluster-control-plane"
  fi
  docker network connect kind "$(hostname)" 2> /dev/null || true
  kind get kubeconfig --internal --name "$cluster" > "$KUBECONFIG"
  kubectl cluster-info
}

kind_down() {
  docker network disconnect kind "$(hostname)" > /dev/null 2>&1 || true
  kind delete cluster --name "$1" || true
  true > /dev/null 2>&1 || true
}

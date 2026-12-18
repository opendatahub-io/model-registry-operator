#!/usr/bin/env bash
set -euo pipefail
image=${1:?operator image}
operand=${2:?registry image}
engine=${CONTAINER_TOOL:-docker}
work=$(mktemp -d)
export KUBECONFIG="$work/kubeconfig"
cluster="mro-$$-$RANDOM"
ns=model-registry-operator-system
manager=model-registry-operator-controller-manager
owned=false
container=
k() { "${KUBECTL:-kubectl}" --context "kind-$cluster" "$@"; }
cleanup() {
  if [[ $owned == true ]]; then
    if [[ $1 != 0 ]]; then
      k --request-timeout=10s get pods -A -o wide || true
      k --request-timeout=10s get events -A --sort-by=.lastTimestamp | tail -40 || true
      k --request-timeout=10s logs -n "$ns" "deployment/$manager" --tail=80 || true
    fi
    kind delete cluster --name "$cluster" || true
  fi
  if [[ -n $container ]]; then "$engine" rm "$container" >/dev/null; fi
  rm -rf "$work"
}
trap 'cleanup $?' EXIT

user=$("$engine" image inspect "$image" --format '{{.Config.User}}')
[[ $user =~ ^[1-9][0-9]*(:[0-9]+)?$ ]] || { echo "Unsafe image user $user"; exit 1; }
echo "$image configured user $user"
"$engine" run --rm "$image" --help > "$work/model-registry-operator.help"
for command in aihub catalog; do
  "$engine" run --rm "$image" "$command" --help > "$work/$command.help"
done
container=$("$engine" create "$image")
"$engine" cp "$container:/opt/manifests-template/modelregistry" "$work/"
mkdir "$work/overlays"
cp -R config/overlays/aihub "$work/overlays/"
"${PYTHON:-/usr/bin/python3}" scripts/build-validation/render.py "$work" "$image" "$operand"

kind create cluster --name "$cluster" --kubeconfig "$KUBECONFIG" --wait 120s
owned=true
if [[ $engine == podman ]]; then
  podman save -o "$work/image.tar" "$image"
  kind load image-archive --name "$cluster" "$work/image.tar"
else
  kind load docker-image --name "$cluster" "$image"
fi
k create namespace opendatahub
k create namespace "$ns"
for bundle in default openshift catalog odh aihub; do
  echo "Server validation for $bundle"
  k apply --server-side --dry-run=server --validate=strict -f "$work/$bundle.json"
done
k apply --server-side -f "$work/default.json"
k wait --for=condition=Established crd/modelregistries.modelregistry.opendatahub.io --timeout=60s
k rollout status -n "$ns" "deployment/$manager" --timeout=180s
k apply -k manifests/pr-testing
k wait --for=condition=Available modelregistries/modelregistry-sample --timeout=5m
k get deployment modelregistry-sample -o json | jq -e --arg image "$operand" '
  any(.metadata.ownerReferences[]; .controller and .kind == "ModelRegistry" and .name == "modelregistry-sample")
  and any(.spec.template.spec.containers[]; .name == "rest-container" and .image == $image)
' || { echo "Unexpected registry owner or image, expected $operand"; exit 1; }
pod=$(k get pods -n "$ns" -l control-plane=controller-manager -o json | jq -er --arg image "$image" '
  .items | select(length == 1) | .[0]
  | select(.spec.securityContext.runAsNonRoot == true)
  | select(any(.spec.containers[]; .name == "manager" and .image == $image))
  | select(any(.status.containerStatuses[]; .name == "manager" and .ready and .restartCount == 0
                and .state.running and (.user.linux.uid > 0)))
  | .metadata.name
') || { echo "Expected one ready, non-root manager running $image with zero restarts"; exit 1; }
# Both handlers return an empty 200. kubectl fails on non-2xx responses.
for endpoint in healthz readyz; do
  echo "Checking $endpoint"
  k get --request-timeout=10s --raw "/api/v1/namespaces/$ns/pods/$pod:8081/proxy/$endpoint"
done
echo "Verified $pod health and registry reconciliation"

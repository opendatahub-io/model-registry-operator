#!/usr/bin/env bash
# Run from the repository root. Only the new, private Kind cluster is targeted.
set -euo pipefail
engine=${CONTAINER_TOOL:-docker}
work=$(mktemp -d)
images=()
cleanup() {
  local status=$?
  set +e
  if (( ${#images[@]} )); then
    "$engine" image rm "${images[@]}" >/dev/null
  fi
  rm -rf "$work"
  exit "$status"
}
trap cleanup EXIT
# Main and stable use the same root Dockerfile. A sync to stable retains its
# two existing PipelineRuns alongside the main PR PipelineRun.
known_main_tekton='4e281e6366844deb3e71cb72488fe7f7c4739b545e14598269dbf3173dd5edae  .tekton/odh-model-registry-operator-main-pull-request.yaml'
known_stable_tekton="$known_main_tekton
1ff11990b38e7d832b8fdd2a8604d47f0005b2332d7caa670cb362d2f534c547  .tekton/odh-model-registry-operator-pull-request.yaml
d5640dbc03724c08e9dd44484d30dfc9e4d91c8a29b6091a96083741701bff48  .tekton/odh-model-registry-operator-push.yaml"
if [[ ${CHECK_TEKTON:-true} != true ]]; then
  echo 'Skipping the .tekton inventory check outside opendatahub-io'
else
  if [[ ! -d .tekton || -L .tekton ]]; then
    echo 'Expected a regular .tekton directory' >&2
    exit 1
  fi
  invalid_tekton=$(find .tekton ! -type d ! -type f -print -quit)
  if [[ -n "$invalid_tekton" ]]; then
    printf 'Reject non-regular .tekton entry: %s\n' "$invalid_tekton" >&2
    exit 1
  fi
  local_tekton=$(find .tekton ! -type d -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256)
  if [[ $local_tekton != "$known_main_tekton" && $local_tekton != "$known_stable_tekton" ]]; then
    diff <(printf '%s\n' "$known_stable_tekton") <(printf '%s\n' "$local_tekton") >&2 || true
    echo 'Review new .tekton targets and update the build inventory' >&2
    exit 1
  fi
fi

scripts/build-validation/preflight.sh
make kustomize LOCALBIN="$work/bin"
export PATH="$work/bin:$PATH"
echo "Validating $(git rev-parse HEAD)"
revision=71c55d621eb1a15ddd73bfed75007356435f4dd1
recipe="$work/Dockerfile.konflux"
curl --fail --silent --show-error --location --max-time 60 \
  "https://raw.githubusercontent.com/red-hat-data-services/model-registry-operator/$revision/Dockerfile.konflux" -o "$recipe"
echo "da27cc9ddafc141cabe1b017d9daac5583820005a2a7fc8b1e490bcafdad0dbb  $recipe" | shasum -a 256 -c -

# A digest distinct from the default tag makes ignored overrides observable.
registry=quay.io/opendatahub/model-registry:latest
"$engine" pull "$registry"
operand=$("$engine" image inspect "$registry" --format '{{index .RepoDigests 0}}')
[[ $operand == quay.io/opendatahub/model-registry@sha256:* ]]
echo "Testing registry override $operand"

for variant in upstream konflux; do
  file=Dockerfile
  if [[ $variant == konflux ]]; then file=$recipe; fi
  image="localhost/mro-$variant:$(git rev-parse --short HEAD)-$$"
  echo "Building $image from $file"
  "$engine" build -t "$image" -f "$file" .
  images+=("$image")
  scripts/build-validation/smoke.sh "$image" "$operand"
done

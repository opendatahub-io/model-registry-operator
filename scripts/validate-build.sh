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
if [[ -d .tekton ]]; then
  echo 'Review new .tekton targets and update the build inventory' >&2
  exit 1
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

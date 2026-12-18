#!/usr/bin/env bash
set -euo pipefail
work=$(mktemp -d)
trap 'chmod -R u+w "$work" && rm -rf "$work"' EXIT
root=$PWD
for file in go.mod go.sum; do
  [[ -s $file ]] || { echo "missing or empty $file" >&2; exit 1; }
done
# Only the root module is prefetched by the downstream PipelineRun.
mkdir "$work/src"
cp -R go.mod go.sum main.go api cmd internal "$work/src/"
cd "$work/src"
export GOMODCACHE="$work/modules" GOWORK=off GOTOOLCHAIN=local
go mod download
go mod verify
export GOPROXY=off GONOPROXY=none GOSUMDB=off
CGO_ENABLED=0 GOOS=linux go build -mod=readonly -o "$work/manager" .
for file in go.mod go.sum; do
  cmp "$root/$file" "$file"
done

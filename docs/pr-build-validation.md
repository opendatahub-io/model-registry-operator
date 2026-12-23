# PR build validation

[PR build validation](../.github/workflows/pr-build-validation.yml) replaces the
old image PR workflow and keeps its `build-and-test-image` job. It tests the
PR merge result and runs on merge groups. The [shared relevance job](../.github/workflows/build-relevance.yml)
also gates the existing Go build. Both workflows start even for documentation
changes so required jobs can report an intentional skip.

The gate compares the PR base with the merge result, considers both paths of renames
and reads NUL-delimited names. Only changes confined to `docs/`, root Markdown,
root `LICENSE*`, root `.gitignore`, issue templates, the PR template and
Dependabot configuration skip the expensive jobs. A mixed diff runs them.
Merge groups always run. **Build Validation Summary** accepts only a successful
gate with a successful relevant run or a skipped irrelevant run. A missing
output, failure, cancellation or unexpected skip fails the summary.

The two lanes fail closed differently because only one of them publishes a
summary. Build Validation Summary runs on `always()` and rejects anything it
does not recognise. [Build](../.github/workflows/build.yml) has no summary, and
a skipped job does not block a merge, so it instead defaults to building and
skips only on an explicit irrelevant verdict. A gate that fails or reports
nothing therefore runs the Go build rather than silently passing it.

For the January 2027 rollout, verify a relevant run and a documentation-only
run in Actions. Require **Build Validation Summary** from GitHub Actions on
`main` after it reports on HEAD. Preserve other required checks. The workflow
alone cannot change branch rules. The `build-validation` artifact retains the
script log, including rollout diagnostics on failure, for 14 days.

## Run locally

Use Bash, Git, Go 1.27, make, curl, shasum, Docker, jq, kubectl, Kind v0.31.0
and Python 3.9+ with PyYAML. Run from the repository root with a clean build
context. The downstream recipe copies the whole context except Docker ignores.
No registry push or existing cluster is needed.

```sh
go install sigs.k8s.io/kind@v0.31.0
export PATH="$(go env GOPATH)/bin:$PATH"
scripts/validate-build.sh
```

For the Go check alone run `scripts/build-validation/preflight.sh`.
Set `PYTHON` to a Python with PyYAML if it differs from `/usr/bin/python3`.
For Podman set `CONTAINER_TOOL=podman` and `KIND_EXPERIMENTAL_PROVIDER=podman`.
The script obtains Kustomize through the Makefile. Each image gets a new
Kind cluster and private kubeconfig. The script removes its local operator
image tags on exit. On a failure, inspect the first failing
command, the pod events and the manager logs before retrying.

## Build inventory

| Source | Recipe and context | Inputs |
| --- | --- | --- |
| Upstream ODH `.tekton` PR build on `main`, plus the existing PR and push PipelineRuns on `stable` | [Dockerfile](../Dockerfile), repository root | Native TARGETOS and TARGETARCH defaults, no overrides |
| [Downstream PR PipelineRun](https://github.com/red-hat-data-services/model-registry-operator/blob/71c55d621eb1a15ddd73bfed75007356435f4dd1/.tekton/odh-model-registry-operator-pull-request.yaml) | [Dockerfile.konflux](https://github.com/red-hat-data-services/model-registry-operator/blob/71c55d621eb1a15ddd73bfed75007356435f4dd1/Dockerfile.konflux), repository root | No build arguments, SOURCE_CODE defaults to dot, CGO and strict FIPS runtime, gomod prefetch at root |

The downstream recipe is pinned by commit and SHA-256 and built against the
upstream checkout. Review both linked files before updating the revision and
digest in [validate-build.sh](../scripts/validate-build.sh). The inventory
allows the `main` PR PipelineRun alone, or that file plus the two existing
`stable` PipelineRuns after a sync. Any other inventory or SHA-256 checksum
change stops the lane for review. The workflow
runs this check only in `opendatahub-io/model-registry-operator`, since
downstream repositories carry their own `.tekton` files; set `CHECK_TEKTON=false`
to skip it locally. CI covers Linux x86_64.
The downstream ARM64 leg, source image, index, signing, policy and downstream
source changes are outside this check.

The Go preflight warms a fresh module cache, verifies modules, compiles the
manager in a scratch copy with proxy and direct lookup disabled and compares
both module files. It does not reproduce a network-isolated Konflux image
build. The Docker builds use the network. Neither recipe installs Python
packages or RPMs. PyYAML is a test tool.

## What the lane exercises

- Read the numeric image user and execute the manager help for all three modes.
  Extract `/opt/manifests-template/modelregistry` from each image. Render
  default, OpenShift, Catalog and composed ODH there, plus AIHub from
  `config/overlays/aihub`, the source consumed by the parent operator.
- Check manager flags, duplicate environment names, image replacements, expected
  CRDs and Deployments, role references and namespaced service accounts.
  Both images are seeded into every `params.env` and asserted after rendering,
  so a mis-wired replacement fails. The operand key differs by overlay: ODH core
  reads `IMAGES_REST_SERVICE`, AIHub reads `RELATED_IMAGE_ODH_MODEL_REGISTRY_IMAGE`,
  and Catalog managers declare no operand. Default and OpenShift carry static
  defaults and are only checked for internal consistency.
  Require both cluster manager and namespaced election grants. Kind performs
  strict server dry-runs except for OpenShift Template and ServiceMonitor.
  These checks do not evaluate every permission or external RBAC consumer.
- Load the built image with pull policy Never. Deploy the default manager,
  wait for CRD establishment and rollout, then apply the existing
  [MySQL sample](../config/samples/mysql/kustomization.yaml) through a
  [test overlay](../manifests/pr-testing/kustomization.yaml) that reduces
  database memory use on the single Kind node. Require registry
  availability and a controller-owned Deployment using the supplied registry
  digest. Check manager readiness, image, non-root policy, zero restarts and
  both HTTP health endpoints. A reported runtime UID of zero fails the check.
  Require pod `runAsNonRoot` and reject any manager override that disables it.
  Reject UID 0 whether set on the manager or inherited from the pod. If the
  node omits the runtime UID, warn and rely on these checks and the numeric
  non-root image user. The registry digest comes from a live pull of
  the default tag. Quay, Oracle MySQL and node image availability affect runs.
- [Build](../.github/workflows/build.yml) owns generation drift, tests and Go
  lint. [Kube-linter](kube-linter.md) owns manifest lint. The main-branch
  publish workflow remains separate.

## Jira scope

The December 2026 review sampled RHOAIENG AI Hub issues updated in the previous
180 days, repository mentions and MR condition, management-state and pod-health
test names. The rows describe observed symptoms, without inferring root causes.

| Jira | Test or symptom | Coverage |
| --- | --- | --- |
| RHOAIENG-100439, 100441, 100442, 100443 | Catalog Deployment, Service, pod and operator enablement tests | Partial. Missing packaged Catalog manager or broken substitution fails locally. Live Catalog resources and enablement remain uncovered. |
| RHOAIENG-103141, 101149, 100377 | `test_mr_condition_in_dsc` and `Validate_component_enabled` | Uncovered. The parent operator owns DSC conditions and component enablement. |
| RHOAIENG-102339 | Managed state lost on upgrade | Uncovered. Requires a platform upgrade. |
| RHOAIENG-103231, 101226, 101227 | `test_register_model_with_valid_ca` | Uncovered. External database TLS and peer registration need integration tests. |
| RHOAIENG-56617, 64763 | Async upload Python hermetic dependencies | Uncovered. The job image builds in a different repository. |
| RHOAIENG-69109 | Route connection failures after Catalog restart | Uncovered. Needs OpenShift routing and proxy TLS. |

The [platform operator](https://github.com/opendatahub-io/opendatahub-operator/blob/main/manifests-config.yaml)
consumes `aihub` from `config`. Its [registered AIHub suite](https://github.com/opendatahub-io/opendatahub-operator/blob/main/tests/e2e/controller_test.go)
is the place to verify Managed state, child readiness and DSC propagation
against an updated component pin. This lane does not install the product,
run the platform suite or provide release sign-off.

## Local fault evidence

These are excerpts from December 18, 2026 runs against temporary files, local
images and a disposable Kind cluster. Each row describes a separate mutation.
The summary and path tests executed the workflow shell blocks with supplied
job results and NUL-delimited file lists. Runtime assertion tests used synthetic
Kubernetes responses and a passing control. They do not prove a live crash
recovery or a hosted workflow result.

| Injection | Observed failure or gate decision |
| --- | --- |
| Add or change a `.tekton` file outside the allowlist | `Review new .tekton targets and update the build inventory` |
| Corrupt the pinned recipe | `shasum: WARNING: 1 computed checksum did NOT match` |
| Empty the module checksum file | `missing or empty go.sum` |
| Remove just the Cobra checksum | `missing go.sum entry for module providing package github.com/spf13/cobra` |
| Import an undeclared Go package | `cannot find module providing package example.invalid/missing: import lookup disabled by -mod=readonly` |
| Add a missing COPY source to the local image | `copier: stat: "/missing-input": no such file or directory` |
| Set USER to 0 | `Unsafe image user 0` |
| Replace the entrypoint | `executable file /no-manager` missing, exit 127 |
| Remove the ODH core directory from the extracted image tree | `accumulating resources from 'core'` failed with `no such file or directory` |
| Empty the bundle or remove the CRD | `default CRD inventory mismatch` |
| Duplicate a service account | `default has duplicate resources` |
| Remove the manager | `default manager inventory mismatch` |
| Change the role name or subject namespace | `references missing role` or `references missing account` |
| Drop the election binding | `missing leader-election grant` |
| Duplicate an environment entry | `duplicate environment variable` |
| Change the manager command or add an unknown flag | `unexpected manager command` or `unsupported flag --bad-flag` |
| Change default or composed Catalog image | `inconsistent image` or `catalog-controller-manager operator image substitution failed` |
| Point the ODH core or AIHub operand replacement at another `params.env` key | `model-registry-operator-controller-manager operand image substitution failed` and `aihub-controller-manager operand image substitution failed` |
| Server dry-run with negative replicas | `spec.replicas: Invalid value: -1: must be greater than or equal to 0` |
| Server dry-run with no storage version | `must have exactly one version marked as storage version` |
| Wrong registry owner or REST image | `Unexpected registry owner or image, expected operand` |
| Manager image mismatch, non-root disabled, unready or one restart | `Expected one ready manager running manager with a non-root policy and zero restarts` |
| Report UID 0 | `Manager pod runs as root` |
| Omit runtime UID and disable `runAsNonRoot` on the manager or set UID 0 on the manager or pod | Rejected before health probes |
| Omit the manager status `user` field | Warned about the missing runtime UID and continued through both health checks |
| Return a nonzero client status from either health endpoint | Both probes exited 1 independently |
| Add Dockerfile to docs-only input, or include a newline in an API file name | `relevant=true` versus `relevant=false` for docs alone |
| Skip a relevant build, fail or cancel a job, omit gate output, or report success for an irrelevant build | Summary exited 1 for all seven invalid combinations. Both allowed combinations exited 0. |
| Fail the gate, or leave its output empty, ahead of Build | Build runs instead of skipping. Only an explicit `relevant=false` skips it. Evaluated from the condition, not from a hosted run. |

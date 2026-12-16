# Manifest validation

Run `make lint-manifests` from the root with GNU Make, Bash, Go and jq.
The `kube-linter` job runs this command on every pull request and merge group.
It verifies both fixtures first, then runs every profile independently.
Any unreviewed finding, stale exception, missing input, failed tool, empty
render or invalid report fails the command. There is no advisory switch.

Run lint against the same inputs as CI. By default, `make deploy IMG=...`
edits `config/manager/kustomization.yaml` in place. For overlays with a
`params.env` file, it edits that file instead. A local image override can
change or remove a reviewed image finding. Check `git diff -- config` and
undo only the deployment edits before rerunning lint.

## Manifest assessment

The [RHAI skill](https://github.com/red-hat-data-services/rhoai-guardrail-skills/tree/b481183/.agents/skills/rhai-kube-linter)
provided the baseline and shared engine. The [registry](../hack/lint-manifests.mk)
runs `go run sigs.k8s.io/kustomize/kustomize/v5@v5.1.1 build config/<profile>`
using checked-in parameters. The [engine](../hack/lint-manifests.sh) streams each render
through `go run github.com/mikefarah/yq/v4@v4.54.3 eval --header-preprocess=false 'select(. != null)' -`
and `go run golang.stackrox.io/kube-linter/cmd/kube-linter@v0.8.3 lint`
with the explicit config, strict input flags, plain and SARIF reports.
Each invocation uses `GOFLAGS= GOWORK=off GOTOOLCHAIN=auto`. Initial runs need
module access. The module pin identifies the linter even when it prints `development`.

| Profile under config/ | Deployment evidence | Managers | Findings |
|---|---|---|---:|
| [default](../config/default/kustomization.yaml) | Makefile deploy default | Registry | 5 |
| [overlays/aihub](../config/overlays/aihub/kustomization.yaml) | Parent [manifest source](https://github.com/opendatahub-io/opendatahub-operator/blob/a718de9/manifests-config.yaml#L52-L60) and [module path](https://github.com/opendatahub-io/opendatahub-operator/blob/a718de9/internal/controller/modules/aihub/handler.go#L38) | AIHub | 4 |
| [overlays/catalog](../config/overlays/catalog/kustomization.yaml) | README standalone install | Catalog | 4 |
| [overlays/odh](../config/overlays/odh/kustomization.yaml) | [AIHub controller](../internal/controller/aihub_controller.go#L252), [image assembly](../hack/get_aihub_manifests.sh) and build CI | Registry and Catalog | 7 |

All four profiles passed `make lint-manifests` with 20 reviewed findings.
Resources shared across profiles are counted separately for each deployment.

## Reviewed exceptions

The shared CI script reads `x-reviewed-findings` from [.kube-linter.yaml](../.kube-linter.yaml).
This section is specific to the script. Direct kube-linter runs still report
the reviewed findings. After validating the exit status, diagnostics and SARIF
report, the script compares each profile's sorted list of rule IDs and full
messages with its reviewed list. Messages include the namespace, name, kind
and API version. Both fixtures run without exceptions.

The [RHAI-138190 onboarding assessment](https://redhat.atlassian.net/browse/RHAI-138190)
identified four areas for follow-up. These risks remain until the affected
manifests are updated.

- **RBAC** covers only the listed manager bindings, roles, resources and verbs.
  The controllers deploy workloads and manage credentials. Whether every
  Secret verb is necessary remains open.
- **Images** cover the manager's exact development image. The tag remains
  mutable when deployed without substitution.
- **Isolation** covers default, AIHub and standalone Catalog only. The ODH
  child policies do not establish isolation in those other profiles.
- **Writable root** covers only the Registry manager in default and ODH.
  The hardening gap remains pending a review of filesystem writes.

When a finding is fixed, remove its entry in the same PR. Preserve any
shared YAML anchor still needed by another profile. Use `[]` for a clean
profile. A changed diagnostic, even after a tool upgrade, requires review.
Changes producing identical diagnostics remain outside this comparison.

## Check matrix and disposition

All 38 checks in [the explicit list](../.kube-linter.yaml) are enabled.
No prior kube-linter config or ignore annotations were found. The existing
RBAC drift test and other CI checks remain in place.

| Checks | Render evidence and results |
|---|---|
| Container privileges, host access, mounts, capabilities and sysctls (13) | All profiles run manager containers. `no-read-only-root-fs` flags Registry in default and ODH (2). Verify write needs before changing the base. |
| RBAC (7 including the three controls below) | Each manager binding grants Deployment creation and Secret access (5 each). AIHub installs child roles with these grants. Review scope before changing grants. No blanket binding exemption. |
| Secret environment and ServiceAccounts (4) | Manager pod specs reference dedicated accounts and configure environment variables. No findings. |
| Network exposure and isolation (4) | `non-isolated-pod` flags default, AIHub and standalone Catalog (3). ODH policies select the two pod templates by their respective control-plane labels. Review required traffic per deployment. |
| Health checks and ServiceMonitor (5) | All managers define health checks. ODH also renders a ServiceMonitor. No findings. |
| CPU and memory (2) | Rendered managers specify resources. No findings. |
| Namespace, duplicate environment and image tag (3) | All five manager occurrences use the development `:latest` image. Review tag selection separately from release substitution. No other findings. |

Registry, Catalog and AIHub refer respectively to `model-registry-operator-controller-manager`,
`catalog-controller-manager` and `aihub-controller-manager`. Their ClusterRoleBindings
are `model-registry-operator-manager-rolebinding`, `catalog-manager-rolebinding`
and `aihub-manager-rolebinding`. The bound roles grant create on deployments
and create, delete, get, list, patch, update and watch on secrets.
AIHub's union design is documented in [the RBAC test](../internal/controller/aihub_rbac_test.go).
These static results cannot establish minimum necessary privileges, runtime
aggregation, admission decisions or effective access.

## Committed fixture evidence

The renders include ClusterRoleBindings, RoleBindings and ServiceAccounts.
The [positive](../hack/testdata/kube-linter/positive.yaml) lint exited 1
with exactly four diagnostics. The [negative](../hack/testdata/kube-linter/negative.yaml)
lint exited 0 with none. The script asserts the complete rule ID multiset.

| Custom check | Positive control | Negative control |
|---|---|---|
| no-system-group-binding | system:authenticated (1) | engineers |
| sa-subject-namespace | Missing ClusterRoleBinding subject namespace (1) | Explicit team-a |
| sa-subject-exists | Wrong RoleBinding namespace and unresolved ClusterRoleBinding account (2) | Local and explicit cross-namespace accounts exist |

Existence checking needs at least one ServiceAccount in the profile.
An externally created identity can require manual classification.

## Scope limits and input inventory

The [profile registry](../hack/lint-manifests.mk) selects the four Kustomize
roots linked in the assessment table. Each build follows the current resource,
patch, generator and replacement references from that root. The
[original input inventory](https://github.com/opendatahub-io/model-registry-operator/blob/38b8f9e5572963322d2eea414262961bae35129a/docs/kube-linter.md#L109-L195)
records the files reviewed during onboarding.

OpenShift and ODH core are composed into ODH. Running either alone would
omit the bundle's policies. No published Helm roots were found. Unreferenced
ODH extras, cert-manager fragments, unused patches, sample and test data,
release copies, metadata and externally maintained manifests do not form
part of these deployments. The S3 OpenShift Template renders as a wrapper.
Processed Jobs, other upload examples, controller-generated resources, platform
overrides and live behavior are outside this assessment.

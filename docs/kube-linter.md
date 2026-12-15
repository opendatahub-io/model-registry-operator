# Manifest validation

Run `make lint-manifests` from the root with GNU Make, Bash, Go and jq.
The `kube-linter` job runs this command on every pull request and merge group.
It verifies both fixtures first, then runs every profile independently.
Any unreviewed finding, stale exception, missing input, failed tool, empty
render or invalid report fails the command. There is no advisory switch.

## Assessment at 094a58c

The [RHAI skill](https://github.com/red-hat-data-services/rhoai-guardrail-skills/tree/b481183/.agents/skills/rhai-kube-linter)
provided the baseline and shared engine. The [registry](../hack/lint-manifests.mk)
runs `go run sigs.k8s.io/kustomize/kustomize/v5@v5.1.1 build --enable-helm config/<profile>`
using checked-in parameters. The [engine](../hack/lint-manifests.sh) streams each render
through `go run github.com/mikefarah/yq/v4@v4.54.3 eval --header-preprocess=false 'select(. != null)' -`
and `go run golang.stackrox.io/kube-linter/cmd/kube-linter@v0.8.3 lint`
with the explicit config, strict input flags, plain and SARIF reports.
Each invocation uses `GOFLAGS= GOWORK=off GOTOOLCHAIN=auto`. Initial runs need
module access. The module pin identifies the linter even when it prints `development`.

| Profile under config/ | Deployment evidence | Managers | Findings |
|---|---|---|---:|
| default | Makefile deploy default | Registry | 7 |
| overlays/aihub | Parent [manifest source](https://github.com/opendatahub-io/opendatahub-operator/blob/a718de9/manifests-config.yaml#L52-L60) and [module path](https://github.com/opendatahub-io/opendatahub-operator/blob/a718de9/internal/controller/modules/aihub/handler.go#L38) | AIHub | 6 |
| overlays/catalog | README standalone install | Catalog | 6 |
| overlays/odh | [AIHub controller](../internal/controller/aihub_controller.go#L252), [image assembly](../hack/get_aihub_manifests.sh) and build CI | Registry and Catalog | 11 |

In the initial assessment, all render and filter stages exited 0. Each lint
exited 1 and Make exited 2. The 30 findings count repeated resources in
distinct deployment contexts.

## Reviewed exceptions for PR #801

The shared CI script reads `x-reviewed-findings` from [.kube-linter.yaml](../.kube-linter.yaml).
This section is specific to the script. Direct kube-linter runs still report
the original findings. After validating the exit status, diagnostics and SARIF
report, the script compares each profile's sorted list of rule IDs and full
messages with its reviewed list. Messages include the namespace, name, kind
and API version. Both fixtures run without exceptions.

The current exceptions defer changes to the operator during CI onboarding.
They preserve these risks until the affected manifests are updated.

- **RBAC** covers only the listed manager bindings, roles, resources and verbs.
  The controllers deploy workloads and manage credentials. Whether every
  Secret verb is necessary remains open.
- **Images and probes** cover the manager's exact development image and the
  two undeclared numeric HTTP probe ports at 8081. The tag remains mutable
  when deployed without substitution. Probe reachability is unverified.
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

| Checks | Render evidence and initial results |
|---|---|
| Container privileges, host access, mounts, capabilities and sysctls (13) | All profiles run manager containers. `no-read-only-root-fs` flags Registry in default and ODH (2). Verify write needs before changing the base. |
| RBAC (7 including the three controls below) | Each manager binding grants Deployment creation and Secret access (5 each). AIHub installs child roles with these grants. Review scope before changing grants. No blanket binding exemption. |
| Secret environment and ServiceAccounts (4) | Manager pod specs reference dedicated accounts and configure environment variables. No findings. |
| Ports, Services and isolation (4) | `non-isolated-pod` flags default, AIHub and standalone Catalog (3). ODH policies select the two pod templates by their respective control-plane labels. Review required traffic per deployment. |
| Probes and ServiceMonitor (5) | Every manager uses HTTP probe port 8081 without declaring it (5 liveness and 5 readiness). This declaration gap alone does not establish a failed probe. ODH also renders a ServiceMonitor. |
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

OpenShift and ODH core are composed into ODH. Running either alone would
omit the bundle's policies. No published Helm roots were found. Unreferenced
ODH extras, cert-manager fragments, unused patches, sample and test data,
release copies, metadata and externally maintained manifests do not form
part of these deployments. The S3 OpenShift Template renders as a wrapper.
Processed Jobs, other upload examples, controller-generated resources, platform
overrides and live behavior are outside this assessment.

The following 81 tracked inputs include bases, transformations and parameters.
The registry follows Kustomize references automatically. Refresh this snapshot
when deployment roots or dependencies change.

```text
config/crd/bases/modelregistry.opendatahub.io_modelregistries.yaml
config/crd/kustomization.yaml
config/crd/kustomizeconfig.yaml
config/default/kustomization.yaml
config/default/manager_auth_proxy_patch.yaml
config/jobs-async-upload/jobs-async-upload-s3-to-oci-template.yaml
config/jobs-async-upload/kustomization.yaml
config/manager/kustomization.yaml
config/manager/manager.yaml
config/overlays/aihub/aihub.opendatahub.io_catalogs.yaml
config/overlays/aihub/components.platform.opendatahub.io_aihubs.yaml
config/overlays/aihub/kustomization.yaml
config/overlays/aihub/manager.yaml
config/overlays/aihub/metrics_service.yaml
config/overlays/aihub/params.env
config/overlays/aihub/rbac/clusterrolebinding.yaml
config/overlays/aihub/rbac/kustomization.yaml
config/overlays/aihub/rbac/leader_election_role.yaml
config/overlays/aihub/rbac/leader_election_role_binding.yaml
config/overlays/aihub/rbac/metrics_auth_role.yaml
config/overlays/aihub/rbac/metrics_auth_role_binding.yaml
config/overlays/aihub/rbac/role.yaml
config/overlays/aihub/rbac/service_account.yaml
config/overlays/aihub/rbac/tls_profile_reader_role.yaml
config/overlays/aihub/rbac/tls_profile_reader_role_binding.yaml
config/overlays/aihub/replacements.yaml
config/overlays/catalog/aihub.opendatahub.io_catalogs.yaml
config/overlays/catalog/kustomization.yaml
config/overlays/catalog/manager.yaml
config/overlays/catalog/params.env
config/overlays/catalog/rbac/clusterrolebinding.yaml
config/overlays/catalog/rbac/kustomization.yaml
config/overlays/catalog/rbac/leader_election_role.yaml
config/overlays/catalog/rbac/leader_election_role_binding.yaml
config/overlays/catalog/rbac/metrics_auth_role.yaml
config/overlays/catalog/rbac/metrics_auth_role_binding.yaml
config/overlays/catalog/rbac/role.yaml
config/overlays/catalog/rbac/service_account.yaml
config/overlays/catalog/rbac/tls_profile_reader_role.yaml
config/overlays/catalog/rbac/tls_profile_reader_role_binding.yaml
config/overlays/catalog/replacements.yaml
config/overlays/catalog/webhook.yaml
config/overlays/catalog/webhook_service.yaml
config/overlays/odh/core/kustomization.yaml
config/overlays/odh/core/params.env
config/overlays/odh/core/patches/auth_proxy_service_patch.yaml
config/overlays/odh/core/patches/delete-namespace.yaml
config/overlays/odh/core/patches/manager_auth_proxy_patch.yaml
config/overlays/odh/core/patches/manager_istio_config_patch.yaml
config/overlays/odh/core/patches/manager_migration_env_patch.yaml
config/overlays/odh/core/patches/manager_webhook_patch.yaml
config/overlays/odh/core/patches/mutatingwh_cainjection_patch.yaml
config/overlays/odh/core/patches/servicemonitor_selector_patch.yaml
config/overlays/odh/core/patches/validatingwh_cainjection_patch.yaml
config/overlays/odh/core/patches/webhook_in_modelregistries.yaml
config/overlays/odh/core/patches/webhook_service_patch.yaml
config/overlays/odh/core/replacements.yaml
config/overlays/odh/kustomization.yaml
config/overlays/odh/network-policies/catalog-operator-network-policy.yaml
config/overlays/odh/network-policies/kustomization.yaml
config/overlays/odh/network-policies/model-registry-operator-network-policy.yaml
config/overlays/openshift/kustomization.yaml
config/overlays/openshift/servicemonitor_patch.yaml
config/overlays/openshift/tls_clusterrole.yaml
config/overlays/openshift/tls_clusterrole_binding.yaml
config/prometheus/kustomization.yaml
config/prometheus/monitor.yaml
config/rbac/auth_proxy_service.yaml
config/rbac/kustomization.yaml
config/rbac/leader_election_role.yaml
config/rbac/leader_election_role_binding.yaml
config/rbac/metrics_auth_role.yaml
config/rbac/metrics_auth_role_binding.yaml
config/rbac/metrics_reader_role.yaml
config/rbac/role.yaml
config/rbac/role_binding.yaml
config/rbac/service_account.yaml
config/webhook/kustomization.yaml
config/webhook/kustomizeconfig.yaml
config/webhook/manifests.yaml
config/webhook/service.yaml
```

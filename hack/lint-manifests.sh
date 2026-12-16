#!/usr/bin/env bash
# Adapted from rhai-kube-linter b481183. Check a single isolated render
# or a fixture with the same pinned tools and report validation.
# Submit shared engine fixes to red-hat-data-services/rhoai-guardrail-skills
# (.agents/skills/rhai-kube-linter) first, then sync them here to avoid drift.
set -euo pipefail

config=".kube-linter.yaml"
kube_linter_version="v0.8.3"
yq_version="v4.54.3" # null-document filter, module-pinned

die() {
  printf 'kube-linter: ERROR: %s\n' "$1"
  exit 1
}

cd "$(dirname "${BASH_SOURCE[0]}")/.." || die "cannot enter the repository root"
[ -f "$config" ] || die "lint configuration file is missing"
command -v go >/dev/null || die "Go is required"
command -v jq >/dev/null || die "jq is required"

profile=${1:?missing profile}
entry=${2:?missing entry}
shift 2
[ -f "$entry" ] || die "missing input $entry"
render() {
  case "$profile" in
    positive|negative) cat "$entry" ;;
    *) env GOFLAGS= GOWORK=off GOTOOLCHAIN=auto go run "$@" ;;
  esac
}

text="$(mktemp "${TMPDIR:-/tmp}/kube-linter.XXXXXX")" || die "cannot create temporary report"
report="$(mktemp "${TMPDIR:-/tmp}/kube-linter.XXXXXX")" || die "cannot create temporary report"
render_err="$(mktemp "${TMPDIR:-/tmp}/kube-linter.XXXXXX")" || die "cannot create temporary report"
lint_err="$(mktemp "${TMPDIR:-/tmp}/kube-linter.XXXXXX")" || die "cannot create temporary report"
trap 'rm -f -- "$text" "$report" "$render_err" "$lint_err" 2>/dev/null || printf "%s\n" "kube-linter: WARNING: report cleanup failed"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

tool_log() {
  # Prefix tool text and neutralize legacy Actions command syntax.
  sed 's/[[:cntrl:]]/ /g; s/##\[/# #[/g; s/^/kube-linter:   /' "$1"
}

# Render errors can quote input values. Report only the line count.
suppressed_summary() { # <label> <file>
  [ -s "$2" ] || return 0
  printf 'kube-linter: %s diagnostics suppressed (%s line(s); may contain values)\n' \
    "$1" "$(wc -l < "$2" | tr -d '[:space:]')"
}

# Render, filter, and lint as one stream. The renderer and the filter
# share a pipefail subshell: together they are the render stage, so
# PIPESTATUS still carries exactly (render, lint) and the verified stream
# semantics survive — a renderer that dies mid-render fails the profile
# even when the linter reports clean findings for the partial stream, a
# SIGPIPE cascade from an early-exiting linter defers to the linter's
# failure, and a filter death on malformed render output fails the render
# stage too.
set +e
( set -o pipefail
  render "$@" |
    env GOFLAGS= GOWORK=off GOTOOLCHAIN=auto go run "github.com/mikefarah/yq/v4@$yq_version" \
      eval --header-preprocess=false 'select(. != null)' -
) 2> "$render_err" |
  env GOFLAGS= GOWORK=off GOTOOLCHAIN=auto go run "golang.stackrox.io/kube-linter/cmd/kube-linter@$kube_linter_version" lint \
    --config "$config" --fail-if-no-objects-found --fail-on-invalid-resource \
    --format plain --output "$text" --format sarif --output "$report" - \
    > "$lint_err" 2>&1
statuses=("${PIPESTATUS[@]}")
set -e
render_status="${statuses[0]}"
lint_status="${statuses[1]}"

if [ "$render_status" -ne 0 ]; then
  # A renderer killed by SIGPIPE means the linter exited before draining
  # stdin — usually a configuration error, whose failure is the root
  # cause: fall through to the linter classification below, which fails
  # closed. Any other renderer failure fails here, whatever the linter
  # said about the partial stream.
  if [ "$lint_status" -eq 0 ] ||
    { [ "$render_status" -ne 141 ] && ! grep -q 'signal: broken pipe' "$render_err"; }; then
    printf 'kube-linter: ERROR [%s] render failed (exit %s, %s)\n' "$profile" "$render_status" "$entry"
    suppressed_summary renderer "$render_err"
    exit 1
  fi
fi

if grep -q '^Error: no valid objects found$' "$lint_err"; then
  printf 'kube-linter: ERROR [%s] render produced no objects (%s)\n' "$profile" "$entry"
  tool_log "$lint_err"
  exit 1
fi

status="$lint_status"
if [ ! -s "$text" ] || ! IFS=$'\t' read -r summary operational count < <(jq -ers '
  select(length == 1) | .[0]
  | select(.version == "2.1.0" and (.runs | type == "array" and length == 1))
  | .runs[0]
  | select((.tool.driver.rules | type == "array" and length > 0)
      and all(.tool.driver.rules[]; .id | type == "string" and length > 0)
      and (.invocations[0].executionSuccessful | type == "boolean")
      and (.results == null or (.results | type == "array")))
  | (.tool.driver.rules | map(.id)) as $rules
  | (.results // []) as $results
  | select(all($results[]; (.message.text | type == "string")
      and (.ruleId as $id | $id == "failed-to-load-object" or ($rules | index($id) != null))))
  | [.invocations[0].executionSuccessful,
     ([$results[] | select(.ruleId == "failed-to-load-object" or
         (.message.text | startswith("error evaluating CEL check expression:")
                        or startswith("error while processing resource:")))] | length),
     ($results | length)] | @tsv
' "$report" 2>/dev/null); then
  printf 'kube-linter: ERROR [%s] missing or invalid lint report (%s)\n' "$profile" "$entry"
  tool_log "$text"
  tool_log "$lint_err"
  exit 1
fi

# go run can return 1 for both findings and tool failures. Check stderr
# against the messages expected from pinned kube-linter v0.8.3 — and from
# the go command itself: when a pinned module needs a newer toolchain,
# GOTOOLCHAIN=auto prints `go: <module> requires go >= <v>; switching to
# go<v>` to stderr before exec'ing the switch. Informational, not a
# failure.
known=true
if ! awk -v status="$status" -v count="$count" '
  !NF || /^go: downloading / || /^go: toolchain / ||
    /^go: .* requires go >= .*; switching to go/ ||
    /^Wrote (plain|sarif) output to / { next }
  /^Flag --fail-on-invalid-resource has been deprecated, Use \047schema-validation\047 builtin check or kubeconform template for better schema validation\.$/ { next }
  /^Error: found [0-9]+ lint errors?$/ && status == 1 && $3 == count && count > 0 { next }
  /^exit status 1$/ && status == 1 && count > 0 { next }
  { bad=1 }
  END { exit bad }
' "$lint_err"; then
  known=false
  tool_log "$lint_err"
fi

# A missing namespace also makes that ClusterRoleBinding subject
# unresolvable. Require both diagnostics as well as the cross-namespace case.
if [[ "$profile" == positive ]]; then
  if [[ "$known:$status:$summary:$operational" == true:1:false:0 ]] &&
    jq -e '[.runs[0].results[].ruleId] | sort == [
      "no-system-group-binding", "sa-subject-exists", "sa-subject-exists", "sa-subject-namespace"
    ]' "$report" >/dev/null; then
    echo "kube-linter: positive controls passed"
    exit 0
  fi
  tool_log "$text"
  die "unexpected positive fixture result"
fi

case "$known:$status:$summary:$operational:$count" in
  true:0:true:0:0|true:1:false:0:[1-9]*) ;;
  *)
    tool_log "$text"
    die "[$profile] lint could not complete ($entry, exit $status)" ;;
esac

if [[ "$profile" == negative ]]; then
  if [[ "$count" != 0 ]]; then
    tool_log "$text"
    die "unexpected negative fixture result"
  fi
  echo "kube-linter: negative controls passed"
  exit 0
fi

# Only compare completed lint runs. The pinned SARIF messages include the
# resource identity. Sorting keeps duplicate findings significant.
if ! env GOFLAGS= GOWORK=off GOTOOLCHAIN=auto go run "github.com/mikefarah/yq/v4@$yq_version" \
    eval -o=json '.["x-reviewed-findings"]' "$config" |
  jq -es --arg profile "$profile" --slurpfile report "$report" '
    length == 1 and (.[0][$profile] | type == "array") and
    ((.[0][$profile] | sort) ==
     ([$report[0].runs[0].results[]? | [.ruleId, .message.text]] | sort))
  ' >/dev/null; then
  tool_log "$text"
  die "[$profile] findings differ from x-reviewed-findings in $config. Review new findings and remove stale exceptions."
fi
echo "kube-linter: [$profile] $count reviewed finding(s), no unexpected findings ($entry)"

#!/usr/bin/env bash
# Check an app's rendered workloads against the repo's Kyverno policies, offline.
#
# Usage: check-app.sh -n <namespace> <flux-kustomization> [<flux-kustomization>...]
#          [-p <flux-tree>] [-e <extra-exception.yaml>]... [--no-exceptions] [--explain]
#
# Renders (with flate):
#   - every ValidatingPolicy the cluster runs (the kyverno-policies Flux Kustomization + its chart)
#   - each named Flux Kustomization, plus the chart output of every HelmRelease it contains
# then expands every workload (Deployment, StatefulSet, DaemonSet, Job, CronJob, ReplicaSet) into
# the Pod it would create and runs `kyverno apply` against those Pods.
#
# Why Pods: some exceptions here match labels that exist only on the pod template, so they don't
# match the controller object. Evaluating Pods gives the result that matters for admission of pods;
# check controller-level PolicyReports live (references/policy-reports.md).
#
# Exceptions: every policyexception-*.yaml in the repo is included by default, so the result shows
# what the cluster would actually report. Use --no-exceptions to see the raw violations, and -e to
# try a draft exception that isn't committed yet.
#
# Every loaded PolicyException must carry a policies.kyverno.io/justification annotation; if one
# doesn't, the script names it and exits 3 without checking.
set -euo pipefail

ns="" path="" no_ex=0 explain=0
kss=() extra=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    -n) ns="$2"; shift 2 ;;
    -p) path="$2"; shift 2 ;;
    -e) extra+=("$2"); shift 2 ;;
    --no-exceptions) no_ex=1; shift ;;
    --explain) explain=1; shift ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    *) kss+=("$1"); shift ;;
  esac
done
[[ -n "$ns" && ${#kss[@]} -gt 0 ]] || { sed -n '2,6p' "$0" >&2; exit 2; }

for bin in flate kyverno yq; do
  command -v "$bin" >/dev/null || { echo "missing required tool: $bin" >&2; exit 2; }
done

root="$(git rev-parse --show-toplevel)"
path="${path:-$root/kubernetes}"
export FLATE_NO_PROGRESS=1
# Always pass -p explicitly: an inherited FLATE_PATH may point at a different checkout.
flate_args=(-p "$path")

work="$(mktemp -d "${TMPDIR:-/tmp}/kyverno-check.XXXXXX")"
trap '[[ -n "${KEEP:-}" ]] && echo "kept $work" >&2 || rm -rf "$work"' EXIT

echo "render: policies" >&2
flate build ks kyverno-policies -n kyverno "${flate_args[@]}" --only-kinds ValidatingPolicy > "$work/p1.yaml"
flate build hr kyverno-policies -n kyverno "${flate_args[@]}" --only-kinds ValidatingPolicy > "$work/p2.yaml"
yq 'select(.kind == "ValidatingPolicy")' "$work/p1.yaml" "$work/p2.yaml" > "$work/policies.yaml"

: > "$work/rendered.yaml"
for ks in "${kss[@]}"; do
  echo "render: ks $ns/$ks" >&2
  flate build ks "$ks" -n "$ns" "${flate_args[@]}" > "$work/ks-$ks.yaml"
  cat "$work/ks-$ks.yaml" >> "$work/rendered.yaml"
  # HelmRelease objects keep their own namespace (targetNamespace already applied by flate).
  while IFS=' ' read -r hr_ns hr_name; do
    [[ -n "$hr_name" ]] || continue
    echo "render: hr $hr_ns/$hr_name" >&2
    flate build hr "$hr_name" -n "$hr_ns" "${flate_args[@]}" >> "$work/rendered.yaml"
  done < <(yq 'select(.kind == "HelmRelease") | (.metadata.namespace // "'"$ns"'") + " " + .metadata.name' "$work/ks-$ks.yaml")
done

# Expand workloads into Pods. CronJob -> jobTemplate.spec.template; others -> spec.template.
# shellcheck disable=SC2016 # $w is a yq variable, not a shell one
yq '
  select(.kind == "Pod" or .kind == "Deployment" or .kind == "StatefulSet" or .kind == "DaemonSet"
         or .kind == "ReplicaSet" or .kind == "Job" or .kind == "CronJob")
  | . as $w
  | (if $w.kind == "CronJob" then $w.spec.jobTemplate.spec.template
     elif $w.kind == "Pod" then $w
     else $w.spec.template end)
  | {"apiVersion": "v1", "kind": "Pod",
     "metadata": {"name": ($w.metadata.name + "-" + ($w.kind | downcase)),
                  "namespace": ($w.metadata.namespace // "'"$ns"'"),
                  "labels": (.metadata.labels // {}),
                  "annotations": (.metadata.annotations // {})},
     "spec": .spec}
' "$work/rendered.yaml" > "$work/pods.yaml"

if [[ ! -s "$work/pods.yaml" ]] || ! grep -q 'kind: Pod' "$work/pods.yaml"; then
  echo "no workloads rendered for: ${kss[*]} (nothing for pod policies to check)" >&2
  exit 0
fi
echo "pods: $(yq '.metadata.name' "$work/pods.yaml" | grep -v '^---$' | tr '\n' ' ')" >&2

ex_args=()
if [[ $no_ex -eq 0 ]]; then
  while IFS= read -r f; do ex_args+=(--exception "$f"); done \
    < <(find "$path" -path '*/exceptions/*' -name '*.yaml' ! -name kustomization.yaml -print0 \
        | xargs -0 grep -l 'kind: PolicyException' 2>/dev/null || true)
fi
for f in "${extra[@]+"${extra[@]}"}"; do ex_args+=(--exception "$f"); done

# House rule: every PolicyException must carry a justification annotation.
unjustified=0
for (( i = 1; i < ${#ex_args[@]}; i += 2 )); do
  f="${ex_args[$i]}"
  missing="$(yq 'select(.kind == "PolicyException")
    | select((.metadata.annotations["policies.kyverno.io/justification"] // "") == "")
    | .metadata.name' "$f" | grep -v '^---$' || true)"
  if [[ -n "$missing" ]]; then
    echo "missing policies.kyverno.io/justification: $f ($missing)" >&2
    unjustified=1
  fi
done
[[ $unjustified -eq 0 ]] || { echo "refusing to check: add a justification to every PolicyException" >&2; exit 3; }

apply_args=("$work/policies.yaml" --resource "$work/pods.yaml" --remove-color)
[[ $explain -eq 1 ]] && apply_args+=(--explain)
echo "exceptions loaded: $(( ${#ex_args[@]} / 2 ))" >&2
kyverno apply "${apply_args[@]}" "${ex_args[@]+"${ex_args[@]}"}"

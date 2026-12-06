# Live checking with PolicyReports

Kyverno writes a namespaced `PolicyReport` (`polr`, `wgpolicyk8s.io/v1alpha2`) per evaluated
resource: Pods and, through autogen, their controllers. Each report has a summary
(`pass`/`fail`/`warn`/`error`/`skip`) and per-policy results. Reports update on admission and on
Kyverno's periodic background scan, so a freshly changed workload can take a little while to show
new results.

Reading the cluster is read-only and safe. Changing live objects is not this skill's job; fixes go
through Git.

## Quick checks

```bash
# Overview of one namespace (the NAME column is the resource; KIND/NAME columns show scope)
kubectl get polr -n <ns>

# Everything with failures, cluster-wide: namespace, resource, failing policies
kubectl get polr -A -o json | jq -r '.items[] | select(.summary.fail > 0)
  | "\(.metadata.namespace)\t\(.scope.kind)/\(.scope.name)\t" +
    ([.results[] | select(.result=="fail") | .policy] | unique | join(","))'

# One app: pass/fail/skip per scoped resource
kubectl get polr -n <ns> -o json | jq -r '.items[] | select(.scope.name | test("^<app>"))
  | "\(.scope.kind)/\(.scope.name)\tpass=\(.summary.pass) fail=\(.summary.fail) skip=\(.summary.skip)"'

# Failure messages for one resource
kubectl get polr -n <ns> -o json | jq -r '.items[] | select(.scope.name=="<pod-or-controller>")
  | .results[] | select(.result=="fail") | "\(.policy): \(.message)"'
```

## Reading results

- **Pod-scoped results are authoritative.** If a controller report (`StatefulSet/x`) shows `fail`
  while its Pod report (`Pod/x-0`) shows `skip`, the exception matches a pod-only label and misses
  the autogen controller check (see `exceptions.md`). It isn't a new violation, but it matters
  before switching to `Deny`. Exceptions on `app.kubernetes.io/name` usually cover both.
- **`skip`** means an exception matched. Confirm it's the one you expect via the result's `policy`
  and the exception list below.
- **`error`** means the policy couldn't evaluate (malformed object, CEL error). Read the message,
  because it isn't a pass.
- **Runtime-created pods** (operator-spawned, controller Jobs) appear only here. This is the only
  place to verify them.

## Is a policy blocking or just reporting?

```bash
kubectl get validatingpolicies.policies.kyverno.io \
  -o custom-columns=NAME:.metadata.name,ACTIONS:.spec.validationActions
```

`[Audit]` means failures are only reported, and `[Deny]` means the API server rejects the object. In
Git, the chart's bundle takes `validationFailureAction` from `kubernetes/apps/kyverno/kyverno/policies/helmrelease.yaml`.
The chart only recognizes `Audit` and `Enforce` (capitalized); anything else falls back to Audit.
Confirm by rendering with flate and checking `.spec.validationActions`, rather than trusting the
value in the file.

## Exceptions in the cluster

```bash
kubectl get policyexceptions.policies.kyverno.io -n kyverno-exceptions
kubectl get policyexceptions.policies.kyverno.io -n kyverno-exceptions <name> -o yaml
```

Use the full resource name. The short `polex` resolves to the deprecated `kyverno.io/v2` kind, and
prints a deprecation warning with no results.

## When a pod is denied

A denied create shows up in the controller's events, not as a crash:

```bash
kubectl describe <deployment|statefulset|replicaset> -n <ns> <name> | sed -n '/Events/,$p'
kubectl get events -n <ns> --field-selector reason=FailedCreate
```

The message names the policy. Reproduce offline with `check-app.sh`, then fix or except in Git.

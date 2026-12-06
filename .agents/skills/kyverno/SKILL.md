---
name: kyverno
description: |-
  Pod security for existing workloads in this repo: Kyverno policies, PolicyReports, PolicyExceptions, securityContext, and ServiceAccount tokens. Load it before touching any of these; general Kubernetes knowledge gives the wrong answer here, because this repo has its own policy set, an offline check script, an exceptions namespace with justification rules, and a token convention (ADR 0012).

  Use this skill whenever the user wants to:
  - know why a pod was denied or flagged, or what a policy failure means;
  - check a new or changed app against "our policies" before pushing;
  - decide whether a root, chown, capability, hostPath, or writable-filesystem need gets fixed or excepted;
  - write, review, or tighten an exception file;
  - harden securityContext, or disable SA token automount and add a projected token.

  Prefer it over add-app and flate for these tasks. Not for scaffolding apps, plain rendering, Flux dependency errors, SOPS, Renovate, or conceptual PSA-vs-Kyverno questions.
---

# Kyverno policy compliance

Admission policy here is Kyverno `ValidatingPolicy` (CEL). Two sources, both reconciled by the
`kyverno-policies` Flux Kustomization in `kubernetes/apps/kyverno/kyverno/policies/`:

- The `kyverno-policies` chart's **restricted Pod Security Standard** bundle (18 policies:
  capabilities, host namespaces/paths/ports/probes/process, privilege escalation, privileged, proc
  mount, SELinux, run-as-non-root ×2, AppArmor, seccomp ×2, sysctls, volume types).
- One custom policy, `kyverno-require-ro-rootfs`: every container needs
  `readOnlyRootFilesystem: true`.

They all evaluate **Pods** (Kyverno auto-generates the Deployment/StatefulSet/… variants). A policy's
`spec.validationActions` decides what a failure does: `Audit` only writes a PolicyReport, `Deny`
rejects the object. Don't assume which one is in effect; check it (see `references/policy-reports.md`)
and say which you found, because "it fails but deploys anyway" vs "it will be rejected" changes the
urgency.

## Workflow

1. **Render, then check offline.** Rendering goes through flate (use the flate skill for anything
   beyond this). The bundled script renders the policies and the app, expands every workload into
   the Pod it creates, and runs `kyverno apply` with every PolicyException in the repo:

   ```bash
   .agents/skills/kyverno/scripts/check-app.sh -n <namespace> <flux-ks> [<flux-ks>...]
   #   --no-exceptions   show raw violations, ignoring existing exceptions
   #   -e draft.yaml     include an uncommitted exception you're testing
   #   --explain         show why each policy passed/failed/skipped
   ```

   Pass **every** Flux Kustomization of the app (`flate get ks -p kubernetes -n <ns>`), e.g.
   `chaptarr chaptarr-database`. A clean result is `fail: 0, error: 0`. `skip` means an exception
   covered it.

2. **Triage each failure: fix or except.** Default to fixing. An exception is for a workload that
   genuinely cannot run within the policy, not one that just hasn't been configured to. See
   "Fix or except?" below.

3. **Fix the app**, preferring native chart values over post-rendering (next section). Tips per
   policy are in `references/remediation.md`.

4. **If an exception is warranted, file it** as the app's `<app>-exceptions` stack (see "Exception
   stacks" below; template in `references/exceptions.md`). Test it before committing:
   `check-app.sh -n <ns> <ks> -e path/to/policyexception-<x>.yaml`.

5. **Re-run the check** until it's clean, then confirm with `flate test -p kubernetes -n <ns>`.

6. **After it deploys, check the live PolicyReports** (`references/policy-reports.md`). They catch
   what offline rendering can't: pods created at runtime by operators (e.g. the resume operator's
   `pdf` pod), CRD-driven workloads, and anything set by mutating webhooks.

## Fix or except?

These are guidelines, not a formula. Every app is different, so read the app's docs, image, and
chart before deciding, and explain your reasoning either way.

- **Fix it** when the violation is a default nobody chose: a chart that leaves `securityContext`
  unset, a root default the image doesn't need, a writable rootfs that only needs `/tmp`. Most
  violations are this.
- **Research before excepting.** Check the image's docs and issues for a rootless or non-root
  variant, an env var to skip a chown/su step, a supported way to relocate writable paths, or an
  alternative image (e.g. a home-operations or distroless build). Try the fix and render it.
- **Except it** when the requirement is intrinsic to what the workload does: a CNI or CSI node
  plugin needing host access, a VPN sidecar needing `NET_ADMIN` and `/dev/net/tun`, a headless
  browser that writes all over its rootfs, an s6/LinuxServer image that must start as root to drop
  privileges. Except only the specific policies that fail, for only the pods that need it, and say
  why in the justification.
- **Partial is normal.** Fix what you can and except only the remainder (e.g. flaresolverr runs
  non-root, drops ALL, no escalation, and is excepted only from `kyverno-require-ro-rootfs`).

## Fixing: chart values first

Always prefer the chart's own values, so the fix survives chart upgrades and stays readable:

1. **Native values.** For bjw-s app-template, `defaultPodOptions` (pod `securityContext`,
   `automountServiceAccountToken`), `controllers.<c>.containers.<n>.securityContext`,
   `persistence` (emptyDir for `/tmp` and other scratch, projected volumes), `serviceAccount`.
   Other charts: look at `helm show values` (or the chart's `values.yaml`) for `securityContext`,
   `podSecurityContext`, `containerSecurityContext`, `extraVolumes`, `extraVolumeMounts`,
   `serviceAccount.automountServiceAccountToken`.
2. **`postRenderers` only when the chart has no knob.** Use a Flux `spec.postRenderers` kustomize
   patch targeted by kind plus `labelSelector`/name, and comment why values couldn't do it.
3. **Verify the fix renders** with flate (`flate build hr <app> -n <ns> -p kubernetes`) and re-run
   `check-app.sh`.

### ServiceAccount tokens (repo convention, ADR 0012)

Every workload sets `automountServiceAccountToken: false` on **both** the ServiceAccount and the pod
spec. Patching only the pod still lets anything referencing the SA get a token. Only if the app
actually calls the Kubernetes API (an operator or controller, RBAC in its chart, a kubectl/client-go
job) does it also mount a **projected** short-lived token at
`/var/run/secrets/kubernetes.io/serviceaccount`. Recipes for app-template, generic charts, and
post-renderers: `references/serviceaccount-tokens.md`.

## Exception stacks (house rules)

- One stack per app, named **`<app>-exceptions`**: a Flux Kustomization defined in the app's own
  `ks.yaml`, with `targetNamespace: kyverno-exceptions`, `path: …/<app>/exceptions`, and
  `dependsOn: kyverno` (namespace `kyverno`). The app's Kustomization `dependsOn` it, so the
  exception exists before the pods are admitted.
- Kyverno only honours exceptions in `kyverno-exceptions`; anywhere else they do nothing.
- Use `apiVersion: policies.kyverno.io/v1`, `kind: PolicyException`. `kyverno.io/v2` is deprecated.
  Each file is `exceptions/policyexception-<name>.yaml`, listed in `exceptions/kustomization.yaml`.
- **Every exception carries a `policies.kyverno.io/justification` annotation.** No exception ships
  without one. It's the record a reviewer reads to decide whether the hole is still needed, so make
  it specific: what the workload does, the exact requirement (capability, path, uid, writable dir),
  what you tried or checked that rules out a fix, which pods it's scoped to, and what the workload
  still complies with. "Needed for the app to work" isn't a justification. `check-app.sh` refuses
  any loaded exception without one.
- Scope tightly: `matchConditions` on `request.namespace` **and** a label that only the intended
  pods carry. `policyRefs` lists only the policies that actually fail. Set `reportResult: skip`.

## Things that will trip you up

- **Match a label the controller also carries.** Kyverno checks the Deployment/StatefulSet too
  (autogen), and the exception's `matchConditions` see the controller's own `metadata.labels`.
  `app.kubernetes.io/name` is on both the controller and the pod in app-template, so it covers
  both (live: `Deployment/flaresolverr` shows `skip`). A label that exists only on the pod template
  (gluetun's `egress.policy.home.arpa/vpn`, operator-made CSI DaemonSets with no labels) leaves the
  controller report at `fail` while the Pod shows `skip`: noise under `Audit`, a likely rejection
  under `Deny`. Verify, don't assume: `check-app.sh` evaluates Pods, so also check the controller's
  live PolicyReport after deploy, and flag pod-only-label exceptions when anyone plans `Deny`.
- **Offline can't see runtime pods.** Operator-spawned pods, Jobs created by controllers, and
  CRD-managed workloads only show up in live PolicyReports.
- **Secrets and CRDs are hidden in flate output by default.** Irrelevant to pod policies, but don't
  be surprised by their absence.
- **A clean render isn't a clean cluster.** Mutating webhooks (Istio, Kyverno mutations) and
  operators can change pods after render. Confirm live after deploy.

## Going deeper (load only when needed)

- `references/remediation.md`: each policy, what trips it, and fixes (app-template values, generic
  chart values, post-renderer). Read it when fixing a failure.
- `references/serviceaccount-tokens.md`: automount-off plus projected-token recipes for each
  delivery method. Read it when touching ServiceAccounts or when an app needs API access.
- `references/exceptions.md`: full exception and `ks.yaml` templates, scoping patterns, review
  checklist. Read it before writing or reviewing an exception.
- `references/policy-reports.md`: live checking with PolicyReports, checking policy modes, listing
  exceptions. Read it for any live-cluster question.

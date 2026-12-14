# PolicyException stacks

An exception is a deliberate, reviewed hole in admission policy. Keep each one narrow (only the pods
that need it, only the policies they fail) and justified (why the workload can't comply), so the
whole exception surface stays auditable from one namespace.

## Layout

```
kubernetes/apps/<namespace>/<app>/
├── ks.yaml                       # app Kustomization + <app>-exceptions Kustomization (both here)
├── app/
└── exceptions/
    ├── kustomization.yaml
    └── policyexception-<name>.yaml
```

No change is needed in the namespace's `kustomization.yaml`: it already lists `./<app>/ks.yaml`, and
the ArtifactGenerator publishes the whole app directory.

## `ks.yaml`: add the exceptions Kustomization and the dependency

```yaml
---
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: &app <app>
  namespace: <namespace>
spec:
  # ...existing app spec...
  dependsOn:
    # ...existing deps...
    - name: <app>-exceptions # exception must exist before pods are admitted
      namespace: <namespace>
---
# yaml-language-server: $schema=https://raw.githubusercontent.com/fluxcd-community/flux2-schemas/main/kustomization-kustomize-v1.json
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: <app>-exceptions
  namespace: <namespace>
  labels:
    # Without it, the namespace kustomization rewrites targetNamespace to <namespace>
    kustomize.home.arpa/target-namespace: kyverno-exceptions
spec:
  targetNamespace: kyverno-exceptions
  interval: 1h
  path: "./kubernetes/apps/<namespace>/<app>/exceptions"
  prune: true
  sourceRef:
    kind: ExternalArtifact
    name: <app> # same ExternalArtifact as the app
    namespace: flux-system
  wait: true
  dependsOn:
    - name: kyverno
      namespace: kyverno
```

## `exceptions/kustomization.yaml`

```yaml
---
# yaml-language-server: $schema=https://json.schemastore.org/kustomization
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ./policyexception-<name>.yaml
```

## `exceptions/policyexception-<name>.yaml`

```yaml
---
apiVersion: policies.kyverno.io/v1
kind: PolicyException
metadata:
  name: <namespace>-<name> # or <app>; unique within kyverno-exceptions
  annotations:
    # Required on every exception; check-app.sh refuses exceptions without it.
    policies.kyverno.io/justification: >-
      What the workload does, which specific requirement it has (capability, path, uid, writable
      dir), why it can't be met another way (what you tried or checked), and what it still complies
      with. Name the pods it is scoped to.
spec:
  matchConditions:
    - name: in-namespaces
      expression: request.namespace in ["<namespace>"]
    - name: match-labels
      expression: >-
        has(object.metadata.labels) && ("app.kubernetes.io/name" in object.metadata.labels)
        && object.metadata.labels["app.kubernetes.io/name"] == "<app>"
  policyRefs: # only the policies that actually fail
    - kind: ValidatingPolicy
      name: kyverno-require-ro-rootfs
  reportResult: skip
```

## Scoping

- **Namespace and label, always both.** A label alone would follow the pods into any namespace that
  reuses it.
- **Pick the narrowest label.** `app.kubernetes.io/name` fits a single-workload app. For one
  component of a multi-pod app, use a component label (resume's exception matches only `pdf`). When
  a cross-cutting trait defines the need, a dedicated opt-in label works (the gluetun exception
  matches `egress.policy.home.arpa/vpn: "true"`, which also drives the VPN egress policy).
- **Check the label is on the Pod and the controller.** The condition is evaluated against both the
  Pod and (autogen) the Deployment/StatefulSet/DaemonSet. Prefer a label in both
  `.metadata.labels` and `.spec.template.metadata.labels` of the rendered controller (`flate build
  hr`); `app.kubernetes.io/name` from app-template is.
- **List only failing policies.** Run `check-app.sh --no-exceptions` and copy exactly the policies it
  reports. Never add the whole bundle "to be safe".
- **One exception per distinct need** within an app (rook-ceph has one per daemon type) rather than
  one broad exception.

## Test before committing

```bash
.agents/skills/kyverno/scripts/check-app.sh -n <ns> <ks> -e kubernetes/apps/<ns>/<app>/exceptions/policyexception-<name>.yaml
```

Expect `fail: 0` with the excepted policies showing as `skip`. Then run
`flate test -p kubernetes -n <ns>`, which validates both Kustomizations and the `dependsOn` wiring.

## Known limitation: pod-only labels

If the matched label exists only on the pod template, the condition doesn't match the controller
object, so Kyverno's auto-generated controller check still fails (`fail` on the controller's
PolicyReport while the Pod report shows `skip`). Under `Audit` this is noise. Under `Deny` the
controller itself could be rejected at admission. Avoid it by matching a label the controller also
carries. When the trait label is inherently pod-only (gluetun's VPN label) or the controller is
operator-made without labels (rook CSI), point it out rather than working around it per-app.

## Review checklist

- [ ] `<app>-exceptions` Kustomization in the app's `ks.yaml`, `targetNamespace: kyverno-exceptions` plus the `kustomize.home.arpa/target-namespace: kyverno-exceptions` label, depends on `kyverno`.
- [ ] App Kustomization `dependsOn` `<app>-exceptions`.
- [ ] `policies.kyverno.io/v1` PolicyException, `reportResult: skip`.
- [ ] Namespace and label match conditions; label verified on the rendered pod template and, ideally, the controller.
- [ ] `policyRefs` exactly equal to the failing policies.
- [ ] `policies.kyverno.io/justification` present, and it says what the workload needs, what was tried or checked, which pods it covers, and what still complies.
- [ ] `check-app.sh` with `-e` shows `fail: 0`; `flate test` passes.

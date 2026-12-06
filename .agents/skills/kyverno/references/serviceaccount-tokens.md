# ServiceAccount tokens: automount off, project when needed

The repo convention (ADR 0012) has two parts:

1. **Every workload:** `automountServiceAccountToken: false` on the **ServiceAccount** and on the
   **pod spec**. The pod setting alone isn't enough: anything that references the SA directly could
   still be handed a token.
2. **Only workloads that call the Kubernetes API:** a **projected** token volume, mounted at the
   path client libraries read by default, with a short TTL.

## Does the app need API access?

Yes if any of these apply: it's an operator or controller, its chart ships a Role/ClusterRole and
binding for its SA, it runs `kubectl` or client-go/client-python, it does leader election through
Leases, or its docs say it watches or creates Kubernetes objects. Most apps (media servers, web apps,
databases) don't. Don't add a projected token "just in case": no token is the point.

If unsure, deploy without one. An app that needs the API will log errors such as
`open /var/run/secrets/kubernetes.io/serviceaccount/token: no such file` or a 401/403 from the API
server.

## The projected volume (same in every method)

```yaml
name: serviceaccount-token # app-template examples here also use kube-api-access
projected:
  defaultMode: 0444
  sources:
    - serviceAccountToken:
        expirationSeconds: 3607 # ~1h; kubelet rotates it
        path: token
    - configMap:
        name: kube-root-ca.crt
        items:
          - key: ca.crt
            path: ca.crt
    - downwardAPI:
        items:
          - path: namespace
            fieldRef:
              apiVersion: v1
              fieldPath: metadata.namespace
# mounted read-only at /var/run/secrets/kubernetes.io/serviceaccount
```

`projected` is an allowed volume type, so this passes `restrict-volume-types`.

## Recipe 1: bjw-s app-template (native values)

```yaml
values:
  defaultPodOptions:
    automountServiceAccountToken: false
  serviceAccount:
    main:
      automountServiceAccountToken: false
  controllers:
    main:
      serviceAccount:
        identifier: main
  # only if the app calls the API:
  persistence:
    kube-api-access:
      # app-template's `type: projected` schema rejects downwardAPI sources, so use `custom`
      # with a full volumeSpec (same as dev/forgejo/runner). `type: projected` only works if you
      # drop the namespace file.
      type: custom
      volumeSpec:
        projected:
          defaultMode: 0444
          sources:
            - serviceAccountToken:
                expirationSeconds: 3607
                path: token
            - configMap:
                name: kube-root-ca.crt
                items:
                  - key: ca.crt
                    path: ca.crt
            - downwardAPI:
                items:
                  - path: namespace
                    fieldRef:
                      apiVersion: v1
                      fieldPath: metadata.namespace
      globalMounts:
        - path: /var/run/secrets/kubernetes.io/serviceaccount
          readOnly: true
  rbac: # the permissions the token actually grants
    roles: { ... }
    bindings: { ... }
```

`kubernetes/apps/dns-system/dynamic-dns/app/helmrelease.yaml` is a working example (a CronJob
calling the API with a narrowly scoped Role).

## Recipe 2: upstream charts with values

Most charts expose some combination of these. Check `helm show values` for the exact names, per
component:

```yaml
values:
  serviceAccount:
    automountServiceAccountToken: false # or serviceAccount.automount
  automountServiceAccountToken: false # pod-level; sometimes podSpec/automount
  volumes: # or extraVolumes
    - name: serviceaccount-token
      projected: { ...as above... }
  volumeMounts: # or extraVolumeMounts
    - name: serviceaccount-token
      mountPath: /var/run/secrets/kubernetes.io/serviceaccount
      readOnly: true
```

Working examples: `kubernetes/apps/cert-manager/cert-manager/app/helmrelease.yaml` (repeated for the
controller, webhook and cainjector), `cnpg-system/cloudnative-pg`, `alloy/*`,
`observability/kube-prometheus-stack`. Grep `expirationSeconds: 3607` for more.

## Recipe 3: post-renderer (no chart knob)

Use this when the chart can't set pod-level automount or add volumes. Patch the controller and the
ServiceAccount:

```yaml
spec:
  postRenderers:
    - kustomize:
        patches:
          - target:
              kind: ServiceAccount
              name: <sa-name>
            patch: |
              - op: add
                path: /automountServiceAccountToken
                value: false
          - target:
              kind: Deployment
              labelSelector: app.kubernetes.io/name=<app>
            patch: |
              - op: add
                path: /spec/template/spec/automountServiceAccountToken
                value: false
              # only if the app calls the API:
              - op: add
                path: /spec/template/spec/volumes/-
                value:
                  name: serviceaccount-token
                  projected: { ...as above... }
              - op: add
                path: /spec/template/spec/containers/0/volumeMounts/-
                value:
                  name: serviceaccount-token
                  mountPath: /var/run/secrets/kubernetes.io/serviceaccount
                  readOnly: true
```

`/volumes/-` fails if the list doesn't exist yet; render first and use `add` with a full list
instead in that case. Example: `kubernetes/apps/dragonfly-system/dragonfly-operator/app/helmrelease.yaml`.
Flux controllers get the same treatment through the FluxInstance patches in
`kubernetes/apps/flux-system/flux/instance/helmrelease.yaml`.

## Verify

```bash
flate build hr <app> -n <ns> -p kubernetes | yq '
  (select(.kind=="ServiceAccount") | "ServiceAccount " + .metadata.name + " " + (.automountServiceAccountToken | tostring)),
  (select(.spec.template or .spec.jobTemplate) | .kind + " " + .metadata.name + " " +
    ((.spec.jobTemplate.spec.template.spec // .spec.template.spec).automountServiceAccountToken | tostring))'
```

Every ServiceAccount and workload should print `false`; `null` means unset (the default is to
mount). Don't use yq's `//` on the value itself: it treats `false` as missing.

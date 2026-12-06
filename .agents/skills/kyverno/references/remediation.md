# Fixing policy violations

These are guidelines, not recipes to apply blindly. The same failure can have different right
answers depending on the image (does it really need root, or just a writable `$HOME`?), the chart
(does it expose the field?), and what the workload is for. Read the image's docs and the chart's
values before changing anything, render the result, and re-run `check-app.sh`.

## Contents

- The restricted baseline that satisfies almost everything
- Per-policy notes
- Image-level problems (root entrypoints, s6, chown)
- Post-renderer fallback

## The restricted baseline

Most apps pass every policy with this, so start here. In bjw-s app-template it's mostly the default
shape this repo already uses:

```yaml
values:
  defaultPodOptions:
    automountServiceAccountToken: false
    enableServiceLinks: false
    securityContext:
      runAsNonRoot: true
      runAsUser: 65532 # use the image's documented uid if it has one
      runAsGroup: 65532
      fsGroup: 65532
      fsGroupChangePolicy: OnRootMismatch
      seccompProfile: { type: RuntimeDefault }
  controllers:
    main:
      containers:
        app:
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities: { drop: ["ALL"] }
  persistence:
    tmp:
      type: emptyDir # writable scratch for a read-only rootfs
```

Other charts usually split this into `podSecurityContext` and `securityContext` (or
`containerSecurityContext`). Some charts nest it per component (`controller.securityContext`,
`webhook.securityContext`), so check `helm show values <chart>` for every component that creates
pods, including init containers, sidecars and hook Jobs.

## Per-policy notes

| Policy                           | What trips it                                                                      | Usual fix                                                                                                                                                                                                                                                                                                  |
| -------------------------------- | ---------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `kyverno-require-ro-rootfs`      | Any container (including init and sidecars) without `readOnlyRootFilesystem: true` | Set it, then mount `emptyDir`s where the app writes: `/tmp`, cache dirs, `$HOME`, pid/lock dirs, generated config. Find the paths in the image docs, or from errors in the first run's logs. If the app writes its static assets at startup, seed an emptyDir from an init container (as open-webui does). |
| `disallow-capabilities-strict`   | Missing `drop: [ALL]`, or adds anything but `NET_BIND_SERVICE`                     | `capabilities: { drop: ["ALL"] }` on every container. If the app binds a port below 1024, change the port before reaching for `NET_BIND_SERVICE`.                                                                                                                                                          |
| `disallow-capabilities`          | Adds a capability outside the baseline allow-list (e.g. `NET_ADMIN`, `SYS_ADMIN`)  | Usually means a genuine need, such as a VPN, CNI or device plugin. Look for a mode that avoids it, otherwise except.                                                                                                                                                                                       |
| `disallow-privilege-escalation`  | `allowPrivilegeEscalation` unset or `true`                                         | Set `false` explicitly. Unset fails too.                                                                                                                                                                                                                                                                   |
| `require-run-as-nonroot`         | Pod-level `runAsNonRoot` false, or unset at both pod and container level           | `runAsNonRoot: true` at pod level.                                                                                                                                                                                                                                                                         |
| `require-run-as-non-root-user`   | `runAsUser: 0` anywhere                                                            | Set a non-zero uid; see "Image-level problems".                                                                                                                                                                                                                                                            |
| `restrict-seccomp-strict`        | No `seccompProfile`, or `Unconfined`                                               | `seccompProfile: { type: RuntimeDefault }` at pod level covers every container.                                                                                                                                                                                                                            |
| `restrict-seccomp`               | A custom, non-Localhost profile type                                               | `RuntimeDefault`.                                                                                                                                                                                                                                                                                          |
| `restrict-volume-types`          | `hostPath`, inline `nfs`, `iscsi`, `cephfs`, etc.                                  | Use a PVC: NFS shares go through a PV and PVC (as the media and backup mounts here do), and storage goes through Ceph CSI. Allowed types: configMap, csi, downwardAPI, emptyDir, ephemeral, image, persistentVolumeClaim, projected, secret.                                                               |
| `disallow-host-path`             | Any `hostPath` volume                                                              | As above. A device or `/dev/*` need is usually a device plugin or DRA claim, not hostPath. Otherwise except (node agents).                                                                                                                                                                                 |
| `disallow-host-namespaces`       | `hostNetwork`, `hostPID`, `hostIPC`                                                | Remove them; use a Service or LoadBalancer IP for reachability. Node agents (CNI, metrics, eBPF) are legitimate exceptions.                                                                                                                                                                                |
| `disallow-host-ports`            | `containerPort.hostPort` set                                                       | Remove it; expose through a Service.                                                                                                                                                                                                                                                                       |
| `disallow-host-probes`           | Probe or lifecycle `httpGet.host`/`tcpSocket.host` set                             | Drop `host`; probes hit the pod IP. Use `httpHeaders: [{name: Host, value: localhost}]` if the app checks the Host header (as chaptarr does).                                                                                                                                                              |
| `disallow-privileged-containers` | `privileged: true`                                                                 | Almost never needed by apps. If a chart sets it for a feature you don't use, turn the feature off.                                                                                                                                                                                                         |
| `disallow-proc-mount`            | `procMount: Unmasked`                                                              | Remove it.                                                                                                                                                                                                                                                                                                 |
| `disallow-selinux`               | Custom `seLinuxOptions` user/role                                                  | Remove them; a chart setting these is usually a default you can unset.                                                                                                                                                                                                                                     |
| `restrict-apparmor-profiles`     | AppArmor `Unconfined` or a non-localhost custom profile                            | Remove it or use `RuntimeDefault`.                                                                                                                                                                                                                                                                         |
| `restrict-sysctls`               | Unsafe `sysctls` in the pod securityContext                                        | Remove; if a kernel tunable is truly required, it's a node (Talos machine config) concern.                                                                                                                                                                                                                 |
| `disallow-host-process`          | Windows HostProcess                                                                | Not applicable to this cluster; remove.                                                                                                                                                                                                                                                                    |

## Image-level problems

Many failures come from the image, not the manifest.

- **Image expects root, but only to write somewhere.** Set the uid/gid, give it writable volumes, and
  point `HOME`/config env vars at them. Many apps work fine like this.
- **s6-overlay / LinuxServer images** start as root, then `chown` and `su` down to `PUID`/`PGID`.
  Look for a supported non-root mode first (some honour `--user` with `S6_READ_ONLY_ROOT=1` or skip
  the chown step via env, e.g. `SKIP_CHOWN`). Otherwise prefer a rootless image of the same app
  (home-operations, Chainguard, distroless, the upstream "rootless" tag). If none works, this is a
  legitimate exception: list the specific capabilities and policies, as `download-gluetun` does for
  rdt-client.
- **Entry point chowns volumes.** `fsGroup` plus `fsGroupChangePolicy: OnRootMismatch` usually
  makes the chown unnecessary; look for a flag or env to skip it.
- **Binds port 80/443.** Change the listen port through config or env rather than adding
  `NET_BIND_SERVICE`.

When a fix depends on runtime behaviour you can't verify offline (does the app start read-only?),
say so, and plan to confirm through the live PolicyReport and pod logs after deploy.

## Post-renderer fallback

Use this only when the chart has no value for the field. Patch by kind plus a label or name, keep the
patch minimal, and comment why:

```yaml
spec:
  postRenderers:
    - kustomize:
        patches:
          # chart exposes no container securityContext for the hook job
          - target:
              kind: Job
              labelSelector: app.kubernetes.io/component=migrate
            patch: |
              - op: add
                path: /spec/template/spec/containers/0/securityContext
                value:
                  allowPrivilegeEscalation: false
                  readOnlyRootFilesystem: true
                  capabilities: { drop: ["ALL"] }
```

JSON-patch `add` on an existing map replaces it, so render first to see what's already there. Then
verify with `flate build hr <app> -n <ns> -p kubernetes` and `check-app.sh`.

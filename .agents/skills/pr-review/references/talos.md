# Talos and Kubernetes updates

Versions are pinned in `talos/cluster.yaml.j2`:

- the installer image `factory.talos.dev/metal-installer/<schematic>:v<talos>`
- the kubelet image `ghcr.io/siderolabs/kubelet:v<kubernetes>`

Node-specific overrides live in `talos/nodes/{controlplane,workers}/`, extensions in
`talos/schematic.yaml.j2`, upgrade/apply tasks in `talos/mise.toml`. Renovate groups these as
`talos` and `kubernetes` (`.renovate/groups.json5`); the preset `apps/talosFactory.json5` tracks the
factory installer.

## Checks

1. **Support matrix.** Verify the target Kubernetes version against the _specific_ Talos release's
   published support matrix (Talos docs "Support Matrix" for that minor). Cite it. An unchecked
   pairing is **unverified**, not compatible, even for a patch bump.
2. **Talos release notes** for every release in range: removed machine-config fields (check them in
   the `.j2` templates and node patches), kernel/module changes that affect extensions in the
   schematic (GPU drivers, gVisor, iSCSI/Ceph), and required upgrade order.
3. **Kubernetes** minor bumps: removed APIs (`flate test` or Konflate render catches manifests in git;
   operator-created objects it doesn't), feature-gate changes, and kubelet config fields used in the
   templates.
4. **Workloads with version requirements** (Cilium, Rook-Ceph, Istio, Kyverno, CNPG operator): their
   supported Kubernetes range at the versions pinned here.

## Wording

A version in git is a target, not proof that every node runs it: the upgrade is applied by the
`talos/mise.toml` tasks, not by Flux. Say that a line rests on the target, and that merging does not
upgrade nodes by itself.

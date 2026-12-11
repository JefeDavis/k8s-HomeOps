# Searching for exposure here

The question is not whether this repo _sets_ the old thing but whether anything here _depends_ on
it. Apps live in `kubernetes/apps/<namespace>/<app>/`; shared components in `kubernetes/components/`
(trace every app that includes a changed component); cluster-wide objects in `kubernetes/cluster/`.

## What to search `kubernetes/` for

- **A label key or value**: `matchLabels`/`selector` in ServiceMonitors, PodMonitors,
  CiliumNetworkPolicies (including `kubernetes/cluster/` clusterwide ones and per-app
  `_networkpolicies/`), PDBs, Istio AuthorizationPolicies; label matchers in PrometheusRules and
  Grafana dashboards.
- **A resource name**: HTTPRoute `backendRefs`, cross-namespace DNS
  (`<name>.<namespace>.svc.cluster.local`), Flux `dependsOn` and `healthChecks` in `ks.yaml`,
  `valuesFrom` refs, ExternalSecret targets, CNPG `externalClusters`.
- **A value, flag or CRD field**: HelmRelease `values`, `valuesFrom`, `postRenderers`, kustomize
  patches, and the patches the FluxInstance applies to every Kustomization and HelmRelease in
  `kubernetes/apps/flux-system/flux/instance/helmrelease.yaml` (postBuild substitutions, retry,
  `install`/`upgrade` with `crds: CreateReplace`, so CRD upgrades apply automatically).
- **A CRD group**: custom resources other apps create from it (`grep -r "apiVersion: <group>"`), e.g.
  Kyverno PolicyExceptions, CNPG Clusters/Databases, Gateway API routes, Kanidm clients.
- **Secrets**: secrets here are SOPS-encrypted (`*.sops.yaml`), and external-secrets is used to
  _generate/template_ secrets from those (e.g. ClusterSecretStores `cnpg-objectstore`,
  `volsync-template`). There is no external vault: judge key names and mappings from the manifests.

Outside `kubernetes/`: `.forgejo/workflows/` for Actions, `talos/` for Talos, `bootstrap/` for
helmfile bootstrap, `infrastructure/` for Terraform, `.renovate/` for presets.

## Things search can't prove

An app configured through its own UI (Home Assistant, the *arrs, Grafana edits) keeps that config
on its volume, not in git. A search of this repo proves nothing about it; name it as unverified and
say what to check after merge.

## Before prescribing an edit

Confirm a rename or new value from the upstream PR diff or the chart template at the new tag. Without
that, make it a post-merge check, not a suggested change: a wrong edit that gets applied is worse
than none. Suggested YAML follows `.agents/instructions/sorting.instructions.md`.

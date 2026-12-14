<div align="center">

# k8s-HomeOps

_A GitOps-driven home lab: Talos Linux, Kubernetes and Flux, kept up to date by Renovate._

![Talos](https://img.shields.io/badge/Talos-v1.14.8-FF7300?style=for-the-badge&logo=talos&logoColor=white)
![Kubernetes](https://img.shields.io/badge/Kubernetes-v1.37.4-326CE5?style=for-the-badge&logo=kubernetes&logoColor=white)
![Flux](https://img.shields.io/badge/GitOps-Flux-5468FF?style=for-the-badge&logo=flux&logoColor=white)
![Renovate](https://img.shields.io/badge/Renovate-enabled-1A1F6C?style=for-the-badge&logo=renovatebot&logoColor=white)

</div>

---

## 📖 Overview

This repository is the single source of truth for my home Kubernetes cluster, `jsdyb-k8s-001`.
Nodes run [Talos Linux](https://www.talos.dev), workloads are declared as YAML under
[`kubernetes/`](./kubernetes), and [Flux](https://fluxcd.io) reconciles that tree onto the cluster.
Design decisions are recorded as ADRs in [`design/adr/`](./design/adr).

## 🖥️ Hardware

| Node            | Role          | Hardware                    | OS disk      | Ceph disk |
| --------------- | ------------- | --------------------------- | ------------ | --------- |
| `jsdyb-nuc-001` | control plane | Intel NUC 11 Pro, 2.5GbE    | 1TB SATA SSD | 2TB NVMe  |
| `jsdyb-nuc-002` | control plane | Intel NUC 11 Pro, 2.5GbE    | 1TB SATA SSD | 2TB NVMe  |
| `jsdyb-nuc-003` | control plane | Intel NUC 11 Pro, 2.5GbE    | 1TB SATA SSD | 2TB NVMe  |
| `jsdyb-nuc-004` | worker (GPU)  | C246 workstation, RTX A2000 | 4TB NVMe     | none      |

Networking is a UniFi Dream Machine Pro, which peers with Cilium over BGP for LoadBalancer IPs.
See [`talos/README.md`](./talos/README.md) for VLANs, the control-plane VIP and per-node details.

## ⚙️ Core Components

**Platform**

- [Talos Linux](https://www.talos.dev): immutable, API-driven OS for Kubernetes; upgrades run in-cluster with [tuppr](https://github.com/home-operations/tuppr).
- [Flux](https://fluxcd.io) via the [Flux Operator](https://fluxcd.control-plane.io/operator/): GitOps reconciliation of this repository.
- [Renovate](https://github.com/renovatebot/renovate) (run by [renovate-operator](https://github.com/mogenius/renovate-operator)): opens PRs for every dependency it finds.
- [Spegel](https://github.com/spegel-org/spegel): peer-to-peer, in-cluster container image mirror.

**Networking**

- [Cilium](https://cilium.io): CNI, BGP LoadBalancer IPs and default-deny network policy.
- [Istio ambient mesh](https://istio.io/latest/docs/ambient/): STRICT mTLS between workloads.
- [Envoy Gateway](https://gateway.envoyproxy.io): Gateway API ingress with internal and external gateways; the external one runs the [Coraza](https://coraza.io) WAF.
- [agentgateway](https://agentgateway.dev): gateway for AI and MCP traffic.
- [CrowdSec](https://www.crowdsec.net): threat detection and blocking at the edge.
- [external-dns](https://github.com/kubernetes-sigs/external-dns): publishes external routes to Cloudflare.
- [Multus](https://github.com/k8snetworkplumbingwg/multus-cni): secondary interfaces for IoT VLAN workloads.

**Security & identity**

- [cert-manager](https://cert-manager.io) and [trust-manager](https://cert-manager.io/docs/trust/trust-manager/): certificates and CA bundles.
- [Kanidm](https://kanidm.com) (via [Kaniop](https://github.com/pando85/kaniop)): OIDC identity provider.
- [SPIRE](https://spiffe.io) with [Tornjak](https://github.com/spiffe/tornjak): SPIFFE workload identity.
- [Kyverno](https://kyverno.io): restricted Pod Security Standard and read-only root filesystem policies.
- [SOPS](https://github.com/getsops/sops) (age + GCP KMS) and [external-secrets](https://external-secrets.io): encrypted secrets in Git, generated and templated in cluster.

**Storage & data**

- [Rook-Ceph](https://rook.io): distributed block, file and object storage on the NUCs' NVMe drives.
- [CloudNativePG](https://cloudnative-pg.io): PostgreSQL clusters with object-store backups.
- [Dragonfly](https://www.dragonflydb.io): Redis-compatible in-cluster cache.
- [Kopiur](https://github.com/home-operations/kopiur): PersistentVolumeClaim backup and restore.

**Observability**

- [kube-prometheus-stack](https://github.com/prometheus-community/helm-charts) and [Grafana Operator](https://grafana.github.io/grafana-operator/): metrics, alerting and dashboards.
- [VictoriaLogs](https://docs.victoriametrics.com/victorialogs/) with [Grafana Alloy](https://grafana.com/docs/alloy/): log collection and storage.
- [Tempo](https://grafana.com/oss/tempo/) and [Beyla](https://grafana.com/oss/beyla-ebpf/): tracing and eBPF auto-instrumentation.
- [Kiali](https://kiali.io) and [Gatus](https://gatus.io): mesh visualisation and uptime checks.

## 🔁 GitOps

[Flux](https://fluxcd.io) watches the [`kubernetes/`](./kubernetes) folder and applies whatever is
merged to `main`. Forgejo push-mirrors `main` to GitHub on every commit, and a GitHub webhook
triggers reconciliation within minutes.

Rather than reconciling the whole repository for every app, an
[`ArtifactGenerator`](./kubernetes/apps/flux-system/artifactgenerator.yaml) slices it into one
artifact per app (that app's directory plus the shared components). Each app's `ks.yaml` holds
Flux `Kustomization`s that read from that artifact, so a change only reconciles the apps it touches.

```mermaid
flowchart LR
  forgejo[("Forgejo<br/>k8s-HomeOps")] -->|push mirror| gh[("GitHub<br/>mirror")]
  gh -->|webhook| gr["GitRepository<br/>flux-system"]
  gr --> root["Kustomization<br/>flux-system<br/><code>kubernetes/</code>"]
  gr --> ag["ArtifactGenerator<br/>apps"]
  ag -->|one per app| ea["ExternalArtifact<br/>&lt;app&gt;"]
  root -->|namespaces, network policies,<br/>cluster objects| ns["Namespace + CNPs"]
  root -->|each app's ks.yaml| ks["Kustomization<br/>&lt;app&gt;"]
  ea -.->|sourceRef| ks
  ks --> hr["HelmRelease<br/>+ OCIRepository"]
```

[Renovate](https://github.com/renovatebot/renovate) watches the **entire** repository for
dependency updates (charts, images, Talos, Kubernetes and tools) and opens a PR for each.
Forgejo Actions renders every change with [flate](https://github.com/home-operations/flate), and
[kritika](./kubernetes/apps/kritika-system/kritika) adds an AI review. Once merged, Flux rolls it out.

### Dependencies

Apps declare `dependsOn` only for real runtime ordering. Forgejo, for example, waits for its
database and cache, which in turn wait for the operators and storage beneath them:

```mermaid
flowchart TD
  ceph["rook-ceph-cluster"]
  cnpg["cloudnative-pg"]
  dfo["dragonfly-operator"]
  kopiur["kopiur"]
  db["forgejo-database<br/><i>CNPG Cluster</i>"]
  cache["forgejo-cache<br/><i>Dragonfly</i>"]
  app["forgejo<br/><i>HelmRelease</i>"]
  runner["forgejo-runner"]

  cnpg --> db
  ceph --> db
  dfo --> cache
  db --> app
  cache --> app
  kopiur --> app
  ceph --> app
  app --> runner
```

## 🌐 Traffic

```mermaid
flowchart LR
  user(["Internet"]) --> cf["Cloudflare<br/>proxied DNS"]
  cf --> udm["UDM Pro"]
  lan(["LAN clients"]) --> udm
  udm -->|BGP LoadBalancer IP| ext["external-gateway<br/>Envoy + Coraza WAF + CrowdSec"]
  udm -->|BGP LoadBalancer IP| int["internal-gateway<br/>Envoy"]
  ext --> mesh
  int --> mesh
  subgraph mesh["Istio ambient mesh (STRICT mTLS)"]
    apps["Apps"]
  end
  edns["external-dns"] -.->|records| cf
```

Every app also ships per-direction default-deny Cilium network policies, so a new traffic path
needs a matching policy change.

## 📁 Directories

```sh
📁 k8s-HomeOps
├── 📁 bootstrap           # helmfile + mise tasks to bring up a fresh cluster
├── 📁 design/adr          # architecture decision records
├── 📁 hack                # one-off migration and maintenance scripts
├── 📁 infrastructure      # Terraform for the SOPS GCP KMS key, UDM Pro notes
├── 📁 kubernetes
│   ├── 📁 apps            # applications, grouped by namespace
│   │   └── 📁 dev         # namespace
│   │       └── 📁 forgejo # app: ks.yaml, app/, database/, _networkpolicies/
│   ├── 📁 cluster         # PriorityClasses, clusterwide network policies
│   └── 📁 components      # reusable Kustomize components (cnpg, kopiur, dragonfly, ...)
└── 📁 talos               # Talos machine config templates and node overrides
```

Tooling is pinned with [mise](https://mise.jdx.dev): run `mise install`, then `mise tasks` to
see what is available in each directory.

## 🤝 Thanks

Thanks to everyone who donates their time to the
[Home Operations](https://discord.gg/home-operations) Discord community. A lot of inspiration for
this cluster comes from the people who share theirs under the
[k8s-at-home](https://github.com/topics/k8s-at-home) GitHub topic. Check out
[Kubesearch](https://kubesearch.dev) for ideas on what to deploy and how others deploy it.

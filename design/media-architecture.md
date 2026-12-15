# Media Architecture

A deep dive on the media domain — automated acquisition, management, and serving — split out of the
[reference architecture](reference-architecture.md) because the \*arr automation stack, its shared
database, and the hardlink storage model carry more design than a single reference-architecture
section holds. It follows the same shape: **how it works** (with diagrams), a **secure/robust by
design** note, and a **design decisions** table. Cluster-wide fact IDs (R, C, A, X) are defined in the
reference architecture's [fact registers](reference-architecture.md#15-fact-registers); this domain
adds its own facts in [section 1](#1-media-fact-register), numbered in continuation.

**Facts:** R005, R006, R007, R008, R009, R010, R012, R015, R016 · A003 · X009 · plus the media
register below.

Related ADR: [0007 — Volsync to Kopiur migration](adr/0007-volsync-to-kopiur-migration.md).

---

## 1. Media fact register

Extends the central register with the drivers specific to this domain.

#### Requirements

| ID   | Requirement                                                                                                                                                                                       |
| ---- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| R019 | Automated media lifecycle: indexer aggregation, movie/TV/music acquisition, subtitles, and user request management.                                                                               |
| R020 | Imports are instant and space-efficient (hardlink / atomic move on one filesystem), never copies.                                                                                                 |
| R021 | The \*arr apps' databases are consolidated onto managed PostgreSQL rather than per-app SQLite.                                                                                                    |
| R022 | Existing SQLite instances migrate to PostgreSQL without data loss.                                                                                                                                |
| R023 | Book lifecycle: ebook/audiobook acquisition and audiobook/podcast serving.                                                                                                                        |
| R024 | Direct torrent acquisition (not only debrid), privacy-preserving so the home IP never appears in a swarm.                                                                                         |
| R025 | Standardized \*arr quality profiles / custom formats (TRaSH Guides) and curated, auto-refreshed Plex collections.                                                                                 |
| R026 | Real-time, cross-seed-aware torrenting: grab releases the instant a tracker announces them (IRC/RSS), and reuse one download to seed on every tracker that has the same content (no re-download). |
| R027 | Library retention: automatically remove stale/unwatched media to reclaim space, surfaced to users (a "leaving soon" collection) before anything is deleted.                                       |

#### Constraints

| ID   | Constraint                                                                                                                                                                                                            |
| ---- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| C012 | The \*arr apps do not migrate SQLite→Postgres themselves; data movement is out-of-band and schema-version sensitive.                                                                                                  |
| C013 | Prowlarr pushes indexers to the other \*arr using a stored API key that nothing re-pushes automatically, so those keys can't rotate.                                                                                  |
| C014 | With Real-Debrid, torrent downloading happens on the provider's servers; the home IP never joins a swarm.                                                                                                             |
| C015 | Secrets are namespaced; an app in `media` cannot reference a DB credential Secret that lives in `download`.                                                                                                           |
| C016 | Mullvad dropped WireGuard port forwarding, so a _connectable_ torrent client needs a port-forwarding provider (ProtonVPN); egress-only leaves it passive.                                                             |
| C017 | Shelfmark, Audiobookshelf, Agregarr, and Maintainerr are SQLite-only upstream (no external Postgres), so they stay on per-app SQLite + Kopiur, off `pg-download`.                                                     |
| C018 | autobrr and qui have no first-class auth for headless use, so they run auth-disabled and are gated solely by the internal gateway + a Cilium CIDR allowlist — no credential to rotate, but no app-layer authz either. |

#### Risks

| ID   | Risk                                                                                                                                                                            | Primary mitigation                                                                                                                                               |
| ---- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| X013 | One shared `pg-download` cluster is a correlated failure domain for the whole \*arr stack.                                                                                      | Barman backups to MinIO; multi-instance HA; data is low-criticality and rebuildable.                                                                             |
| X014 | pgloader `data only` fails when the backup DB predates the deployed image (schema skew).                                                                                        | Run the deployed app against the SQLite first so its own migrator upgrades the schema, then load.                                                                |
| X015 | A debrid client needing a FUSE mount runs privileged, widening blast radius.                                                                                                    | Scope a Kyverno exception; container stays non-root otherwise; namespace is already privileged.                                                                  |
| X016 | A self-hosted torrent client joins public swarms, exposing the home IP to monitors / ISP copyright notices.                                                                     | gluetun WireGuard VPN + CNI kill-switch; Cilium permits only the tunnel out; the \*arr reach the WebUI in-cluster.                                               |
| X017 | Cross-seeding multiplies active torrents several-fold, and all qBittorrent traffic shares one ProtonVPN tunnel + one forwarded port — connection storms can degrade the tunnel. | Moderate libtorrent connection/half-open ceilings tuned for the tunnel; qui automations enforce per-tracker seed limits and prune orphans/unregistered torrents. |

---

## 2. Shape of the stack

Two namespaces split by role: **`download`** owns _acquisition and automation_ (the \*arr apps, book
acquisition, download clients, quality-profile sync, and the shared database); **`media`** owns
_serving, requests, and curation_ (Plex, SeerrNG, Audiobookshelf, Agregarr). Everything meshes over
ambient mTLS and is default-deny at L3/L4.

```mermaid
flowchart TB
  subgraph download["namespace: download -privileged PSS-"]
    PR[Prowlarr<br/>indexers] --> RA[Radarr]
    PR --> SO[Sonarr]
    PR --> LI[Lidarr]
    PR --> FS[FlareSolverr<br/>Cloudflare solver]
    RA --> RDT[rdt-client<br/>Real-Debrid +VPN+]
    SO --> RDT
    LI --> RDT
    RA --> QB[qBittorrent<br/>+ProtonVPN +PF+]
    SO --> QB
    LI --> QB
    AB[autobrr<br/>IRC/RSS automation] --> QB
    AB -.cross-seed webhook.-> QUI[qui<br/>qBit WebUI + cross-seed]
    QUI --> QB
    TL[TheLounge<br/>IRC client]
    RC[Recyclarr<br/>TRaSH sync] -.-> RA
    RC -.-> SO
    SM[Shelfmark<br/>book acquisition]
    BZ[Bazarr<br/>subtitles]
    PG[(pg-download<br/>CNPG shared)]
    RA -.-> PG
    SO -.-> PG
    LI -.-> PG
    PR -.-> PG
    BZ -.-> PG
    AB -.-> PG
    QUI -.-> PG
  end
  subgraph media["namespace: media -restricted PSS-"]
    PX[Plex<br/>iGPU transcode]
    SE[SeerrNG<br/>requests, SQLite]
    ABS[Audiobookshelf<br/>audiobooks/podcasts]
    AG[Agregarr<br/>Plex collections]
    MN[Maintainerr<br/>library retention]
  end
  SE -->|request| RA
  SE -->|request| SO
  SE -->|auth/library| PX
  AG -->|collections| PX
  AG -->|requests| SE
  MN -->|retention| PX
  MN -->|requests| SE
  MN -->|delete| RA
  MN -->|delete| SO
  BZ -->|read libraries| RA
  BZ -->|read libraries| SO
  NAS[(Synology NFS<br/>/volume1/media)]
  download --- NAS
  PX -. read-only .- NAS
  ABS --- NAS
```

- **Prowlarr** aggregates indexers — offloading Cloudflare-challenged ones to **FlareSolverr** (a
  stateless headless-Chrome solver) — and syncs them to Radarr/Sonarr/Lidarr. **Radarr/Sonarr/Lidarr**
  manage movies/TV/music and hand grabs to **rdt-client** (Real-Debrid) and **qBittorrent** (self-hosted
  torrents, behind VPN). **autobrr** watches tracker **IRC/RSS announces** and pushes matching releases
  straight to qBittorrent the instant they drop (ahead of RSS polling); **qui** is the multi-instance
  qBittorrent WebUI and also the **cross-seed engine**, injecting the same download onto every tracker
  that has it via a first-party autobrr webhook (R026). **TheLounge** keeps a persistent IRC presence on
  the announce channels autobrr listens to. **Recyclarr** syncs TRaSH-Guides quality profiles / custom
  formats into Radarr/Sonarr. **Shelfmark** acquires ebooks/audiobooks (via Prowlarr + the download
  clients) into the library. **Bazarr** fetches subtitles for the Radarr/Sonarr libraries.
- **SeerrNG** (a Seerr fork, which replaced Seerr) is the user request front-end at `request.${DOMAIN}`,
  talking to Plex for library/auth and to the \*arr to fulfill requests; users sign in through Kanidm OIDC.
  **Plex** serves the library with iGPU transcoding (R015).
  **Audiobookshelf** serves audiobooks/podcasts from the library (R023). **Agregarr** curates Plex
  collections from external lists, requesting missing items via SeerrNG/the \*arr (R025); **Maintainerr**
  closes the loop on the other end with rule-based **retention** — surfacing stale/unwatched media in a
  "Leaving Soon" Plex collection, then deleting it from Plex and the \*arr when its rules trip (R027).
- **Status:** the stack is deployed — Prowlarr/Radarr/Sonarr/Lidarr, Plex, SeerrNG, Bazarr, FlareSolverr,
  qBittorrent + qui + autobrr + TheLounge, Shelfmark, Audiobookshelf, Agregarr, Maintainerr, and
  Recyclarr; a second debrid client (Decypharr) is under evaluation (see
  [section 6](#6-download-clients-automation--cross-seeding)).

---

## 3. Storage & the hardlink model

All media lives on one Synology NFS export, `10.77.0.2:/volume1/media` (A003), with a deliberate
split of **which slice each role mounts and with what access**:

| PV             | NFS path                   | Namespace  | Access       | Consumer                                                                             |
| -------------- | -------------------------- | ---------- | ------------ | ------------------------------------------------------------------------------------ |
| `media-nfs`    | `/volume1/media`           | `download` | RWX          | Radarr/Sonarr/Lidarr (imports), qBittorrent + Shelfmark (downloads/ingest)           |
| `download-nfs` | `/volume1/media/downloads` | `download` | RWX          | rdt-client (completed downloads)                                                     |
| `library-nfs`  | `/volume1/media/library`   | `media`    | RO Plex / RW | Plex (**RO**); Audiobookshelf (RW, podcasts); Agregarr (RW, `placeholders/` subtree) |
| `<app>-backup` | `/volume1/backups/<app>`   | both       | RWX          | per-app internal backups                                                             |

**The hardlink rule.** An \*arr import hardlinks the completed file from `downloads/` into the
`library/`; a hardlink is instant, uses no extra space, and lets the download keep seeding while Plex
plays the same inode. The hard requirement is that both live on **one filesystem as the importer sees
it** — so Radarr/Sonarr/Lidarr mount the **whole** `/volume1/media` (`media-nfs`) as a single mount,
where `downloads/` and `library/` are the same device (R020). Mounting them as two separate volumes
would make `link()` fail cross-device and silently fall back to copy.

**Least privilege at the edges.** Plex never writes and never needs the downloads scratch, so it gets
`library-nfs` — `/volume1/media/library` only, **read-only** — not the whole tree. The download
client only needs the scratch folder, so it gets `download-nfs` only. The broad RW mount is confined
to the managers that actually do the linking. The two media apps that _do_ write to the library mount
`library-nfs` **RW** but narrowly: **Audiobookshelf** (podcast downloads) and **Agregarr**, whose
"coming soon" placeholders are scoped to a dedicated `placeholders/{movies,series,anime}` subtree so
Plex can scan them as separate library folders without touching the real media.

> **Path consistency (operational note).** Because the managers mount at `/media` while rdt-client
> writes under `/data/downloads`, the \*arr need a download-client **remote path mapping**
> (`/data/downloads` → `/media/downloads`) — or the mounts aligned to one path — for imports to
> resolve and hardlink. Keep all of `downloads/` + `library/` reachable under one path per app.

---

## 4. Shared database

The \*arr apps run on **one CloudNativePG cluster, `pg-download`** (R021), carved per-tenant rather
than a cluster each — the DBs are small and the apps are a cohesive stack, so N three-instance
clusters would be wasteful (X013 accepted).

```mermaid
flowchart LR
  subgraph cluster["pg-download -CNPG, HA, barman to MinIO-"]
    DB1[(radarr)]
    DB2[(sonarr)]
    DB3[(prowlarr)]
    DB4[(lidarr)]
    DB5[(bazarr)]
    DB6[(autobrr)]
    DB7[(qui)]
  end
  M1[DatabaseRole + Database<br/>+ pg-radarr-app secret] -.owned by Radarr module.-> DB1
  M2[DatabaseRole + Database<br/>+ pg-sonarr-app secret] -.owned by Sonarr module.-> DB2
```

- **The cluster** lives in the `download/` shared module ([download module](../kubernetes/apps/download/download));
  each **tenant app owns its own** `DatabaseRole` + `Database` + credential `ExternalSecret` in its
  module (`<app>/database/`), referencing the cluster by name. Adding a tenant never edits the cluster.
- The tenant Flux Kustomizations **health-gate on reconcile**: `Database`/`DatabaseRole`
  `status.applied == true` before the app starts, so an app never comes up before its role/DB exist.
- **SeerrNG stays on SQLite.** It's in `media`, and a cross-namespace DB credential can't be referenced
  (C015); a `pg-media` cluster would be the clean home if it moves.
- **autobrr and qui support Postgres natively**, so they join `pg-download` as their own tenants
  (`autobrr`, `qui`) rather than carrying SQLite — one more reason the cluster earns its keep.
- **Shelfmark, Audiobookshelf, Agregarr, and Maintainerr are SQLite-only upstream** (C017), so they don't
  join `pg-download`; each keeps per-app SQLite on a Kopiur-backed PVC. **Recyclarr** keeps only a small,
  regenerable state DB (TRaSH-ID ↔ \*arr-ID mappings) on its own PVC — not backed up, since a re-sync
  rebuilds it; its config (`recyclarr.yml`) and schedule (`settings.yml`) live in git, not the DB.

### SQLite → Postgres migration

The \*arr apps don't self-migrate (C012). The repeatable play (one-off Jobs under `hack/migrations/<app>/`):

1. **App creates the schema** — start the app on the empty Postgres DB (it runs its own migrations),
   then scale to 0. (If the restored SQLite predates the deployed image, run the app against the
   SQLite first so its migrator upgrades it — X014.)
2. **pgloader `data only`** — truncate the app-created tables, copy rows, then **reset sequences**
   (via `regclass`, covering serial + identity) so the next insert doesn't collide.
3. **Cut over** — point the app's `*__POSTGRES__*` env at `pg-download-rw`, scale back to 1, verify a
   write.

DB passwords are generated **alphanumeric** (no symbols) precisely so they're URI-safe for pgloader's
connection string.

---

## 5. Networking & exposure

```mermaid
flowchart TB
  U[LAN / remote users] -->|direct 32400 + discovery| PXLB[Plex LoadBalancer<br/>192.168.77.79 -eTP Local-]
  U -->|https| GE[external-gateway + WAF]
  GE --> PX[Plex]
  GE --> SE[SeerrNG]
  GE --> ABS[Audiobookshelf]
  Op[operator LAN/VPN] -->|https| GI[internal-gateway]
  GI --> ARR[Prowlarr/Radarr/Sonarr/Lidarr/Bazarr/Shelfmark/<br/>qBittorrent/qui/autobrr/TheLounge/Recyclarr/<br/>Agregarr/Maintainerr]
```

- **Automation + admin apps: internal only.** The \*arr plus Shelfmark, qBittorrent, qui, autobrr,
  TheLounge, Recyclarr, Agregarr, and Maintainerr opt into the internal gateway with the
  `ingress.policy.home.arpa/internal-gateway` label; reachable at `<app>.internal.${DOMAIN}`, LAN/VPN
  only (R007). qBittorrent's WebUI is reachable the same way even though its pod sits behind gluetun (the
  sidecar opens the WebUI port inbound).
- **Slow upstreams get per-route timeouts.** Envoy's ~15s default route timeout 504s legitimately slow
  calls — book/indexer searches through Shelfmark→FlareSolverr cold Cloudflare solves, and qui's calls
  through to qBittorrent. A per-route **BackendTrafficPolicy** (`requestTimeout 120s`,
  `connectionIdleTimeout 300s`) on the Shelfmark and qui HTTPRoutes lifts them off the default (raised
  per-route, not globally); FlareSolverr also carries a CPU bump so cold solves finish inside the window.
- **Plex: dual-path.** A BGP `LoadBalancer` VIP (`192.168.77.79`, `externalTrafficPolicy: Local`)
  gives LAN clients a **direct** connection with **preserved source IP** — required for Plex's LAN /
  no-auth detection, which a reverse proxy can't provide (R016). Remote access goes through the
  external gateway + WAF (R008); the Plex host is exempt from CrowdSec's CRS rules (virtual patching
  and generic rules still apply) so transcode requests aren't false-flagged.
- **SeerrNG + Audiobookshelf: external.** Internet-exposed via the external gateway + WAF so users can
  request/listen remotely.
- **Egress** is default-deny (R005); each app gets a `*-egress-internet` CiliumNetworkPolicy (world
  443/80) for metadata/indexers/guides (e.g. Recyclarr→GitHub TRaSH Guides, Agregarr→list providers,
  Maintainerr→plex.tv/GitHub/TMDB), while in-cluster talk (Prowlarr↔\*arr, Prowlarr↔FlareSolverr,
  SeerrNG↔Plex, Bazarr↔\*arr, Recyclarr↔\*arr, Agregarr↔Plex/SeerrNG, Maintainerr↔Plex/SeerrNG/\*arr,
  autobrr→qui cross-seed webhook) rides the ambient mesh over ztunnel (R006). **autobrr** additionally
  needs egress to tracker **IRC over TLS** (not just 443/80) plus indexer HTTPS. **qBittorrent is the
  exception:** it sits _outside_ the mesh (gluetun owns its netns), so its egress is locked to the
  WireGuard tunnel only and the \*arr — plus **qui and autobrr**, which drive it — reach its WebUI via an
  explicit `ingress-arr` policy rather than the mesh. NFS mounts are node-kernel, so they need no pod
  egress.

---

## 6. Download clients, automation & cross-seeding

- **rdt-client** (Real-Debrid) runs **behind gluetun** (WireGuard/Mullvad) with a CNI kill-switch
  (`egress-vpn` permits only the tunnel). It needs `NET_ADMIN` + root for the sidecar, carried by a
  Kyverno `PolicyException` in `kyverno-exceptions`.
- **qBittorrent** is a self-hosted torrent client, so unlike debrid it _does_ join swarms — it runs
  **behind its own gluetun on ProtonVPN** with the same CNI kill-switch, hiding the home IP (X016) and
  defeating ISP protocol inspection. Mullvad can't forward ports (C016), so ProtonVPN is used with
  **NAT-PMP port forwarding** plus a small **`gluetun-qb-port-sync` sidecar** that pushes the forwarded
  port into qBittorrent's listen port on each reconnect (keeping it connectable for ratio/speed). It
  reuses the same label-scoped `download-gluetun` Kyverno exception as rdt-client; the qBittorrent
  container itself stays non-root with a read-only rootfs — only gluetun is privileged.
- **autobrr** is the real-time grabber: it joins tracker **IRC announce channels** (and RSS) and, the
  moment a release matching a filter is announced, pushes it to qBittorrent — beating Prowlarr/\*arr RSS
  polling for freeleech and perfect-match races. It stores config in `pg-download` and runs auth-disabled
  behind the gateway + CIDR allowlist (C018). **TheLounge** keeps a persistent IRC presence on those
  announce channels so the operator can watch/debug them.
- **qui** is the multi-instance qBittorrent WebUI **and** the cross-seed engine. Rather than the
  standalone `cross-seed` daemon (extra container, config file, Torznab endpoints), qui does cross-seed
  **natively**: autobrr calls qui's first-party webhook (`/api/cross-seed/webhook/check` → `/apply`) on
  every announce, and qui injects the same release onto every tracker that has the content — **reusing
  the on-disk files, no re-download** (R026, R020). qui also runs **rule-based automations** (per-tracker
  seed limits, unregistered-torrent cleanup, stalled recovery, orphan pruning) that keep the swarm count
  sane as cross-seed multiplies torrents on the single VPN tunnel (X017).
- **Decypharr** (evaluation) is a qBittorrent-compatible debrid client to run **alongside** rdt-client,
  **direct** (no VPN — with Real-Debrid the home IP never joins swarms, C014). Its standard mode needs
  an **rclone FUSE mount** (`/dev/fuse` + `SYS_ADMIN` + unconfined AppArmor) → privileged, needing a
  Kyverno exception like gluetun's (X015). A non-privileged NFS/WebDAV-served mode exists but is
  unproven for the \*arr workflow; the mode decision is pending.

---

## 7. Secrets

- **API keys** (`<app>` secret, `apiKey`) are generated by an ESO `ClusterGenerator` but pinned
  **`refreshPolicy: CreatedOnce` / `refreshInterval: "0"`** — generate once, never rotate — because
  Prowlarr stores each \*arr's key for sync and nothing re-pushes it on rotation (C013).
- **DB passwords** (`pg-<app>-app`) are ESO-generated **alphanumeric** (URI-safe), labeled
  `cnpg.io/reload` so CloudNativePG updates the role when they change.
- **Debrid / VPN provider tokens** are SOPS-encrypted in-repo. qBittorrent's `qbittorrent-secret`
  holds the ProtonVPN WireGuard key plus a gluetun control-server API key (shared with the port-sync
  sidecar via an `auth.toml`).
- **Recyclarr** consumes the existing `radarr`/`sonarr` API-key Secrets via env (`!env_var` in
  `recyclarr.yml`); its own server API key is ESO-generated (`recyclarr-secret`, `CreatedOnce`) and
  mounted as a file.

---

## 8. Hardening

Every workload runs hardened regardless of its namespace's PSS: non-root (`65532` for the \*arr,
Shelfmark, qBittorrent, qui, autobrr, Audiobookshelf, Maintainerr, and SeerrNG; `1000` for the Node/Chromium apps
— Agregarr — and Recyclarr, matching their images' baked user), `readOnlyRootFilesystem` (relaxed
only for Shelfmark's runtime — Maintainerr keeps it, staging its mutable UI into the data
PVC instead of the app tree), all capabilities dropped, `seccompProfile: RuntimeDefault`,
`automountServiceAccountToken: false`, and only restricted-safe volume types (PVC/emptyDir — inline
`nfs` volumes are replaced with PV/PVCs so pods pass restricted PSS). `media` enforces **restricted**;
`download` runs **privileged** only to accommodate the gluetun sidecars (rdt-client, qBittorrent; and,
if adopted, Decypharr's FUSE), each via a single label-scoped `download-gluetun` Kyverno exception — the
apps themselves stay least-privilege.

---

## Design decisions

| DD    | Decision                                                                                        | Rationale                                                                                                                                | Facts            |
| ----- | ----------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------- | ---------------- |
| DD032 | Split `download` (automation) from `media` (serving/requests)                                   | Role separation; serving stays restricted, acquisition isolates the privileged bits                                                      | R007, R019       |
| DD033 | One shared `pg-download` cluster, tenant-owned DB/role CRDs                                     | Small cohesive DBs; per-app ownership without editing the cluster; avoids N HA clusters                                                  | R021, R009, X013 |
| DD034 | \*arr mount the whole `/volume1/media` as one volume                                            | Single filesystem for downloads + library → instant hardlink imports                                                                     | R020             |
| DD035 | Plex mounts only `/volume1/media/library`, read-only                                            | Least privilege: the server never writes and never sees the downloads scratch                                                            | R005             |
| DD036 | SQLite→Postgres via app-schema + pgloader `data only`                                           | App owns the correct schema; pgloader moves data; sequence reset + schema-upgrade for skew                                               | R022, C012, X014 |
| DD037 | API keys generated once and never rotated                                                       | Prowlarr↔\*arr integration stores keys nothing re-pushes; rotation would break sync                                                      | R012, C013       |
| DD038 | Debrid clients direct; rdt-client VPN'd; Decypharr FUSE-gated                                   | Real-Debrid keeps the home IP off swarms; privilege only where a client truly needs it                                                   | R005, C014, X015 |
| DD039 | Plex LoadBalancer for LAN + gateway/WAF for remote                                              | LB preserves client source IP (LAN/no-auth detection); WAF covers the internet path                                                      | R016, R008       |
| DD040 | Hardened workloads even in the privileged `download` namespace                                  | Namespace privilege is for gluetun/FUSE only; every app stays non-root/least-privilege                                                   | R013             |
| DD041 | FlareSolverr as an internal-only, stateless solver                                              | Prowlarr offloads Cloudflare challenges to it; no route/DB/persistence keeps the surface minimal                                         | R019             |
| DD042 | Books split like the main stack: Shelfmark (acquire) + Audiobookshelf (serve)                   | Mirrors \*arr↔Plex; Shelfmark feeds the library, Audiobookshelf serves it; both SQLite + Kopiur                                          | R023, C017       |
| DD043 | qBittorrent behind its own ProtonVPN gluetun with port forwarding + port-sync sidecar           | A real torrent client joins swarms → VPN hides the home IP; Mullvad can't forward ports, so ProtonVPN for connectability                 | R024, C016, X016 |
| DD044 | Agregarr writes "coming soon" placeholders into a dedicated library subtree (RW)                | Collection items show in Plex before download; separate folder added to Plex, not the \*arr                                              | R025, R005       |
| DD045 | Recyclarr v9 run as the official chart's persistent server, not a sync CronJob                  | Built-in scheduler + UI/API; config/schedule declared in git (`recyclarr.yml`/`settings.yml`), state DB disposable                       | R025             |
| DD046 | Recyclarr consumes the \*arr API-key Secrets directly; server key ESO-generated                 | Keys already exist in-namespace — no combined/1Password secret; state needs no backup (re-sync rebuilds it)                              | R025, C015       |
| DD047 | autobrr for real-time IRC/RSS grabbing alongside Prowlarr's RSS                                 | Instant freeleech/perfect-match grabs beat polling; narrow high-priority filters push straight to qBittorrent                            | R026             |
| DD048 | qui's native cross-seed (first-party autobrr webhook), not the standalone `cross-seed` daemon   | No extra daemon/config/Torznab; reuses files on the one filesystem; one UI for qBittorrent + cross-seed + automations                    | R026, R020, X017 |
| DD049 | Per-route BackendTrafficPolicy timeouts on slow routes (Shelfmark, qui) + FlareSolverr CPU bump | Envoy's ~15s default 504s legit slow searches/upstreams; raise per-route, not globally                                                   | R007             |
| DD050 | Maintainerr for library retention, complementing Agregarr's curation                            | Agregarr adds collections, Maintainerr removes stale/unwatched; "Leaving Soon" warns users first; SQLite + Kopiur, internal-only         | R027, C017       |
| DD051 | autobrr and qui join `pg-download`; the SQLite-only apps stay off it                            | They support Postgres natively → fold into the shared cluster; SQLite-only apps (Maintainerr, Shelfmark, …) keep per-app SQLite + Kopiur | R021, C017       |

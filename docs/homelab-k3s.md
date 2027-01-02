# Homelab k3s: full setup

How to build the homelab cluster that runs coregateway, its downstream
services, and the self-hosted apps moving out of Docker Compose.

- Cluster manifests live in this repository, `core-infra` (Flux tree). CORE's
  code, images and its own runbooks are in
  [coregateway](https://github.com/ejsadiarin/coregateway); daily work on CORE
  is in its [`core-on-k3s.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/runbooks/core-on-k3s.md).
- This guide and its companions moved here from coregateway's `docs/deploy/`
  on 2026-12-24. Section numbers did not change. "The laptop" is `orion`.
- Immich has three guides, used in this order:
  [`immich-restore-drill.md`](./immich-restore-drill.md) (prove the backup,
  before anything changes), [`immich-migration.md`](./immich-migration.md)
  (the move), and
  [`immich-k3s-backup-restore.md`](./immich-k3s-backup-restore.md) (backups
  and restores once it runs here).
- coreban's attachment storage (Cloudflare R2) has its own runbook,
  [`coreban-attachments.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/deploy/coreban-attachments.md), called from
  section 15.2.
- Gateway signing-key wiring and rotation: [`templates/README.md`](./templates/README.md)
  (Source B, sops + age) and [`docs/runbooks/jwt-key-rotation.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/runbooks/jwt-key-rotation.md).

Work top to bottom. Every phase ends with a **Verify** block; do not continue
until it passes.

The migration is sections 1–19 on two nodes, `sirius` and `homelab`: build
the cluster, then move every Compose service into it. Section 20 is not part
of it: it grows the cluster once a third machine, `zolt`, exists.

### Order of work

| Step | What | Where | Touches the running services? |
|---|---|---|---|
| 0 | Prove the backup restores | **Done 2026-12-13**: `~/services/RESTORE.md` in drill mode, `homelab` → `sirius` (its run log). It ran the checks of [`immich-restore-drill.md`](./immich-restore-drill.md) section 9 and more | No |
| 1 | Build the platform on `sirius` | Sections 2–5 | No |
| 2 | Join the N100 as `homelab` | Section 6 | Adds k3s beside Docker; Compose keeps running |
| 3 | Secrets, Flux, controllers, storage, certificates, Gateways, tailnet, tunnel | Sections 7–14 | No |
| 4 | Platform backups work, and the platform drill passes | **Done 2026-12-23**: backups run by themselves (detached volumes too, build guide 10.2), the daily check is on `sirius`, and the platform drill on the spare laptop `drill` passed ([`homelab-backup-restore.md`](./homelab-backup-restore.md), its run log) | No: the drill runs on a separate machine |
| 5 | Syncthing and restic on `sirius` | **Done 2026-12-23**: section 3.2 steps 1 and 2 (its Verify table, first row). Steps 3 and 4 come with step 6, the timer with step 7 | No: `sirius` joins the vault as one more device |
| 6 | `coredb` into CloudNativePG, then the coregateway stack (vault worker and journal on `sirius`), then ntfy | **CORE moved 2026-12-23**: 15.8 and 15.1–15.6 are done. So are 15.7 (2026-12-24) and 3.2 step 4 (2026-12-25). ntfy (16.1) followed on 2026-12-25: **step 6 is done** | Moves those services and their database: a short CORE outage at the database move; `homelab`'s vault becomes a receive-only copy |
| 7 | Immich, library copied to `sirius` | **Moved 2026-12-25**, straight to v4.0.1 ([`immich-migration.md`](./immich-migration.md), "What was done"). Left: the Compose copy's removal after two weeks | An hour of Immich downtime |
| 8 | Glance, BentoPDF, then Gitea | Sections 16.2–16.4. **Done 2026-12-28**: Gitea moved on 2026-12-26, Glance and BentoPDF on 2026-12-28 | Each is down for minutes; their `*.local` names stop |
| 9 | The first full restore drill, then operate | **The drill passed 2026-12-26**, by hand and then by `homelab-restore` ([`homelab-backup-restore.md`](./homelab-backup-restore.md), its run log). Section 17 (monitoring) runs since 2026-12-29; its alerts and the backup check's heartbeat are connected since the same day (17.3), and all of 17.4's alert tests passed that day; the `homelab-backups` email arrived on 2026-12-30 (backup guide 2.3, step 6). The rewritten backup scripts passed on `drill` and on production on 2026-12-30 (2.7 there). Section 19 (upgrades): the k3s part runs since the same day; the Renovate app since 2026-12-30 | No: the drill runs on a separate machine |
| 10 | Empty `homelab`'s Compose | Section 16.5 | Traefik and every `*.local` name stop; the old copies of the moved data on `homelab` are deleted |

Step 10 ends the migration: every service runs on the two nodes, and
`homelab` runs nothing outside k3s. Adding `zolt` is section 20, "Scaling
and expansion", whenever that machine exists, and is tracked in
[#180](https://github.com/ejsadiarin/coregateway/issues/180).

Step 0 comes first on purpose. Nothing about how the photos are stored
changes until the existing backup has rebuilt Immich on another machine.
It has: the 2026-12-13 drill restored all 222 GiB from B2 onto `sirius`
and matched every Immich original's SHA-1 ("Where things stand").

### For agents following this guide

The owner runs this guide with an agent: the agent runs the commands and
writes the manifests, the owner does what needs their accounts or their
say-so. Rules:

1. **One step of the order of work at a time**, and only the step the owner
   named. Each section's **Verify** must pass before the next section
   starts. Record progress in `~/k3s-build-state` on the laptop, one line
   per finished section (`section 5.2 done 2026-12-13T10:04`), and resume
   from the first section not in it.
2. **Run hostname-guarded blocks exactly as written**, on the machine the
   guard names.
3. **The owner does, the agent waits:** creating accounts, tokens and keys
   (section 2), Tailscale access rules, Cloudflare records, anything in the
   off-site store, and pasting secret values into files before `sops -e`.
   Never print a secret: check that a value is set (`[ -n "$X" ]`,
   `sops -d … | grep -c KEY`), never its content.
4. **Ask the owner first, each time,** before anything that touches what
   runs today: stopping or changing a Compose service, the `coredb` move
   (15.8), the Immich move, deleting data on `homelab`. Database writes
   against production (restores, migrations) are the owner's to run.
5. **The vault rules in `AGENTS.md` apply** (`~/vault`, the journal).
6. **When the guide is wrong, stop.** Tell the owner what you saw and what
   you expected. Fix the guide in the same session, once the owner agrees
   on the fix.

### Where things stand (2026-12-13)

**Since then** (2026-12-24): the platform runs on both nodes, and CORE runs on
the cluster with its database, at `https://core.lab.ejsadiarin.com`, on the
tailnet only. Its Compose containers on `homelab` are stopped and must stay so.
ntfy followed on 2026-12-25, at `https://ntfy.lab.ejsadiarin.com`.
Immich moved the same day, to `https://immich.lab.ejsadiarin.com`, with its
photos on `sirius`. Gitea moved on 2026-12-26, Glance and BentoPDF on
2026-12-28. Traefik is still on Compose, and so is `aurelith`, the owner's game, which
the owner moves with [`templates/app`](./templates/app/README.md). The
table below is the state before the build, kept because sections refer to it.

Checked on `homelab` on 2026-12-13, and from the Compose restore drill onto
`sirius` the same day (`~/services/RESTORE.md`, its run log). Where a later
section assumes something else, this table wins.

| Topic | Today | What it means for this guide |
|---|---|---|
| Machines | `homelab` (N100, 12 GB, Debian 12) runs everything. `sirius` (i5-7500T, 16 GB, **Ubuntu 26.04**) is on the tailnet; it ran the restore drill and its teardown left it empty, with Docker and restic installed and a fresh clone of `~/services`. After the drill it ran one container, `aurelith` (the owner's game, port 4180); it was removed and Docker disabled on 2026-12-14, in section 3.1. There is no SSH between the two servers | Both keep their host names; the node names match them (sections 4 and 6). Section 3.1 has what differs on Ubuntu and what the drill left. `zolt` is a third node, later (section 20) |
| Disks | `homelab`: one 477 GB NVMe (467 GB usable), 90 % full on 2026-12-13, **71 % full with 133 GB free** since its Docker leftovers were removed on 2026-12-20 (section 6). 14 GB of unused volumes are left on purpose. `sirius`: one 512 GB SSD (checked: etcd needs fast disk writes). No data drives are attached | Longhorn places nothing on `homelab` below about 117 GB free: check again before it goes in (section 10.2). Skip "Data drives" in section 3 |
| Immich | `v3.4.1` on Compose on `homelab` (v4 came out 2026-12-18; Compose goes to it before the move, and the cluster's database is Postgres 19: [`immich-migration.md`](./immich-migration.md) section 1). Library at `~/services/immich/library` on that NVMe: **209 GB** (176 GB of originals), 52,388 assets. It was 181 GB on 2026-11-15 | The library moves to `sirius` with Immich (step 7); `homelab`'s copy is kept until the move is proven. Its growth decides when `sirius` needs a data drive (section 10.2) |
| Running on Compose | Traefik, Immich, Gitea, ntfy, Glance, BentoPDF, the coregateway stack | Each moves: the coregateway stack in section 15, Immich in its own guide, the rest in section 16. Section 16.5 then empties Compose and retires Traefik |
| Not running | AdGuard Home (stopped for months; dropped from this design), Vaultwarden, Authentik, Uptime Kuma, Beszel | Secrets this guide says to keep "off-site" go in the off-site store (section 2), never on a node |
| Internal DNS | `*.local.ejsadiarin.com` is a public Cloudflare record pointing at `homelab`'s tailnet address | Section 13.3 does the same for `*.lab` |
| Vault | `~/vault` on `homelab`, synced by Syncthing | Moves to `sirius` (section 3.2); `homelab` keeps a receive-only copy |
| Backups | restic to B2 through `,backup-homelab`, run by hand; no timer. Its 12 targets already include `~/vault`; `,verify-backup` checks a snapshot | The job moves to `sirius` with the library (section 3.2) |
| Restore drill | `~/services/RESTORE.md`, `homelab` → `sirius`, 2026-12-13: **PASS**. 222 GiB restored in 3 h 42 min; Immich rows equal, every original's SHA-1 matched; `coredb` 41/41 tables; Gitea clone and push | Step 0 is done. The times are the yardstick for restoring from restic ([`homelab-backup-restore.md`](./homelab-backup-restore.md) section 4.4) |
| `core-infra` | The repository checked out at `~/services`; public on GitHub | Everything secret goes in as sops-encrypted files (section 7). The pre-commit guard there is not optional |
| Ubuntu 26.04 and k3s's containerd | On 2026-12-14, section 5's `cilium connectivity test` failed on `sirius`: AppArmor denied every signal between processes in one container ([k3s#15079](https://github.com/k3s-io/k3s/issues/15079), [containerd#14485](https://github.com/containerd/containerd/issues/14485)). Ubuntu's `kernel.apparmor_restrict_unprivileged_unconfined=1` stacks each container's label (`cri-containerd.apparmor.d//&unconfined`), and containerd's profile before `v2.3.8` allows signals only to the plain name. k3s `v1.36.7+k3s1` bundles containerd `v2.3.7`; `v1.36.8+k3s1` bundles `v2.3.8` | A node on Ubuntu 26.04 needs k3s with containerd `v2.3.8` or later, and a reboot after the upgrade (a loaded profile survives it). Without it PostgreSQL 18 hangs, so `coredb` and Immich's database cannot run on `sirius`. `v1.36.8+k3s1` (2026-12-16) is the pin. A node installed on an older k3s upgrades in place: section 4's (or 6's) install line with the new version, then a reboot. Section 21 has the symptom |

- [1. Design](#1-design)
- [2. Before you start](#2-before-you-start)
- [3. Prepare the nodes](#3-prepare-the-nodes)
- [4. k3s server on sirius](#4-k3s-server-on-sirius)
- [5. Cilium](#5-cilium)
- [6. Join the N100 as a worker](#6-join-the-n100-as-a-worker)
- [7. sops + age](#7-sops--age)
- [8. Flux](#8-flux)
- [9. Platform controllers](#9-platform-controllers)
- [10. Storage](#10-storage)
- [11. cert-manager and the wildcard certificate](#11-cert-manager-and-the-wildcard-certificate)
- [12. The two Gateways](#12-the-two-gateways)
- [13. Tailnet access and internal DNS](#13-tailnet-access-and-internal-dns)
- [14. Cloudflare Tunnel](#14-cloudflare-tunnel)
- [15. Deploying the coregateway stack](#15-deploying-the-coregateway-stack)
- [16. Moving the Compose apps](#16-moving-the-compose-apps)
- [17. Observability](#17-observability)
- [18. Backups](#18-backups)
- [19. Upgrades](#19-upgrades)
- [20. Scaling and expansion](#20-scaling-and-expansion)
- [21. Troubleshooting](#21-troubleshooting)

---

## 1. Design

```
                Internet                                  Tailnet devices only
                   │                                    (laptop, phone: at home or away)
            Cloudflare edge                                       │
        *.ejsadiarin.com (proxied)                  DNS: *.lab.ejsadiarin.com
                   │ tunnel (outbound only)          → 172.31.255.1, a subnet route
   ┌───────────────┼──────────────────────────────────────────────┼──────────────┐
   │        cloudflared (2 pods)                  tailscale0 on either node      │
   │               │ http                                         │ https        │
   │      Gateway "public"                             Gateway "internal"        │
   │        no app today: 404                          *.lab.ejsadiarin.com      │
   │        (section 14.8 publishes one)               LE wildcard (DNS-01)      │
   │                                                   immich, ntfy, hubble, …   │
   │                                                   core.lab.ejsadiarin.com   │
   │                                                     /api → coregateway-api  │
   │                                                     /    → web              │
   │                                                                             │
   │   coregateway-api ──internal token──► corefinance / coredraw / coreban      │
   │               └────────────── CNPG `coredb` (or Neon, external) ────────────│
   └─────────────────────────────────────────────────────────────────────────────┘
```

Neither Gateway has an address on the LAN, and neither opens a port on the
nodes' LAN addresses. The only ways in are the Cloudflare Tunnel (public) and
the tailnet (internal). A device on the home network that is not on the
tailnet cannot reach `*.lab`. Tailscale runs on the nodes only: no Tailscale
pod, no operator.

### Decisions

| Area | Choice |
|---|---|
| Nodes | `sirius` = i5-7500T, 16 GB: the only server (embedded etcd) and the home of the data that matters (Immich library, the vault, restic). `homelab` = N100, 12 GB: agent; runs the Compose stack until it is emptied (section 16.5), then holds spare replicas. Not HA: see "What one server means" below. `zolt`, later, makes three servers (section 20) |
| Kubernetes | k3s, no taint on the server; heavy pods prefer `sirius`, disk-bound pods are pinned ("Where things run" below) |
| API address | `https://k3s.lab.ejsadiarin.com:6443` everywhere: joins, kubeconfig, Cilium. A DNS-only record to the servers' tailnet addresses (section 2). No kube-vip |
| CNI | Cilium: kube-proxy replacement, Hubble, Gateway API. LB IPAM only hands the Gateways cluster-internal addresses; no L2 announcements |
| GitOps | Flux, tree in `core-infra` under `clusters/homelab` |
| Secrets | sops + age, two recipients (cluster key, personal key) |
| Internal traffic | Gateway `internal`, `*.lab.ejsadiarin.com`, Let's Encrypt wildcard. **Tailnet-only**: its fixed in-cluster address `172.31.255.1` is a subnet route that both nodes advertise to the tailnet, and nothing announces it on the LAN (section 13) |
| Public traffic | Gateway `public` for `*.ejsadiarin.com` behind one wildcard DNS record and one Cloudflare Tunnel. Cloudflare's edge certificate covers every name; no router port-forward. **No app uses it today**: CORE is tailnet-only, at `https://core.lab.ejsadiarin.com` (decided 2026-12-23) |
| Remote access | Same as local access: be on the tailnet. The nodes are the subnet routers, for the Gateway's address and Gitea SSH's only; k3s's own ports answer only the other nodes on the LAN (section 3.1) |
| Storage | `longhorn` (default, 2 replicas, Retain), `local-path-retain` (node-pinned), static local PVs for existing directories |
| Databases | CloudNativePG in-cluster, one cluster each for `coredb` and Immich. `coredb` was on Neon until 2026-11-30 and runs in the Compose stack's `postgres` until the move ([ADR-0010](https://github.com/ejsadiarin/coregateway/blob/main/docs/adr/0010-shared-database-runs-on-the-homelab.md), section 15.8); Neon stays the fallback. The services reach `coredb` through PgBouncer in transaction mode (CloudNativePG's `Pooler`, section 15.8 step 3); migrations, backups and the vault worker connect directly |
| Observability | victoria-metrics-k8s-stack: VictoriaMetrics and VictoriaLogs on `local-path` on `sirius`, Grafana, alerts to ntfy, a Healthchecks.io dead-man check by email (section 17) |
| Backups | Backblaze B2: one bucket for the cluster (etcd, Longhorn, CNPG), the existing restic repo for Immich media and `~/vault`. No Velero |
| Outside the cluster | On `sirius`'s host: Syncthing (`~/vault`), the restic timer. No AdGuard: internal names are public DNS records to addresses only the tailnet can reach (section 13.3) |

### Where things run

`sirius` holds everything that is hard to replace. `homelab` holds second
copies and the spare halves of what has two replicas, so it can be reset
(section 20) without touching Immich or the vault.

| Workload | Replicas | Where | Why |
|---|---|---|---|
| Control plane, etcd | 1 | `sirius` | The only server until section 20 |
| Immich server and database, Immich library | 1 | Pinned to `sirius` | The library is plain files on `sirius`'s disk ([`immich-migration.md`](./immich-migration.md)) |
| Immich machine learning | 1 | Prefers `sirius` | CPU-heavy; Immich only calls it for new uploads and searches |
| `coreban-vault-worker` | 1, `Recreate` | Pinned to `sirius` | It mirrors `~/vault/core` through a `hostPath`: one folder, one writer ([`coreban-vault.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/deploy/coreban-vault.md) section 6) |
| `coreban-journal` | 2 | Both pinned to `sirius` | The only pods that touch the journal: `hostPath`s of `~/vault/Personal/Journal` and `~/vault/assets` ([`coreban-vault.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/deploy/coreban-vault.md) section 9). Each write waits on a database lock (coreban#65), so two on one folder are safe and an update rolls without downtime |
| `coreban-api` | 2 | One per node | Holds no folder: it forwards the journal to `coreban-journal` (coreban#71). Its reminders and shutdown are safe on several pods (coreban#67, #68) |
| `coregateway-api`, `web` | 2 | One per node | The front door: a node can restart without taking the login down |
| `corefinance-api`, `coredraw-api` | 1 | Anywhere | Stateless; their data is in `coredb` |
| `coredb` (CloudNativePG) | 2 (3 after section 20) | One per node, `local-path-retain` | Section 15.8 |
| `coredb-pooler-rw` (PgBouncer) | 2 | One per node | Section 15.8 step 3. The services' only way to `coredb` |
| CoreDNS | 2 | One per node | Section 5.4 |
| `cloudflared` | 2 | One per node | Section 14.3 |
| Glance, BentoPDF | 1 | Anywhere | Stateless (sections 16.2, 16.3) |
| Gitea, and its database `gitea-db` | 1 each | Anywhere | Both on Longhorn, so their data is on both nodes (section 16.4) |
| Cilium agent and its Gateway proxy | 1 per node | Every node | DaemonSet |
| Longhorn volumes | 2 copies | One per node | Section 10.2 |

### What one server means

Two nodes, one server: this is not high availability, and it is the design
on purpose until `zolt` exists. Two servers on embedded etcd would be worse
than one (etcd needs a majority, so either one down stops both), and an
external datastore on one of these two machines would only move the single
point of failure.

| What fails | What keeps working | What stops | Way back |
|---|---|---|---|
| `homelab` | Everything pinned to `sirius`; one replica of each two-replica workload. `sirius` reschedules `homelab`'s single-replica pods within about five minutes | `coredb`'s replica, until `homelab` returns | Section 18, "`homelab` is lost" |
| `sirius` | Pods already running on `homelab` keep serving | `kubectl`, scheduling, self-healing; Immich and the vault (their data is on `sirius`); `coredb`'s primary, so the CORE app answers but cannot read or write. Nothing moves to `homelab`: there is no scheduler | Section 18, "`sirius` is lost": an etcd snapshot from B2 onto a new `sirius` |

Losing `sirius` takes the services down whatever runs on `homelab`, because
the database primary and the data are on `sirius`. Some downtime is
acceptable here, and the cure is three servers (section 20), not a second
server.

### Pinned versions (checked 2026-11-10; patches raised 2026-12-14, k3s 2026-12-20, the charts of sections 9 and 10 2026-12-21)

| Component | Version | Note |
|---|---|---|
| k3s | `v1.36.8+k3s1` | **Not** 1.37: Cilium 1.20 is tested with Kubernetes 1.33–1.36. At least `v1.36.8`: it bundles containerd `v2.3.8`, which Ubuntu 26.04 needs ("Where things stand") |
| Cilium (chart and CLI target) | `1.20.5` | cilium-cli `v0.20.3` |
| Gateway API CRDs | `v1.6.3` | The version Cilium 1.20 documents, not the newest release |
| CoreDNS chart | `1.50.8` | CoreDNS `1.14.7`; replaces k3s's bundled copy (section 5.4) |
| Flux | `v2.10.2` | |
| cert-manager | `v1.21.4` | |
| Longhorn | `1.13.1` | Not `1.13.0`: it can lose data while a replica rebuilds |
| local-path-provisioner | `v0.0.37` | Installed by Flux, not the k3s bundled copy |
| CloudNativePG | chart `0.29.2` (operator 1.30.2) | Barman Cloud plugin chart `0.9.0` |
| victoria-metrics-k8s-stack | chart `0.100.2` | VictoriaMetrics `v1.158.0`; checked 2026-12-13 |
| prometheus-operator-crds | chart `33.0.2` | Prometheus Operator `v0.95.2` CRDs only; checked 2026-12-13 |
| Reloader | chart `2.2.21` | |
| system-upgrade-controller | `v0.21.1` | |
| cloudflared | `2026.12.2` | |
| sops / age | `v3.13.3` / `v1.3.2` | |
| ntfy | `v2.38.4` | |

Before raising k3s to a new minor, check
<https://docs.cilium.io/en/stable/network/kubernetes/compatibility/>.

### Placeholders used below

| Placeholder | Meaning |
|---|---|
| `<SIRIUS_IP>`, `<HOMELAB_IP>`, `<ZOLT_IP>` | Static LAN addresses of the nodes |
| `<SIRIUS_TS_IP>`, `<HOMELAB_TS_IP>`, `<ZOLT_TS_IP>` | Tailnet (`100.x`) addresses of the nodes: `tailscale ip -4` on each |
| `<SIRIUS_NIC>`, `<HOMELAB_NIC>`, `<ZOLT_NIC>` | Wired interface name on each node (`ip -br -4 addr`): `eno1` on `sirius`, `enp2s0` on `homelab`. They differ, so section 5.2 matches them with a wildcard |
| `<B2_REGION>` | B2 region of the cluster bucket, e.g. `us-west-004` |
| `<B2_CLUSTER_BUCKET>` | New bucket for etcd, Longhorn and CNPG |
| `<TUNNEL_ID>` | UUID printed by `cloudflared tunnel create` |

---

## 2. Before you start

### Workstation tools

Install on the laptop: `kubectl`, `helm`, `flux`, `cilium` (cilium-cli),
`sops`, `age`, `cloudflared`, `gh`, `pluto` (section 19), and the `kubectl cnpg`
plugin (section 15.8), in the operator's version: `kubectl-cnpg_<version>_linux_x86_64.tar.gz`
from the [CloudNativePG releases](https://github.com/cloudnative-pg/cloudnative-pg/releases),
its `kubectl-cnpg` file put on the `PATH`. The operator's version is in
`kubectl -n cnpg-system get deploy cnpg-cloudnative-pg -o jsonpath='{..image}'`.

### Accounts and credentials to create

| What | Where | Scope |
|---|---|---|
| Cloudflare API token `cert-manager-dns01` | Cloudflare → My Profile → API Tokens | `Zone / DNS / Edit` and `Zone / Zone / Read`, limited to the `ejsadiarin.com` zone |
| B2 bucket `<B2_CLUSTER_BUCKET>` | Backblaze | Private, default encryption on, Object Lock off. Lifecycle Settings: "Keep only the last version of the file": k3s, Longhorn and CloudNativePG prune their own backups, and the default "Keep all versions" keeps every pruned file as a billed hidden version |
| B2 application key `homelab-cluster` | Backblaze | Read and write, restricted to that bucket only. It must not reach the restic bucket |
| R2 bucket `coreban-attachments` and its API token | Cloudflare → R2 | Private bucket; token with Object Read & Write on that bucket only. [`coreban-attachments.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/deploy/coreban-attachments.md) sections 2–4 |
| GitHub fine-grained token for bootstrap | GitHub → Developer settings | `core-infra` only: Administration (read/write, to add the deploy key) and Contents (read/write), expiring in 7 days. **A new one for each bootstrap**: section 8.2's, and each drill's or restore's ([`homelab-backup-restore.md`](./homelab-backup-restore.md) section 4.6). Delete it once bootstrap is done. It is not kept for reuse on purpose: Administration write can change the repository's settings and deploy keys, Flux never needs it again, and a new one takes a minute |

### Network reservations

On the router, give the nodes static DHCP leases (`<SIRIUS_IP>`,
`<HOMELAB_IP>`, later `<ZOLT_IP>`); section 3.1's firewall lists them.
Nothing else is reserved: no Gateway has a LAN address, and there is no
virtual IP.

### API address

Everything that talks to the Kubernetes API uses one name,
**`k3s.lab.ejsadiarin.com`**, never a node's address: the agent join
(section 6), the kubeconfig (section 4), Cilium (section 5.2), and every
server that joins later (section 20). When the servers change, the DNS
record changes and nothing else does. The name is in the server
certificate from the first install (`tls-san`, section 4), so adding servers
needs no new certificate.

In Cloudflare DNS, before section 4:

| Name | Type | Content | Proxy |
|---|---|---|---|
| `k3s.lab` | `A` | `<SIRIUS_TS_IP>` | DNS only (grey cloud) |

An exact record wins over the `*.lab` wildcard of section 13.3, which points
somewhere else (the `internal` Gateway). After section 20 the name has one
`A` record per server.

- **Tailnet addresses, not LAN addresses**, so `kubectl` works from the
  laptop away from home. The cost: a node reaches the API only while
  Tailscale is up on both ends. Joins and Cilium need it at boot.
- **Public DNS.** The record is public; the address is useless off your
  tailnet. A node that boots while the internet is down cannot resolve the
  name. If that ever bites, add `<SIRIUS_TS_IP> k3s.lab.ejsadiarin.com` to
  that node's `/etc/hosts` until it is back.
- **No kube-vip.** Its control-plane address is a LAN address announced over
  ARP, so it would be reachable from the LAN, which this design avoids for
  the API. Each agent also keeps its own connections to every
  server once it has joined (k3s's client-side load balancer), so the name
  is needed only to join and to start Cilium.

**Who may reach the API on the tailnet.** A device sees another in
`tailscale status` only if the access rules let one of them connect to the
other. Your own devices (`autogroup:member`) already reach the tagged
servers. Nodes tagged `tag:server` do **not** reach each other, so
`homelab` cannot see `sirius` and the agent join (section 6) would hang.
Add, in the Tailscale admin console under **Access controls**:

```json
"grants": [
  {"src": ["tag:server"], "dst": ["tag:server"], "ip": ["tcp:6443"]}
]
```

Port 6443 is the API and the join. Nothing else needs the tailnet between
nodes: once joined, the nodes talk to each other on the LAN (pod traffic,
kubelet, and etcd after section 20).

```sh
dig +short k3s.lab.ejsadiarin.com            # <SIRIUS_TS_IP>
ssh homelab 'tailscale status | grep -w sirius'   # listed, once the grant is saved
```

After section 4, `ssh homelab 'nc -zv k3s.lab.ejsadiarin.com 6443'` must
connect.

### The off-site store

A few secrets unlock everything else: the k3s server token, `sirius`'s
`config.yaml` (it holds the B2 key), the cluster age key, the tunnel
credentials, the restic password and key. Each must also exist somewhere that
is **not a node of this cluster**, or the machine that dies takes the key to
its own backup with it.

"The off-site store" in this guide means both of:

1. your password manager, which is hosted off-site: nothing of it runs on
   `sirius`, `homelab` or `zolt`;
2. a paper copy of the same values, kept at home.

Section 18 lists what goes in it. A self-hosted Vaultwarden on a node does
not count.

---

## 3. Prepare the nodes

### 3.1 Every node

Run on **every** node unless noted: `homelab` (Debian 12), `sirius` (Ubuntu
26.04), later `zolt`. The commands are the same on both; on Ubuntu,
`unattended-upgrades` is already installed, and `multipathd` runs by default
(the blacklist below applies). The host names stay as they are; each node's Kubernetes name is the
same word, set by `node-name` in its k3s config.

```sh
hostname                                    # sirius, homelab or zolt
tailscale ip -4                             # its <…_TS_IP>; Tailscale must be up

sudo apt update
sudo apt install -y curl open-iscsi nfs-common cryptsetup dmsetup jq \
  unattended-upgrades
sudo systemctl enable --now iscsid
sudo dpkg-reconfigure -plow unattended-upgrades
```

**On `sirius`, what the restore drill left.** Its teardown removed every
container, the restored data and `/etc/restic`, and cloned `~/services`
again. Docker is still installed. Nothing may run beside k3s on `sirius`,
and Docker's firewall rules get in Cilium's way (section 6), so stop it:

```sh
[ "$(hostname)" = sirius ] || echo "STOP: this is not sirius"
. /etc/os-release; echo "$PRETTY_NAME"                    # Ubuntu 26.04…
docker ps -aq | wc -l                                     # 0: the teardown removed every container
ls -d ~/services/immich/library ~/vault 2>&1 | grep -c 'No such'   # 2: the drill's copies are gone
git -C ~/services status --short | wc -l                  # 0: a clean clone
df -h / | tail -1                                         # most of the disk free
sudo systemctl disable --now docker.service docker.socket
systemctl is-active docker                                # inactive
```

Keep the restic binary (the drill installed 0.18.1): section 3.2 uses it.

`open-iscsi` and `nfs-common` are Longhorn requirements. `iptables` must also
be present: Cilium's Gateway API proxy uses it for transparent proxying unless
`bpf.tproxy` is enabled.

Kernel modules and sysctls:

```sh
cat <<'EOF' | sudo tee /etc/modules-load.d/k8s.conf
iscsi_tcp
dm_crypt
xt_socket
xt_TPROXY
EOF
sudo systemctl restart systemd-modules-load

cat <<'EOF' | sudo tee /etc/sysctl.d/90-k8s.conf
fs.inotify.max_user_instances = 8192
fs.inotify.max_user_watches   = 524288
net.ipv4.ip_forward           = 1
EOF
sudo sysctl --system
```

**Let Cilium's proxy work beside Tailscale.** Tailscale sets
`net.ipv4.conf.all.src_valid_mark=1`. The kernel then counts Cilium's mark on
proxied packets when it checks where they came from, takes them for packets
from the node itself, and drops them
([cilium#48706](https://github.com/cilium/cilium/issues/48706), closed
without a fix). Everything through the proxy times out or answers 503: DNS and
HTTP policies, and by the same check both Gateways. `accept_local` lets those
packets in, on the pods' interfaces, the wired card and `tailscale0`:

```sh
cat <<'EOF' | sudo tee /etc/sysctl.d/91-cilium-tailscale.conf
-net.ipv4.conf.lxc*.accept_local = 1
-net.ipv4.conf.en*.accept_local = 1
-net.ipv4.conf.tailscale0.accept_local = 1
EOF
sudo sysctl -p /etc/sysctl.d/91-cilium-tailscale.conf
cat /proc/sys/net/ipv4/conf/{<NIC>,tailscale0}/accept_local     # 1 and 1
```

The pods' interfaces (`lxc…`) do not exist before Cilium runs; systemd applies
the file to each interface as it appears. Do not set `src_valid_mark` to 0
instead: Tailscale sets it again when it starts.

What it gives up: the kernel no longer drops a packet on these interfaces that
claims to come from the node's own address. Only a device on the home network
could send one, and the answer goes to the node, not to the sender. Nothing on
the internet can: the nodes have no public address and the router forwards no
port.

If `multipathd` is installed, stop it from claiming Longhorn devices:

```sh
systemctl is-active multipathd && cat <<'EOF' | sudo tee -a /etc/multipath.conf
blacklist {
    devnode "^sd[a-z0-9]+"
}
EOF
# multipathd reads its config only at start: restart it, or the blacklist waits for a reboot
systemctl is-active multipathd && sudo systemctl restart multipathd && systemctl is-active multipathd   # active
```

If a host firewall is on, allow between all nodes: TCP 6443, 10250,
2379–2380, 4240, 4244; UDP 8472. Simplest is to trust the other nodes' LAN
and tailnet addresses. 2379–2380 (etcd) matter as soon as a second server
exists (section 20).

**k3s's ports: the other nodes only, on the LAN.** k3s listens on every
interface. The API (6443), the kubelet (10250), etcd (2379–2380) and the
metrics ports section 17 opens (2381, 10257, 10259) would answer any device
on the home network. Most need a certificate or a token, but etcd's metrics
on 2381 need nothing. The rule below drops those ports on the network card
unless the sender is a node or a pod. Pods count because Cilium does not
masquerade a pod's traffic to another node's address: a controller on
`homelab` reaches the API on `sirius` from its `10.42.x` address. The tailnet (`tailscale0`, governed by
Tailscale's access rules) and pods are not affected, so `kubectl` over
`k3s.lab` works as before. Its own table, so it never touches Docker's or
Cilium's rules:

```sh
sudo apt install -y nftables          # the nft tool; leave nftables.service as it is
cat <<'EOF' | sudo tee /etc/k3s-lan-guard.nft
add table inet k3s_lan_guard
delete table inet k3s_lan_guard
table inet k3s_lan_guard {
  set cluster {
    type ipv4_addr
    flags interval
    elements = { <SIRIUS_IP>, <HOMELAB_IP>,    # add <ZOLT_IP> in section 20
                 10.42.0.0/16 }                # the pod range (section 5.2)
  }
  chain input {
    type filter hook input priority -10; policy accept;
    iifname "<NIC>" tcp dport { 2379-2381, 6443, 10250, 10257, 10259 } ip saddr != @cluster drop
    iifname "<NIC>" meta nfproto ipv6 tcp dport { 2379-2381, 6443, 10250, 10257, 10259 } drop
  }
}
EOF
cat <<'EOF' | sudo tee /etc/systemd/system/k3s-lan-guard.service
[Unit]
Description=k3s ports answer only the other nodes on the LAN
Before=k3s.service k3s-agent.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/nft -f /etc/k3s-lan-guard.nft
ExecStop=/usr/sbin/nft delete table inet k3s_lan_guard

[Install]
WantedBy=multi-user.target
EOF
sudo systemctl daemon-reload && sudo systemctl enable --now k3s-lan-guard
sudo nft list table inet k3s_lan_guard | grep -c drop     # 2
```

`<NIC>` is this node's wired card: `<SIRIUS_NIC>` on `sirius`, `<HOMELAB_NIC>`
on `homelab`. The file loads
whole or not at all, and running it again replaces the table. Check it once
k3s runs (section 4): from a laptop on the home network,
`nc -zv -w3 <SIRIUS_IP> 6443` times out, while `kubectl get nodes` over the
tailnet answers; from `homelab`, `nc -zv -w3 <SIRIUS_IP> 6443` connects.
After section 6, a pod on `homelab` still reaches the API:
`kubectl run api --rm -it --restart=Never --image=curlimages/curl --overrides='{"spec":{"nodeName":"homelab"}}' -- curl -sk -m5 https://kubernetes.default/healthz`
prints `ok` or a 401 (an answer, not a timeout).

#### Data drives (none attached yet)

No data drives are attached as of 2026-11-15, and the Immich library is on
the root NVMe. Skip this block until a drive is added.

When drives are attached, they are mounted by
`core-infra/scripts/,mount-drive`, by hand.
Kubernetes needs them present at boot, or pods will write into empty mount
points on the root disk.

```sh
lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINT      # confirm labels and filesystems

cat <<'EOF' | sudo tee -a /etc/fstab
LABEL=Storage1     /mnt/Storage1     auto  defaults,nofail,x-systemd.device-timeout=30s  0 2
LABEL=Storage2     /mnt/Storage2     auto  defaults,nofail,x-systemd.device-timeout=30s  0 2
LABEL=Backups      /mnt/Backups      auto  defaults,nofail,x-systemd.device-timeout=30s  0 2
LABEL=ColdStorage  /mnt/ColdStorage  auto  defaults,nofail,x-systemd.device-timeout=30s  0 2
EOF
sudo systemctl daemon-reload && sudo mount -a && findmnt | grep /mnt
```

Replace `auto` with the real filesystem type if `mount -a` complains. `nofail`
lets the node boot with a drive missing; the static volumes in the Immich guide
add a guard so a pod cannot start against an unmounted path.

**Verify**

```sh
systemctl is-active iscsid                 # active
lsmod | grep -E 'iscsi_tcp|xt_TPROXY'      # both listed
findmnt /mnt/Storage1                      # only if drives are attached: mounted, survives a reboot
```

### 3.2 Host services on `sirius`: the vault, Syncthing, restic

`sirius` keeps the personal data on its own disk, outside Kubernetes:

| What | On `sirius` | Who uses it |
|---|---|---|
| `~/vault` (pages in `~/vault/core`, the journal in `~/vault/Personal/Journal` and `~/vault/assets`) | Local disk, owned `1000:1000` | Syncthing; `coreban-vault-worker` (`~/vault/core`) and `coreban-journal` (the journal) through `hostPath` volumes (section 15.4) |
| The restic jobs: the Immich library, `~/vault` and the Feed's files, plus the daily check of every backup | Scripts in `/usr/local/lib/homelab-backup`, from this repository; credentials in `~/services/restic` | The host's systemd timers, not the cluster ([`homelab-backup-restore.md`](./homelab-backup-restore.md) section 2.5) |
| `~/.password-store` | **Not copied** (2026-12-23): it is out of date and no longer used. It stays on `homelab`, inside the restic backup | Nobody |
| The Immich library | `/home/ejs/services/immich/library` | Immich, through a static volume ([`immich-migration.md`](./immich-migration.md)) |

Syncthing and restic run as host services, not in the cluster. They move a
host folder to other machines, so a pod would add a `hostPath` and a node pin
and gain nothing. They also keep working while k3s is down, which is when
you need them most.

Nothing in the cluster mounts the restic files. Only
the vault and the library are mounted, and only by pods pinned to `sirius`.

**1. Syncthing on `sirius`.** From Syncthing's own repository, channel
`stable-v2`: Ubuntu 26.04's archive has `1.29.5`, a major version behind
the other devices (`homelab` runs `2.1.7`). Installed 2026-12-23: `2.2.0`.
`homelab` follows the `candidate` channel, which gets release candidates;
keep new devices on `stable-v2`.

```sh
[ "$(hostname)" = sirius ] || echo "STOP: this is not sirius"
sudo install -d -m 0755 /etc/apt/keyrings
sudo curl -fsSL -o /etc/apt/keyrings/syncthing-archive-keyring.gpg https://syncthing.net/release-key.gpg
echo "deb [signed-by=/etc/apt/keyrings/syncthing-archive-keyring.gpg] https://apt.syncthing.net/ syncthing stable-v2" \
  | sudo tee /etc/apt/sources.list.d/syncthing.list
printf 'Package: *\nPin: origin apt.syncthing.net\nPin-Priority: 990\n' | sudo tee /etc/apt/preferences.d/syncthing.pref
sudo apt update -qq && sudo apt install -y syncthing
syncthing --version                               # v2.x
sudo systemctl enable --now syncthing@ejs
ss -ltn | grep -E ':8384|:22000'                  # 127.0.0.1:8384 (the UI), *:22000
```

`ufw` is installed but off on `sirius` (`ENABLED=no` in `/etc/ufw/ufw.conf`),
so nothing blocks port 22000. Between `sirius` and `homelab` the tailnet
rules open port 6443 only (section 2), so those two find each other on the
LAN, by local discovery.

In its web UI (`ssh -L 8384:localhost:8384 sirius`, then
<http://localhost:8384>), add the laptop, the phone and `homelab` as devices.
Accept the existing vault folder at `/home/ejs/vault`, with the same folder
ID, as **Send & Receive**. Wait for **Up to Date**. Until step 4, `homelab`
stays an ordinary peer: Compose's coreban still writes there.

**2. restic.** Three jobs run on `sirius` every night: `backup-photos`,
`backup-vault` and `backup-feed`, and at 06:00 `backup-check` looks at every
backup. They come from this repository, and restic encrypts before anything
leaves the machine. [`homelab-backup-restore.md`](./homelab-backup-restore.md)
section 2.5 is the whole of it; in short, on the laptop, then on `sirius`:

```sh
scripts/,backup-install sirius                               # orion: copies and installs, and says what is missing
bash ~/backup-install/backup-credentials restic              # sirius: the four values, from the off-site store
bash ~/backup-install/backup-credentials feed                # sirius: a read-only R2 token (2.6 there)
sudo bash ~/backup-install/backup-credentials check          # sirius: the ntfy token and the heartbeat's URL (2.3 there)
scripts/,backup-install sirius                               # orion: again, now everything is there
```

There is no SSH between the servers, so credentials are typed on each one,
never copied across. Keep the values in the off-site store (section 2).

How it was before: until 2026-12-25, `,backup-homelab`, a script in the vault, did
this by hand from `homelab`; its snapshots stay in the repository, without tags.
`~/.password-store` was one of its targets (in snapshot `c6105444` of 2026-12-23).
It is out of date, no longer used, and not backed up any more.

Done 2026-12-23 (order of work step 5): Syncthing `2.2.0` on `sirius`, the
vault **Up to Date** there as Send & Receive; `~/services/restic/` on
`sirius` typed from the password manager (the repository opens with it);
the `.stversions` exclude in `,backup-homelab`, then a manual run on
`homelab` and `,verify-backup`: 29 checks passed.

**3. The vault worker and the journal service** (`coreban-journal`) move to
the cluster with coreban (section 15.4): pinned to `sirius`, reading
`sirius`'s `~/vault`. Follow
[`coreban-vault.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/deploy/coreban-vault.md) section 6 with `sirius` as the node.
Compose's `coreban-vault-worker` and `coreban-journal` on `homelab` must
be stopped first (15.8 step 6 stops them): once step 4 makes `homelab`'s copy
receive-only, a worker there would be keeping an out-of-date folder.

**4. `homelab` becomes a cold copy**, once nothing on `homelab` writes the
vault: Compose's `coreban-journal` and `coreban-vault-worker` are stopped. In
`homelab`'s Syncthing, change the folder's type to **Receive Only**, and set
**File Versioning → Staggered** with a maximum age of 90 days.

- Receive Only takes every change from the other devices and sends none
  back. A stray edit on `homelab` stays local, and the folder shows
  "Revert Local Changes".
- Staggered versioning moves files that another device replaces or deletes
  into `.stversions` and keeps them for up to 90 days. Without it, a
  deletion on the laptop deletes `homelab`'s copy too.
- Sync is still not backup. A file damaged on `sirius` reaches `homelab` as
  a new version. The 90-day history is one way back; restic to B2 (step 2)
  is the backup, and the only copy that survives losing every device.

**Verify.** This section is done in three stages, at three steps of the
order of work, and each has its own check:

| Order of work | 3.2 steps | Passes when |
|---|---|---|
| Step 5 | 1 and 2 | `ssh sirius 'systemctl is-active syncthing@ejs; stat -c "%u:%g" ~/vault ~/vault/core'` prints `active` and `1000:1000` twice; the vault folder is **Up to Date** in every device's Syncthing UI; `sirius`'s restic env files exist, `0600`; `,verify-backup` passes on `homelab` after the run with the new exclude |
| Step 6 (15.8 step 6) | 3 and 4 | The vault worker and `coreban-journal` run on `sirius`; on `homelab` the folder is **Receive Only**, with versioning on |
| Step 7 (the Immich cutover) | 2's timers | `ssh sirius 'systemctl list-timers "backup-*"'` shows the photos, the vault, the Feed and the check, all with a next run |

---

## 4. k3s server on sirius

`sirius` is bootstrapped first because nothing depends on it yet. `homelab`
keeps serving Compose apps until the platform is proven. The `k3s.lab`
record from section 2 must resolve before you start.

`/etc/rancher/k3s/config.yaml` on `sirius`:

```yaml
cluster-init: true                # embedded etcd, so more servers can join later
node-name: sirius
tls-san:                          # every address the API is reached by, now and later
  - k3s.lab.ejsadiarin.com        # the API address (section 2)
  - <SIRIUS_TS_IP>
  - <SIRIUS_IP>
write-kubeconfig-mode: "0600"
secrets-encryption: true

# Cilium replaces all of these.
flannel-backend: none
disable-network-policy: true
disable-kube-proxy: true
disable:
  - traefik
  - servicelb
  - local-storage                 # reinstalled by Flux with a Retain class
  - coredns                       # two replicas from a chart instead (section 5.4)

etcd-expose-metrics: true
kube-controller-manager-arg: ["bind-address=0.0.0.0"]
kube-scheduler-arg: ["bind-address=0.0.0.0"]

# etcd snapshots straight to B2 (S3 API).
etcd-snapshot-schedule-cron: "0 */6 * * *"
etcd-snapshot-retention: 28       # local copies, on each server
etcd-s3-retention: 28             # in the bucket, all servers together: 7 days with one server
etcd-s3: true
etcd-s3-endpoint: s3.<B2_REGION>.backblazeb2.com
etcd-s3-region: <B2_REGION>
etcd-s3-bucket: <B2_CLUSTER_BUCKET>
etcd-s3-folder: etcd
etcd-s3-access-key: <B2 keyID>
etcd-s3-secret-key: <B2 applicationKey>
```

```sh
sudo install -d -m 700 /etc/rancher/k3s
sudo chmod 600 /etc/rancher/k3s/config.yaml

[ "$(hostname)" = sirius ] || echo "STOP: this is not sirius"
curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION='v1.36.8+k3s1' sh -s - server
sudo cat /var/lib/rancher/k3s/server/token      # into the off-site store, now
```

The token joins every other node, and it is the only key to the etcd
snapshots: the cluster's certificates and keys inside each snapshot are
encrypted with it, and a restore onto a new machine needs the same value. Never let the only copy sit on `sirius`.

Copy the kubeconfig to the laptop and point it at the API address. `sudo`
on `sirius` asks for a password, which a plain `ssh sirius sudo …` has no
terminal for, so the copy goes through your home folder there:

```sh
mkdir -p ~/.kube
ssh -t sirius 'sudo install -m 600 -o "$USER" /etc/rancher/k3s/k3s.yaml ~/k3s.yaml'
ssh sirius 'cat ~/k3s.yaml && rm ~/k3s.yaml' \
  | sed "s/127.0.0.1/k3s.lab.ejsadiarin.com/" > ~/.kube/homelab.yaml
chmod 600 ~/.kube/homelab.yaml
export KUBECONFIG=~/.kube/homelab.yaml
```

**Verify**

```sh
kubectl get nodes          # sirius is NotReady: expected, there is no CNI yet (and no DNS: section 5.4)
kubectl cluster-info       # https://k3s.lab.ejsadiarin.com:6443, no certificate error
sudo k3s etcd-snapshot save && sudo k3s etcd-snapshot ls   # one local, one s3
```

Put the server token and a copy of `config.yaml` in the off-site store
(section 2). Both are needed for a restore, and `config.yaml` holds the B2
key, so treat it as a secret too.

**Settings every server must share.** k3s refuses to join a server whose
cluster-wide settings differ from the first one's. When `homelab` and
`zolt` become servers (section 20), their `config.yaml` repeats these lines
from the one above unchanged: `secrets-encryption`, `flannel-backend`,
`disable-network-policy`, `disable-kube-proxy`, and the whole `disable`
list. `servicelb` must match by k3s's rule, and `coredns` must match by this
guide's: a server without it would install k3s's own CoreDNS beside the
chart's.

---

## 5. Cilium

### 5.1 Gateway API CRDs first

Cilium only enables its Gateway controller if the CRDs already exist.

```sh
GWAPI=v1.6.3
for crd in gatewayclasses gateways httproutes referencegrants grpcroutes \
           backendtlspolicies tlsroutes; do
  kubectl apply --server-side -f \
    "https://raw.githubusercontent.com/kubernetes-sigs/gateway-api/${GWAPI}/config/crd/standard/gateway.networking.k8s.io_${crd}.yaml"
done
```

### 5.2 Install

Cilium has to exist before Flux can run, so it is installed by hand once and
adopted by Flux in section 9. Save the values as
`core-infra/infrastructure/controllers/cilium/values.yaml`; the same file feeds
both installs.

```yaml
kubeProxyReplacement: true
k8sServiceHost: k3s.lab.ejsadiarin.com   # the API address (section 2), never a node's
k8sServicePort: 6443

ipam:
  operator:
    clusterPoolIPv4PodCIDRList: ["10.42.0.0/16"]   # k3s default pod CIDR

operator:
  replicas: 1                     # raise to 2 when there are three nodes
  prometheus:
    enabled: true

# tailscale0 too: tailnet devices reach the internal Gateway's address
# through a node's Tailscale (section 13), and Cilium must handle what
# arrives there.
#
# The wired cards are named differently on each node (eno1 on sirius, enp2s0
# on homelab), and Cilium needs one list for all of them: "en+" matches
# both. The first match wins, so "!enp1s0" keeps homelab's unused second
# port out. A new node's wired card must match "en+" (section 20).
devices: ["!enp1s0", "en+", tailscale0]
# tailscale0's MTU is 1280. Without this, Cilium sizes every pod's network
# for it (1230 with VXLAN), and cloudflared's QUIC connections fail.
MTU: 1500

gatewayAPI:
  enabled: true

hubble:
  relay:
    enabled: true
  ui:
    enabled: true
  metrics:
    enabled: [dns, drop, tcp, flow, icmp, http]

prometheus:
  enabled: true
```

```sh
helm repo add cilium https://helm.cilium.io && helm repo update
helm install cilium cilium/cilium --version 1.20.5 \
  --namespace kube-system -f infrastructure/controllers/cilium/values.yaml

# Hubble Relay needs cluster DNS, which arrives in 5.4: until then it is not
# ready, and `cilium status --wait` would wait for it. Wait for the rest instead.
kubectl -n kube-system rollout status ds/cilium ds/cilium-envoy deploy/cilium-operator --timeout=5m
kubectl -n kube-system exec ds/cilium -- cilium-dbg shell -- db/show devices | grep -E '<SIRIUS_NIC>|tailscale0'
#   both: Selected true (section 6 checks <HOMELAB_NIC> on homelab)
kubectl -n kube-system exec ds/cilium -- cilium-dbg shell -- db/show mtu
#   RouteMTU 1450 (1500 less VXLAN's 50), not 1230. A pod's eth0 shows 1500:
#   Cilium takes the tunnel's overhead off the route, not the interface
```

Tailscale must be up before k3s starts on a node; section 2 already needs it
for the API name. If a node came up without it and `tailscale0` is not
`Selected`, restart that node's Cilium agent once Tailscale is up
(`kubectl -n kube-system delete pod -l k8s-app=cilium --field-selector spec.nodeName=<node>`).

With kube-proxy gone, Cilium is what makes the API reachable inside the
cluster, so it needs the API's real address. It gets the name, which section
20 points at every server, so adding servers changes no Cilium setting.

### 5.3 Address pool for the Gateways

Cilium creates a `LoadBalancer` Service for every Gateway, and the Gateway is
not marked ready until that Service has an address. The pool below hands out
addresses that exist only inside the cluster: nothing announces them, so
nothing on the LAN can reach them. Saved later as
`infrastructure/configs/cilium-lb.yaml`; apply by hand for now.

```yaml
apiVersion: cilium.io/v2
kind: CiliumLoadBalancerIPPool
metadata:
  name: gateways
spec:
  allowFirstLastIPs: "No"          # LB-IPAM uses every address by default: keep .0 and .15 out
  blocks:
    - cidr: "172.31.255.0/28"      # any range unused on your LAN and tailnet
```

Three addresses are fixed in Git, because DNS records and the tailnet's
routes name them: `172.31.255.1` the `internal` Gateway, `172.31.255.2`
Gitea SSH, `172.31.255.3` the `public` Gateway (sections 12, 13, 16.4). The
first and last of the range are reserved (`allowFirstLastIPs: "No"`), so no Service
gets `.0` or `.15`: `kubectl get ciliumloadbalancerippool gateways` shows 14
addresses available.

L2 announcements stay off (the chart default), and must: they would put
these addresses on the LAN, where any device at home could open `*.lab`
without Tailscale.

### 5.4 CoreDNS, two replicas

k3s's own CoreDNS is one pod, and k3s rewrites its manifest on every start,
so it cannot be scaled for good. It is disabled in section 4 and replaced by
the upstream chart: two replicas on different nodes. If `sirius` dies,
`homelab`'s pods can still resolve names, because nothing would reschedule
a DNS pod that lived only on `sirius`.

Like Cilium, it is installed by hand once and adopted by Flux in section 9.
Flux has to wait: its controllers resolve GitHub and the chart repositories
through this DNS. Save the values as
`core-infra/infrastructure/controllers/coredns/values.yaml`:

```yaml
replicaCount: 2
# The label network policies select for DNS (section 15.7).
k8sAppLabelOverride: kube-dns
service:
  name: kube-dns
  clusterIP: 10.43.0.10            # k3s's cluster-dns: every pod's resolv.conf points here
priorityClassName: system-cluster-critical
# A hard rule, not a topology spread: a spread balances only across nodes
# that exist, so with sirius alone both replicas would land there and stay
# there after homelab joins (nothing moves a running pod).
affinity:
  podAntiAffinity:
    requiredDuringSchedulingIgnoredDuringExecution:
      - topologyKey: kubernetes.io/hostname   # never both on one node
        labelSelector:
          matchLabels: {k8s-app: kube-dns}
podDisruptionBudget:
  maxUnavailable: 1                # a drain takes one at a time
servers:
  - zones:
      - zone: .
        use_tcp: true
    port: 53
    plugins:
      - name: errors
      - name: health
        configBlock: |-
          lameduck 10s
      - name: ready
      - name: kubernetes
        parameters: cluster.local in-addr.arpa ip6.arpa
        configBlock: |-
          pods insecure
          fallthrough in-addr.arpa ip6.arpa
          ttl 30
      - name: prometheus
        parameters: 0.0.0.0:9153
      # The chart default is /etc/resolv.conf, which on a host with Tailscale's
      # MagicDNS can be Tailscale's resolver. Public resolvers keep pod DNS
      # independent of Tailscale.
      - name: forward
        parameters: . 1.1.1.1 1.0.0.1
      - name: cache
        parameters: 30
      - name: loop
      - name: reload
      - name: loadbalance
```

```sh
helm repo add coredns https://coredns.github.io/helm && helm repo update
helm install coredns coredns/coredns --version 1.50.8 \
  --namespace kube-system -f infrastructure/controllers/coredns/values.yaml
```

With one node, the second replica stays `Pending` until `homelab` joins
(section 6). That is expected. Hubble Relay, not ready since 5.2 because it
could not resolve `hubble-peer`, recovers by itself within a minute.

What changes compared with k3s's copy:

- **Node names stop resolving inside pods.** k3s's copy also answers for
  the nodes' host names. Nothing here needs that; use the node IP if
  something ever does.
- **Every server must keep `coredns` in its `disable` list** (section 4). A
  server without it would install k3s's copy beside this one, both claiming
  `10.43.0.10`.
- **Flux manages DNS, and Flux needs DNS.** If a bad CoreDNS release breaks
  resolution, Flux cannot fetch the fix. Recover by hand with the
  `helm upgrade` form of the command above, from the laptop.
- **When `zolt` joins**, two replicas are still enough: with three servers,
  a dead node's replica is rescheduled. `replicaCount: 3` is optional.

**Verify**

```sh
kubectl get nodes                               # sirius Ready
cilium status                                   # all OK, KubeProxyReplacement: True
kubectl get gatewayclass cilium                 # ACCEPTED True
kubectl -n kube-system get ds kube-proxy        # NotFound
kubectl -n kube-system get svc kube-dns         # CLUSTER-IP 10.43.0.10
kubectl -n kube-system get pods -l k8s-app=kube-dns -o wide   # one Running; the second Pending until section 6
kubectl run dnstest --rm -i --restart=Never --image=busybox:1.37 -- nslookup kubernetes.default.svc.cluster.local
#   Address: 10.43.0.1. Use the full name: busybox's nslookup skips the search domains
cilium connectivity test --external-target www.google.com.   # about 10 minutes; let it finish
```

Two things about the connectivity test:

- **`--external-target`**: the default site, `one.one.one.one`, has a P-384
  certificate since 2026, which Cilium's proxy does not accept. With it, the
  `client-egress-l7-tls-headers` tests fail with 503 on a healthy cluster.
- **`no-unexpected-packet-drops` may fail, alone.** It did on 2026-12-20 (79 of
  80 passed): the router sends VLAN-tagged announcements, which Cilium drops
  because no node has a VLAN. Accept it only when the reason listed is `VLAN
  traffic disallowed by VLAN filter` (a stray fragment beside it is fine).

After a node reboot, or when CoreDNS came up late, `check-log-errors` fails on the
pods' restart counts.
Restart Cilium's pods first: `kubectl -n kube-system rollout restart ds/cilium
ds/cilium-envoy deploy/cilium-operator deploy/hubble-relay deploy/hubble-ui`.

---

## 6. Join the N100 as a worker

Do this only after section 5 verifies. `homelab` keeps Docker and the Compose
stack; k3s uses its own containerd and the two do not share containers.

**Free the disk first.** k3s evicts pods when about 5 % of the disk is free,
and needs room for its own images. Docker's leftovers grow with every `make
stack-up`. Ask the owner first. Nothing running uses them, and `image prune
-a` keeps every image a container uses:

```sh
# homelab
[ "$(hostname)" = homelab ] || echo "STOP: this is not homelab"
docker system df                 # RECLAIMABLE: build cache and images
docker builder prune -a -f | tail -1
docker image prune -a -f | tail -1
df -h / | tail -1                # 130 GB or more free
docker ps -q | wc -l             # the same number of containers as before
```

On 2026-12-20 this took the disk from 92 % to 71 % full (133 GB free). Then do
section 3.1 on `homelab`, if it is not done yet.

`/etc/rancher/k3s/config.yaml` on `homelab`:

```yaml
server: https://k3s.lab.ejsadiarin.com:6443   # the API address, never a node's
token: <server token from section 4>
node-name: homelab
```

```sh
curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION='v1.36.8+k3s1' sh -s - agent
```

Label the nodes so workloads can express a preference:

```sh
kubectl label node sirius lab.ejsadiarin.com/class=compute
kubectl label node homelab lab.ejsadiarin.com/class=spare
```

`compute` is the node that holds the data and gets the heavy pods; `spare`
carries second replicas (section 1, "Where things run").

### Docker and Cilium on the same host

Both program packet filtering on `homelab`. What to expect:

- Traefik keeps ports 80 and 443 on the node address. The Gateways use
  separate addresses, so nothing collides.
- Do not create `NodePort` or `hostPort` workloads that reuse a port Docker has
  published.
- Docker sets the `FORWARD` chain policy to `DROP`. Cilium inserts its own
  accept rules; if pod traffic through `homelab` fails after a Docker restart,
  restart the Cilium agent on that node
  (`kubectl -n kube-system delete pod -l k8s-app=cilium --field-selector spec.nodeName=homelab`).

**Verify**

```sh
kubectl get nodes -o wide                       # both Ready
cilium status                                   # 2/2 agents
kubectl -n kube-system exec "$(kubectl -n kube-system get pod -l k8s-app=cilium \
    --field-selector spec.nodeName=homelab -o name)" -- cilium-dbg shell -- db/show devices \
  | grep -E '<HOMELAB_NIC>|enp1s0|tailscale0'
#   <HOMELAB_NIC> and tailscale0: Selected true; enp1s0: false (section 5.2's devices)
kubectl -n kube-system get pods -l k8s-app=kube-dns -o wide   # 2 Running, one per node
cilium connectivity test --external-target www.google.com.   # passes across both nodes (section 5's two notes apply)
# On homelab: Compose apps still answer
curl -skI https://immich.local.ejsadiarin.com | head -1
```

---

## 7. sops + age

Two recipients on every secret: the cluster decrypts with one, you edit with
the other. Losing either is recoverable.

The cluster key is made in `/dev/shm`, which is memory: `core-infra` is
public, and `shred` cannot be relied on to wipe a file on the laptop's btrfs
disk. A reboot empties `/dev/shm`, so save the key (below) before one.

```sh
mkdir -p ~/.config/sops/age && chmod 700 ~/.config/sops/age
age-keygen -o ~/.config/sops/age/keys.txt        # personal key, stays on the laptop
age-keygen -o /dev/shm/cluster.agekey            # cluster key

age-keygen -y ~/.config/sops/age/keys.txt        # → age1personal…
age-keygen -y /dev/shm/cluster.agekey            # → age1cluster…
```

Save the cluster key in the off-site store now (section 2: the password
manager and the paper copy): the `AGE-SECRET-KEY-…` line of
`cat /dev/shm/cluster.agekey`. Then prove the saved copy, pasting it from the
password manager:

```sh
printf 'key from the password manager: '; read -rs K; echo
[ "$(printf '%s\n' "$K" | age-keygen -y)" = "$(age-keygen -y /dev/shm/cluster.agekey)" ] \
  && echo "saved copy matches" || echo "DOES NOT MATCH"
unset K
```

`core-infra/.sops.yaml` (must be at the repo root):

```yaml
creation_rules:
  - path_regex: .*\.sops\.ya?ml$
    encrypted_regex: ^(data|stringData)$
    age: >-
      age1cluster…,
      age1personal…
```

Convention: every encrypted file ends in `.sops.yaml`. Only `data` and
`stringData` are encrypted, so diffs still show which Secret changed.

Give the cluster its key, then take the plaintext off the laptop:

```sh
kubectl create namespace flux-system
kubectl -n flux-system create secret generic sops-age \
  --from-file=age.agekey=/dev/shm/cluster.agekey
```

Once "saved copy matches" and the Secret exists: `rm /dev/shm/cluster.agekey`.

Everyday use:

```sh
sops -e -i path/to/thing.sops.yaml     # encrypt in place
sops path/to/thing.sops.yaml           # edit (decrypts with the personal key)
```

Add a guard so plaintext never gets committed. In `core-infra`,
`.git/hooks/pre-commit`:

```sh
#!/bin/sh
# [^/] skips .sops.yaml itself: the rules file holds only public keys
for f in $(git diff --cached --name-only --diff-filter=ACM | grep -E '[^/]\.sops\.ya?ml$'); do
  grep -q '^sops:' "$f" || { echo "NOT ENCRYPTED: $f"; exit 1; }
done
```

**Verify**

```sh
kubectl -n flux-system get secret sops-age
sops -d some.sops.yaml | head -3       # decrypts with the personal key
```

---

## 8. Flux

### 8.1 Repository layout

`core-infra` keeps its Compose directories; the cluster tree sits beside them.

```
core-infra/
├── .sops.yaml
├── clusters/homelab/
│   ├── flux-system/              # written by bootstrap
│   ├── infrastructure.yaml       # Kustomizations: controllers → configs
│   └── apps.yaml                 # Kustomization: apps
├── infrastructure/
│   ├── controllers/              # HelmReleases: cilium, cert-manager, longhorn, …
│   └── configs/                  # things that need those CRDs: issuers, gateways, pools
└── apps/
    ├── coregateway/
    ├── cloudflared/
    ├── ntfy/
    └── immich/
```

### 8.2 Bootstrap

```sh
printf 'GitHub token: '; read -rs GITHUB_TOKEN; echo; export GITHUB_TOKEN   # section 2's; a prompt keeps it out of shell history
flux check --pre
flux bootstrap github \
  --owner=ejsadiarin --repository=core-infra --personal \
  --branch=main --path=clusters/homelab
```

Bootstrap commits the Flux components and adds a read-only deploy key to the
repo. Then `unset GITHUB_TOKEN` and delete the token on GitHub; Flux uses
the deploy key from then on, and the next bootstrap gets a new token
(section 2).

### 8.3 The three Kustomizations

`clusters/homelab/infrastructure.yaml`:

```yaml
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: infra-controllers
  namespace: flux-system
spec:
  interval: 30m
  retryInterval: 2m
  timeout: 15m
  prune: true
  wait: true
  path: ./infrastructure/controllers
  sourceRef: {kind: GitRepository, name: flux-system}
  decryption:
    provider: sops
    secretRef: {name: sops-age}
  patches:
    - target: {kind: HelmRelease}
      patch: |
        apiVersion: helm.toolkit.fluxcd.io/v2
        kind: HelmRelease
        metadata:
          name: all                   # ignored; target selects every HelmRelease
        spec:
          install: {crds: CreateReplace}
          upgrade: {crds: CreateReplace}
---
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: infra-configs
  namespace: flux-system
spec:
  dependsOn: [{name: infra-controllers}]
  interval: 30m
  retryInterval: 2m
  prune: true
  wait: true
  path: ./infrastructure/configs
  sourceRef: {kind: GitRepository, name: flux-system}
  decryption:
    provider: sops
    secretRef: {name: sops-age}
```

`clusters/homelab/apps.yaml`:

```yaml
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: apps
  namespace: flux-system
spec:
  dependsOn: [{name: infra-configs}]
  interval: 10m
  retryInterval: 2m
  prune: true
  path: ./apps
  sourceRef: {kind: GitRepository, name: flux-system}
  decryption:
    provider: sops
    secretRef: {name: sops-age}
  patches:                        # same CRD policy as infra-controllers, see section 9
    - target: {kind: HelmRelease}
      patch: |
        apiVersion: helm.toolkit.fluxcd.io/v2
        kind: HelmRelease
        metadata:
          name: all                   # ignored; target selects every HelmRelease
        spec:
          install: {crds: CreateReplace}
          upgrade: {crds: CreateReplace}
```

`prune: true` means deleting a file from Git deletes the object. Volumes are
protected separately by `Retain` (section 10).

**Verify**

```sh
flux check
flux get kustomizations          # flux-system Ready
```

Useful from here on: `flux get all -A`, `flux reconcile kustomization apps
--with-source`, `flux logs --level=error`.

---

## 9. Platform controllers

Each controller is a directory under `infrastructure/controllers/` with a
namespace, a `HelmRepository`, and a `HelmRelease`, listed in that directory's
`kustomization.yaml`. The pattern, shown once with cert-manager:

```yaml
# infrastructure/controllers/cert-manager/release.yaml
apiVersion: v1
kind: Namespace
metadata:
  name: cert-manager
---
apiVersion: source.toolkit.fluxcd.io/v1
kind: HelmRepository
metadata:
  name: jetstack
  namespace: cert-manager
spec:
  interval: 12h
  url: https://charts.jetstack.io
---
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: cert-manager
  namespace: cert-manager
spec:
  interval: 30m
  chart:
    spec:
      chart: cert-manager
      version: v1.21.4
      sourceRef: {kind: HelmRepository, name: jetstack}
  install:
    remediation: {retries: 3}
  upgrade:
    remediation: {retries: 3}
  values:
    crds:
      enabled: true
    config:
      apiVersion: controller.config.cert-manager.io/v1alpha1
      kind: ControllerConfiguration
      enableGatewayAPI: true
    # DNS-01 self-check asks public resolvers, never a local one.
    dns01RecursiveNameserversOnly: true
    dns01RecursiveNameservers: "1.1.1.1:53,1.0.0.1:53"
```

**CRDs on upgrade.** Helm creates the CRDs in a chart's `crds/` directory on
install and never touches them again. Flux does the same unless told
otherwise, so a chart bump can ship new controllers against stale CRDs and
nothing reports it. The monitoring charts (section 17) are the known case in this cluster.
The `patches` block on the `infra-controllers` and `apps` Kustomizations
(section 8.3) sets `install.crds` and `upgrade.crds` to `CreateReplace` on
every HelmRelease, so no release needs it written out. Charts that keep CRDs
in `templates/` (Longhorn, CloudNativePG) are unaffected, and `CreateReplace`
never deletes a CRD.

The full set. `local-path`, `longhorn`, `monitoring` and `system-upgrade` are
added by their own sections (10, 17 and 19), the rest now:

| Directory | Chart (repository) | Version | Namespace | Values that matter |
|---|---|---|---|---|
| `cilium` | `cilium` (`https://helm.cilium.io`) | `1.20.5` | `kube-system` | The `values.yaml` from section 5, loaded with `valuesFrom` a ConfigMap generated by kustomize. Release name must stay `cilium` so Flux adopts the manual install |
| `coredns` | `coredns` (`https://coredns.github.io/helm`) | `1.50.8` | `kube-system` | The `values.yaml` from section 5.4, loaded like Cilium's. Release name must stay `coredns` so Flux adopts the manual install |
| `cert-manager` | `cert-manager` (`https://charts.jetstack.io`) | `v1.21.4` | `cert-manager` | Above |
| `local-path` | Plain manifests, see section 10 | `v0.0.37` | `local-path-storage` | |
| `longhorn` | `longhorn` (`https://charts.longhorn.io`) | `1.13.1` | `longhorn-system` | Section 10 |
| `reloader` | `reloader` (`https://stakater.github.io/stakater-charts`) | `2.2.21` | `reloader` | Defaults |
| `cnpg` | `cloudnative-pg` (`https://cloudnative-pg.github.io/charts`) | `0.29.2` | `cnpg-system` | Defaults |
| `cnpg-barman` | `plugin-barman-cloud` (same repository) | `0.9.0` | `cnpg-system` | Needs cert-manager; add `dependsOn` |
| `prometheus-crds` | `prometheus-operator-crds` (`https://prometheus-community.github.io/helm-charts`) | `33.0.2` | `monitoring` | Defaults. CRDs only, so charts' `ServiceMonitor`s apply |
| `monitoring` | `victoria-metrics-k8s-stack` (`https://victoriametrics.github.io/helm-charts`) | `0.100.2` | `monitoring` | Section 17. In `infrastructure/monitoring`, a Flux Kustomization of its own |
| `system-upgrade` | Plain manifests from the release page | `v0.21.1` | `system-upgrade` | Section 19. In `infrastructure/upgrades`, a Flux Kustomization of its own |

Adopting Cilium: when the `HelmRelease` named `cilium` in `kube-system`
reconciles, Flux upgrades the existing Helm release in place. Confirm with
`flux get helmrelease -n kube-system cilium` and `cilium status`; there should
be no agent restart storm if the values are identical. CoreDNS is adopted
the same way (`flux get helmrelease -n kube-system coredns`). From then on,
deleting either directory from Git uninstalls it, and the cluster loses its
network or its DNS. Its
`HelmRelease` gets no `dependsOn`: everything else depends on it, so keep it
reconciling on its own.

**Verify**

```sh
flux get helmreleases -A         # all Ready
kubectl get pods -A | grep -v Running | grep -v Completed   # nothing stuck
```

---

## 10. Storage

| Class | Backed by | Reclaim | Use for |
|---|---|---|---|
| `longhorn` (default) | Longhorn, 2 replicas (one per node; 3 after section 20) | Retain | Anything that should survive a node loss and follow a pod between nodes |
| `local-path-retain` | A directory on one node's SSD | Retain | Data tied to one node where local speed matters (Immich's database) |
| `local-path` | The same, deleted with its claim | Delete | Data you can lose: metrics and logs (section 17) |
| Static local PV | An existing directory | Retain | Data that already exists and must stay as plain files (Immich library) |

`Retain` means deleting a claim never deletes data. The cost is manual
cleanup: a released volume stays until you delete it.

### 10.1 local-path with a Retain class

k3s's bundled copy is disabled (section 4) because its only class deletes data
with the claim and k3s re-applies its own manifest on every restart.

```yaml
# infrastructure/controllers/local-path/kustomization.yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  # renovate: datasource=github-releases depName=rancher/local-path-provisioner
  - https://raw.githubusercontent.com/rancher/local-path-provisioner/v0.0.37/deploy/local-path-storage.yaml
  - storageclass-retain.yaml
```

```yaml
# infrastructure/controllers/local-path/storageclass-retain.yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: local-path-retain
provisioner: rancher.io/local-path
reclaimPolicy: Retain
volumeBindingMode: WaitForFirstConsumer
```

Volumes land under `/opt/local-path-provisioner` on whichever node the pod is
scheduled to, and the pod is then tied to that node.

### 10.2 Longhorn

**No old storage folders.** A node that was in another cluster may still have
its volumes, and Longhorn would pick up the old disk record. On each node,
before the first install:

```sh
ls -d /var/lib/longhorn /opt/local-path-provisioner      # No such file or directory, twice
```

If one exists, nothing in this cluster has written to it yet. Ask the owner,
then move it aside or delete it. (`homelab` had 10 GB from a 2025 cluster,
deleted on 2026-12-21.)

`HelmRelease` values:

```yaml
persistence:
  defaultClass: true
  defaultClassReplicaCount: 2               # 3 when zolt joins (section 20)
  reclaimPolicy: Retain
defaultSettings:
  defaultReplicaCount: 2                    # the same
  defaultDataPath: /var/lib/longhorn
  replicaSoftAntiAffinity: false            # never both replicas on one node
  storageMinimalAvailablePercentage: 25     # stop scheduling before the OS disk fills
  storageOverProvisioningPercentage: 100
  nodeDownPodDeletionPolicy: delete-both-statefulset-and-deployment-pod
  allowRecurringJobWhileVolumeDetached: true # a stopped app's volume is still backed up nightly
defaultBackupStore:
  backupTarget: s3://<B2_CLUSTER_BUCKET>@<B2_REGION>/longhorn
  backupTargetCredentialSecret: b2-longhorn
```

Credentials, as `infrastructure/controllers/longhorn/b2.sops.yaml`. The key
goes from a hidden prompt straight into `sops`, so it is never on disk
unencrypted. Keep the quotes around the values: an all-digit key would
otherwise become a number.

```sh
cd core-infra
F=infrastructure/controllers/longhorn/b2.sops.yaml
printf 'B2 keyID: '; read -rs A; echo
printf 'B2 applicationKey: '; read -rs B; echo
sops encrypt --filename-override $F --input-type yaml --output-type yaml /dev/stdin > $F <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: b2-longhorn
  namespace: longhorn-system
stringData:
  AWS_ACCESS_KEY_ID: '$A'
  AWS_SECRET_ACCESS_KEY: '$B'
  AWS_ENDPOINTS: https://s3.<B2_REGION>.backblazeb2.com
EOF
unset A B
grep -c 'ENC\[' $F                # 4: three values and the checksum
```

Longhorn stores replicas on the root SSDs under `/var/lib/longhorn`, shared
with the OS, so the 25 % floor matters. Every volume keeps a replica on both
nodes, so the node with less free space caps the whole cluster.

**Space, before and after the Immich move.** On 2026-12-13 `homelab`'s disk
(467 GB) had **49 GB free**: the 209 GB Immich library, and about 100 GB of
Docker leftovers. Longhorn stops placing replicas on a disk with less than
25 % free (about 117 GB here), and also holds back 30 % of a root disk for
the OS when it counts what it may schedule
(`storageReservedPercentageForDefaultDisk`). As it stands, `homelab` takes
**no** replicas, and every two-replica volume, starting with this section's
probe claim, stays degraded.

**Before installing Longhorn**, check `homelab`'s free space. Section 6 freed
its Docker leftovers; they grow back while Compose builds there. Below 130 GB
free, run section 6's cleanup again:

```sh
# homelab
df -h / | tail -1                # 130 GB or more free
```

Leave the volumes: one is Immich's model cache, and the rest need a look
first. That leaves roughly 15 GB above the floor: room for the probe claim,
ntfy (2 GB) and the gateway's backups (5 GB). Metrics and logs (section 17)
are on `local-path` on `sirius`, outside Longhorn. The library's move
to `sirius` ([`immich-migration.md`](./immich-migration.md)) and the
deletion of `homelab`'s copy afterwards free 209 GB. The volumes this guide
creates add up to about 26 GB (machine-learning cache 10, Gitea 10,
Grafana 2, ntfy 2, Gitea's database 2).

`sirius`'s budget. Its 512 GB disk shows as about 477 GiB. Longhorn keeps 25 %
free (about 119 GB), which leaves about 358 GB for everything on it:

| What | GB |
|---|---|
| Immich library (2026-12-13) | 209 |
| Immich database volume | 20 |
| Longhorn replicas this guide creates | 26 |
| Metrics and logs on `local-path` (section 17) | 15 |
| Left for the OS, `~/vault` and growth | about 85 |

That is enough to move, not for long. Once the OS takes its share, the
library can grow by roughly 60 GB before Longhorn stops placing replicas on
`sirius`; Immich itself keeps working past that. The library grew 28 GB
from 2026-11-15 to 2026-12-13: at that pace, `sirius` needs a data drive
for it within a few months. Check the real figures on `sirius` before
installing Longhorn, and again every month:

```sh
ssh sirius 'df -h / /var/lib/longhorn 2>/dev/null; sudo du -sh /home/ejs/services/immich/library 2>/dev/null'
```

When the library nears that, give it its own drive on `sirius` (section 3.1,
"Data drives").

Check with `df -h /var/lib/longhorn` on both nodes and the schedulable
figure under **Node** in the Longhorn UI.

**Three replicas, later.** With three nodes, Longhorn recommends 3 replicas.
Section 20 raises them. A new default does not change existing volumes:
`defaultClassReplicaCount` governs the `longhorn` StorageClass, so new
claims only, and `defaultReplicaCount` only volumes made in the UI. Each
existing volume is raised by hand.

Nightly backup of every volume, as `infrastructure/configs/longhorn-backup.yaml`:

```yaml
apiVersion: longhorn.io/v1beta2
kind: RecurringJob
metadata:
  name: nightly-b2
  namespace: longhorn-system
spec:
  task: backup
  cron: "30 2 * * *"
  retain: 14
  concurrency: 1
  groups: [default]          # "default" applies to every volume with no explicit job
---
# The records a restore needs to bring those volumes back with their claims
# (homelab-backup-restore.md section 4.7): PVs, PVCs, volumes, recurring jobs.
apiVersion: longhorn.io/v1beta2
kind: RecurringJob
metadata:
  name: nightly-system
  namespace: longhorn-system
spec:
  task: system-backup
  cron: "15 3 * * *"         # after nightly-b2, so each volume's latest backup is fresh
  retain: 7
  concurrency: 1
  parameters:
    volume-backup-policy: if-not-present
```

**Verify**

```sh
kubectl get storageclass          # longhorn (default), local-path, local-path-retain
kubectl -n longhorn-system get nodes.longhorn.io    # both Ready, Schedulable
# Throwaway claim: bind, write, back up, delete
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: probe, namespace: default}
spec: {accessModes: [ReadWriteOnce], resources: {requests: {storage: 1Gi}}}
EOF
kubectl get pvc probe             # Bound, 2 healthy replicas in the Longhorn UI
```

Without `allowRecurringJobWhileVolumeDetached`, `nightly-b2` skips every
volume no pod is using, such as a stopped app's, or this probe once its pod
is gone (added 2026-12-22, after the probe went two nights without a
backup). With it, Longhorn attaches the volume for the few seconds the backup
takes; a pod that starts at that moment waits for it.

Trigger one backup from the Longhorn UI and confirm objects appear under
`longhorn/` in the bucket, then one system backup (**System Backup →
Create**). Keep the claim: the platform drill (order of work, step 4)
restores it on another machine. Delete the claim **and** the released volume
once that drill has passed.

---

## 11. cert-manager and the wildcard certificate

The internal wildcard is issued over DNS-01, so nothing has to be reachable
from the internet. Cloudflare's own edge certificate covers the public name.

`infrastructure/configs/cloudflare-token.sops.yaml`, encrypted straight from a
hidden prompt, as in section 10.2:

```sh
cd core-infra
F=infrastructure/configs/cloudflare-token.sops.yaml
printf 'Cloudflare token: '; read -rs A; echo          # cert-manager-dns01
sops encrypt --filename-override $F --input-type yaml --output-type yaml /dev/stdin > $F <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: cloudflare-api-token
  namespace: cert-manager
stringData:
  api-token: '$A'
EOF
unset A
grep -c 'ENC\[' $F                # 2: the token and the checksum
```

The issuers carry no `email`: `core-infra` is public, the field is optional,
and Let's Encrypt no longer sends expiry mails. cert-manager renews by itself.

`infrastructure/configs/issuers.yaml`:

```yaml
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: letsencrypt-staging
spec:
  acme:
    server: https://acme-staging-v02.api.letsencrypt.org/directory
    privateKeySecretRef: {name: letsencrypt-staging-account}
    solvers:
      - dns01:
          cloudflare:
            apiTokenSecretRef: {name: cloudflare-api-token, key: api-token}
        selector:
          dnsZones: [ejsadiarin.com]
---
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: letsencrypt-prod
spec:
  acme:
    server: https://acme-v02.api.letsencrypt.org/directory
    privateKeySecretRef: {name: letsencrypt-prod-account}
    solvers:
      - dns01:
          cloudflare:
            apiTokenSecretRef: {name: cloudflare-api-token, key: api-token}
        selector:
          dnsZones: [ejsadiarin.com]
```

`infrastructure/configs/wildcard-cert.yaml`:

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: gateway
---
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: lab-wildcard
  namespace: gateway
spec:
  secretName: lab-wildcard-tls
  issuerRef: {kind: ClusterIssuer, name: letsencrypt-staging}   # switch to prod once Ready
  dnsNames:
    - lab.ejsadiarin.com
    - "*.lab.ejsadiarin.com"
```

Start on staging: production has strict rate limits and a misconfigured token
burns them quickly. When the staging certificate is `Ready`, change the issuer
to `letsencrypt-prod` and push. cert-manager sees the new issuer and replaces
the certificate by itself, in a few minutes (done so on 2026-12-21). Do not
delete the Secret to hurry it: that can order a second certificate, and
production allows only a few identical ones a week.

**Verify**

```sh
kubectl get clusterissuer                              # both Ready True
kubectl -n gateway get certificate lab-wildcard        # Ready True (1–3 minutes)
kubectl -n gateway describe challenge                  # empty once solved
kubectl -n gateway get secret lab-wildcard-tls -o jsonpath='{.data.tls\.crt}' | base64 -d \
  | openssl x509 -noout -issuer -enddate               # Let's Encrypt, without "(STAGING)"
```

---

## 12. The two Gateways

`infrastructure/configs/gateways.yaml`:

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: internal
  namespace: gateway
spec:
  gatewayClassName: cilium
  infrastructure:
    annotations:                               # copied onto the Gateway's Service
      # Fixed: *.lab and the nodes' tailnet routes point here (section 13).
      io.cilium/lb-ipam-ips: "172.31.255.1"
      # This address only. Without it Cilium also opens a NodePort on every
      # node's LAN address, a way into *.lab that skips the tailnet.
      service.cilium.io/type: LoadBalancer
  listeners:
    - name: http
      protocol: HTTP
      port: 80
      allowedRoutes:
        namespaces: {from: Same}               # only the redirect below
    - name: https
      protocol: HTTPS
      port: 443
      hostname: "*.lab.ejsadiarin.com"
      tls:
        mode: Terminate
        certificateRefs: [{name: lab-wildcard-tls}]
      allowedRoutes:
        namespaces: {from: All}
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: https-redirect
  namespace: gateway
spec:
  parentRefs: [{name: internal, sectionName: http}]
  rules:
    - filters:
        - type: RequestRedirect
          requestRedirect: {scheme: https, statusCode: 301}
---
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: public
  namespace: gateway
spec:
  gatewayClassName: cilium
  # Reachable only from inside the cluster, which in practice means the
  # cloudflared pods. Never advertised to the tailnet.
  infrastructure:
    annotations:
      io.cilium/lb-ipam-ips: "172.31.255.3"    # cloudflared's target (section 14.3)
      # No NodePort: a LAN device could otherwise skip Cloudflare's
      # rate limits (section 14.6).
      service.cilium.io/type: LoadBalancer
  listeners:
    - name: http
      protocol: HTTP
      port: 80
      hostname: "*.ejsadiarin.com"
      allowedRoutes:
        namespaces:
          from: Selector
          selector:
            matchLabels:
              lab.ejsadiarin.com/public: "true"
```

Notes:

- Cilium creates a Service per Gateway named `cilium-gateway-<name>`.
  `service.cilium.io/type: LoadBalancer` makes Cilium serve only its
  `172.31.255.x` address: no NodePort and no in-cluster name
  (`cilium-gateway-public.gateway.svc` does not answer). So the tunnel
  targets `http://172.31.255.3:80`, which pods reach like any other
  address. Kubernetes still lists a node port in `kubectl get svc`;
  Cilium does not open it.
- The public listener is plain HTTP: TLS ends at Cloudflare and the tunnel is
  encrypted end to end. Nothing on the LAN can reach that listener.
- The public listener accepts any `*.ejsadiarin.com` name, and a wildcard DNS
  record points all of them at the tunnel (section 14.4). A name is live only
  once an `HTTPRoute` claims it.
- A namespace can attach routes to `public` only if it carries the
  `lab.ejsadiarin.com/public: "true"` label. An app is public by an explicit
  act, never by accident.
- To expose an app internally, add an `HTTPRoute` in its namespace with
  `parentRefs: [{name: internal, namespace: gateway, sectionName: https}]`.

Exposing Hubble UI as the first internal route
(`infrastructure/configs/hubble-route.yaml`):

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: hubble-ui
  namespace: kube-system
spec:
  parentRefs: [{name: internal, namespace: gateway, sectionName: https}]
  hostnames: [hubble.lab.ejsadiarin.com]
  rules:
    - backendRefs: [{name: hubble-ui, port: 80}]
```

Hubble UI and the Longhorn UI (`longhorn-frontend:80` in `longhorn-system`)
have no login. They are protected by the internal Gateway being tailnet-only;
see section 20 for adding a login on top.

**Verify**

```sh
kubectl -n gateway get gateway
# internal  PROGRAMMED True  ADDRESS 172.31.255.1
# public    PROGRAMMED True  ADDRESS 172.31.255.3

# From inside the cluster, before the tailnet routes and DNS exist:
kubectl run probe --rm -it --restart=Never --image=curlimages/curl -- \
  curl -sI --resolve hubble.lab.ejsadiarin.com:443:172.31.255.1 \
  https://hubble.lab.ejsadiarin.com                    # 200, valid certificate

# No NodePort on the LAN. Take the port Kubernetes lists for 443:
kubectl -n gateway get svc cilium-gateway-internal   # 443:3xxxx/TCP
# then from a laptop at home: curl -m5 -k https://<SIRIUS_IP>:3xxxx   times out
```

If the probe fails, remove the `service.cilium.io/type` line from both
Gateways and try again. If it then passes, that line is the cause: report it,
and treat the NodePort gap as open until it is closed another way.

---

## 13. Tailnet access and internal DNS

The internal Gateway is reachable only over Tailscale. That is true at home as
well: a device must be signed in to the tailnet to open any `*.lab` address.
On the same network Tailscale connects devices directly, so there is no speed
penalty at home.

Tailscale runs on the nodes, on the host, as it does today; nothing about it
runs in the cluster. The Gateway is not a node: its address, `172.31.255.1`,
exists only inside the cluster (sections 5.3 and 12). Each node tells the
tailnet "send traffic for that one address to me": a subnet route of a
single address. Cilium watches `tailscale0` (section 5.2) and hands what
arrives there to the Gateway. Both nodes advertise the same routes, so when
one goes down the tailnet moves them to the other.

| Address | What | Advertised | Ports allowed |
|---|---|---|---|
| `172.31.255.1` | Gateway `internal`, every `*.lab` name | Yes, by every node | 80, 443 |
| `172.31.255.2` | Gitea SSH (section 16.4) | Yes, by every node | 22 |
| `172.31.255.3` | Gateway `public`, cloudflared's target | **Never** | None |

### 13.1 Access rules

In the Tailscale admin console under **Access controls**, beside section 2's
grant for `tag:server`:

```json
"autoApprovers": {
  "routes": {
    "172.31.255.0/28": ["tag:server"]
  }
},
"grants": [
  {"src": ["autogroup:member"], "dst": ["172.31.255.1/32"], "ip": ["tcp:443", "tcp:80"]},
  {"src": ["autogroup:member"], "dst": ["172.31.255.2/32"], "ip": ["tcp:22"]}
]
```

- **`autoApprovers`**: a route a `tag:server` node advertises inside that
  range is approved as it appears, so a reinstalled node needs no click in
  the console. It approves only what a node advertises: 13.2 decides that.
- **The grants** are the only way to those addresses. They narrow access
  only if the policy has no allow-all rule (the default policy's
  `"src": ["*"], "dst": ["*"]`). With one, every device of yours reaches
  every port. Devices you share the tailnet with can be included or left
  out by changing `src`.

### 13.2 Advertise the routes (each node)

On `sirius` and `homelab`, and on `zolt` when it joins (section 20):

```sh
hostname                                   # sirius, homelab or zolt: never a drill machine
sudo tailscale set --accept-routes=false --advertise-routes=172.31.255.1/32,172.31.255.2/32
tailscale debug prefs | jq -c '{AdvertiseRoutes, RouteAll}'
#   AdvertiseRoutes: both addresses; RouteAll: false
```

- **`--accept-routes` must be off on the nodes** (`RouteAll: false`). It is the
  Linux default, but `homelab` had it on from before, so the command sets it.
  A node that accepts the routes would send traffic for its own Gateway to the
  other node. Before turning it off on a machine, check that nothing there
  uses another device's routes.
- **A restore drill never runs this.** If its machine carries
  `tag:server`, its routes would be approved at once, and tailnet devices
  could be sent to the drill instead of production ([`homelab-backup-restore.md`](./homelab-backup-restore.md)
  section 4.1).
- `net.ipv4.ip_forward = 1`, which Tailscale wants for a subnet router, is
  already set (section 3.1).

**On your devices:** macOS, iOS, Android and Windows use advertised routes
by default. Linux does not: run `sudo tailscale set --accept-routes` once on
each Linux laptop.

**Verify**, from a laptop on the tailnet:

```sh
tailscale status --json | jq -r '.Peer[] | select(.HostName == "sirius" or .HostName == "homelab") | "\(.HostName) \(.PrimaryRoutes)"'
#   one node lists both addresses (it is serving them), the other null (standby)
curl -sI --resolve hubble.lab.ejsadiarin.com:443:172.31.255.1 https://hubble.lab.ejsadiarin.com | head -1   # 200
```

Then the failover: one node stops offering the routes, and the other must
take over. On the node that is serving them (`sirius` here):

```sh
[ "$(hostname)" = sirius ] && sudo tailscale set --advertise-routes=
```

On the laptop:

```sh
who() { tailscale status --json | jq -r '.Peer[] | select((.PrimaryRoutes // []) | length > 0) | .HostName'; }
for i in $(seq 30); do [ "$(who)" = homelab ] && break; sleep 2; done; echo "now serving: $(who)"   # homelab
curl -sS -m 10 -o /dev/null -w '%{http_code}\n' \
  --resolve hubble.lab.ejsadiarin.com:443:172.31.255.1 https://hubble.lab.ejsadiarin.com            # 200
```

Put the routes back on that node with the full `tailscale set` line above.
Either node may serve them afterwards.

### 13.3 DNS

Every `*.lab` name must resolve to `172.31.255.1`. One public record does it,
the same way `*.local` works today. There is no AdGuard in this design.

In Cloudflare DNS: `*.lab` → `A` → `172.31.255.1`, **DNS only** (grey cloud).
The address is private and useless to anyone off your tailnet, but the name
and address are publicly visible. It is fixed in Git, so a rebuild or
restore never changes the record. Internal DNS depends on no node being up.

Nodes and pods resolve the same record. Pods reach the address inside the
cluster (section 12's probe). A node's own processes do too, through
Cilium's socket load balancing (seen on `sirius` on 2026-12-21: 200). One host
process needs it: the backup check on `sirius`
([`homelab-backup-restore.md`](./homelab-backup-restore.md) section 2.3),
which posts to `ntfy.lab`. It is in the checks below; if it fails, point
that check's env file at ntfy's in-cluster address instead
(`kubectl -n ntfy get svc ntfy -o jsonpath='{.spec.clusterIP}'`, plain
HTTP), which the host reaches like any Service.

Every name the homelab answers to, and what each depends on:

| Record | Points at | Depends on |
|---|---|---|
| `k3s.lab.ejsadiarin.com` | `<SIRIUS_TS_IP>` (each server's, after section 20) | The server it names. Section 2 |
| `*.lab.ejsadiarin.com` | `172.31.255.1`, the `internal` Gateway | Either node: the tailnet uses whichever is up (13.2) |
| `*.ejsadiarin.com` (proxied) | The Cloudflare Tunnel | Either `cloudflared` replica (section 14) |
| `gitea-ssh.lab.ejsadiarin.com` | `172.31.255.2`, Gitea SSH (section 16.4) | Either node, like `*.lab` |
| `*.local.ejsadiarin.com` | `homelab`'s tailnet address: Compose's Traefik | `homelab`. Deleted in section 16.5 |

An exact record (`k3s.lab`, `gitea-ssh.lab`) always wins over the wildcard
beside it.

**Verify**

```sh
dig +short hubble.lab.ejsadiarin.com            # 172.31.255.1
curl -sI https://hubble.lab.ejsadiarin.com | head -1     # 200, valid certificate

# Tailscale off, on the home network: it must time out (000). Drops SSH sessions over Tailscale
sudo tailscale down
curl -m 5 -sS -o /dev/null -w '%{http_code}\n' https://hubble.lab.ejsadiarin.com
sudo tailscale up

ssh sirius 'curl -m5 -sI https://hubble.lab.ejsadiarin.com | head -1'   # 200: a node reaches it too
```

Last, a phone with Wi-Fi off (mobile data) and Tailscale on: open
`https://hubble.lab.ejsadiarin.com`, and the page loads.

### 13.4 What "tailnet-only" does and does not guarantee

- Nothing announces `172.31.255.x` on the LAN (no L2 announcements, section
  5.3), so ordinary LAN devices have no route to it. Only tailnet devices
  get one, from Tailscale, and only to the two advertised addresses.
- Neither Gateway opens a NodePort (section 12), so there is no side door
  on the nodes' LAN addresses either. k3s's own ports answer only the other
  nodes on the LAN (section 3.1); over the tailnet, section 2's grants decide.
- On the tailnet, the grants in 13.1 decide who reaches which port.
- A LAN device whose owner deliberately adds a static route for that range
  through a node could still reach the listener, because Cilium accepts
  traffic for load-balancer addresses on the node's network card. Closing that
  fully takes a Cilium policy on the reserved `ingress` identity that admits
  only in-cluster and tailnet sources. Treat that as a hardening step for
  later and test it carefully: the same policy governs the public Gateway.
- If a node goes down, the tailnet moves the routes to the other within
  seconds, and Cilium on that node serves the Gateway. The tailnet knows
  only whether a node's Tailscale is up, not its Cilium: before taking k3s
  off a node that stays on, withdraw its routes (section 20 does). Whether a page then
  loads depends on where its pods run (section 1, "What one server means");
  most of what `*.lab` serves (Immich) is on `sirius` anyway.

---

## 14. Cloudflare Tunnel

One tunnel carries every public hostname to the `public` Gateway. Routing
between apps happens in `HTTPRoute`s, in Git, not in the Cloudflare dashboard.

**Nothing is published today.** CORE was going to be, and is on the internal
Gateway instead (decided 2026-12-23, section 15.5), so every name behind the
tunnel answers 404. The tunnel stays up for an app that should be public
later (14.8).

```
browser → Cloudflare edge (TLS) → tunnel → cloudflared pod → Gateway "public" → HTTPRoute → Service
```

The tunnel connects outbound from the cluster. No port is opened on the router.

### 14.1 Create the tunnel (laptop)

```sh
cloudflared tunnel login                 # browser opens; pick the ejsadiarin.com zone
cloudflared tunnel create homelab        # prints <TUNNEL_ID>, writes ~/.cloudflared/<TUNNEL_ID>.json
```

`login` writes `~/.cloudflared/cert.pem`, an account-level credential used
only to create tunnels and DNS routes. The cluster needs only the per-tunnel
JSON file.

### 14.2 Credentials into Git, encrypted

```sh
cd core-infra
kubectl create secret generic cloudflared-credentials -n cloudflared \
  --from-file=credentials.json=$HOME/.cloudflared/<TUNNEL_ID>.json \
  --dry-run=client -o yaml > apps/cloudflared/credentials.sops.yaml
sops -e -i apps/cloudflared/credentials.sops.yaml
```

Keep a copy of the JSON file in the off-site store (section 2), then delete it and `cert.pem`
from the laptop.

### 14.3 Deployment

`apps/cloudflared/cloudflared.yaml`:

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: cloudflared
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: cloudflared
  namespace: cloudflared
data:
  config.yaml: |
    tunnel: <TUNNEL_ID>
    credentials-file: /etc/cloudflared/creds/credentials.json
    metrics: 0.0.0.0:2000
    no-autoupdate: true
    ingress:
      # Every hostname pointed at this tunnel goes to the public Gateway,
      # which decides by Host header. Unknown hosts get the Gateway's 404.
      # Its fixed address, not a Service name: the Gateway has none (section 12).
      - service: http://172.31.255.3:80
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: cloudflared
  namespace: cloudflared
  annotations:
    reloader.stakater.com/auto: "true"
spec:
  replicas: 2
  selector:
    matchLabels: {app: cloudflared}
  template:
    metadata:
      labels: {app: cloudflared}
    spec:
      topologySpreadConstraints:
        - maxSkew: 1
          topologyKey: kubernetes.io/hostname
          whenUnsatisfiable: DoNotSchedule   # never both on one node
          labelSelector:
            matchLabels: {app: cloudflared}
          # Count only pods of the same version, or an update can leave both on one node.
          matchLabelKeys: [pod-template-hash]
      securityContext:
        sysctls:
          - {name: net.ipv4.ping_group_range, value: "65532 65532"}
      containers:
        - name: cloudflared
          image: cloudflare/cloudflared:2026.12.2
          args: [tunnel, --config, /etc/cloudflared/config/config.yaml, run]
          livenessProbe:
            httpGet: {path: /ready, port: 2000}
            initialDelaySeconds: 10
            periodSeconds: 10
            failureThreshold: 3
          resources:
            requests: {cpu: 20m, memory: 64Mi}
            limits: {memory: 256Mi}
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            runAsNonRoot: true
            runAsUser: 65532
            capabilities: {drop: [ALL]}
          volumeMounts:
            - {name: config, mountPath: /etc/cloudflared/config, readOnly: true}
            - {name: creds, mountPath: /etc/cloudflared/creds, readOnly: true}
      volumes:
        - name: config
          configMap: {name: cloudflared}
        - name: creds
          secret: {secretName: cloudflared-credentials}
---
# A drain (section 19's upgrades) waits rather than take the last connector.
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: cloudflared
  namespace: cloudflared
spec:
  minAvailable: 1
  selector:
    matchLabels: {app: cloudflared}
```

Two replicas, one per node, each holding its own connections to Cloudflare.
`DoNotSchedule` keeps them apart: with `ScheduleAnyway`, a node restart could
leave both on one node for good. While a node is down, its replica waits in
`Pending`, which is the point: the other one is already serving.

Either node can go down without the tunnel going with it. Whether the site
still works depends on what is behind it (section 1, "What one server
means").

### 14.4 Wildcard DNS record

One proxied wildcard record sends every `<name>.ejsadiarin.com` to the tunnel:

```sh
cloudflared tunnel route dns homelab '*.ejsadiarin.com'
```

Or by hand in the dashboard: `*` → `CNAME` → `<TUNNEL_ID>.cfargotunnel.com`,
proxied (orange cloud).

A name you looked up before the record existed can stay "not found" for up to
half an hour on that device: resolvers remember the miss. Try a name you have
not used, or ask Cloudflare directly: `dig +short <name>.ejsadiarin.com @1.1.1.1`.

This is the equivalent of the Traefik wildcard setup, with one difference in
who holds the certificate: Cloudflare's edge certificate already covers
`*.ejsadiarin.com` and renews itself. cert-manager is not involved on the
public side at all; it only issues the `*.lab` certificate.

How the wildcard behaves:

- **A name is live only when a route claims it.** A name with no `HTTPRoute`
  reaches the Gateway and gets its 404. Publishing an app is therefore a
  change in Git (section 14.8), never a DNS change.
- **Explicit records win.** Any record you already have for a specific name
  (mail, verification records, anything not meant for the cluster) keeps
  working; the wildcard only answers names that have no record of their own.
  Review the zone's existing records once before adding it.
- **One level only.** `app.ejsadiarin.com` is covered; `a.b.ejsadiarin.com`
  is not, by either the record or the free certificate. `*.lab` and `*.local`
  are unaffected for the same reason.
- **The bare name `lab.ejsadiarin.com`** matches the wildcard and would get
  the public Gateway's 404. Harmless; internal apps live at `<app>.lab…`.

### 14.5 Zone settings

| Setting | Value | Why |
|---|---|---|
| SSL/TLS → Overview | **Full (strict)** | Applies to the zone's other records (`ejsadiarin.com` is on Cloudflare Pages); tunnel traffic is encrypted regardless. The default, Automatic, had picked Flexible, which leaves Cloudflare → origin unencrypted |
| SSL/TLS → Edge Certificates → Always Use HTTPS | On | No plaintext hop from the browser |
| Security → WAF → Rate limiting rules | Section 14.6 | The gateway cannot see real client IPs behind the tunnel |
| Security → Bots → Bot Fight Mode | On | Free tier |

Right after changing the encryption mode, check both kinds of name:

```sh
for u in https://ejsadiarin.com https://not-a-real-app.ejsadiarin.com; do
  curl -sS -m 15 -o /dev/null -w "$u %{http_code}\n" $u       # 200, then 404 from the Gateway
done
```

A 525 or 526 means that record's origin has no valid certificate: go back to
Automatic and fix the origin first.

### 14.6 Rate-limit the credential endpoints

Needed once an app with a login is public; today none is, and CORE is
reachable only from the tailnet. Free plans allow one rate-limiting rule. As an
example, this is CORE's, if it is ever published: its login, register, demo
login and key creation all sit under `/api/auth/` (`internal/server/routes.go`):

Security → WAF → Rate limiting rules, one rule named `login-endpoints`, with
these fields in the form's own words (2026-12):

- **When incoming requests match** (Edit expression): `http.host eq "core.ejsadiarin.com" and
  starts_with(http.request.uri.path, "/api/auth/")`
- **With the same characteristics**: IP (locked on the free plan)
- **When rate exceeds**: Requests 10, Period 10 seconds
- **Then take action**: Block
- **For duration**: 10 seconds (the free-plan maximum)
- **Status**: Active

With one rule and many public apps, widen the match instead of naming one
host: drop the `http.host` condition and match the login paths of every app
with `or`. Apps the rule cannot cover should sit behind Cloudflare Access
(section 14.8).

### 14.7 Limits to know

- The free plan rejects request bodies over **100 MB**. That is the
  reason Immich is not published through the tunnel.
- WebSockets work with no extra setting.
- Requests arrive at an app from the `cloudflared` pod. The real client
  address is in the `CF-Connecting-IP` header; coregateway does not read it.

### 14.8 Publishing another app

Three steps, all in `core-infra`. No Cloudflare or DNS change.

1. Label the app's namespace, which is the explicit act that allows it to
   attach to the public Gateway:

   ```yaml
   metadata:
     labels:
       lab.ejsadiarin.com/public: "true"
   ```

2. Add a route with the hostname you want:

   ```yaml
   apiVersion: gateway.networking.k8s.io/v1
   kind: HTTPRoute
   metadata:
     name: myapp-public
     namespace: myapp
   spec:
     parentRefs: [{name: public, namespace: gateway}]
     hostnames: [myapp.ejsadiarin.com]
     rules:
       - backendRefs: [{name: myapp, port: 8080}]
   ```

3. Push. The name answers as soon as Flux reconciles.

An app can be on both Gateways at once: one route to `public` with
`myapp.ejsadiarin.com`, another to `internal` with `myapp.lab.ejsadiarin.com`.

Before publishing anything, ask what protects it. Everything behind this
Gateway is on the open internet:

- An app with solid built-in login can stand on its own, with
  the rate-limit rule.
- An app with weak or no login should get **Cloudflare Access** in front:
  Zero Trust → Access → Applications → Self-hosted, hostname
  `myapp.ejsadiarin.com`, policy "emails matching yours". The free plan covers
  50 users. Requests are then authenticated at Cloudflare's edge before they
  ever reach the tunnel.
- Admin dashboards (Hubble, Longhorn, Grafana) belong on the internal Gateway
  only.

One hostname can also serve several services by path, which is what
`core.lab.ejsadiarin.com` does on the internal Gateway with `/api` and `/`. Use that for parts of one
application. Separate applications get separate hostnames, so their cookies
and browser storage stay isolated from each other.

**Verify**

```sh
kubectl -n cloudflared get pods -o wide          # 2 Running, one per node
kubectl -n cloudflared logs deploy/cloudflared | grep -c 'Registered tunnel connection'   # ≥ 4
cloudflared tunnel info homelab                  # connectors listed
dig +short anything-at-all.ejsadiarin.com        # Cloudflare addresses: wildcard is live
curl -sI https://not-a-real-app.ejsadiarin.com | head -1   # 404 from the Gateway; a published app: 200, also on mobile data
```

Then confirm nothing is exposed directly: the router has no port-forward, and
`curl -m5 http://<your public IP>` times out.

---

## 15. Deploying the coregateway stack

Nine workloads in one namespace, as plain manifests under
`core-infra/apps/coregateway/`. **Do section 15.8 first:** it moves `coredb`
into the cluster and puts PgBouncer in front of it, and every Secret below
points at one or the other.

| Workload | Kind | Image | Port |
|---|---|---|---|
| `coregateway-api` | Deployment | `ghcr.io/ejsadiarin/coregateway-api` | 8080 |
| `web` | Deployment | `ghcr.io/ejsadiarin/coregateway-web` | 80 |
| `corefinance-api` | Deployment | `ghcr.io/ejsadiarin/corefinance-api` | 6969 |
| `coredraw-api` | Deployment | `ghcr.io/ejsadiarin/coredraw-api` | 6971 |
| `coreban-api` | Deployment (two replicas, one per node) | `ghcr.io/ejsadiarin/coreban-api` | 6972 |
| `coreban-journal` | Deployment (`journal`, two replicas, pinned to `sirius`) | `ghcr.io/ejsadiarin/coreban-api` | 6973 |
| `corefinance-worker` | CronJob (`--once`) | `ghcr.io/ejsadiarin/corefinance-cron-worker` | none |
| `coreban-vault-worker` | Deployment (`vault`, one replica, pinned to a node) | `ghcr.io/ejsadiarin/coreban-api` | none |
| `coremcp` | Deployment (two replicas, stateless) | `ghcr.io/ejsadiarin/coremcp` | 8090 |

`coremcp` is the MCP server for agents on the tailnet (coregateway#201).
Its Deployment, Service, route rule and network policy are in
[`coremcp.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/coremcp.md) section "k3s"; it holds no secret.

Service names are part of a contract: keep the Service named
`coregateway-api`. The templates in `docs/templates/` use the same names. The `web`
image's `nginx.conf.template` proxies `/api/` to `GATEWAY_UPSTREAM` (default
`coregateway-api:8080`), resolved per request, so nginx starts whether or not
that name resolves. nginx's resolver ignores resolv.conf search domains, so if
`/api` ever does go through nginx here, set `GATEWAY_UPSTREAM` to
`coregateway-api.coregateway.svc.cluster.local:8080`.

### 15.1 Build and push images

Each of the four repos builds its own images with one workflow,
`.github/workflows/image.yml`, on every push to `main`. This is the gateway's:

```yaml
name: image
# Builds and pushes to ghcr.io. The cluster runs the sha- tags
# (core-infra docs/homelab-k3s.md section 15.1).
on:
  push:
    branches: [main]
    tags: ["v*"]
permissions:
  contents: read
  packages: write
jobs:
  build:
    runs-on: ubuntu-latest
    timeout-minutes: 30
    strategy:
      fail-fast: false
      matrix:
        include:
          - {name: coregateway-api, context: ., file: Dockerfile.coregateway-api}
          - {name: coregateway-web, context: ./web, file: web/Dockerfile}
          - {name: coremcp, context: ., file: Dockerfile.coremcp}
    steps:
      - uses: actions/checkout@v7
      - uses: docker/setup-buildx-action@v4
      - uses: docker/login-action@v4
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}
      - id: meta
        uses: docker/metadata-action@v6
        with:
          images: ghcr.io/${{ github.repository_owner }}/${{ matrix.name }}
          tags: |
            type=sha,format=short,prefix=sha-
            type=semver,pattern={{version}}
      - uses: docker/build-push-action@v7
        with:
          context: ${{ matrix.context }}
          file: ${{ matrix.file }}
          push: true
          tags: ${{ steps.meta.outputs.tags }}
          labels: ${{ steps.meta.outputs.labels }}
          cache-from: type=gha,scope=${{ matrix.name }}
          cache-to: type=gha,mode=max,scope=${{ matrix.name }}
```

The gateway repo does not need submodules checked out: its Dockerfiles build
only `./cmd/coregateway` and `./cmd/coremcp`, and `.dockerignore` keeps
`go.work`, which names the submodule paths, out of the build.

The downstream repos' workflows also set `target`, the stage each Compose
service uses (`api`, `worker`).

Keep the Dockerfiles' `alpine` base on a pinned tag, never `latest`: a
floating base makes two builds of the same commit differ.

Private packages need a pull secret in the namespace
(`apps/coregateway/ghcr.sops.yaml`, type `kubernetes.io/dockerconfigjson`,
from a token with `read:packages`) and `imagePullSecrets` on each pod. Public
packages need nothing.

### 15.2 Namespace and secrets

The namespace already exists if you did 15.8 first, as you should: its
step 1 creates it from this manifest.

```yaml
# apps/coregateway/namespace.yaml
apiVersion: v1
kind: Namespace
metadata:
  name: coregateway                        # no public label: it can't attach to the public Gateway (section 12)
```

One encrypted Secret per workload, holding only what that workload needs.
The role passwords are the ones created in 15.8 step 4. `corefinance` and
`coredraw` follow the same shape: their own `<service>_role` in
`DATABASE_URL`.

Two hosts, and which one a URL names matters:

| Host | What it is | Who uses it |
|---|---|---|
| `coredb-pooler-rw.coregateway.svc.cluster.local:5432` | PgBouncer, transaction mode (15.8 step 3) | Every service's `DATABASE_URL` |
| `coredb-rw.coregateway.svc.cluster.local:5432` | The primary, direct | `MIGRATION_URL` (goose, `pg_dump`), and the vault worker (`DATABASE_DIRECT_URL` below) |

Anything that holds a lock or a setting for a whole session must go direct:
behind a transaction-mode pooler, the next statement may run on another
server connection. Today that is goose's migration lock, `pg_dump`, and the
vault worker's lock. Everything the services run per request is
transaction-scoped (their advisory locks are `pg_advisory_xact_lock`, and
each role's `search_path` is set on the role, not per connection), so it
works through the pooler.

```yaml
# apps/coregateway/coregateway-api.sops.yaml
apiVersion: v1
kind: Secret
metadata:
  name: coregateway-api
  namespace: coregateway
stringData:
  # Through PgBouncer (15.8 step 3).
  DATABASE_URL: postgresql://coregateway_role:…@coredb-pooler-rw.coregateway.svc.cluster.local:5432/coredb
  # Owner role: used only by pg_dump for in-app backups
  # (ADR-0006). Leave it out and backups are off; the gateway still runs.
  # Direct, never the pooler: pg_dump needs one session for the whole dump.
  MIGRATION_URL: postgresql://neondb_owner:<pw>@coredb-rw.coregateway.svc.cluster.local:5432/coredb
  ADMIN_EMAIL: …
  ADMIN_PASSWORD: …
```

`DATABASE_URL` is the DML-only role the gateway queries with.
`MIGRATION_URL` is the database owner. It goes into the gateway's Secret
only so the gateway can run `pg_dump` for backups
([ADR-0006](https://github.com/ejsadiarin/coregateway/blob/main/docs/adr/0006-gateway-runs-database-backups.md)): the gateway never
opens a connection with it, and migrations still run from the laptop (15.6).
No other workload gets it.

The signing key is a separate Secret, `gateway-jwt-keys`, with the four keys
`private_pem`, `kid`, `prev_private_pem`, `prev_kid`. Create it from
`docs/templates/examples/sops-gateway-jwt-keys-secret.yaml`:

```sh
openssl genpkey -algorithm ed25519 -out /tmp/new.pem
cp docs/templates/examples/sops-gateway-jwt-keys-secret.yaml \
   apps/coregateway/gateway-jwt-keys.sops.yaml
$EDITOR apps/coregateway/gateway-jwt-keys.sops.yaml     # paste the PEM, set kid
sops -e -i apps/coregateway/gateway-jwt-keys.sops.yaml
shred -u /tmp/new.pem
```

Generate a **new** key for the cluster. Do not reuse `jwt_ed25519.pem` from
the dev checkout.

coreban's Secret also carries the attachment bucket, so images and videos
in the Feed work (coreban ADR-0004). Create the bucket, its CORS policy and
its token first: [`coreban-attachments.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/deploy/coreban-attachments.md)
sections 2–4. Then:

```yaml
# apps/coregateway/coreban-api.sops.yaml
apiVersion: v1
kind: Secret
metadata:
  name: coreban-api
  namespace: coregateway
stringData:
  DATABASE_URL: postgresql://coreban_role:…@coredb-pooler-rw.coregateway.svc.cluster.local:5432/coredb
  # The same role, direct to the primary: read only by coreban-vault-worker
  # (15.4), whose lock lasts as long as its connection.
  DATABASE_DIRECT_URL: postgresql://coreban_role:…@coredb-rw.coregateway.svc.cluster.local:5432/coredb
  NTFY_TOKEN: …
  S3_ENDPOINT: https://<account-id>.r2.cloudflarestorage.com
  S3_BUCKET: coreban-attachments
  S3_ACCESS_KEY_ID: …
  S3_SECRET_ACCESS_KEY: …
  S3_REGION: auto
```

Leave `S3_PUBLIC_ENDPOINT` unset. Without `S3_ENDPOINT`, coreban still
starts, with attachments off. The runbook's section 5 explains every
variable.

### 15.3 The gateway

```yaml
# apps/coregateway/coregateway-api.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: coregateway-api
  namespace: coregateway
  annotations:
    reloader.stakater.com/auto: "true"      # roll on any Secret change (key rotation)
spec:
  replicas: 2
  selector:
    matchLabels: {app: coregateway-api}
  template:
    metadata:
      labels: {app: coregateway-api}
    spec:
      topologySpreadConstraints:
        - maxSkew: 1
          topologyKey: kubernetes.io/hostname
          whenUnsatisfiable: DoNotSchedule   # one per node: a node restart never takes both
          labelSelector:
            matchLabels: {app: coregateway-api}
      containers:
        - name: coregateway-api
          image: ghcr.io/ejsadiarin/coregateway-api:sha-<short>
          ports: [{containerPort: 8080}]
          envFrom:
            - secretRef: {name: coregateway-api}
          env:
            - {name: PORT, value: "8080"}
            - {name: ENV, value: production}          # exact string: makes the session cookie Secure
            - {name: ALLOWED_ORIGINS, value: "https://core.lab.ejsadiarin.com"}
            - {name: COREFINANCE_URL, value: "http://corefinance-api:6969"}
            - {name: COREDRAW_URL, value: "http://coredraw-api:6971"}
            - {name: COREBAN_URL, value: "http://coreban-api:6972"}
            - {name: JWT_ISSUER, value: "https://gateway.internal"}
            - {name: JWT_AUDIENCE, value: "corefinance,coredraw,coreban"}
            - {name: JWT_TTL_SECONDS, value: "300"}
            - {name: JWT_PRIVATE_KEY_FILE, value: /etc/coregateway/jwt/private_pem}
            - {name: JWT_PREV_PRIVATE_KEY_FILE, value: /etc/coregateway/jwt/prev_private_pem}
            - name: JWT_KID
              valueFrom: {secretKeyRef: {name: gateway-jwt-keys, key: kid}}
            - name: JWT_PREV_KID
              valueFrom: {secretKeyRef: {name: gateway-jwt-keys, key: prev_kid}}
          readinessProbe:
            httpGet: {path: /.well-known/jwks.json, port: 8080}
            periodSeconds: 5
          livenessProbe:
            httpGet: {path: /health, port: 8080}
            periodSeconds: 10
          resources:
            requests: {cpu: 25m, memory: 64Mi}
            limits: {memory: 256Mi}
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities: {drop: [ALL]}
          volumeMounts:
            - {name: jwt-keys, mountPath: /etc/coregateway/jwt, readOnly: true}
            - {name: backups, mountPath: /backups}
      volumes:
        - name: jwt-keys
          secret: {secretName: gateway-jwt-keys, defaultMode: 0440}
        - name: backups
          persistentVolumeClaim: {claimName: coregateway-backups}
      securityContext:
        runAsNonRoot: true
        runAsUser: 10001
        fsGroup: 10001
---
apiVersion: v1
kind: Service
metadata:
  name: coregateway-api
  namespace: coregateway
spec:
  selector: {app: coregateway-api}
  ports: [{port: 8080, targetPort: 8080}]
```

The image runs as a non-root user with fixed IDs, UID and GID 10001
(`Dockerfile.coregateway-api`); `runAsUser`/`fsGroup` must match them, or the
key file will be unreadable and the gateway will refuse to start.

**Database backups.** The gateway backs up the whole of `coredb` itself
([ADR-0006](https://github.com/ejsadiarin/coregateway/blob/main/docs/adr/0006-gateway-runs-database-backups.md)): a nightly backup
at 02:00 Asia/Manila, and a manual one from **Back up now** on the admin
**Backups** page. It keeps the three newest successful backups, and the page
shows the last failure until a backup succeeds. Both replicas mount one
shared volume at `/backups` and coordinate through a lock file in it, so
there is one nightly a day. The volume must be ReadWriteMany; Longhorn serves
that over NFS, which `nfs-common` from section 3 provides. `fsGroup: 10001`
above makes it writable by the gateway.

```yaml
# apps/coregateway/coregateway-backups-pvc.yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: coregateway-backups
  namespace: coregateway
spec:
  accessModes: [ReadWriteMany]
  storageClassName: longhorn
  resources:
    requests: {storage: 5Gi}
```

Three compressed backups of `coredb` use a small part of 5 Gi. The volume is in
Longhorn's nightly backup to B2 (section 18), which makes it the off-site
copy. Without `MIGRATION_URL` in the Secret, backups are off and the page says
so. Copying a backup off and restoring it:
[`coredb-backup-restore.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/deploy/coredb-backup-restore.md).

With two replicas, a manual backup that cannot start (the volume not mounted
or not writable) shows its error right after **Back up now**, but the page's
failure notice is kept only by the replica that answered the click. Look for
it in the gateway's logs instead: `backup.Handler.Trigger: failed to start`.
A nightly that cannot start fails on both replicas, so the page shows it.

**Moving from Compose.** The new volume starts empty; the first nightly fills
it. To keep the Compose backups too, copy them in once the gateway pods run:

```sh
POD=$(kubectl -n coregateway get pod -l app=coregateway-api -o name | head -1)
sudo cp ~/services/coregateway/backups/coredb-*.dump /tmp/ && sudo chown "$USER" /tmp/coredb-*.dump
for f in /tmp/coredb-*.dump; do kubectl -n coregateway cp "$f" "${POD#pod/}:/backups/"; done
kubectl -n coregateway exec "$POD" -- sh -c 'chmod 600 /backups/coredb-*.dump'   # backups are owner-only
rm /tmp/coredb-*.dump
```

Retention applies after the next successful backup, so at most three stay.

Two replicas are safe only if sessions live in Postgres, which they do
(a stored session record). Rate limits or caches held in process memory would
not be shared.

### 15.4 Web and downstream services

`web` is a two-replica Deployment of the nginx image with a Service on port 80
and no environment, spread like the gateway (one per node, `DoNotSchedule`).
It needs a writable `/var/cache/nginx` and `/var/run` (`emptyDir`) if you set
a read-only root filesystem.

Where the downstreams run (section 1, "Where things run"):

| Service | Replicas | Placement |
|---|---|---|
| `corefinance-api`, `coredraw-api` | 1 | None: any node. Their state is in `coredb` |
| `coreban-api` | 2 | One per node, spread like the gateway. It mounts no folder |
| `coreban-journal` | 2 | Both pinned to `sirius`, where the journal's folders are |

**The journal service** (coreban#71, [`coreban-vault.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/deploy/coreban-vault.md)
section 9). The journal is the owner's Obsidian journal, read and written in
place in `~/vault/Personal/Journal` and `~/vault/assets` on `sirius`. Only
`coreban-journal` touches those folders: it is coreban's image run with
`journal`, serving just the journal's routes, behind the same token check
as `coreban-api`. `coreban-api` forwards every `/api/coreban/journal/*`
request to it unchanged, so the gateway and the web know nothing of it.

```yaml
# apps/coregateway/coreban-journal.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: coreban-journal
  namespace: coregateway
spec:
  replicas: 2
  strategy:
    type: RollingUpdate
    rollingUpdate: {maxSurge: 1, maxUnavailable: 0}   # a new pod is ready before an old one stops
  selector:
    matchLabels: {app: coreban-journal}
  template:
    metadata:
      labels: {app: coreban-journal}
    spec:
      nodeSelector:
        kubernetes.io/hostname: sirius          # where ~/vault is (section 3.2)
      terminationGracePeriodSeconds: 30         # coreban drains requests for up to 20 s on SIGTERM
      securityContext:                          # the folders' owner; fsGroup doesn't re-own a hostPath
        runAsUser: 1000
        runAsGroup: 1000
        runAsNonRoot: true
      containers:
        - name: journal
          image: ghcr.io/ejsadiarin/coreban-api:sha-<short>
          args: ["./coreban-api", "journal"]
          envFrom:
            - secretRef: {name: coreban-api}    # DATABASE_URL (the pooler); it ignores the rest
          env:
            - {name: PORT, value: "6973"}
            - {name: JWT_ISSUER, value: "https://gateway.internal"}
            - {name: JWT_AUDIENCE, value: coreban}   # it checks coreban's tokens, forwarded as they came
            - name: JWT_JWKS_URL
              value: http://coregateway-api.coregateway.svc.cluster.local:8080/.well-known/jwks.json
          ports: [{containerPort: 6973}]
          readinessProbe:
            httpGet: {path: /health, port: 6973}
          resources:
            requests: {cpu: 10m, memory: 32Mi}
            limits: {memory: 256Mi}
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true        # it writes only in /journal and /assets
            capabilities: {drop: [ALL]}
          volumeMounts:
            - {name: journal, mountPath: /journal}   # JOURNAL_DIR's default
            - {name: assets, mountPath: /assets}     # JOURNAL_ASSETS_DIR's default
      volumes:
        - name: journal
          hostPath: {path: /home/ejs/vault/Personal/Journal, type: Directory}   # waits rather than make an empty one
        - name: assets
          hostPath: {path: /home/ejs/vault/assets, type: Directory}
---
apiVersion: v1
kind: Service
metadata:
  name: coreban-journal
  namespace: coregateway
spec:
  selector: {app: coreban-journal}
  ports: [{port: 6973, targetPort: 6973}]
```

`coreban-api` then needs only, beyond the shape below:

```yaml
spec:
  replicas: 2
  strategy:
    type: RollingUpdate
    rollingUpdate: {maxSurge: 1, maxUnavailable: 0}
  template:
    spec:
      terminationGracePeriodSeconds: 30
      topologySpreadConstraints:                # one per node, as the gateway
        - maxSkew: 1
          topologyKey: kubernetes.io/hostname
          whenUnsatisfiable: DoNotSchedule
          labelSelector:
            matchLabels: {app: coreban-api}
      containers:
        - name: coreban-api
          env:
            - {name: JOURNAL_URL, value: "http://coreban-journal:6973"}   # forward the journal; mount nothing
```

If `coreban-journal` is down, the journal answers 503 and the rest of Core
is unaffected. A pinned pod is down while its node is, and while `sirius`
is down so is the database primary ("What one server means", section 1), so
spreading `coreban-api` buys little until a third server exists: the
follow-up is [#180](https://github.com/ejsadiarin/coregateway/issues/180).

Why several coreban pods are safe, and what the image must include:

- **The journal** (coreban#65): a write reads the entry, compares it with
  the text the edit started from, and renames a new file over it. Two pods
  doing that at once could each miss the other's edit. Each write now holds
  a database lock (`pg_advisory_xact_lock`, which works through the
  pooler), so the second waits and then merges or keeps a conflict copy.
- **Reminders** (coreban#68): each `coreban-api` pod runs a dispatcher.
  Claims already skip rows another pod holds; a claim now also records the
  occurrence, so a timezone change while the other pod sends can't send it
  twice. It needs migration `00040`.
- **Shutdown** (coreban#67): on SIGTERM coreban stops taking requests,
  finishes those under way and any reminder it already claimed, then exits.
  With `maxUnavailable: 0`, an update never has zero ready pods.
- **The journal service** (coreban#71): `journal` and `JOURNAL_URL` exist
  from coreban commit `53a111d` (2026-12-13).

Use an image from `53a111d` or later, with migrations `00040` and `00041`
applied (done on Compose on 2026-12-13, so the dump in 15.8 step 6 carries
them). An image from before the journal service can't split this way: run
it as one `coreban-api` pod pinned to `sirius` with the two `hostPath`
volumes and `strategy: {type: Recreate}`.

Each downstream otherwise follows the gateway's shape with these differences:

```yaml
env:
  - {name: PORT, value: "6972"}                       # per service
  - {name: JWT_ISSUER, value: "https://gateway.internal"}
  - {name: JWT_AUDIENCE, value: coreban}              # its own name, never the list
  - name: JWT_JWKS_URL
    value: http://coregateway-api.coregateway.svc.cluster.local:8080/.well-known/jwks.json
readinessProbe:
  httpGet: {path: /health, port: 6972}
```

Probe `/health`, never a route that queries the database (corefinance's
`/ready`): a probe every few seconds would query the database for nothing
(ADR-0007; on Neon it also kept the compute from scaling to zero).

A downstream fails to boot if the JWKS URL is unreachable, so on a cold start
its pods restart until the gateway is ready. That is expected and settles in
under a minute.

coreban also takes `NTFY_URL` (in its Deployment:
`http://ntfy.ntfy.svc.cluster.local`, section 16.1) and `NTFY_TOKEN`. Its
attachment cleaner runs inside `coreban-api` and deletes files of deleted
notes from R2; it is safe on several replicas (each queued file is leased to
one at a time).

The worker:

```yaml
# apps/coregateway/corefinance-worker.yaml
apiVersion: batch/v1
kind: CronJob
metadata:
  name: corefinance-worker
  namespace: coregateway
spec:
  schedule: "5 * * * *"          # hourly; a run with nothing due is one small query
  timeZone: Asia/Manila
  concurrencyPolicy: Forbid
  successfulJobsHistoryLimit: 3
  failedJobsHistoryLimit: 5
  jobTemplate:
    spec:
      backoffLimit: 2
      activeDeadlineSeconds: 900   # a stuck job would block every later one
      template:
        spec:
          restartPolicy: Never
          containers:
            - name: worker
              image: ghcr.io/ejsadiarin/corefinance-cron-worker:sha-<short>
              args: ["--once"]
              envFrom:
                - secretRef: {name: corefinance}
```

The page vault worker keeps one admin's pages as Markdown files in a folder on
one node's disk, both ways (coreban#60). It is coreban's image run with
`vault`, reading the `coreban-api` Secret. Because the folder is on one node,
the Deployment pins the pod to that node, mounts the folder as a `hostPath`
of type `Directory`, runs as the folder's owner (`1000:1000`), and keeps one
replica with the `Recreate` strategy. The manifest, with the reasons, is
[`apps/coregateway/coreban-vault-worker.yaml`](../apps/coregateway/coreban-vault-worker.yaml).
The node is `sirius`, and Syncthing runs on its host, outside the cluster
(section 3.2). The steps,
the sync intervals and troubleshooting are in the runbook,
[`coreban-vault.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/deploy/coreban-vault.md).

Two things differ from `coreban-api`:

- **It connects directly, not through the pooler.** It holds a session
  advisory lock for as long as it runs, so only one worker keeps the vault;
  behind a transaction-mode pooler that lock would be taken on one server
  connection and checked on another. The template sets `DATABASE_URL` from
  the Secret's `DATABASE_DIRECT_URL` key (an `env` entry wins over
  `envFrom`).
- **More replicas would not help.** There is one folder on one disk, and a
  pass takes milliseconds. The lock makes a second worker wait, and since
  coreban#66 a worker started on an out-of-date copy of the folder keeps
  Core's text (the old file becomes a conflict copy) and archives nothing on
  its first pass. That is a safety net, not a way to run two: **stop the
  Compose worker before the cluster's starts** (15.8 step 6 does), and never
  point a worker at `homelab`'s receive-only copy.

### 15.5 Routes

```yaml
# apps/coregateway/route.yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: core
  namespace: coregateway
spec:
  parentRefs: [{name: internal, namespace: gateway, sectionName: https}]
  hostnames: [core.lab.ejsadiarin.com]
  rules:
    - matches:                                  # the journal's attachments, up to 100 MB
        - path: {type: PathPrefix, value: /api/coreban/journal/assets}
      backendRefs: [{name: coregateway-api, port: 8080}]
      timeouts: {request: 0s}                   # none: a long video streams for as long as it plays
    - matches:
        - path: {type: PathPrefix, value: /api}
      backendRefs: [{name: coregateway-api, port: 8080}]
      timeouts: {request: 60s}
    - matches:                                  # agents, over MCP (docs/coremcp.md)
        - path: {type: PathPrefix, value: /mcp}
      backendRefs: [{name: coremcp, port: 8090}]
      timeouts: {request: 90s}
    - matches:
        - path: {type: PathPrefix, value: /}
      backendRefs: [{name: web, port: 80}]
```

CORE is **tailnet-only** (decided 2026-12-23): a device reaches it with
Tailscale on, at home or away. The name needs no DNS or certificate work: the
`*.lab` record (13.3) and the wildcard certificate (section 11) cover it.
Services in a vendor's cloud, such as the claude.ai connector, cannot reach
`/mcp` ([`coremcp.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/coremcp.md)). Images and videos need the address in
the bucket's CORS policy ([`coreban-attachments.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/deploy/coreban-attachments.md)
section 3). To publish CORE later: section 14.8, with 14.6's rule first.

API calls go straight from the Gateway to `coregateway-api`. The `/api` block
in `web/nginx.conf.template` is no longer on the request path; it can stay in
the image, and nginx starts without that name resolving.

### 15.6 Database migrations

Nothing migrates at boot. Before pushing a manifest that bumps an image tag:

```sh
# In the repo being released, with MIGRATION_URL (owner role, direct host) in .env
make migrate-status
make migrate-up
```

Then push the tag bump. Migrations must be backward compatible with the
running version, because old pods serve traffic until the new ones are ready.

`MIGRATION_URL` names `coredb-rw` directly, never the pooler: goose holds
a session lock while it migrates (coreban's since coreban#70), so two runs
at once wait for each other instead of both applying a version. To reach
`coredb-rw` from the laptop, run
`kubectl -n coregateway port-forward svc/coredb-rw 5434:5432` and put
`127.0.0.1:5434` in the URL. If it stops with "lost connection to pod",
check `make migrate-status` before running anything again.

The cluster's copy of `MIGRATION_URL` (15.2) is for backups only; nothing in
the cluster runs migrations
([ADR-0006](https://github.com/ejsadiarin/coregateway/blob/main/docs/adr/0006-gateway-runs-database-backups.md)).

### 15.7 Network policy

One file per service in
[`apps/coregateway/network-policies/`](../apps/coregateway/network-policies/).
A policy closes everything it doesn't list, in each direction it has rules
for. All are on since 2026-12-24, turned on one per push, each checked before
the next. Do the same with a new one; the folder's `kustomization.yaml` lists
them.

What the files rely on:

1. **Traffic through a Gateway has no pod's identity.** Cilium marks it as the
   reserved `ingress` entity, so coremcp, web and the gateway allow
   `fromEntities: [ingress]`.
2. **Names need DNS with a `dns` rule.** `toFQDNs` knows only the addresses
   Cilium saw in the pod's own DNS answers. Pods that call no outside name have
   plain DNS. `*.` matches one label and `**.` any number.
3. **Address ranges never match nodes or pods**, only what is outside the
   cluster. A node needs `toEntities: [host, remote-node]`; a pod in another
   namespace needs `toEndpoints` with that namespace and the pod's own port,
   not the Service's (`coreban-api` to ntfy: 2586).
4. **The kubelet's health checks always pass:** Cilium lets a node reach its
   own pods.
5. **The services use the pooler; the vault worker and the gateway's `pg_dump`
   use `coredb` itself.** `cnpg.io/cluster` is on both kinds of pod, so
   `cnpg.io/podRole: instance` tells them apart.

Calls that leave the cluster, read from the code on 2026-12-24:

| Service | Calls | Rule |
|---|---|---|
| corefinance API and worker | `api.frankfurter.dev` and `api.coinbase.com`, exchange rates | By name |
| `coreban-vault-worker` | R2, pages' attachments | By name |
| `coreban-api` | R2; push services (Google, Mozilla, Apple, Microsoft); Reddit, for link previews; **any public https address, for calendar feeds**; ntfy | Port 443 anywhere except private ranges, plus ntfy's pod |
| The gateway | Its health checks call every address on the Services page. Only the built-in three exist | Add a rule with any service added there by hand, or it shows as offline |
| coredraw, `coreban-journal`, coremcp, web | Nothing | – |

A new outside call in the code needs its rule here first.

The database's policy covers incoming traffic only. Its pods also need the API
server and B2, and a mistake there would stop the backups.

**Your own way into the database stays open**, on `orion`, with the admin
kubeconfig. Policies filter the network between pods; these go through the
Kubernetes API into the pod itself:

```sh
kubectl cnpg psql coredb -n coregateway -- -d coredb          # psql, as the superuser postgres
kubectl cnpg psql coredb --replica -n coregateway -- -d coredb   # the same on the copy: cannot write
kubectl -n coregateway port-forward svc/coredb-rw 5434:5432   # for a desktop client on 127.0.0.1:5434
```

If a policy ever locks CORE out, these still work, and so does deleting it.

**To turn one on:** uncomment its line, push, wait for Flux, then:

```sh
kubectl -n coregateway get cnp                     # VALID True
# What was blocked, on each node (run it while you use the feature):
for p in $(kubectl -n kube-system get pods -l k8s-app=cilium -o name); do
  kubectl -n kube-system exec "$p" -c cilium-agent -- \
    hubble observe -n coregateway --verdict DROPPED --last 50
done
```

**To turn one off**, revert the commit and push. In a hurry, also
`kubectl -n coregateway delete cnp <name>`, which works at once; without the
revert, Flux brings it back.

**Verify**

```sh
kubectl -n coregateway get pods                    # all Running, 0 restarts after settling
kubectl -n coregateway get httproute core          # Accepted and ResolvedRefs True
curl -sI https://core.lab.ejsadiarin.com | head -1     # 200, on the tailnet
curl -s -o /dev/null -w '%{http_code}\n' https://core.ejsadiarin.com   # 404: not public
# Only /api reaches the gateway. /.well-known/jwks.json and /health
# fall through to the web pod:
curl -s https://core.lab.ejsadiarin.com/.well-known/jwks.json | head -c 15   # HTML, not JSON
# Browser: log in, open the budget page, check the cookie is Secure and HttpOnly
# Deny test: the web pod may not reach corefinance (its policy, or web's, is on):
#   kubectl -n coregateway exec deploy/web -- wget -T 4 -O /dev/null http://corefinance-api.coregateway.svc.cluster.local:6969/health   # times out
# Attachments: coreban-attachments.md section 8 (log line, private bucket, CORS, phone check)
```

### 15.8 `coredb` in CloudNativePG

`coredb` runs today in the Compose stack's `postgres` on `homelab`
([ADR-0010](https://github.com/ejsadiarin/coregateway/blob/main/docs/adr/0010-shared-database-runs-on-the-homelab.md),
[`coredb-local-postgres.md`](./archive/coredb-local-postgres.md)). It moves into a
CloudNativePG cluster **before** the services do (15.1–15.7), by dump and
restore. CORE is down from the move (step 6) until 15.7's **Verify** passes:
plan an hour.

The version: Postgres 18 or newer (corefinance's ids come from the built-in
`uuidv7()`), and the same major as the gateway's `pg_dump`
(`postgresql18-client` in `Dockerfile.coregateway-api`), which cannot back
up a newer server: raise the two together. No extension is needed, so the
stock image works. On 2026-11-15 the database was 14 MB.

**1. Namespace and secrets.** Create the namespace first, as
`apps/coregateway/namespace.yaml` (the manifest is in 15.2): everything here
lives in it. Then the secrets, as `apps/coregateway/coredb.sops.yaml`. The owner keeps the
name `neondb_owner`, so the dumps and every repo's `bootstrap.sql` work
unchanged. Give it a new password:

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: coredb-owner
  namespace: coregateway
type: kubernetes.io/basic-auth
stringData:
  username: neondb_owner
  password: <new owner password>
---
apiVersion: v1
kind: Secret
metadata:
  name: b2-cnpg
  namespace: coregateway
stringData:
  ACCESS_KEY_ID: <B2 keyID>              # the same key as Immich's
  ACCESS_SECRET_KEY: <B2 applicationKey>
```

**2. The cluster**, as `apps/coregateway/coredb.yaml`. Two instances, one
per node, each on its own node's disk:

```yaml
apiVersion: barmancloud.cnpg.io/v1
kind: ObjectStore
metadata:
  name: coredb-b2
  namespace: coregateway
spec:
  retentionPolicy: 30d
  configuration:
    destinationPath: s3://<B2_CLUSTER_BUCKET>/cnpg/coredb
    endpointURL: https://s3.<B2_REGION>.backblazeb2.com
    s3Credentials:
      accessKeyId: {name: b2-cnpg, key: ACCESS_KEY_ID}
      secretAccessKey: {name: b2-cnpg, key: ACCESS_SECRET_KEY}
    wal:
      compression: gzip
---
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: coredb
  namespace: coregateway
spec:
  instances: 2                       # 3 when zolt joins (section 20)
  imageName: ghcr.io/cloudnative-pg/postgresql:18.7-standard-trixie
  storage:
    storageClass: local-path-retain  # Postgres replicates itself; Longhorn would copy every write twice more
    size: 5Gi
  affinity:
    enablePodAntiAffinity: true
    topologyKey: kubernetes.io/hostname
    podAntiAffinityType: required    # never both on one node (the default, "preferred", allows it)
  bootstrap:
    initdb:                          # becomes `recovery` after the first backup (step 7)
      database: coredb
      owner: neondb_owner
      secret: {name: coredb-owner}
      dataChecksums: true
  managed:
    roles:
      - name: neondb_owner           # a superuser, as on Compose and on Neon
        ensure: present
        login: true
        superuser: true
        passwordSecret: {name: coredb-owner}
  plugins:
    - name: barman-cloud.cloudnative-pg.io
      isWALArchiver: true
      parameters:
        barmanObjectName: coredb-b2
        serverName: coredb
  resources:
    requests: {memory: 256Mi, cpu: 100m}
    limits: {memory: 1Gi}
---
apiVersion: postgresql.cnpg.io/v1
kind: ScheduledBackup
metadata:
  name: coredb-daily
  namespace: coregateway
spec:
  schedule: "0 30 19 * * *"          # 03:30 in Manila: six fields, seconds first, in UTC
  cluster: {name: coredb}
  method: plugin
  pluginConfiguration:
    name: barman-cloud.cloudnative-pg.io
```

Push, and wait for the cluster. If the primary landed on `homelab`, move it
(see "Keep the primary on `sirius`" below).

**3. PgBouncer in front**, as `apps/coregateway/coredb-pooler.yaml`. Every
service process keeps its own pool of up to 20 connections, so two gateway
pods, two `coreban-api` pods and the rest could pass Postgres's
`max_connections` (100) at once. PgBouncer takes all of them and shares a
few server connections between them, handing one out per transaction:

```yaml
apiVersion: postgresql.cnpg.io/v1
kind: Pooler
metadata:
  name: coredb-pooler-rw             # also the Service name the services connect to
  namespace: coregateway
spec:
  cluster: {name: coredb}            # immutable once created
  instances: 2
  type: rw                           # to the primary, wherever it is
  deploymentStrategy:                # replace in place: with one pod per node there is
    type: RollingUpdate              # no third node for the default's extra pod
    rollingUpdate: {maxSurge: 0, maxUnavailable: 1}
  pgbouncer:
    poolMode: transaction
    parameters:
      # pgx (every service's driver) prepares its statements; PgBouncer
      # 1.21+ keeps them across server connections in transaction mode.
      # 512 matches pgx's statement cache.
      max_prepared_statements: "512"
      max_client_conn: "500"         # every pod's pool, with room for a rollout's extra pods
      default_pool_size: "10"        # server connections per role, per PgBouncer pod
      max_db_connections: "40"       # per PgBouncer pod: 2 x 40, well under max_connections
  template:
    metadata:
      labels: {app: coredb-pooler}
    spec:
      containers: []
      affinity:
        podAntiAffinity:
          requiredDuringSchedulingIgnoredDuringExecution:   # one per node
            - topologyKey: kubernetes.io/hostname
              labelSelector:
                matchLabels: {app: coredb-pooler}
```

The operator does the authentication: it creates the role
`cnpg_pooler_pgbouncer` and a lookup function in the `postgres` database,
and PgBouncer checks each service's own password through them. The service
roles of step 4 need nothing extra.

What does not go through it, and why (15.2 has the URLs):

- **Migrations** (`MIGRATION_URL`): goose holds a session lock while it
  migrates.
- **The gateway's `pg_dump`** (`MIGRATION_URL`): one session for the whole
  dump.
- **`coreban-vault-worker`** (`DATABASE_DIRECT_URL`): its lock lasts as long
  as its connection.

The Compose stack keeps connecting directly until it is retired; it gets no
PgBouncer.

**4. The runtime roles.** Roles are not in a dump. Make four new passwords
(letters and digits only, 32 or more: they go into URLs), keep them for the
services' Secrets (15.2), and create the roles with them. From the laptop.
The block asks for each password without showing it and sends them to `psql`
on stdin, so they appear in no history, file or process list. Then it logs in
as each role through PgBouncer:

```sh
(
  export KUBECONFIG=~/.kube/homelab.yaml
  [ "$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')" = https://k3s.lab.ejsadiarin.com:6443 ] || { echo "STOP: wrong cluster"; exit 1; }
  ask() {
    printf '%s password (hidden): ' "$1"; read -rs v; echo
    printf '%s' "$v" | grep -qE '^[A-Za-z0-9]{32,}$' || { echo "STOP: letters and digits only, 32 or more"; exit 1; }
  }
  ask coregateway_role; gw=$v
  ask corefinance_role; cf=$v
  ask coredraw_role; cd=$v
  ask coreban_role; cb=$v
  P=$(kubectl -n coregateway get cluster coredb -o jsonpath='{.status.currentPrimary}')
  {
    printf "\\\\set gw '%s'\n\\\\set cf '%s'\n\\\\set cd '%s'\n\\\\set cb '%s'\n" "$gw" "$cf" "$cd" "$cb"
    cat <<'SQL'
SET log_min_error_statement = panic;
BEGIN;
CREATE ROLE coregateway_role LOGIN PASSWORD :'gw';
CREATE ROLE corefinance_role LOGIN PASSWORD :'cf';
CREATE ROLE coredraw_role LOGIN PASSWORD :'cd';
CREATE ROLE coreban_role LOGIN PASSWORD :'cb';
ALTER ROLE coregateway_role SET search_path = coregateway;
ALTER ROLE corefinance_role SET search_path = corefinance;
ALTER ROLE coredraw_role SET search_path = coredraw;
ALTER ROLE coreban_role SET search_path = coreban;
COMMIT;
SQL
  } | kubectl -n coregateway exec -i "$P" -c postgres -- psql -X -q -d coredb -v ON_ERROR_STOP=1 || { echo "STOP: creating the roles failed"; exit 1; }
  check() {
    printf '%s: ' "$1"
    printf '%s\n' "$2" | kubectl -n coregateway exec -i "$P" -c postgres -- sh -c 'read -r PGPASSWORD; export PGPASSWORD; psql -X -h coredb-pooler-rw -U "$1" -d coredb -Atc "show search_path"' sh "$1"
  }
  check coregateway_role "$gw"
  check corefinance_role "$cf"
  check coredraw_role "$cd"
  check coreban_role "$cb"
)
# coregateway_role: coregateway, and so on: each role's own schema
```

**5. A drill restore, while CORE still runs.** "Drill" is a practice run into
a throwaway database, `coredb_drill`; it has nothing to do with the `drill`
machine. The restore script (`scripts/coredb-restore.sh`) runs on `homelab`,
where the dumps are, and connects to the Compose database. A copy of it is
pointed at the cluster instead: `homelab` is a node, so it reaches
`coredb-rw`'s cluster address directly. Do not use `kubectl port-forward`
here: one reset connection closes the whole tunnel ("lost connection to
pod"), and the script opens several.

```sh
(
  [ "$(hostname)" = orion ] || { echo "STOP: this is not orion"; exit 1; }
  export KUBECONFIG=~/.kube/homelab.yaml
  [ "$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')" = https://k3s.lab.ejsadiarin.com:6443 ] || { echo "STOP: wrong cluster"; exit 1; }
  ip=$(kubectl -n coregateway get svc coredb-rw -o jsonpath='{.spec.clusterIP}')
  [ -n "$ip" ] || { echo "STOP: no address for coredb-rw"; exit 1; }
  printf 'neondb_owner password (hidden): '; read -rs pw; echo
  printf '%s\n' "$pw" | ssh homelab "ip=$ip; "'
    [ "$(hostname)" = homelab ] || { echo "STOP: this is not homelab"; exit 1; }
    read -r PGPASSWORD; export PGPASSWORD
    cd ~/personal/coregateway || exit 1
    s=$(mktemp) && sed "s/-h 127.0.0.1 -p 5433/-h $ip -p 5432/" scripts/coredb-restore.sh > "$s"
    [ "$(grep -c -- "-h $ip -p 5432" "$s")" = 2 ] && ! grep -q -- "-p 5433" "$s" || { echo "STOP: the script copy is not on the cluster"; rm -f "$s"; exit 1; }
    dump=$(ls -t ~/services/coregateway/backups/coredb-*.dump | head -1)
    bash "$s" "$dump" coredb_drill </dev/null; rc=$?
    rm -f "$s"
    [ "$rc" = 0 ] || { echo "FAILED (exit $rc)"; exit 1; }
    psql -X -h "$ip" -p 5432 -U neondb_owner -d postgres -c "drop database coredb_drill"
  '
)
```

The script compares every table's row count with the dump and fails loudly
if one differs.

**6. The move.** Ask the owner first: this stops CORE.

```sh
# homelab
[ "$(hostname)" = homelab ] || echo "STOP: this is not homelab"
cd ~/personal/coregateway
docker compose stop corefinance-api coredraw-api coreban-api coreban-journal coreban-vault-worker corefinance-cron-worker
```

Then **Back up now** on the backup page (`web` and the gateway still run, and
nothing else writes). Then stop the rest, on `homelab`:

```sh
docker compose stop web coregateway-api postgres
```

And restore that backup into the cluster, as in step 5 but on the real
database, from the laptop. It refuses a dump older than 15 minutes:

```sh
(
  [ "$(hostname)" = orion ] || { echo "STOP: this is not orion"; exit 1; }
  export KUBECONFIG=~/.kube/homelab.yaml
  [ "$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')" = https://k3s.lab.ejsadiarin.com:6443 ] || { echo "STOP: wrong cluster"; exit 1; }
  ip=$(kubectl -n coregateway get svc coredb-rw -o jsonpath='{.spec.clusterIP}')
  [ -n "$ip" ] || { echo "STOP: no address for coredb-rw"; exit 1; }
  printf 'neondb_owner password (hidden): '; read -rs pw; echo
  printf '%s\n' "$pw" | ssh homelab "ip=$ip; "'
    [ "$(hostname)" = homelab ] || { echo "STOP: this is not homelab"; exit 1; }
    read -r PGPASSWORD; export PGPASSWORD
    cd ~/personal/coregateway || exit 1
    s=$(mktemp) && sed "s/-h 127.0.0.1 -p 5433/-h $ip -p 5432/" scripts/coredb-restore.sh > "$s"
    [ "$(grep -c -- "-h $ip -p 5432" "$s")" = 2 ] && ! grep -q -- "-p 5433" "$s" || { echo "STOP: the script copy is not on the cluster"; rm -f "$s"; exit 1; }
    dump=$(ls -t ~/services/coregateway/backups/coredb-*.dump | head -1)
    [ -n "$(find "$dump" -mmin -15)" ] || { echo "STOP: the newest dump is over 15 minutes old: Back up now first"; rm -f "$s"; exit 1; }
    bash "$s" "$dump" coredb --replace </dev/null; rc=$?
    rm -f "$s"; exit "$rc"
  '
)
```

From here the Compose stack must stay down: `make stack-up` would start it
again on the old database, with a second copy of CORE taking writes.
coregateway's `AGENTS.md` forbids it since 2026-12-23. An agent session that
started before that still has the old "Redeploy after every push" rule in
memory: end it, or tell it, and run `git pull` on `homelab`.

**Rolling back**, until the cluster's services have taken writes:
`docker compose up -d` on `homelab`. The old database is untouched. After
that, restore a dump taken from the cluster into Compose first
([`coredb-local-postgres.md`](./archive/coredb-local-postgres.md) section 5 step 3).

**7. Backups.** Take the first base backup now rather than at 03:30, then
switch the manifest to its recovery form
([`homelab-backup-restore.md`](./homelab-backup-restore.md) section 2.2):

```sh
kubectl cnpg backup coredb -n coregateway --method plugin --plugin-name barman-cloud.cloudnative-pg.io
kubectl -n coregateway get backups.postgresql.cnpg.io     # phase completed
```

Keep `~/services/coregateway/pgdata` on `homelab` until the first restore
drill passes (order of work, step 9).

**Verify**

```sh
kubectl cnpg status coredb -n coregateway        # 2 instances streaming, primary on sirius, WAL archiving OK
P=$(kubectl -n coregateway get cluster coredb -o jsonpath='{.status.currentPrimary}')
kubectl -n coregateway exec "$P" -c postgres -- psql -d coredb -Atc '\du' | cut -d'|' -f1
#   neondb_owner, the four *_role roles, and cnpg_pooler_pgbouncer
kubectl -n coregateway get pooler coredb-pooler-rw -o jsonpath='{.status.image}{"\n"}'
#   pgbouncer 1.21 or newer (max_prepared_statements needs it)
kubectl -n coregateway get pods -l cnpg.io/poolerName=coredb-pooler-rw -o wide
#   two Running, one on each node
# Through the pooler, as a service role (one connection, so a port-forward is fine):
kubectl -n coregateway port-forward svc/coredb-pooler-rw 5435:5432 &
read -rs PGPASSWORD && export PGPASSWORD     # coreban_role's password from step 4
psql -h 127.0.0.1 -p 5435 -U coreban_role -d coredb -Atc 'show search_path'
#   coreban: the role's own setting, applied through the pooler
unset PGPASSWORD; kill %1
```

Then go on to 15.1.

#### Placement

What two instances buy today, and what they do not:

| Event | With one instance on `sirius` | With two |
|---|---|---|
| `homelab` lost | No effect | No effect if the primary is on `sirius`; if it was on `homelab`, CloudNativePG promotes `sirius`'s replica by itself |
| `sirius` lost | Database down | Database down as well: with the API gone and no other instance reachable, a primary on `homelab` shuts itself down within about 30 s (CloudNativePG's primary isolation check, on by default since 1.27). Nothing can promote without the API either |
| A disk dies | Restore from B2 | A second live copy, seconds behind, on the other node |
| `zolt` joins | Must be rebuilt for HA | Raise `instances` to 3: automatic failover, no new design |

Keep the primary on `sirius`. It makes resetting `homelab` (section 20) a
non-event for the database. If a failover moves it, move it back when
`sirius` is healthy:

```sh
kubectl cnpg status coredb -n coregateway                # which instance is primary, and on which node
kubectl cnpg promote coredb <instance on sirius> -n coregateway
```

Leave the isolation check on. Turning it off would let a cut-off primary keep
accepting writes, the split-brain it exists to prevent.

---

## 16. Moving the Compose apps

What runs on `homelab`'s Compose besides the coregateway stack (section 15)
and Immich (its own guide) moves here: ntfy (16.1), Glance (16.2), BentoPDF
(16.3) and Gitea (16.4). Then 16.5 empties Compose: Traefik stops, `*.local`
goes, and the old copies of the data are deleted.

### 16.1 The recipe, and ntfy

The recipe for any Compose service, using ntfy as the worked case because
coreban depends on it.

1. **Inventory** from the compose file: image and tag, ports, bind mounts and
   named volumes (which hold state), environment, anything on the host it
   touches.
2. **Translate**: bind mount with state → claim on `longhorn`; config file →
   ConfigMap; secret environment → `.sops.yaml` Secret; Traefik labels →
   `HTTPRoute` on the internal Gateway.
3. **Stop, copy, start**: stop the Compose service so the data is quiet, copy
   it into the claim, start the pod.
4. **Cut over**: confirm on the new `lab` name, then remove the Compose
   service. Keep the old directory until a backup of the new volume exists.

ntfy has two bind mounts: `./cache` (empty: messages were only kept in memory)
and `./etc`, with `server.yml` and **`user.db`, the accounts, tokens and access
rules**. Only `user.db` is copied.

The manifests are in [`apps/ntfy/`](../apps/ntfy/). What differs from Compose:

- **2.11 to 2.38.4.** `user.db` migrates by itself at the first start.
  Rehearsed on 2026-12-25 with made-up accounts: passwords, tokens and access
  rules all worked afterwards. The copy on `homelab` stays at the old schema,
  so it is the way back.
- **Messages are kept on the volume**, so they survive a restart.
- **The pod waits for `user.db`** (`wait-for-accounts`): on an empty volume ntfy
  would start with no accounts and refuse everyone.
- **It listens on 2586**, not 80, as a non-root user. The Service is still on
  80; network policies use the pod's port.
- **The route has no time limit**: phones hold one request open to listen.

**1. Push the manifests.** The pod stays at `Init:0/1`, waiting. After ten
minutes the Deployment reports `exceeded its progress deadline`, and the
`rollout status` in step 2 repeats it. Harmless: look at the pod instead.

**2. Copy the accounts** (the owner, on `orion`). ntfy is down from here until
the pod is ready, about a minute:

```sh
(
  export KUBECONFIG=~/.kube/homelab.yaml
  [ "$(hostname)" = orion ] || { echo "STOP: run this on orion"; exit 1; }
  [ "$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')" = https://k3s.lab.ejsadiarin.com:6443 ] || { echo "STOP: wrong cluster"; exit 1; }
  pod=$(kubectl -n ntfy get pod -l app=ntfy -o jsonpath='{.items[0].metadata.name}')
  [ "$(kubectl -n ntfy get pod "$pod" -o jsonpath='{.status.initContainerStatuses[0].state.running.startedAt}')" ] || { echo "STOP: the pod is not waiting for user.db"; exit 1; }
  ssh homelab 'cd ~/services/ntfy && docker compose stop' || exit 1
  want=$(ssh homelab 'sha256sum < ~/services/ntfy/etc/user.db')
  # One command writes and prints the checksum: a lone `cat > file` that prints
  # nothing wrote 0 bytes when its input came through ssh.
  got=$(ssh homelab 'cat ~/services/ntfy/etc/user.db' |
    kubectl -n ntfy exec -i "$pod" -c wait-for-accounts -- sh -c 'cat > /var/lib/ntfy/user.db.new && sha256sum < /var/lib/ntfy/user.db.new')
  [ -n "$want" ] && [ "$want" = "$got" ] || { echo "STOP: the copy differs. Go back: ssh homelab 'cd ~/services/ntfy && docker compose start'"; exit 1; }
  kubectl -n ntfy exec "$pod" -c wait-for-accounts -- mv /var/lib/ntfy/user.db.new /var/lib/ntfy/user.db
  kubectl -n ntfy rollout status deploy/ntfy --timeout=2m
  curl -s https://ntfy.lab.ejsadiarin.com/v1/health; echo
)
```

**3. Move what sends to it.**

- `apps/coregateway/coreban-api.yaml`: `NTFY_URL` becomes
  `http://ntfy.ntfy.svc.cluster.local`; delete `hostAliases`.
- `network-policies/coreban-api.yaml`: the rule for the nodes becomes one for
  the pods with `app: ntfy` in the namespace `ntfy`, port 2586.
- On `sirius`, `/etc/backup-check/env`: `NTFY_URL=https://ntfy.lab.ejsadiarin.com`,
  and delete `NTFY_RESOLVE`. Since 2026-12-29 `sudo backup-credentials check` writes
  this file, and asks only for what is missing.
- On the phone: the ntfy app's server becomes `https://ntfy.lab.ejsadiarin.com`,
  same user, and the topics are subscribed again. Tailscale must be on.
- The failure alert of the nightly jobs (`backup-alert`) uses the same address. On a
  machine without the check's token it posts to the topic `backups`.

**4. Remove the Compose container**, once the Verify below passes and
`ntfy-data` has a Longhorn backup: `docker compose down` in `~/services/ntfy` on
`homelab`. Done on 2026-12-25; the folder stays until section 16.5.

**Going back:** `docker compose up -d` in `~/services/ntfy` on `homelab`, then
revert step 3's commit and its addresses. `user.db` there is the one from the
day of the move.

**Verify**

```sh
kubectl -n ntfy exec deploy/ntfy -- ntfy access           # the same users and rules as before
# A reminder set a minute ahead in CORE arrives on the phone.
# A stream stays open for over two minutes (the owner's password is asked for):
curl -sN -m 130 -u <user> https://ntfy.lab.ejsadiarin.com/coreban-test/json
```

Anonymous users may write to the topic `backups`: `backup-alert` on `homelab`, which
has no token, uses it. Keep the rule while a backup job runs there.

### 16.2 Glance

Done 2026-12-28. For another app, start from [`templates/app`](./templates/app/README.md).
A new app is always the same four things:

| Step | What |
|---|---|
| 1 | A folder `apps/<name>/` with the manifests: Namespace, Deployment, Service, `HTTPRoute` |
| 2 | A `kustomization.yaml` in it that lists them |
| 3 | The folder's name in `apps/kustomization.yaml`. Without this line, Flux ignores the folder |
| 4 | Commit and push. Flux reads `main` and applies it within a minute or two |

DNS, the certificate and the Gateway already cover every `*.lab` name.

The files below were tested on 2026-12-27: `flux build`, a server dry run, and
the image run with the same limits. Tag `v0.8.4` is the image Compose runs
(same digest).

**1. The config**, `apps/glance/glance.yml`. This copies the old one, changes the
monitored sites to those that run here, and drops the Stats page, which showed
Beszel:

```sh
# orion, in core-infra
mkdir -p apps/glance
{ sed -n '1,64p' glance/config/glance.yml
cat <<'EOF'
              - title: CORE
                url: https://core.lab.ejsadiarin.com
              - title: Immich
                url: https://immich.lab.ejsadiarin.com
                icon: di:immich
              - title: Gitea
                url: https://gitea.lab.ejsadiarin.com
                icon: di:gitea
              - title: Ntfy
                url: https://ntfy.lab.ejsadiarin.com
                icon: di:ntfy
              - title: Hubble
                url: https://hubble.lab.ejsadiarin.com
                icon: di:cilium

EOF
sed -n '102,/^  - name: Stats/p' glance/config/glance.yml | sed '$d'
} > apps/glance/glance.yml
```

It holds no secrets. If a widget ever needs a token, put it in a sops Secret and
pass it with `envFrom`; Glance reads `${NAME}` from its environment.

**2. The list**, `apps/glance/kustomization.yaml`:

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - glance.yaml
configMapGenerator:                 # makes a ConfigMap from glance.yml; a changed file restarts the pod
  - name: glance
    namespace: glance
    files: [glance.yml]
```

**3. The workload**, `apps/glance/glance.yaml`:

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: glance
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: glance
  namespace: glance
spec:
  replicas: 1
  selector:
    matchLabels: {app: glance}
  template:
    metadata:
      labels: {app: glance}
    spec:
      securityContext: {runAsNonRoot: true, runAsUser: 1000, runAsGroup: 1000}
      containers:
        - name: glance
          image: glanceapp/glance:v0.8.4
          env: [{name: TZ, value: Asia/Manila}]
          ports: [{containerPort: 8080}]
          readinessProbe:
            tcpSocket: {port: 8080}
          resources:
            requests: {cpu: 10m, memory: 32Mi}
            limits: {memory: 256Mi}
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities: {drop: [ALL]}
          volumeMounts:
            - {name: config, mountPath: /app/config, readOnly: true}
      volumes:
        - name: config
          configMap: {name: glance}
---
apiVersion: v1
kind: Service
metadata:
  name: glance
  namespace: glance
spec:
  selector: {app: glance}
  ports: [{port: 80, targetPort: 8080}]
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: glance
  namespace: glance
spec:
  parentRefs: [{name: internal, namespace: gateway, sectionName: https}]
  hostnames: [glance.lab.ejsadiarin.com]
  rules:
    - backendRefs: [{name: glance, port: 80}]
```

**4. Turn it on**: add `  - glance` to `resources` in `apps/kustomization.yaml`.

**5. Test, then push:**

```sh
flux build kustomization apps --path ./apps --kustomization-file ./clusters/homelab/apps.yaml --dry-run >/dev/null && echo BUILD OK
kubectl apply --dry-run=client -k apps/glance      # five lines; a server dry run fails until the namespace exists
git add apps/glance apps/kustomization.yaml && git commit -m "feat(glance): run it on the cluster" && git push
```

**Verify**

```sh
flux reconcile kustomization apps --with-source             # don't wait for the next check
kubectl -n glance get pods                                  # 1/1 Running
curl -sI https://glance.lab.ejsadiarin.com | head -1        # 200
```

In the browser, the monitor shows all five sites as OK. Then stop the old one,
on `homelab`: `cd ~/services/glance && docker compose stop`. Section 16.5 removes it.

To change the config later, edit `glance.yml`, commit and push: the ConfigMap
gets a new name, so the pod restarts by itself. To undo any change, `git revert`
and push. Removing the line from `apps/kustomization.yaml` removes the app.

### 16.3 BentoPDF

Done 2026-12-28; two PDFs merged in the browser.

The same steps. It works on PDFs in the browser: no config, no volume, no
secrets. The digest is the image Compose runs.

`apps/bentopdf/kustomization.yaml`:

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - bentopdf.yaml
```

`apps/bentopdf/bentopdf.yaml`:

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: bentopdf
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: bentopdf
  namespace: bentopdf
spec:
  replicas: 1
  selector:
    matchLabels: {app: bentopdf}
  template:
    metadata:
      labels: {app: bentopdf}
    spec:
      securityContext: {runAsNonRoot: true, runAsUser: 101, runAsGroup: 101}
      containers:
        - name: bentopdf
          image: ghcr.io/alam00000/bentopdf@sha256:c3729000f885059680cee9d49df50b21410cf80896be06f7e070de8f85a37816
          ports: [{containerPort: 8080}]
          readinessProbe:
            tcpSocket: {port: 8080}
          resources:
            requests: {cpu: 10m, memory: 32Mi}
            limits: {memory: 256Mi}
          securityContext:
            allowPrivilegeEscalation: false
            capabilities: {drop: [ALL]}
---
apiVersion: v1
kind: Service
metadata:
  name: bentopdf
  namespace: bentopdf
spec:
  selector: {app: bentopdf}
  ports: [{port: 80, targetPort: 8080}]
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: bentopdf
  namespace: bentopdf
spec:
  parentRefs: [{name: internal, namespace: gateway, sectionName: https}]
  hostnames: [bentopdf.lab.ejsadiarin.com]
  rules:
    - backendRefs: [{name: bentopdf, port: 80}]
```

Then `  - bentopdf` in `apps/kustomization.yaml`, and 16.2's test, push and Verify
with `bentopdf` in place of `glance` (the client dry run prints four lines).

In the browser, merge two small PDFs. Then stop the old one, on `homelab`:
`cd ~/services/bentopdf && docker compose stop`.

### 16.4 Gitea

**Done 2026-12-26.** What runs is in [`apps/gitea`](../apps/gitea). It differs
from the manifests below in two ways. The database is on `local-path-retain`, on
`sirius`, **not on Longhorn**: a Longhorn system restore would bring back the claim
`gitea-db-1`, and the new database could not create its own. And its password is
in Git, encrypted (`gitea-db-owner`), because a recovery needs a known one. The
files were copied by a pod on `homelab` that mounted the old folder read-only,
and compared one by one: 2,470 files, 111 tables, 6 repositories, all the same.
The old containers are stopped with restart `no`, and their data stays until 16.5.

Today: `gitea/gitea:1.23.4` with its own `postgres:14` (`gitea-db`), at
`gitea.local.ejsadiarin.com`, and SSH on `homelab`'s port 2221. On
2026-12-13, `~/services/gitea/data` held 3.5 GB (repositories, `app.ini`,
the SSH host keys) and `~/services/gitea/gitea-db` 75 MB. It has no push
mirrors and no webhooks (checked 2026-12-12), so nothing outside notices
the move. Actions is on, with no runner.

| Today | In the cluster |
|---|---|
| `./data` bind mount | Longhorn claim `gitea-data`, 10 Gi |
| `postgres:14` container | CloudNativePG cluster `gitea-db`: one instance, Postgres 18, on Longhorn, backed up to B2 like `coredb` |
| `gitea.local…` through Traefik | `gitea.lab.ejsadiarin.com` on the `internal` Gateway |
| SSH on `homelab:2221` | Its own fixed address `172.31.255.2`, port 22, advertised to the tailnet like the Gateway's, named `gitea-ssh.lab.ejsadiarin.com` |

- **The same Gitea image.** The move changes where it runs, not its
  version. Upgrade afterwards, on its own.
- **One database instance.** Nothing else depends on Gitea, and Longhorn
  keeps both volumes on both nodes. If a node dies, Gitea's pod moves by
  itself (section 10.2's `nodeDownPodDeletionPolicy`). The database's pod
  belongs to CloudNativePG, not to a Deployment: if it stays
  `Terminating` on the dead node, delete it with `--force` and it starts
  on the other.
- **Postgres 18 from a 14 dump.** `pg_restore` 18 reads it; Gitea supports
  Postgres 12 and newer. The Compose copy stays untouched for rollback.
- **SSH over the tailnet.** `gitea.lab` resolves to the `internal`
  Gateway, which carries HTTP only, so SSH gets its own `LoadBalancer`
  address, which the nodes already advertise (section 13.2), and its own
  exact DNS record. Section 13.1's grant allows `tcp:22` to it, and only
  that.

**Before you start.** Two Longhorn copies of 12 Gi need room on `homelab`,
which has little until its old Immich library is deleted
([`immich-migration.md`](./immich-migration.md), "Decommission Compose",
step 4; section 10.2). In the Longhorn UI under **Node**, `homelab` must
have at least 15 GB schedulable. Ask the owner first: Gitea is down from
step 2 to the Verify.

**1. Manifests**, in `apps/gitea/`. The B2 Secret is a copy of `coredb`'s
(15.8 step 1) in this namespace, `apps/gitea/b2-cnpg.sops.yaml`, with
`namespace: gitea`. Then `apps/gitea/gitea.yaml`, with the Deployment at
**`replicas: 0`** for now, so Gitea doesn't set up a new, empty install
before the data is in:

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: gitea
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: gitea-data
  namespace: gitea
spec:
  accessModes: [ReadWriteOnce]
  resources: {requests: {storage: 10Gi}}     # longhorn by default
---
apiVersion: barmancloud.cnpg.io/v1
kind: ObjectStore
metadata:
  name: gitea-b2
  namespace: gitea
spec:
  retentionPolicy: 30d
  configuration:
    destinationPath: s3://<B2_CLUSTER_BUCKET>/cnpg/gitea
    endpointURL: https://s3.<B2_REGION>.backblazeb2.com
    s3Credentials:
      accessKeyId: {name: b2-cnpg, key: ACCESS_KEY_ID}
      secretAccessKey: {name: b2-cnpg, key: ACCESS_SECRET_KEY}
    wal:
      compression: gzip
---
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: gitea-db
  namespace: gitea
spec:
  instances: 1
  imageName: ghcr.io/cloudnative-pg/postgresql:18.7-standard-trixie   # coredb's
  storage:
    storageClass: longhorn           # one instance: Longhorn's second copy lets it start on the other node
    size: 2Gi
  bootstrap:
    initdb:                          # becomes `recovery` after the first backup (step 5)
      database: gitea
      owner: gitea                   # the operator puts its password in the Secret gitea-db-app
  plugins:
    - name: barman-cloud.cloudnative-pg.io
      isWALArchiver: true
      parameters:
        barmanObjectName: gitea-b2
        serverName: gitea-db
  resources:
    requests: {memory: 128Mi, cpu: 50m}
    limits: {memory: 512Mi}
---
apiVersion: postgresql.cnpg.io/v1
kind: ScheduledBackup
metadata:
  name: gitea-db-daily
  namespace: gitea
spec:
  schedule: "0 45 3 * * *"           # after coredb's
  cluster: {name: gitea-db}
  method: plugin
  pluginConfiguration:
    name: barman-cloud.cloudnative-pg.io
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: gitea
  namespace: gitea
spec:
  replicas: 0                        # 1 in step 4, once the data is in
  strategy: {type: Recreate}         # one writer on a ReadWriteOnce volume
  selector:
    matchLabels: {app: gitea}
  template:
    metadata:
      labels: {app: gitea}
    spec:
      containers:
        - name: gitea
          image: gitea/gitea:1.23.4
          env:
            - {name: USER_UID, value: "1000"}
            - {name: USER_GID, value: "1000"}
            - {name: TZ, value: Asia/Manila}
            - {name: GITEA__database__DB_TYPE, value: postgres}
            - {name: GITEA__database__HOST, value: "gitea-db-rw:5432"}
            - {name: GITEA__database__NAME, value: gitea}
            - name: GITEA__database__USER
              valueFrom: {secretKeyRef: {name: gitea-db-app, key: username}}
            - name: GITEA__database__PASSWD
              valueFrom: {secretKeyRef: {name: gitea-db-app, key: password}}
            - {name: GITEA__server__ROOT_URL, value: "https://gitea.lab.ejsadiarin.com/"}
            - {name: GITEA__server__SSH_DOMAIN, value: gitea-ssh.lab.ejsadiarin.com}
            - {name: GITEA__server__SSH_PORT, value: "22"}   # shown in clone URLs; sshd listens on 22 in the container
            - {name: GITEA__actions__ENABLED, value: "true"}
          ports:
            - {name: http, containerPort: 3000}
            - {name: ssh, containerPort: 22}
          readinessProbe:
            httpGet: {path: /api/healthz, port: 3000}
            periodSeconds: 10
          resources:
            requests: {cpu: 50m, memory: 256Mi}
            limits: {memory: 1Gi}
          volumeMounts:
            - {name: data, mountPath: /data}
      volumes:
        - name: data
          persistentVolumeClaim: {claimName: gitea-data}
---
apiVersion: v1
kind: Service
metadata:
  name: gitea
  namespace: gitea
spec:
  selector: {app: gitea}
  ports: [{name: http, port: 3000, targetPort: 3000}]
---
apiVersion: v1
kind: Service
metadata:
  name: gitea-ssh
  namespace: gitea
  annotations:
    lbipam.cilium.io/ips: "172.31.255.2"       # advertised by the nodes (section 13.2)
    service.cilium.io/type: LoadBalancer       # no NodePort on the LAN (section 12)
spec:
  type: LoadBalancer
  selector: {app: gitea}
  ports: [{name: ssh, port: 22, targetPort: 22}]
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: gitea
  namespace: gitea
spec:
  parentRefs: [{name: internal, namespace: gateway, sectionName: https}]
  hostnames: [gitea.lab.ejsadiarin.com]
  rules:
    - backendRefs: [{name: gitea, port: 3000}]
      timeouts: {request: 600s}      # a large push or clone over HTTPS
```

Push, then:

```sh
kubectl -n gitea get cluster gitea-db -w        # "Cluster in healthy state"
kubectl -n gitea get pvc gitea-data             # Bound
kubectl -n gitea get svc gitea-ssh             # EXTERNAL-IP 172.31.255.2
```

In Cloudflare DNS: `gitea-ssh.lab` → `A` → `172.31.255.2`, **DNS only**.
The exact record wins over the `*.lab` wildcard.

**2. Stop Gitea and take its data.** The `pg_dump` runs with the
container's own settings, so no credential is typed:

```sh
# homelab
[ "$(hostname)" = homelab ] || echo "STOP: this is not homelab"
cd ~/services/gitea
docker compose stop server                      # the database keeps running for the dump
docker exec gitea-db sh -c 'pg_dump -Fc -U "$POSTGRES_USER" "$POSTGRES_DB"' > ~/gitea-db.dump
docker exec gitea-db sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Atc "select count(*) from pg_tables where schemaname = current_schema()"'   # note the number
docker compose stop db
sudo tar -C ~/services/gitea/data --numeric-owner -cpf ~/gitea-data.tar .
sudo chown "$USER" ~/gitea-data.tar && chmod 600 ~/gitea-data.tar ~/gitea-db.dump   # app.ini's secrets, the SSH host keys
ls -l ~/gitea-db.dump ~/gitea-data.tar          # both owned by you, mode 600; the tar about 3.5 GB
```

**3. Load them into the cluster**, from the laptop:

```sh
P=$(kubectl -n gitea get cluster gitea-db -o jsonpath='{.status.currentPrimary}')
ssh homelab 'cat ~/gitea-db.dump' | kubectl -n gitea exec -i "$P" -c postgres -- \
  pg_restore --no-owner --no-acl --role=gitea -d gitea --exit-on-error
echo "exit=$?"                                  # exit=0
kubectl -n gitea exec "$P" -c postgres -- psql -d gitea -Atc \
  "select count(*) from pg_tables where schemaname='public' and tableowner='gitea'"   # the number from step 2

kubectl -n gitea run copy --image=debian:trixie-slim --restart=Never --overrides='
{"spec":{"containers":[{"name":"copy","image":"debian:trixie-slim","command":["sleep","3600"],
 "volumeMounts":[{"name":"d","mountPath":"/data"}]}],
 "volumes":[{"name":"d","persistentVolumeClaim":{"claimName":"gitea-data"}}]}}'
kubectl -n gitea wait --for=condition=Ready pod/copy
ssh homelab 'cat ~/gitea-data.tar' | kubectl -n gitea exec -i copy -- tar -C /data --numeric-owner -xpf -
kubectl -n gitea exec copy -- sh -c 'du -sh /data; ls /data'   # about 3.5G; git gitea ssh
kubectl -n gitea delete pod copy
```

`--role=gitea` makes the cluster's `gitea` role own what the dump creates,
whatever the old role was called. `debian` has GNU `tar`, which keeps the
files' numeric owners (`root` and `1000`).

**4. Start it.** Set `replicas: 1` in `apps/gitea/gitea.yaml` and push.
On start, Gitea writes the cluster's database settings into its `app.ini`.

```sh
flux reconcile kustomization apps --with-source
kubectl -n gitea rollout status deploy/gitea
kubectl -n gitea logs deploy/gitea | grep -i -E 'error|fatal' | head   # nothing
kubectl -n gitea exec deploy/gitea -- su git -c 'gitea doctor check'  # no [E] lines
```

**Rolling back**, until anyone pushes to the new Gitea: scale it to 0 in
Git, then `cd ~/services/gitea && docker compose start` on `homelab`. After
a push, the new one has commits the old lacks.

**5. Backups.** Take the first base backup, then switch `gitea-db` to its
recovery form, as for `coredb`
([`homelab-backup-restore.md`](./homelab-backup-restore.md) section 2.2,
with `barmanObjectName: gitea-b2` and `serverName: gitea-db`):

```sh
kubectl cnpg backup gitea-db -n gitea --method plugin --plugin-name barman-cloud.cloudnative-pg.io
kubectl -n gitea get backups.postgresql.cnpg.io   # phase completed
```

`gitea-data` is in Longhorn's nightly backup like every volume.

**6. Clients.** Point each clone's remote at the new names (on each
machine with clones):

```sh
git remote -v                                   # in a clone: which use gitea.local
git remote set-url origin git@gitea-ssh.lab.ejsadiarin.com:<owner>/<repo>.git
```

The host key is the old one (it came with the data), under a new name, so
the first `ssh` asks to trust it. Compare its fingerprint with the old
entry first: `ssh-keygen -lF '[gitea.local.ejsadiarin.com]:2221'`.

Then delete the copies on `homelab`:
`rm ~/gitea-db.dump ~/gitea-data.tar`. The Compose data stays until 16.5.

**Verify**

```sh
curl -sI https://gitea.lab.ejsadiarin.com | head -1                 # 200
curl -s https://gitea.lab.ejsadiarin.com/api/healthz | head -c 40   # {"status":"pass"…
dig +short gitea-ssh.lab.ejsadiarin.com                             # 172.31.255.2
ssh -T git@gitea-ssh.lab.ejsadiarin.com     # "Hi there, <user>! You've successfully authenticated…"
git ls-remote git@gitea-ssh.lab.ejsadiarin.com:<owner>/<repo>.git | head -1   # a commit hash
```

In the browser, log in: your repositories, issues and settings are there.

### 16.5 Empty `homelab`'s Compose

The last Compose step. When it is done, nothing on `homelab` runs outside
k3s, `*.local` is gone, and the old copies of the moved data are deleted.

**Before you start**, every one of these:

- the coregateway stack has run on the cluster since 15.8 step 6, and its
  Compose services are stopped;
- ntfy, Glance, BentoPDF and Gitea (16.1–16.4) each passed their Verify;
- Immich's "Decommission Compose"
  ([`immich-migration.md`](./immich-migration.md)) is done;
- the first full restore drill passed (order of work, step 9), and the
  backup check (`homelab-backup-restore.md` section 2.3) reports the
  cluster's backups fresh, including `gitea-db` and `gitea-data`.

Ask the owner first: steps 3 and 4 delete data.

**1. What is left.**

```sh
# homelab
[ "$(hostname)" = homelab ] || echo "STOP: this is not homelab"
docker ps --format '{{.Names}}'                 # traefik, and aurelith (the owner's game): ask where it goes first
docker compose ls -a                            # traefik running; the others exited or absent
```

Anything else still running is a service this guide doesn't know about:
stop and ask the owner.

**2. Stop Traefik, and remove the stopped stacks' containers.** `down`
without `-v` keeps every named volume and bind-mounted folder:

```sh
cd ~/services/traefik && docker compose down
for d in glance bentopdf gitea; do (cd ~/services/$d && docker compose down); done
cd ~/personal/coregateway && docker compose down
```

Then in Cloudflare DNS, delete the `*.local` record (section 13.3).
`homelab`'s ports 80 and 443 are free from now on.

**3. Delete the old data.** Each one has a newer copy in the cluster and in
B2:

| On `homelab` | Its copy now |
|---|---|
| `~/services/coregateway/pgdata` | `coredb` (CloudNativePG, B2) |
| `~/services/coregateway/backups` | The `coregateway-backups` volume (15.3) |
| `~/services/gitea/data`, `gitea-db`, `backups` | `gitea-data`, `gitea-db` (16.4) |
| `~/services/ntfy/etc/user.db` | `ntfy-data` (16.1) |

```sh
[ "$(hostname)" = homelab ] || echo "STOP: this is not homelab"
sudo rm -rf ~/services/coregateway/pgdata ~/services/coregateway/backups \
  ~/services/gitea/data ~/services/gitea/gitea-db ~/services/gitea/backups \
  ~/services/ntfy/etc/user.db
docker volume ls                                # leftovers of the stacks above: remove each, after a look
```

The Compose files and Traefik's `acme.json` stay in `core-infra`'s checkout:
they are the way back to Compose. In `core-infra`, add a note to each moved
app's Compose folder that it is retired, with the section that moved it.

**4. restic.** `backup-settings` on `homelab` exists only for Compose, and it
stops as soon as one of its folders is gone, so it ends with this step. Run it
once more by hand before step 3 (`backup-settings`: `BACKUP OK`), then delete
`homelab`'s `settings` line from `scripts/backup-check/jobs`, push, and take the job off:

```sh
scripts/,backup-install homelab sirius   # orion: homelab's jobs go; sirius's check stops expecting them
```

Its old snapshots stay in the repository. If something on `homelab` still needs a
nightly copy, keep the line and list only those paths. Nothing else in the
backups names `homelab`.

**5. Docker stays installed** on `homelab`, with nothing running and
nothing restarting at boot: `scripts/coredb-restore.sh` runs `pg_restore`
in a container. Section 6's notes on Docker beside Cilium still apply.

**6. The redeploy rule.** Done 2026-12-24: coregateway's `AGENTS.md` says to
deploy through this repository and Flux, and forbids `make stack-up` on
`homelab`. Check that no agent's memory still says otherwise.

**Verify**

```sh
ssh homelab 'docker ps -q | wc -l'                         # 0
ssh homelab 'docker compose ls -a -q | wc -l'              # 0
dig +short anything.local.ejsadiarin.com                   # nothing
ssh homelab 'df -h /'                                       # the freed space
kubectl get pods -A | grep -v -E 'Running|Completed'        # only the header
```

Then `homelab` is a k3s node and nothing else, ready for section 20.

---

## 17. Observability

- **Hubble UI** at `hubble.lab.ejsadiarin.com` for live flows and policy
  verdicts. CLI: `cilium hubble port-forward &` then `hubble observe`.
- **victoria-metrics-k8s-stack** for metrics, logs, dashboards and alerts:
  one chart and an operator. The pieces are:
  - vmagent scrapes the nodes, pods and control plane;
  - VMSingle stores metrics and answers PromQL;
  - vlagent tails every pod's log on every node;
  - VLSingle (VictoriaLogs) stores the logs;
  - VMAlert runs the kube-prometheus alert rules (about 200);
  - Alertmanager sends what fires to ntfy;
  - Grafana shows both.

**Why not kube-prometheus-stack.** Dashboards, alert rules and PromQL are
the same; VictoriaMetrics needs roughly half to a third of the RAM and disk.
On a 3-node homelab the whole stack, logs included, measured about 1.3 GiB
an hour after install, and Grafana was the largest single piece. Loki would
add object storage and more memory for the same logs. What you learn
carries to Prometheus at work. The operator reads the same
`ServiceMonitor`, `PodMonitor` and `PrometheusRule` objects and converts
them, and every query is PromQL.

### 17.1 Before the chart

**Control-plane metrics** are already exposed by section 4's
`config.yaml`:
- `etcd-expose-metrics` serves etcd's metrics on plain HTTP, port 2381;
- the `bind-address` arguments put the controller manager (10257) and the
  scheduler (10259) on the node's address.

Nothing else is needed on k3s.

**Prometheus Operator CRDs.** Cilium, cert-manager, Longhorn and
CloudNativePG create `ServiceMonitor` or `PodMonitor` objects when their
`serviceMonitor`/`monitoring` values are on, and those kinds come from the
Prometheus Operator, not from this chart. Install only the CRDs; the
VictoriaMetrics operator turns each object into its own kind. It's the
`prometheus-crds` row in section 9.

**Storage.** Metrics and logs can be lost without harm, and they are
written all the time. So they go on `local-path` (section 10.1): one copy,
on the node, no Longhorn replica traffic, no nightly backup, deleted with
the claim. Pin them to `sirius`, which has the room. Grafana's small volume
(users and preferences; dashboards come from the chart) is on `local-path` too: on
Longhorn, a restore would bring back its claim next to the new one.

### 17.2 The HelmRelease

Done 2026-12-29: [`infrastructure/monitoring`](../infrastructure/monitoring/release.yaml),
with `releaseName: vmks` so the names below are predictable.

| Choice | Why |
|---|---|
| Its own Flux Kustomization, `clusters/homelab/monitoring.yaml` | In `infra-controllers`, a broken chart would hold up every deploy of CORE |
| Not in `clusters/drill` | A drill would scrape production and ping its dead-man check |
| The control plane is found by the server's label (`VMNodeScrape`) | No node address in a public repository, and a new server needs no change. The chart's own three scrapes are off: without a Service they match every pod |
| CORE's logs are not collected, except the pods listed in `excludeFilter` | They can hold the names of journal files (`AGENTS.md`). A new pod stays out until it is listed. Read the others with `kubectl logs` |
| Each control-plane scrape keeps only its own metrics (`metricRelabelConfigs`, since 2026-12-30) | k3s is one process, so the API server's, scheduler's, controller-manager's and kubelet's ports on a server all return the same metrics: about 275,000 of 427,000 series were copies. Large API server histograms that no rule or dashboard reads are dropped too. **A new rule or dashboard without data: check these lists first** |

Grafana: <https://grafana.lab.ejsadiarin.com>, user `admin`. The password, on `orion`:

```sh
sops -d --extract '["data"]["admin-password"]' infrastructure/monitoring/grafana-admin.sops.yaml | base64 -d; echo
```

Grafana has its own login, but it still stays off the public Gateway.

cert-manager, Longhorn and CloudNativePG (its operator, every database and pooler) are
scraped from [`platform-scrapes.yaml`](../infrastructure/monitoring/platform-scrapes.yaml),
not through switches in their charts: nothing of theirs changes or restarts, and the drill
stays without them. Longhorn's chart has its own network policy on its managers, so that
file also opens their metrics port to vmagent.

Still to do: Cilium, on its own, because changing its values restarts the network's agents.

**Network policies block scrapes without an error.** A namespace with a
default-deny policy (section 15.7) drops vmagent's requests, and its
targets just stay down. Each such namespace needs an ingress rule from
pods labelled `app.kubernetes.io/name: vmagent` in `monitoring` to its
metrics port, for example CloudNativePG's 9187.

### 17.3 Alerts to ntfy, and a dead-man check

**What tells you what:**

| Where | Name | Who sends | What it means |
|---|---|---|---|
| ntfy | `alerts` | Alertmanager | A warning or a critical alert from the cluster, and later its "resolved". Level `info` stays in Grafana. `SSDHot` (above 80 °C for 10 minutes) and `SSDTooHot` (above 90 °C for 5 minutes, high priority) are ours: [`ssd-alerts.yaml`](../infrastructure/monitoring/ssd-alerts.yaml), for the NVMe drive of every node. So are those for storage, certificates and databases: [`platform-alerts.yaml`](../infrastructure/monitoring/platform-alerts.yaml), below |
| ntfy | `flux` | Flux | A push that did not apply, or a chart that failed. The last good version keeps running |
| ntfy | `homelab-backups` | `backup-check`, and a backup job that failed on `sirius` | A backup is stale or failed ([`homelab-backup-restore.md`](./homelab-backup-restore.md) section 2.3) |
| ntfy | `backups` | A backup job that failed on a machine without the check's token (`homelab`) | The same |
| Email, Telegram | `homelab-alerts` is down | Healthchecks.io | No ping for 6 minutes: Alertmanager, the cluster, `sirius`, the power or the internet is down |
| Email, Telegram | `homelab-backups` is down | Healthchecks.io | No ping for 26 hours: a backup is stale, the check did not run, or ntfy refused its token |

These two exist because ntfy runs in the cluster: when the cluster is down, no ntfy
message can say so, and that looks just like a quiet night. So these two checks must
notify by email and Telegram (added 2027-01-01), never through our ntfy.

**Ours for the platform**, on the metrics of `platform-scrapes.yaml` (17.2):

| Alert | Level | When |
|---|---|---|
| `VolumeDegraded` | warning | A Longhorn volume has too few copies for 30 minutes |
| `VolumeFaulted` | critical | A Longhorn volume has no working copy for 5 minutes |
| `CertificateNotRenewed` | warning | A renewal is over a day late |
| `CertificateExpiresSoon` | critical | Under 5 days left |
| `DatabaseMissing` | critical | No pod of `coredb`, `gitea-db` or `immich-database` for 10 minutes. **A new database: add a line** |
| `DatabaseCopyMissing` | warning | Nothing follows `coredb`'s primary for 15 minutes |
| `DatabaseCopyBehind` | warning | The second copy is over 5 minutes behind, for 10 minutes |
| `DatabaseLogsNotArchived` | warning | The primary's WAL has not reached B2 for 30 minutes |

A target that can't be read is the chart's own `TargetDown`. While a node is down on purpose, expect some of these.

**When an email comes:** `ssh sirius` first. If it doesn't answer: power, network,
Tailscale. If it does, for `homelab-alerts`: `kubectl -n monitoring get pods`; for
`homelab-backups`: `journalctl -u backup-check -n 30` on `sirius`. A second
email says when the check is up again. Planned work that stops `sirius` for more than 6 minutes sends
the email too: expect it. Pausing the check beforehand doesn't help, because the next
ping, within a minute or two, un-pauses it.

**Set up**, or again after losing the account or a token:

1. An account at <https://healthchecks.io> (free), with an email address you read. The
   login goes in the password manager. **Integrations** lists that address;
   add Telegram there too, turn it on for both checks, and send its test message.
2. **Two checks**, each with its own ping URL. Don't mix them up; finish one before
   making the other:

   | Check | Schedule | Period, grace | Pinged by | Its URL goes to |
   |---|---|---|---|---|
   | `homelab-backups` | Simple | 1 day, 2 hours | `backup-check`, once a day, when every backup is fresh | `sudo backup-credentials check` on `sirius` ([`homelab-backup-restore.md`](./homelab-backup-restore.md) section 2.3) |
   | `homelab-alerts` | Simple | 1 minute, 5 minutes | Alertmanager's Watchdog, an alert that always fires | `make-alert-secrets`, next step |

   A ping URL is a secret: whoever has it can fake a ping. Nothing has to be saved
   elsewhere: the site shows it again.
3. On `orion`. It asks for `homelab-alerts`' URL, makes the ntfy logins `alertmanager`
   and `flux` (each can only write to its own topic), and writes
   `alertmanager.sops.yaml` and `flux-ntfy.sops.yaml`, encrypted. It prints no secret:

   ```sh
   infrastructure/monitoring/make-alert-secrets
   ```

4. Commit those two files and push. `kustomization.yaml` lists them, with
   [`flux-alerts.yaml`](../infrastructure/monitoring/flux-alerts.yaml), and
   `release.yaml` points Alertmanager at the first (`configSecret`).
5. On the phone, in the ntfy app, server `https://ntfy.lab.ejsadiarin.com`: subscribe to
   `alerts`, `flux`, `homelab-backups` and `backups`. Tailscale must be on.
6. Then 17.4's tests.

**A new URL or token** later: steps 3 and 4 again. The old tokens stay valid until removed:

```sh
kubectl -n ntfy exec deploy/ntfy -- ntfy token list alertmanager 2>&1      # prints tokens: not where others can read it
kubectl -n ntfy exec deploy/ntfy -- ntfy token remove alertmanager <old token>    # the same for flux
```

ntfy's network policy lets only Alertmanager and Flux's notification controller in,
besides CORE and the Gateway.

What the script writes to `alertmanager-config`, key `alertmanager.yaml`:

```yaml
route:
  receiver: ntfy
  group_by: [alertname, namespace]
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 12h
  routes:
    - matchers: [alertname = "Watchdog"]      # always firing, by design
      receiver: deadman
      group_wait: 0s
      group_interval: 1m
      repeat_interval: 1m
    - matchers: [alertname = "InfoInhibitor"]
      receiver: blackhole
    - matchers: [severity = "info"]           # Grafana only, never the phone
      receiver: blackhole
    - matchers: [severity = "critical"]       # high priority: pops up as a banner
      receiver: ntfy-critical
receivers:
  - name: ntfy
    webhook_configs:
      - url: http://ntfy.ntfy.svc.cluster.local/alerts?template=alertmanager
        http_config:
          authorization: {type: Bearer, credentials: <NTFY_TOKEN>}
  - name: ntfy-critical                       # the same, with &priority=high
    webhook_configs:
      - url: http://ntfy.ntfy.svc.cluster.local/alerts?template=alertmanager&priority=high
        http_config:
          authorization: {type: Bearer, credentials: <NTFY_TOKEN>}
  - name: deadman
    webhook_configs:
      - url: https://hc-ping.com/<UUID>
        send_resolved: false
  - name: blackhole
inhibit_rules:
  # A critical alert mutes the matching warning.
  - source_matchers: [severity = "critical"]
    target_matchers: [severity = "warning"]
    equal: [alertname, namespace]
```

`?template=alertmanager` is one of ntfy's built-in templates, so the
notification reads as text, not JSON. On Android, a warning makes a sound and waits in
the notification list; a critical alert has high priority and pops up as a banner too.
`release.yaml` sets the link in each alert (`external.alert.source`): the chart's own
holds a `{`, where ntfy's app cuts it off.

**Flux failures to ntfy.** A sync that fails, or a HelmRelease stuck on an
upgrade, otherwise shows only in `flux get`. Flux's notification
controller posts those events. ntfy has no Flux template, so the URL
carries an inline one: the title and message in `t=` and `m=`.

By hand: `flux get all -A --status-selector ready=false`.

### 17.4 Verify

```sh
kubectl -n monitoring get pods,pvc         # vmsingle and vlsingle claims Bound on local-path, on sirius
kubectl -n monitoring port-forward svc/vmagent-vmks-victoria-metrics-k8s-stack 8429 &
# http://localhost:8429/targets: apiserver, controller manager, scheduler, etcd,
# kubelet, node-exporter (one per node), CoreDNS, kube-state-metrics: all up.
# "connection refused" on 10257/10259/2381 means section 4's config is missing a line.
```

Prove the alert path end to end with a rule that always fires:

```sh
kubectl apply -f - <<'YAML'
apiVersion: operator.victoriametrics.com/v1beta1
kind: VMRule
metadata: {name: test-alert, namespace: monitoring}
spec:
  groups:
    - name: test
      rules:
        - alert: HomelabTestAlert
          expr: vector(1)
          labels: {severity: warning}
          annotations: {summary: Test alert from the homelab}
YAML
# within a minute: a notification on the ntfy "alerts" topic
kubectl -n monitoring delete vmrule test-alert   # up to 10 minutes later: "resolved"
```

The first test, on 2026-12-29, arrived within a minute. **After a change to Alertmanager's
settings**, `AlertmanagerFailedToSendAlerts` and `AlertmanagerClusterFailedToSendAlerts` can
arrive once: the reload cuts off a ping on its way, and with one ping a minute, a single
failure is a large share. They resolve by themselves in about half an hour. If they stay,
see whether this number still rises:

```sh
kubectl get --raw /api/v1/namespaces/monitoring/services/vmalertmanager-vmks-victoria-metrics-k8s-stack:9093/proxy/metrics \
  | grep '^alertmanager_notifications_failed_total{integration="webhook"' | grep -v ' 0$'
```

Then the dead-man check. Healthchecks.io should show a ping every
minute or two.
Scale Alertmanager to zero and wait for the email:

```sh
kubectl -n monitoring patch vmalertmanager vmks-victoria-metrics-k8s-stack \
  --type merge -p '{"spec":{"replicaCount":0}}'
# about 6 minutes later: the email. Then back:
kubectl -n monitoring patch vmalertmanager vmks-victoria-metrics-k8s-stack \
  --type merge -p '{"spec":{"replicaCount":1}}'
```

**Passed 2026-12-29:** the email came about 5 minutes after Alertmanager went off. Afterwards
the phone gets one more warning, `TooManyErrorLogs` for `vmalert`: it had nobody to send
alerts to for a while. It resolves by itself.

Then the Flux path, without breaking anything real: a Kustomization of its own that points
at a folder that doesn't exist. It isn't in Git, and it has nothing to deploy or delete:

```sh
kubectl apply -f - <<'YAML'
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata: {name: flux-alert-test, namespace: flux-system}
spec:
  interval: 1h
  path: ./does-not-exist
  prune: false
  sourceRef: {kind: GitRepository, name: flux-system}
YAML
# within a minute or two: a message on the topic "flux" about flux-alert-test
kubectl -n flux-system delete kustomization flux-alert-test
```

**Passed 2026-12-29:** the message arrived at once. Flux sends no "resolved".

Logs: in Grafana's Explore, choose the VictoriaLogs data source.
`_stream:{kubernetes.pod_namespace="coregateway"} error` finds the errors in
one namespace. Filtering on the stream first is the fast path. Lines that
are JSON have their keys turned into fields (`level:error`). For
`key=value` lines (logfmt), add `| unpack_logfmt`.

### 17.5 What it costs, measured

An hour after install, in Explore on the VictoriaMetrics data source:

```promql
sum by (pod) (container_memory_working_set_bytes{namespace="monitoring", container!=""})
```

Expect about 1–1.5 GiB in total, with Grafana and VMSingle the largest.
After a few days, check the disk:

```promql
sum(vm_data_size_bytes)                                # heading past 10Gi in 15 days? see below
topk(10, count by (__name__) ({__name__=~".+"}))       # the metrics with the most series
```

The API server's latency histograms are usually most of it. If the disk is
filling up, drop the heaviest ones that no dashboard or rule reads with a
`metricRelabelConfigs` drop rule under `kubeApiServer.vmScrape.spec`. Copy
the chart's endpoint whole, because lists replace. Or shorten
`retentionPeriod`. VictoriaLogs typically compresses logs about 50 to 100
times, so its 5 Gi lasts.

Uptime Kuma and Beszel on Compose (neither is running as of 2026-11-15) are
worth bringing back: they watch the cluster from outside it.

---

## 18. Backups

| What | How | Where | Schedule |
|---|---|---|---|
| Cluster state (etcd) | k3s snapshots, from every server | Local disk and `b2://<B2_CLUSTER_BUCKET>/etcd` | Every 6 h; 28 kept in the bucket across all servers (84 after section 20) |
| Manifests and encrypted secrets | Git | GitHub `core-infra` | Every push |
| Longhorn volumes | `RecurringJob nightly-b2` | `…/longhorn` | Nightly, keep 14 |
| Longhorn's volume records | `RecurringJob nightly-system` (section 10.2) | `…/longhorn` | Nightly, keep 7 |
| Immich database | CloudNativePG + Barman Cloud plugin | `…/cnpg/immich` | Continuous WAL, daily base |
| Immich media | restic, `backup-photos`, on `sirius` today ([`homelab-backup-restore.md`](./homelab-backup-restore.md) section 2.5) | Existing restic bucket | 03:00 |
| `~/vault` | Syncthing copies on the laptop, the phone and `homelab` (receive-only, 90 days of versions); restic, `backup-vault` on `sirius` | Those devices; the restic bucket | Syncthing continuous; restic at 03:40 |
| coreban attachments | rclone from R2 to `sirius`, then restic: `backup-feed` ([`homelab-backup-restore.md`](./homelab-backup-restore.md) section 2.6) | The restic bucket | 04:00 |
| `coredb` | CloudNativePG + Barman Cloud plugin, as for Immich (on Neon: Neon's own history); plus the gateway's own `pg_dump`, last three kept ([`coredb-backup-restore.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/deploy/coredb-backup-restore.md)) | `…/cnpg/coredb`; PVC `coregateway-backups`, so also in Longhorn's B2 backup | Continuous WAL, daily base; `pg_dump` nightly 02:00 Asia/Manila, and **Back up now** |
| Gitea | Repositories: Longhorn `nightly-b2` (`gitea-data`). Database: CloudNativePG + Barman Cloud plugin (section 16.4) | `…/longhorn`; `…/cnpg/gitea` | Nightly; continuous WAL, daily base |
| Keys that unlock everything | The off-site store (section 2) | Off every node | On change |

To start all of it by hand, before a risky change: `,backup-now`
([`homelab-backup-restore.md`](./homelab-backup-restore.md) section 2.4).

**The restic jobs, the check and `,backup-now` are tied to no machine** (since
2026-12-29). `scripts/backup-check/jobs` says which machine runs what;
`scripts/,backup-install` puts that in place; `backup-credentials` gives a machine its
passwords and tokens. Sections 2.3 to 2.5 there have the steps, and 2.7 how to prove
it on a drill machine: passed on 2026-12-30.

**Known gaps.** The first two are about the restic job (2026-12-13), the third
about the Feed (2026-12-23). None blocks the migration:

1. **It does not run by itself.** Closed on 2026-12-25: three nightly jobs, each
   with an alert ([`homelab-backup-restore.md`](./homelab-backup-restore.md)
   section 2.5), replace `,backup-homelab`.
2. **Nothing is ever deleted from the repository.** There is no
   `restic forget`: 87 snapshots on 2026-12-13, growing with every run. With
   the owner, add a weekly prune, on one machine only:
   `restic forget --keep-daily 14 --keep-weekly 8 --keep-monthly 12 --prune`,
   then `restic check`. Old snapshot groups from before the current
   target list (for example one from 2024 with only `~/wizardry`) are
   pruned by the same rule, and snapshots are grouped by machine and folder, so a
   job that moved to another machine keeps two sets. Look at `restic snapshots`
   once before the first run.
3. **The Feed's images and videos had no backup.** Closed on 2026-12-27:
   `backup-feed` ([`homelab-backup-restore.md`](./homelab-backup-restore.md)
   section 2.6).

**In the off-site store (section 2), or nothing above can be restored:**

- the cluster age key
- the k3s server token and `sirius`'s `config.yaml`
- the B2 application key
- the tunnel credentials JSON
- the restic repository, its password, access key ID and secret access key
- the GPG key that opens `~/.password-store`: only to read the old store from its backups, since it is no longer used

"Off-site" means off every node, `sirius` included. The restic values live
in `~/services/restic` on `homelab` and `sirius`, both inside the backup they
unlock, so a copy on a node never counts. On 2026-12-22 every item above was
confirmed in the password manager, and on 2026-12-23 `sirius`'s restic files
were typed from it and opened the repository. The owner confirmed the
paper copy (section 2) on 2026-12-30.
[`immich-restore-drill.md`](./immich-restore-drill.md) section 3 tests
exactly this.

### The drill machine

A backup counts only once it has been restored, and the drills rebuild the
cluster on a **separate** machine: never `sirius`, never `homelab`, and not a
virtual machine on either. Have it ready before step 4.

What it needs, from the platform as measured on 2026-12-21 (all pods together
used 0.3 CPU and 1.5 GB of memory, requested about 2 CPUs, and each node
held about 7 GB of images):

| | Minimum | Recommended | Why |
|---|---|---|---|
| CPU | 2 cores | 4 cores | The platform requests about 2; Longhorn reserves a share of every node |
| Memory | 4 GB | 8 GB | About 2 GB for the platform, plus k3s and room to look around |
| Disk | 40 GB | 60 GB SSD | About 15 GB of OS and images. Longhorn keeps 25 % free and holds back 30 % of a root disk, so a small disk has no room for a restored volume |
| OS | Ubuntu Server 26.04 LTS | The same | Same as `sirius`: section 3.1 applies unchanged, and k3s `v1.36.8` or later is required on it ("Where things stand") |
| Network | Internet, Tailscale | Wired | Images, charts, B2 and GitHub come from the internet; `kubectl` reaches it over the tailnet |

The full drill (build step 9, then monthly) also restores a sample of the
Immich library and every database: give it 100 GB of disk or more, and all
of the library (quarterly) needs about 250 GB.

Where it can run:

| Option | Fits | Notes |
|---|---|---|
| A spare laptop or PC | Yes, if it meets the table | What this homelab uses: a spare laptop, wiped and reinstalled for drills. Keep it out of daily use, so it can be wiped again |
| A cloud server by the hour (4 cores, 8 GB, 80 GB) | Yes | Delete it afterwards. Also proves recovery away from home |
| A VM on your workstation | If it has the disk | 4 cores and 8 GB are easy; the disk is usually the limit |
| A VM on `sirius` or `homelab` | **No** | The drill must not touch production, and shares its disk and power |

Preparing it, once (owner):

1. Install Ubuntu Server 26.04 LTS. Host name **`drill`**, the same user name
   as on the nodes, OpenSSH server on (the installer can import your SSH keys
   from GitHub). Whole disk, no other OS, if you can. This homelab's drill
   laptop keeps its other systems: Ubuntu has its own 103 GB partition, and
   a drill ends by removing k3s rather than wiping
   ([`homelab-backup-restore.md`](./homelab-backup-restore.md) section 4.10).
   Its card is Wi-Fi, `wlp2s0`, which section 5.2's `devices` do not match:
   the runbook's section 4.1 sets it for the drill.
2. A laptop must keep running with the lid closed:

   ```sh
   [ "$(hostname)" = drill ] || echo "STOP: this is not drill"
   sudo mkdir -p /etc/systemd/logind.conf.d
   printf '[Login]\nHandleLidSwitch=ignore\nHandleLidSwitchExternalPower=ignore\nHandleLidSwitchDocked=ignore\n' \
     | sudo tee /etc/systemd/logind.conf.d/lid.conf
   sudo systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target
   sudo systemctl restart systemd-logind
   ```

3. Tailscale, signed in as **`drill`**, **without `tag:server`** and without
   advertising routes: a tagged drill would be auto-approved for `*.lab`,
   and tailnet devices could be sent to it instead of production.

   ```sh
   curl -fsSL https://tailscale.com/install.sh | sh
   sudo tailscale up --hostname=drill
   ```

4. On the workstation, a `drill` entry in `~/.ssh/config` with its tailnet
   address, then:

   ```sh
   ssh drill 'hostname; . /etc/os-release; echo "$PRETTY_NAME"; nproc; free -h | sed -n 2p; df -h / | tail -1; tailscale ip -4'
   tailscale status --json | jq -r '.Peer[] | select(.HostName == "drill") | "\(.HostName) tags=\(.Tags) routes=\(.PrimaryRoutes)"'
   #   drill, Ubuntu 26.04, the cores, memory and disk above; tags=null routes=null
   ```

Section 3.1 and the rest happen in the drill itself
([`homelab-backup-restore.md`](./homelab-backup-restore.md) section 4.3).
Afterwards, wipe the machine, or on a shared one remove k3s and what the
drill restored, and remove the `drill` device from Tailscale (the same
runbook, section 4.10).

How to know these backups still work (a daily check), how to restore from
them, and the monthly drill on a separate cluster are in their own runbook:
[`homelab-backup-restore.md`](./homelab-backup-restore.md).

| What was lost | Restore |
|---|---|
| `sirius` (the server, and the disk with Immich and the vault) | [`homelab-backup-restore.md`](./homelab-backup-restore.md) section 5 |
| `homelab` | Same runbook, section 6 |
| Both, or the cluster is beyond repair | Same runbook, section 4: rebuild from Git, then restore the data |
| Immich alone | [`immich-k3s-backup-restore.md`](./immich-k3s-backup-restore.md) |

---

## 19. Upgrades

Renovate opens pull requests against `core-infra`, you merge them, Flux
applies them. Nothing merges by itself: `core-infra` has no CI to gate an
automerge, and a weekly batch takes minutes to review by hand.

### What is tracked

| What | Where the version lives | Picked up by |
|---|---|---|
| Helm charts | `chart.spec.version` in each HelmRelease | Renovate's `flux` manager |
| Flux itself | `clusters/homelab/flux-system/gotk-components.yaml` | `flux` manager (its default file) |
| Images in plain manifests (cloudflared, ntfy) | `image:` under `apps/` and `infrastructure/` | `kubernetes` manager |
| Postgres images and VectorChord | `imageName:` and `reference:` in the `Cluster` manifests under `apps/` | A regex in `renovate.json` |
| Immich itself | `image: {tag: …}` in `apps/immich/release.yaml` | A regex in `renovate.json`, from its GitHub releases |
| The old Compose files | Top-level folders | Not tracked, on purpose |
| k3s | `version:` in both upgrade Plans (below) | `# renovate:` comment |
| local-path-provisioner, system-upgrade-controller | Release URLs in their `kustomization.yaml` | `# renovate:` comment |
| Gateway API CRDs | Applied by hand (5.1) | Not tracked: they follow Cilium, see below |
| Your own images (`ghcr.io/ejsadiarin/*`) | `sha-` tags in `apps/coregateway/` | Not tracked: see below |
| Laptop CLIs (flux, cilium-cli, sops, age, cloudflared, pluto) | `~/.local/bin` on the laptop (`age` from dnf) | Not tracked: by hand. Raise `flux` to the same version with every Flux PR, and `cilium` with every Cilium chart PR |

A `# renovate:` comment goes on the line directly above a version that no
manager understands on its own, and names where to look for releases:

```yaml
# renovate: datasource=github-releases depName=k3s-io/k3s
version: v1.36.8+k3s1
```

### Renovate

Installed since 2026-12-30: the hosted Renovate GitHub app, on `core-infra` only (no token to keep),
<https://github.com/apps/renovate>, as **Renovate Only** and **Scan and Alert** (**Scan Only** opens nothing in GitHub).
Its list is the issue "Dependency Dashboard". `renovate.json` is at the repo root since
2026-12-29, checked with Renovate's own validator:

```json
{
  "$schema": "https://docs.renovatebot.com/renovate-schema.json",
  "extends": ["config:recommended"],
  "timezone": "Asia/Manila",
  "schedule": ["before 9am on saturday"],
  "minimumReleaseAge": "3 days",
  "docker-compose": {"enabled": false},
  "flux": {"managerFilePatterns": ["/^(clusters|infrastructure|apps)/.+\\.ya?ml$/"]},
  "kubernetes": {"managerFilePatterns": ["/^(infrastructure|apps)/.+\\.ya?ml$/"]},
  "customManagers": [
    {
      "customType": "regex",
      "description": "Versions marked with a # renovate: comment on the line above",
      "managerFilePatterns": ["/^(clusters|infrastructure|apps)/.+\\.ya?ml$/"],
      "matchStrings": [
        "# renovate: datasource=(?<datasource>\\S+) depName=(?<depName>\\S+)\\n[^\\n]*?(?<currentValue>v\\d+\\.\\d+\\.\\d+(?:\\+k3s\\d+)?)"
      ]
    },
    {
      "customType": "regex",
      "description": "CloudNativePG: the Postgres image and its extensions",
      "managerFilePatterns": ["/^apps/.+\\.ya?ml$/"],
      "matchStrings": ["(?:imageName|reference): (?<depName>ghcr\\.io/[^:\\s]+):(?<currentValue>\\S+)"],
      "datasourceTemplate": "docker"
    },
    {
      "customType": "regex",
      "description": "Immich's own version, in the chart's values",
      "managerFilePatterns": ["/^apps/immich/release\\.yaml$/"],
      "matchStrings": ["image: \\{tag: (?<currentValue>v[^}\\s]+)\\}"],
      "depNameTemplate": "immich-app/immich",
      "datasourceTemplate": "github-releases"
    }
  ],
  "packageRules": [
    {"matchUpdateTypes": ["major"], "dependencyDashboardApproval": true},
    {"matchPackageNames": ["ghcr.io/ejsadiarin/**"], "enabled": false},
    {
      "matchPackageNames": ["k3s-io/k3s"],
      "versioning": "regex:^v(?<major>\\d+)\\.(?<minor>\\d+)\\.(?<patch>\\d+)\\+k3s(?<build>\\d+)$"
    },
    {
      "matchPackageNames": ["k3s-io/k3s"],
      "matchUpdateTypes": ["minor"],
      "dependencyDashboardApproval": true,
      "prBodyNotes": ["Kubernetes minor: check Cilium compatibility and run pluto first (homelab-k3s.md section 19)."]
    },
    {
      "matchPackageNames": ["cilium", "longhorn", "k3s-io/k3s"],
      "separateMultipleMinor": true
    },
    {
      "matchPackageNames": ["cilium", "longhorn"],
      "prBodyNotes": ["Read this version's upgrade notes before merging. One minor at a time."]
    },
    {
      "matchPackageNames": ["gitea/gitea", "immich-app/immich", "ghcr.io/immich-app/**", "ghcr.io/pgsty/cnpg/vchord"],
      "dependencyDashboardApproval": true
    },
    {
      "matchPackageNames": ["immich-app/immich", "ghcr.io/immich-app/**", "ghcr.io/pgsty/cnpg/vchord"],
      "prBodyNotes": ["Before merging: immich-k3s-backup-restore.md section 4."]
    },
    {
      "description": "Only what Immich supports: immich-k3s-backup-restore.md section 4.1",
      "matchPackageNames": ["ghcr.io/pgsty/cnpg/vchord"],
      "allowedVersions": "/^1\\.\\d+\\.\\d+-19$/"
    },
    {
      "description": "Immich's database stays on Postgres 19, VectorChord's build: section 4.1",
      "matchFileNames": ["apps/immich/database.yaml"],
      "matchPackageNames": ["ghcr.io/cloudnative-pg/postgresql"],
      "allowedVersions": "/^19\\./"
    }
  ]
}
```

What each part does:

- **Saturday, 3 days old.** Pull requests arrive in one weekly batch, and only
  for releases that have been out three days, so a broken release is usually
  pulled or patched before you see it.
- **Majors** wait until you tick them in the Dependency Dashboard issue. So does every
  update of Gitea, Immich, its chart and VectorChord.
- **`allowedVersions`** hides VectorChord and Postgres versions that Immich does not
  support. When to change it: [Immich guide, section 4.1](./immich-k3s-backup-restore.md#41-which-versions-go-together).
- **`separateMultipleMinor`** on Cilium, Longhorn and k3s: when one falls two
  minors behind, you get one pull request per minor instead of a single jump.
  All three only support upgrading one minor at a time.
- **No grouping.** Every component gets its own pull request, so a failure
  points at one change and reverts cleanly.
- **`prBodyNotes`** puts the matching runbook step in the pull request body.
- The `-alpine` style suffixes on image tags need nothing: Renovate keeps the
  suffix and compares the version in front of it.

### Merging

One pull request at a time:

```sh
gh pr merge <n> --squash          # or merge in the browser
flux reconcile kustomization infra-controllers --with-source   # or apps
flux get helmreleases -A          # the bumped release is Ready
kubectl get pods -A | grep -v Running | grep -v Completed
```

If it breaks, revert the pull request and Flux rolls the chart back.

**Cilium.** A Cilium minor can change the Gateway API version its docs name.
If it does, rerun 5.1 with the new `GWAPI` before merging the Cilium bump, and
update the pinned-versions table.

**Your own images.** Renovate ignores `ghcr.io/ejsadiarin/*`. Bump the `sha-`
tag by hand after the migrations in 15.6. Flux image automation is not used
on purpose: it would roll out an image before its migrations run. Revisit once
the migration Jobs from section 20 exist.

### k3s: system-upgrade-controller

Runs since 2026-12-29: [`infrastructure/upgrades`](../infrastructure/upgrades/k3s.yaml),
its own Flux Kustomization, not in `clusters/drill`. **Changing `version` in both Plans
upgrades the nodes.** The first run, at the version already there, found nothing to
replace and restarted nothing.

After any upgrade: `kubectl -n system-upgrade get plans` says `COMPLETE True` twice, and
`kubectl get nodes` shows the version.

Renovate bumps both Plans in one pull request. Release candidates
(`-rc1+k3s1`) do not match the versioning pattern and are never offered.

**Patch** (`v1.36.8` → `v1.36.9`): merge it.

**Minor** (`v1.36` → `v1.37`): it waits in the Dependency Dashboard. Before
ticking it:

1. Check Cilium's compatibility table
   (<https://docs.cilium.io/en/stable/network/kubernetes/compatibility/>). If
   the running Cilium does not support the new minor, merge a Cilium bump
   first.
2. Find APIs the new version removes, in Git and in the live releases:

   ```sh
   TARGET=v1.37.0
   pluto detect-files -d ~/services --target-versions k8s=$TARGET
   pluto detect-helm -o wide --target-versions k8s=$TARGET
   ```

   Anything listed as removed gets fixed (usually a chart bump) before the k3s
   pull request is merged.
3. Tick the update in the dashboard, merge, and watch
   `kubectl get nodes -w`: `sirius` upgrades first, then `homelab`.


### The OS: Debian on `homelab`, Ubuntu on `sirius`

`unattended-upgrades` applies security updates on both. A release upgrade
(Debian 13, or the next Ubuntu LTS) is a planned reboot like any other,
one node at a time; check Cilium's and Longhorn's kernel requirements
first. Reboots are manual, one node
at a time: `kubectl drain homelab --ignore-daemonsets --delete-emptydir-data`,
reboot, `kubectl uncordon homelab`. With one server, reboot `sirius` without
draining it: the API and everything pinned to it are down for the reboot
either way, and come back where they were. Running pods on `homelab` keep
serving. After section 20, drain and reboot any one server at a time; the
other two keep etcd's majority.

---

## 20. Scaling and expansion

**Not part of the migration.** Everything above runs on two nodes, and the
migration ends at step 10 of the order of work. Start here only when `zolt`
exists and is on the tailnet; the checks before starting, and what spreads
once it has joined, are in
[#180](https://github.com/ejsadiarin/coregateway/issues/180). The other
items in 20.2 can be done in any order, once the migration is finished.

### 20.1 Three servers: `zolt` joins, `homelab` becomes a server

The end state: `sirius`, `homelab` and `zolt` are all servers and all run
workloads. etcd has three members and keeps working with any one down. This
is an addition: `sirius` is not reinstalled, the datastore stays where it
is, and no certificate changes, because every node joins through the name
already in `tls-san` (section 4).

k3s cannot turn an agent into a server in place. `homelab`'s agent is
uninstalled and the machine joins again as a server, under the same name.

**The order keeps the fragile part short.** Two etcd members are worse than
one: either one down stops both. So `zolt` is prepared completely first, and
it is started the moment `homelab` has joined. That keeps two members for
minutes, not for the hour the `homelab` reset takes.

**What the reset touches.** Only k3s's own state on `homelab`. Its home
directory, Docker, the vault's receive-only copy, `/var/lib/longhorn` and
`/opt/local-path-provisioner` stay. Never reinstall the OS for this.
Nothing irreplaceable should be on `homelab` by now: Immich, the vault and
their restic jobs live on `sirius` (section 3.2). If `scripts/backup-check/jobs` still
has a line for `homelab`, that job goes on after the reset: its files stay. Check
before you start:

```sh
kubectl get pods -A -o wide --field-selector spec.nodeName=homelab   # no Immich, vault worker or coreban-journal
ssh homelab 'ls ~/services/immich/library 2>/dev/null | head -1'     # empty, or a copy you have already verified on sirius
```

#### Before: `zolt` ready but stopped, backups fresh

1. `zolt`: Ubuntu Server 26.04 LTS like `sirius` (Debian works too), host
   name `zolt`, a static lease on the router, Tailscale up and tagged
   `tag:server`, then **all of section 3.1**: packages, kernel modules,
   sysctls, the proxy fix and the port guard are per machine. On Ubuntu:
   - `multipathd` runs by default, so section 3.1's blacklist applies.
   - k3s must be `v1.36.8+k3s1` or later ("Where things stand": containerd
     before `v2.3.8` stops PostgreSQL there).

   Note `<ZOLT_IP>`, `<ZOLT_TS_IP>` and `<ZOLT_NIC>` (`ip -br -4 addr`). Any
   wired name starting with `en` works (`eno1`, `enp7s0`) **except exactly
   `enp1s0`**: section 5.2's `devices` leaves that name out on every node,
   because it is `homelab`'s unused second port. If `zolt`'s card has it, stop
   and change `devices` first. Firewalls open between all three
   (section 3.1), including 2379–2380: add `<ZOLT_IP>` to the `cluster` set
   in `/etc/k3s-lan-guard.nft` on **every** node and
   `sudo systemctl restart k3s-lan-guard`, or etcd cannot reach its peers.
   Section 13.2's `tailscale set --advertise-routes` on `zolt` too.
2. `/etc/rancher/k3s/config.yaml` on `zolt`. It is the server config below
   with `node-name: zolt` and `zolt`'s addresses under `tls-san`. Install
   without starting:

   ```sh
   [ "$(hostname)" = zolt ] && curl -sfL https://get.k3s.io | \
     INSTALL_K3S_VERSION='<the running k3s version>' INSTALL_K3S_SKIP_START=true sh -s - server
   ```

3. Fresh backups, from the laptop and `sirius`:

   ```sh
   ssh sirius sudo k3s etcd-snapshot save                  # an etcd point to return to
   kubectl cnpg status coredb -n coregateway               # healthy; note which instance is primary
   ```

   In the Longhorn UI, take a backup of every volume and wait for them to
   finish.

The server config, the same on `homelab` and `zolt` except the marked lines:

```yaml
server: https://k3s.lab.ejsadiarin.com:6443   # joins through the name; no cluster-init
token: <server token from the off-site store>
node-name: homelab                            # zolt on zolt
tls-san:
  - k3s.lab.ejsadiarin.com
  - <HOMELAB_TS_IP>                           # zolt's on zolt
  - <HOMELAB_IP>                              # zolt's on zolt
write-kubeconfig-mode: "0600"

# Must match sirius exactly (section 4, "Settings every server must share").
secrets-encryption: true
flannel-backend: none
disable-network-policy: true
disable-kube-proxy: true
disable:
  - traefik
  - servicelb
  - local-storage
  - coredns

etcd-expose-metrics: true
kube-controller-manager-arg: ["bind-address=0.0.0.0"]
kube-scheduler-arg: ["bind-address=0.0.0.0"]

# Every server takes snapshots and uploads them to the same folder.
etcd-snapshot-schedule-cron: "0 */6 * * *"
etcd-snapshot-retention: 28
etcd-s3-retention: 84                         # 3 servers × 28: still 7 days in the bucket
etcd-s3: true
etcd-s3-endpoint: s3.<B2_REGION>.backblazeb2.com
etcd-s3-region: <B2_REGION>
etcd-s3-bucket: <B2_CLUSTER_BUCKET>
etcd-s3-folder: etcd
etcd-s3-access-key: <B2 keyID>
etcd-s3-secret-key: <B2 applicationKey>
```

Both files go into the off-site store, like `sirius`'s.

#### Reset `homelab`

4. **`coredb` down to one instance, on `sirius`.** If the primary is on
   `homelab`, move it first (section 15.8). Then set `instances: 1` in
   `apps/coregateway/coredb.yaml`, commit, and let Flux apply it.
   CloudNativePG removes the replica, which is the `homelab` one.

   ```sh
   kubectl cnpg status coredb -n coregateway   # 1 instance, primary on sirius
   ```

5. **Withdraw `homelab`'s tailnet routes, then drain.** Its Tailscale stays
   up while k3s is off it, and the tailnet cannot tell: if `homelab` were
   serving `*.lab` (section 13.2), `*.lab` would stop answering. On
   `homelab`: `sudo tailscale set --advertise-routes=`. Step 11 puts them
   back. `homelab`'s pods move to `sirius`. The second replica of
   CoreDNS, `cloudflared`, `coregateway-api` and `web` waits in `Pending`;
   that is expected. Longhorn allows the drain because each volume's other
   replica is healthy on `sirius`, and the volumes run **Degraded** until
   step 8.

   ```sh
   kubectl drain homelab --ignore-daemonsets --delete-emptydir-data
   ```

6. **Uninstall the agent and its network leftovers**, on `homelab`. Read
   the uninstall script first. It should remove only k3s's own directories;
   if it names `/var/lib/longhorn` or `/opt/local-path-provisioner`, stop
   and ask why.

   ```sh
   less /usr/local/bin/k3s-agent-uninstall.sh
   [ "$(hostname)" = homelab ] && sudo /usr/local/bin/k3s-agent-uninstall.sh
   [ "$(hostname)" = homelab ] && sudo rm -f /etc/cni/net.d/05-cilium.conflist \
     /opt/cni/bin/cilium-cni /etc/sysctl.d/99-zzz-override_cilium.conf /etc/rancher/node/password
   ```

   Then, from the laptop, clear its old node password, so the new join is
   not rejected. The Node object itself stays, with its labels:

   ```sh
   kubectl -n kube-system delete secret homelab.node-password.k3s --ignore-not-found
   ```

#### Join both, back to back

7. **`homelab` joins as a server.** Write the server config above on
   `homelab`, then:

   ```sh
   [ "$(hostname)" = homelab ] && curl -sfL https://get.k3s.io | \
     INSTALL_K3S_VERSION='<the running k3s version>' sh -s - server
   kubectl get nodes                  # homelab Ready, roles control-plane,etcd
   ```

   etcd now has two members. **Go straight to step 8.**

8. **`zolt` starts:**

   ```sh
   [ "$(hostname)" = zolt ] && sudo systemctl enable --now k3s
   kubectl get nodes                  # three Ready, all control-plane,etcd
   ```

9. **`sirius`'s snapshot retention.** Add `etcd-s3-retention: 84` to
   `sirius`'s `config.yaml` and `sudo systemctl restart k3s`. With three
   members, one server restarting is safe. Update the off-site copy.

10. **The API record.** In Cloudflare, add two more `A` records for
    `k3s.lab`: `<HOMELAB_TS_IP>` and `<ZOLT_TS_IP>`, DNS only.

11. **Back to work:**

    ```sh
    kubectl uncordon homelab
    kubectl label node zolt lab.ejsadiarin.com/class=spare
    ```

    And on `homelab`, its routes again (section 13.2):
    `sudo tailscale set --advertise-routes=172.31.255.1/32,172.31.255.2/32`.

**Verify**

```sh
kubectl get nodes -o wide                              # 3 Ready, all control-plane,etcd
dig +short k3s.lab.ejsadiarin.com                      # three tailnet addresses
for n in sirius homelab zolt; do ssh $n sudo k3s etcd-snapshot ls | tail -2; done   # each lists local and s3
kubectl -n kube-system get pods -l k8s-app=kube-dns -o wide   # 2 Running, different nodes
cilium status                                          # 3/3 agents
```

Then stop one server for a minute (`sudo systemctl stop k3s` on `zolt`):
`kubectl get nodes` still answers. Start it again.

#### Raise what now has room

| What | Change | Where |
|---|---|---|
| Longhorn | `defaultClassReplicaCount: 3` and `defaultReplicaCount: 3`. Then every existing volume: **Volume → Update Replicas Count → 3** in the UI, or `kubectl -n longhorn-system patch volumes.longhorn.io <name> --type merge -p '{"spec":{"numberOfReplicas":3}}'` | Section 10.2 |
| `coredb` | `instances: 3`. Failover is automatic from now on | Section 15.8 |
| Cilium operator | `operator.replicas: 2` | Section 5.2 |
| VictoriaMetrics | Nothing: it finds servers by their label | Section 17.2 |
| CoreDNS | Nothing needed; `replicaCount: 3` is optional | Section 5.4 |
| Immich, `coreban-vault-worker`, `coreban-journal` | Nothing: they stay pinned to `sirius`, where their data is. Three servers keep the cluster running without `sirius`, not those services | Section 1 |
| The nightly file backups | Nothing: they stay with their files. If `zolt` is to hold any of them, change its line in `scripts/backup-check/jobs` and follow [`homelab-backup-restore.md`](./homelab-backup-restore.md) section 2.5, "A new machine, or a job that moves" | Section 18 |
| `coreban-api` and the other stateless services | Spread across the three nodes | [#180](https://github.com/ejsadiarin/coregateway/issues/180) |

Check every Longhorn volume shows three healthy replicas, and
`kubectl cnpg status coredb -n coregateway` shows three instances
streaming.

### 20.2 Other later work

**Signing-key rotation.** The PR-based rotation jobs are ready in
`docs/templates/sops-rotation-cronjob.yaml`. Follow
[`docs/templates/README.md`](./templates/README.md) once
the platform has been stable for a few weeks.

**Login in front of open dashboards.** Cilium's Gateway API has no
forward-auth filter, so the Authentik-on-Traefik pattern does not carry over.
Put `oauth2-proxy` in front of Hubble UI and Longhorn UI, backed by Authentik,
and route to the proxy instead of the app.

**Migration Jobs.** Replace the manual step in 15.6 with a Job per service
that Flux runs before the Deployment. coreban already has a `migrate`
subcommand; the others need goose in their images.

**DNS records per app instead of a wildcard.** If you ever want unused names
to not resolve at all, replace the wildcard with external-dns, which creates
one record per `HTTPRoute`.

---

## 21. Troubleshooting

| Symptom | Likely cause | Check |
|---|---|---|
| `cilium connectivity test` fails `waiting for lookup … exit code 139 … kill: Permission denied`; PostgreSQL hangs or `pg_ctl` cannot signal; `kill` of a child inside a pod gives `Permission denied` | AppArmor on Ubuntu 26.04 stacks the container label, and containerd before `v2.3.8` does not allow signals to the stacked name ("Where things stand") | On the node: `journalctl -k \| grep 'apparmor="DENIED" operation="signal"'` shows `peer="cri-containerd.apparmor.d//&unconfined"`; `sysctl kernel.apparmor_restrict_unprivileged_unconfined` is `1`. Fix: k3s with containerd `v2.3.8` or later (`v1.36.8+k3s1`), then reboot the node |
| `cilium connectivity test`: `l7` or DNS tests fail with `exit code 28` or 503 while plain pod traffic passes; a Gateway accepts connections but times out | Tailscale's `src_valid_mark=1` makes the kernel drop packets marked for Cilium's proxy | On the node: `cat /proc/sys/net/ipv4/conf/{lxc*,en*,tailscale0}/accept_local` is all `1` (section 3.1). `ip route get <pod IP> from 1.0.0.1 iif <NIC> mark 0x200` answers `local …`, not `Invalid argument` |
| `cilium connectivity test` stops at once with `timeout reached waiting for lookup` | A run stopped with Ctrl-C left its policies behind | `kubectl delete ns cilium-test-1 cilium-test-ccnp1 cilium-test-ccnp2`, then run it again |
| `k3s-uninstall.sh` (or `k3s-agent-uninstall.sh`) exits `0` but k3s's files and binary stay | It skips when any other `/etc/systemd/system/k3s*.service` exists, and section 3.1's `k3s-lan-guard.service` is one: the output says `Additional k3s services installed, skipping uninstall of k3s` | `ls /etc/systemd/system/k3s*`. Disable the guard and move its unit aside, uninstall, then put it back ([`homelab-backup-restore.md`](./homelab-backup-restore.md) section 4.10). Applies to every node, including section 20's reset of `homelab` |
| Node stays `NotReady` after install | No CNI yet, or Cilium cannot reach the API | `cilium status`; `k8sServiceHost` must be `k3s.lab.ejsadiarin.com`, resolvable on the node (section 2), not `127.0.0.1` |
| `GatewayClass cilium` missing | CRDs were applied after Cilium started | `kubectl -n kube-system rollout restart deploy/cilium-operator ds/cilium` |
| Gateway `PROGRAMMED False`, no address | Address pool missing or exhausted | `kubectl get ciliumloadbalancerippool`, `kubectl -n gateway describe svc cilium-gateway-internal` |
| Connections to a Gateway hang | Missing `xt_TPROXY`/`xt_socket` modules or no `iptables` on the node | `lsmod \| grep TPROXY`; Cilium agent logs |
| `*.lab` times out from a tailnet device, works from a pod | The device does not use the routes (Linux without `--accept-routes`), no node advertises them, or a grant is missing | `tailscale status --json` on the device (13.2's check); the console's Machines page shows each node's routes as approved; section 13.1 |
| `*.lab` times out, the routes are fine | Cilium does not handle `tailscale0` | `cilium-dbg shell -- db/show devices` in the agent: `tailscale0` `Selected true` (section 5.2) |
| Gateway address is not `172.31.255.1` or `.3` | The annotation did not reach the Service, or another Service took the address first | `kubectl -n gateway get svc -o wide`; `kubectl get svc -A \| grep 172.31.255` |
| `*.lab` does not resolve | The Cloudflare wildcard is missing | `dig +short hubble.lab.ejsadiarin.com`: `172.31.255.1` |
| A node or laptop at home cannot reach the API on a LAN address | Section 3.1's rule: only the nodes may | Use `k3s.lab` (the tailnet); add a new node's address to the `cluster` set in `/etc/k3s-lan-guard.nft` on every node |
| Pods on one node time out reaching the API or metrics on another | Section 3.1's rule without the pod range | `sudo nft list set inet k3s_lan_guard cluster` lists `10.42.0.0/16` |
| `kubectl` or a join cannot reach `k3s.lab.ejsadiarin.com` | The record is missing or stale, or Tailscale is down on either end | `dig +short k3s.lab.ejsadiarin.com`; `tailscale ping sirius`; section 2 |
| Slow or stalling transfers between pods, cloudflared's QUIC failing | Cilium sized pods for `tailscale0`'s MTU | `cilium config view \| grep -E 'devices\|mtu'`: `MTU: 1500` must be in section 5.2's values |
| Certificate stuck `Issuing` | Token scope, or the self-check is resolving through a local resolver | `kubectl -n gateway describe challenge`; the `dns01RecursiveNameservers` values in section 9 |
| Public site returns Cloudflare 1033 or 502 | No healthy connector, or the Gateway has no matching route | `kubectl -n cloudflared logs deploy/cloudflared`; `kubectl -n <namespace> describe httproute` |
| Public site returns 404 from the Gateway | Namespace lacks the `public` label, or hostname mismatch | `kubectl get ns <namespace> --show-labels`. For CORE it is right: it is not public |
| Login works but the session does not stick | `ENV` is not exactly `production`, or `ALLOWED_ORIGINS` does not match the address in the browser | Pod env; browser cookie flags |
| Downstream pods crash-loop at boot | JWKS URL unreachable (gateway not ready, or a policy blocks it) | Pod logs; `hubble observe --verdict DROPPED -n coregateway` |
| Everything breaks after applying a policy | Gateway-delivered traffic needs `fromEntities: [ingress]` | Section 15.7 |
| Flux says `decryption failed` | File encrypted without the cluster recipient | `sops -d` works locally but not in cluster: re-encrypt with `sops updatekeys <file>` |
| Longhorn volume `Degraded` | One node down, or a disk below the 25 % floor | Longhorn UI → Node; `df -h /var/lib/longhorn` |
| Pod stuck `ContainerCreating` with a Longhorn volume | `iscsid` not running on that node | `systemctl status iscsid` |

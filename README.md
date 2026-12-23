# core-infra

My homelab: a two-node k3s cluster that Flux runs from this repository, and
the Docker Compose services that haven't moved to it yet.

## What runs where

| | Where | Address |
|---|---|---|
| CORE ([coregateway](https://github.com/ejsadiarin/coregateway) and its services) and its database | Cluster | `core.lab.ejsadiarin.com` |
| Immich, Gitea, ntfy, Glance, BentoPDF, behind Traefik | Compose on `homelab`, until each moves | `*.local.ejsadiarin.com` |

Every address is on the tailnet only. The nodes are `sirius` (k3s server, i5,
16 GB) and `homelab` (agent, N100, 12 GB). How far the move is:
["Order of work"](docs/homelab-k3s.md#order-of-work).

## Docs

| To | Read |
|---|---|
| Build the cluster, understand it, or continue the migration | [`docs/homelab-k3s.md`](docs/homelab-k3s.md) |
| Back up, restore, or run a drill | [`docs/homelab-backup-restore.md`](docs/homelab-backup-restore.md) |
| Move Immich to the cluster | [`docs/immich-migration.md`](docs/immich-migration.md) |
| Back up and restore Immich, once it is there | [`docs/immich-k3s-backup-restore.md`](docs/immich-k3s-backup-restore.md) |
| Restore Immich on Compose | [`docs/immich-restore-drill.md`](docs/immich-restore-drill.md) |
| Restore every Compose service on another machine | [`RESTORE.md`](RESTORE.md) |
| Deploy, watch and fix CORE | [`core-on-k3s.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/runbooks/core-on-k3s.md), in coregateway |
| Use the manifests that aren't applied yet | [`docs/templates/`](docs/templates/README.md) |
| Go back to CORE's old Compose database | [`docs/archive/coredb-local-postgres.md`](docs/archive/coredb-local-postgres.md) |

Agents: [`AGENTS.md`](AGENTS.md).

## Layout

| Path | What |
|---|---|
| `clusters/` | Flux entry points: `homelab`, and `drill` for the restore drill |
| `infrastructure/` | The platform: Cilium, CoreDNS, cert-manager, Longhorn, CloudNativePG, the Gateways |
| `apps/` | What runs on the cluster |
| `scripts/` | `,core-status`, `,backup-now`, `backup-check`, `check-docs` |
| Other folders | One per Compose service. Several no longer run |

A push to `main` goes live within about a minute. Secrets are `*.sops.yaml`
files, encrypted with sops and age. After cloning, install the pre-commit
guard from [section 7 of the build guide](docs/homelab-k3s.md#7-sops--age):
git doesn't clone hooks.

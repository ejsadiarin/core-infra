# core-infra

My homelab: a two-node k3s cluster that Flux runs from this repository, and
the Docker Compose services that haven't moved to it yet.

## What runs where

| | Where | Address |
|---|---|---|
| CORE ([coregateway](https://github.com/ejsadiarin/coregateway) and its services) and its database | Cluster | `core.lab.ejsadiarin.com` |
| ntfy | Cluster | `ntfy.lab.ejsadiarin.com` |
| Immich | Cluster, its photos on `sirius` | `immich.lab.ejsadiarin.com` |
| Gitea | The cluster, `apps/gitea` | `gitea.lab.ejsadiarin.com`; SSH: `gitea-ssh.lab.ejsadiarin.com` |
| Glance, BentoPDF, behind Traefik | Compose on `homelab`, until each moves | `*.local.ejsadiarin.com` |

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

## Did my push go live?

Flux looks at this repository every minute. The usual times, measured on
2026-12-24:

| Step | Takes |
|---|---|
| CORE's image, after a push to a CORE repository | 1.5 to 2 minutes. Production doesn't change yet |
| New pods starting, after the tag is pushed here | 1 to 2 minutes |
| New pods ready | About 15 seconds more |

If nothing has changed after 5 minutes, look at Flux's message (step 1).

```sh
export KUBECONFIG=~/.kube/homelab.yaml      # on homelab the shell's default is another file
```

**1. Did Flux apply my commit?** The two must match. If READY is False,
MESSAGE says why, and the cluster keeps running the last good version.

```sh
git log -1 --format=%h                      # my commit
flux get kustomizations                     # REVISION: the commit the cluster runs
flux get kustomization apps --watch         # the same, live; Ctrl+C to stop
```

**2. Are the new pods ready?** Only after step 1: before it, this reports the
old pods as fine.

```sh
kubectl -n coregateway rollout status deploy/web      # waits until it is done
kubectl -n coregateway get pods -w                    # live; Ctrl+C to stop
```

**3. Which version is running?** The image tag is the first seven characters
of the commit in CORE's repository.

```sh
kubectl -n coregateway get deploy -o wide             # the IMAGES column
```

**All of it at once:** `scripts/,core-status`, or `scripts/,core-status web` for
one app.

**When CORE's code was pushed**, watch its image build first
(`gh run list -R ejsadiarin/coregateway -w image -L 3`; the services have their
own repositories). Then change the tag here:
[how to deploy CORE](https://github.com/ejsadiarin/coregateway/blob/main/docs/runbooks/core-on-k3s.md#3-deploy-a-change).

### Reconcile by hand

Flux does this by itself every minute, so it's never required. Push first: Flux
reads GitHub, not your disk. Run it on `orion`; `homelab` has read-only access,
so there you wait the minute.

```sh
# After any push here: fetch the commit, apply it to the apps, wait for the result
flux reconcile kustomization apps --with-source

# After a change in infrastructure/: in this order
flux reconcile kustomization infra-controllers --with-source
flux reconcile kustomization infra-configs

# Only fetch the newest commit; Flux then applies it by itself
flux reconcile source git flux-system

# The same fetch without the flux CLI
kubectl -n flux-system annotate --overwrite gitrepository/flux-system \
  reconcile.fluxcd.io/requestedAt="$(date +%s)"
```

It should end with `applied revision main@sha1:<your commit>`.

This doesn't pick up new CORE code by itself: the cluster runs the image tags
written in `apps/coregateway/`. Change the tag and push first.
`kubectl rollout restart` only restarts the version already running.

## Layout

| Path | What |
|---|---|
| `clusters/` | Flux entry points: `homelab`, and `drill` for the restore drill |
| `infrastructure/` | The platform: Cilium, CoreDNS, cert-manager, Longhorn, CloudNativePG, the Gateways |
| `apps/` | What runs on the cluster |
| `scripts/` | `,core-status`, `,backup-now`, `backup-check`, `restore`, `check-docs` |
| Other folders | One per Compose service. Several no longer run |

Secrets are `*.sops.yaml`
files, encrypted with sops and age. After cloning, install the pre-commit
guard from [section 7 of the build guide](docs/homelab-k3s.md#7-sops--age):
git doesn't clone hooks.

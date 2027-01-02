# core-infra

My homelab: a two-node k3s cluster that Flux runs from this repository, and
the Docker Compose services that haven't moved to it yet.

## What runs where

| | Where | Address |
|---|---|---|
| CORE ([coregateway](https://github.com/ejsadiarin/coregateway) and its services) and its database | Cluster | `core.lab.ejsadiarin.com` |
| ntfy | Cluster | `ntfy.lab.ejsadiarin.com` |
| Immich | Cluster, its photos on `sirius` | `immich.lab.ejsadiarin.com` |
| Gitea | Cluster | `gitea.lab.ejsadiarin.com`; SSH: `gitea-ssh.lab.ejsadiarin.com` |
| Glance | Cluster | `glance.lab.ejsadiarin.com` |
| BentoPDF | Cluster | `bentopdf.lab.ejsadiarin.com` |
| Grafana: metrics, logs, alerts ([how](docs/homelab-k3s.md#17-observability)) | Cluster | `grafana.lab.ejsadiarin.com` |
| `aurelith` | Docker on `homelab`, until it moves | `homelab`, port 4180 |

Every address is on the tailnet only. A Cloudflare Tunnel is ready for an app that
should be public; none is today ([how to publish one](docs/homelab-k3s.md#148-publishing-another-app)). The nodes are `sirius` (k3s server, i5,
16 GB) and `homelab` (agent, N100, 12 GB). How far the move is:
["Order of work"](docs/homelab-k3s.md#order-of-work).

## Docs

| To | Read |
|---|---|
| Build the cluster, understand it, or continue the migration | [`docs/homelab-k3s.md`](docs/homelab-k3s.md) |
| Back up, restore, or run a drill | [`docs/homelab-backup-restore.md`](docs/homelab-backup-restore.md) |
| Move Immich to the cluster | [`docs/immich-migration.md`](docs/immich-migration.md) |
| See what is open, and what not to update yet | [`docs/state.md`](docs/state.md) |
| Back up and restore Immich, once it is there | [`docs/immich-k3s-backup-restore.md`](docs/immich-k3s-backup-restore.md) |
| Restore Immich on Compose | [`docs/immich-restore-drill.md`](docs/immich-restore-drill.md) |
| Restore every Compose service on another machine | [`RESTORE.md`](RESTORE.md) |
| Deploy, watch and fix CORE | [`core-on-k3s.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/runbooks/core-on-k3s.md), in coregateway |
| **Deploy a new app** | [`docs/templates/app/`](docs/templates/app/README.md) |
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

## What tells me something is wrong?

| Where | Name | Means |
|---|---|---|
| ntfy | `alerts` | The cluster has a problem, a node's SSD is hot, or it is resolved |
| ntfy | `flux` | A push did not apply. The last good version keeps running |
| ntfy | `homelab-backups`, `backups` | A backup failed or is too old |
| Email and Telegram from Healthchecks.io | `homelab-alerts` | The cluster went quiet: it, `sirius`, the power or the internet is down |
| Email and Telegram from Healthchecks.io | `homelab-backups` | The daily backup check has not said "all fresh" for a day |

What to do then, and how it is set up:
[17.3](docs/homelab-k3s.md#173-alerts-to-ntfy-and-a-dead-man-check). Dashboards and logs:
<https://grafana.lab.ejsadiarin.com> ([17.2](docs/homelab-k3s.md#172-the-helmrelease)).

## An app is misbehaving: which command?

For any app; CORE has its own list, with `,core-status`, in
[its runbook](https://github.com/ejsadiarin/coregateway/blob/main/docs/runbooks/core-on-k3s.md#6-watch-it).
All of these only read:

```sh
export KUBECONFIG=~/.kube/homelab.yaml
ns=coregateway                                         # the app's namespace

kubectl -n $ns get deploy,rs,pods -o wide              # start here
kubectl -n $ns describe pod <pod>                      # what Kubernetes saw
kubectl -n $ns logs <pod> --tail=100                   # what the app saw
kubectl -n $ns logs <pod> --previous                   # what it said before it crashed
kubectl -n $ns get events --sort-by=.lastTimestamp     # what happened lately; kept about an hour
kubectl -n $ns rollout status deploy/<app>             # is the rollout done, or what does it wait for
kubectl -n $ns rollout history deploy/<app>            # its earlier revisions
```

| `get` shows | Look at |
|---|---|
| A pod crashing, `Pending` or not ready | `describe pod`, then `logs` |
| Fewer pods than wanted, or none | `describe rs <name>` (`FailedCreate`), then `describe deploy <app>` |
| Old and new pods side by side for long | The new pod: it usually fails its checks |
| All ready, but the address doesn't answer | The Service and the HTTPRoute, not the pods |
| All ready, but the wrong version | The Deployment's image, then [Flux](#did-my-push-go-live) |

**In `describe pod`, read in this order:**

1. **Events**, at the end. None may only mean they have expired.
2. **State, Last State, Restart Count:** why the container stopped.
3. **Conditions:** the one that is `False` is the stage it is stuck at.
4. **Image** and **Node:** the version you expect? Only one node's pods failing?

| Reason | Usually |
|---|---|
| `OOMKilled` (137) | Over its memory limit |
| `Error`, exit code 1 or 2 | The app quit by itself: `logs --previous` |
| `CrashLoopBackOff` | It keeps stopping, and Kubernetes waits longer before each try |
| `ImagePullBackOff` | A wrong tag, or no access to the registry |
| `CreateContainerConfigError` | A Secret or ConfigMap that isn't there |

**`Readiness probe failed: … connection refused` just after a deploy is normal**
if the pod is ready now: the check came before the app was listening. It is a problem
when its count (`x3 over 10m`) keeps growing.

**Before pasting output anywhere:** `describe` shows the names of the Secrets a pod
uses, not their values, but it prints any value written in the manifest itself.
`kubectl get secret -o yaml` prints the values (base64 hides nothing). Logs can hold
private data; CORE's can name journal files.

The fix goes in this repository, not in `kubectl edit`: Flux puts back what Git says.

## Backup and restore

**Backups run by themselves every night, to Backblaze B2.** A failure reaches the
phone through ntfy. No message means everything is fresh: if the daily check itself goes
quiet, Healthchecks.io sends an email ([2.3](docs/homelab-backup-restore.md#23-the-daily-backup-check)).

| What | How | When |
|---|---|---|
| Databases: CORE, Immich, Gitea | CloudNativePG | All the time, plus a full copy each night |
| Volumes: ntfy, Gitea's files, CORE's dumps | Longhorn | 02:30 |
| Photos and videos | `backup-photos` (restic), on `sirius` | 03:00 |
| Settings of what is still on Compose | `backup-settings` (restic), on `homelab` | 03:20 |
| The vault | `backup-vault` (restic), on `sirius` | 03:40 |
| Images and videos in CORE's Feed | `backup-feed` (rclone from Cloudflare R2, then restic), on `sirius` | 04:00 |
| **Check that all of it is fresh** | `backup-check`, on `sirius` | 06:00 |
| Everything else: manifests, settings, secrets (encrypted) | This repository | Every push |

**Which machine does what is one file, [`jobs`](scripts/backup-check/jobs).** The scripts
themselves run on any machine with the files, the tools and the credentials:

```sh
scripts/,backup-install --status    # are the machines up to date? Changes nothing
scripts/,backup-install             # install or update them all: after a change in scripts/backup-check
backup-credentials restic           # on a new machine: also "feed", and "check" with sudo
```

Moving a job or adding a machine: [2.5](docs/homelab-backup-restore.md#25-files-every-night-photos-vault-feed-settings).

### Is `sirius` all right?

Heat, drive, load, disk, last night's file backups and alerts, with one verdict. It only reads. On
any machine that can SSH to `sirius` (`orion`); without a kubeconfig it skips the cluster's part:

```sh
scripts/,sirius-status
```

### Back up now

Before anything risky, on any machine with a kubeconfig of the cluster and SSH to the
servers (`orion`):

```sh
scripts/,backup-now                 # everything, files included
scripts/,backup-now --no-restic     # databases and volumes only: quicker
scripts/,backup-now --check         # start nothing: is every backup fresh?
```

### Restore

On `orion`. It asks for the secrets first, then runs by itself, and checks the
result at the end. If it stops, it says why; run the same command to continue.

```sh
scripts/restore/homelab-restore --mode drill              # practice, on the laptop "drill"
scripts/restore/homelab-restore --mode real               # a disaster: a new, empty sirius
scripts/restore/homelab-restore --mode drill --teardown   # remove the practice cluster
```

**Have ready**, from the password manager:

1. the restic repository, access key ID, secret access key and password;
2. the cluster age key: it opens every other secret in this repository;
3. a new GitHub token: `core-infra` only, Administration and Contents, read and write.

Also the target's `sudo` password and, for a drill, the passphrase of its 1 TB disk.

**Real mode has never been run**, and a few steps in it are by hand. Read
[section 7](docs/homelab-backup-restore.md#7-automation) first.

### Is it all there?

```sh
scripts/restore/homelab-verify --mode real --no-photos    # production, read-only, under a minute
scripts/restore/homelab-verify --mode real                # and every photo: about an hour
```

### More

| For | Go to |
|---|---|
| The whole guide: what, where, how long it is kept | [`homelab-backup-restore.md`](docs/homelab-backup-restore.md) |
| Restoring by hand, stage by stage | [Section 4](docs/homelab-backup-restore.md#4-path-a-rebuild-from-git) |
| Only `sirius` died, or only `homelab` | [Section 5](docs/homelab-backup-restore.md#5-path-b-sirius-lost-homelab-alive), [section 6](docs/homelab-backup-restore.md#6-homelab-lost) |
| Something fails | [Troubleshooting](docs/homelab-backup-restore.md#9-troubleshooting) |
| When we last practised, and how it went | [Run log](docs/homelab-backup-restore.md#run-log) |
| Only Immich | [`immich-k3s-backup-restore.md`](docs/immich-k3s-backup-restore.md) |
| The scripts | [`restore/`](scripts/restore), [`backup-check/`](scripts/backup-check), [`,backup-now`](scripts/,backup-now), [`,backup-install`](scripts/,backup-install) |

## Layout

| Path | What |
|---|---|
| `clusters/` | Flux entry points: `homelab`, and `drill` for the restore drill |
| `infrastructure/` | The platform: Cilium, CoreDNS, cert-manager, Longhorn, CloudNativePG, the Gateways |
| `apps/` | What runs on the cluster |
| `scripts/` | `,core-status`, `,sirius-status`, `,backup-now`, `,backup-install`, `backup-check`, `restore`, `check-docs` |
| Other folders | One per Compose service. Several no longer run |

Secrets are `*.sops.yaml`
files, encrypted with sops and age. After cloning, install the pre-commit
guard from [section 7 of the build guide](docs/homelab-k3s.md#7-sops--age):
git doesn't clone hooks.

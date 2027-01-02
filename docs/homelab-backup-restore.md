# Homelab k3s: backup and restore

How the cluster built in [`homelab-k3s.md`](./homelab-k3s.md) is backed up,
and how it comes back: on the same machines after a loss, or on a separate
cluster as a drill. The goal is the services and their data, not a
byte-identical copy of the old cluster.

It is written for a person or an agent to follow top to bottom. Every block
that can destroy data starts with a hostname guard. **Agents: read
[For agents](#for-agents-running-this-procedure) before running anything.**

| Runbook | Used for |
|---|---|
| [`homelab-k3s.md`](./homelab-k3s.md) | Building the cluster. Sections 3–9 are reused here as stages |
| [`immich-k3s-backup-restore.md`](./immich-k3s-backup-restore.md) | Immich in depth: database recovery (6.2), library restore (6.3), checks (8) |
| [`coredb-backup-restore.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/deploy/coredb-backup-restore.md) | The gateway's own `pg_dump` files |
| [`coreban-vault.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/deploy/coreban-vault.md) | The vault worker. **Its rule for agents applies here too** |
| [`immich-restore-drill.md`](./immich-restore-drill.md) | The Compose-era drill. Its section 12 (a timer for `,backup-homelab`) is replaced by 2.5 here |

- [For agents running this procedure](#for-agents-running-this-procedure)
- [1. The design](#1-the-design)
- [2. Backups: set up, and know they work](#2-backups-set-up-and-know-they-work)
- [3. The pass bar](#3-the-pass-bar)
- [4. Path A: rebuild from Git](#4-path-a-rebuild-from-git)
- [5. Path B: `sirius` lost, `homelab` alive](#5-path-b-sirius-lost-homelab-alive)
- [6. `homelab` lost](#6-homelab-lost)
- [7. Automation](#7-automation)
- [8. Drill schedule](#8-drill-schedule)
- [9. Troubleshooting](#9-troubleshooting)
- [Run log](#run-log)

---

## For agents running this procedure

1. **Know the mode before the first command.** `real` rebuilds production
   on `sirius` and `homelab`. `drill` builds a separate cluster and must
   never change production. Section 4.1 lists every difference. If you
   cannot tell which mode the owner asked for, stop and ask.
2. **Hostname guards are not optional.** Run every guarded block as
   written. In a drill, no command runs on `sirius` or `homelab` except
   reads that the owner approved.
3. **A drill never writes to production's backups or names.** No
   `restic backup`, `forget` or `prune` **on production's repository** (2.7 uses
   one of its own); no `,backup-now`; no CloudNativePG archiving; no
   Longhorn recurring jobs; no etcd snapshots to the `etcd/` folder; no
   change to the `k3s.lab` or `*.lab` records; no tailnet routes advertised
   (`tailscale set --advertise-routes`); no `cloudflared`; no Syncthing.
   **And no deleting Longhorn `Backup`, `BackupVolume` or `SystemBackup`
   objects on the drill:** its Longhorn mirrors production's B2 store, so
   deleting one there deletes the real backup. Deleting the drill's own
   volumes, claims and PVs is safe, and so is removing k3s (4.10).
4. **The vault holds the owner's journal** (`AGENTS.md`, "Homelab vault").
   Restoring `~/vault` copies the journal, so ask the owner before stage 2
   **each run**, and run the restic restore only with their yes. Check the
   result with counts only, as pass bar check 6 does; list, print or open
   nothing under `~/vault` outside `~/vault/core`.
5. **Keep a state file** (`~/restore-state`, one line per finished stage:
   `stage-3 done 2026-12-12T10:04`). Resume from the first stage not in it.
   Each stage's **Verify** must pass before its line is written.
6. **Finish with the run log** at the end of this document: date, mode,
   what failed, how long each stage took.

---

## 1. The design

### 1.1 What is backed up

| Layer | What | Tool | Where | When | Kept | Data at risk |
|---|---|---|---|---|---|---|
| Services | Every manifest, chart version, and Secret (sops-encrypted) | Git | GitHub `core-infra` | Every push | Full history | Nothing |
| Keys | age key, k3s token and `config.yaml`, restic credentials, tunnel JSON, GPG key | Off-site store | Password manager + paper ([`homelab-k3s.md`](./homelab-k3s.md) section 2) | On change | Forever | Nothing |
| Databases | `coredb`, Immich's database, `gitea-db` | CloudNativePG, Barman Cloud plugin | `b2://<B2_CLUSTER_BUCKET>/cnpg/<db>` | WAL continuously, base daily | 30 days, any second in it | Minutes |
| Databases, second copy | Logical dumps | The gateway's `pg_dump`; Immich's nightly dump | Longhorn volume `coregateway-backups`; `library/backups` | Nightly | 3; 14 | A day |
| Volumes | Every Longhorn volume (ntfy, gateway dumps, Gitea, Grafana, ML cache) | Longhorn backups | `…/longhorn` | 02:30 | 14 | A day |
| Volume records | Longhorn's PVs, PVCs, volumes, recurring jobs | Longhorn system backup | `…/longhorn` | 03:15 | 7 | A day |
| Feed attachments | Images and videos in coreban's Feed | rclone from R2 to a folder, then restic (`backup-feed`, 2.6) | The restic bucket | 04:00 | Until pruned | A day |
| Immich library, on `sirius` | Every file | restic (`backup-photos`, 2.5) | The restic bucket | 03:00 | Until pruned | A day (the phone keeps new photos) |
| Vault, on `sirius` | `~/vault` | restic (`backup-vault`, 2.5) | The restic bucket | 03:40 | Until pruned | A day; Syncthing's other copies hold less |
| Compose settings, on `homelab` | Settings files of Traefik, Glance and BentoPDF, and the old Compose files | restic (`backup-settings`, 2.5) | The restic bucket | 03:20 | Until pruned | A day |
| Cluster state | Every Kubernetes object | k3s etcd snapshots | `…/etcd` | Every 6 h | 7 days | 6 hours; used by path B only |

Not restored, because they rebuild themselves: Grafana's, the metrics' and the logs'
volumes (on `local-path`, never backed up; the dashboards come from the chart), Valkey's queue, container
images.

The two database rows give `coredb` and Immich's database two independent
copies, made by different tools. Section 3 uses that:
a restore passes only when the two agree. Immich's two are also in different
buckets; `coredb`'s are both in the cluster bucket, because its dumps leave the
house inside a Longhorn volume. The dumps hold the database only: the Feed's images
and videos are the "Feed attachments" row. `gitea-db` has only the first; its
check is that it agrees with Gitea's files (check 9).

**Two buckets, on purpose** (2026-12-29). The cluster bucket holds what the cluster
writes itself: etcd, Longhorn, CloudNativePG. The restic bucket holds the files:
photos, vault, Feed, settings. The cluster's B2 key is limited to its own bucket, so a
mistake or a break-in in the cluster can't delete the photos' backup. One bucket would not
be cheaper: B2 charges for the data stored, not for the number of buckets. **Never
delete the restic bucket**: it holds the only off-site copy of the photos.

### 1.2 Why these tools, and not Velero

Velero backs up Kubernetes objects and the files in volumes. Here it would
add a fourth tool and replace none:

- **Objects are already in Git.** Flux rebuilds every Deployment, Secret and
  route from `core-infra`. A second copy of them is a second truth that can
  disagree with the first.
- **It cannot back up `hostPath` volumes**, which is how the vault and the
  journal are mounted (Velero's file-system backup documents this limit).
  restic would stay for them anyway.
- **Copying a live database's files is not a database backup.**
  CloudNativePG's WAL archive gives a consistent restore to any second, and
  it would stay too.
- **Velero shares one encryption key across all its repositories**, and
  anyone with access to the bucket can decrypt them. restic encrypts with
  its own password.

restic stays because the data it covers is plain files on a host, outside
Kubernetes. Those restores need no cluster at all, which is also the way back
to Compose ([`immich-k3s-backup-restore.md`](./immich-k3s-backup-restore.md)
section 6.6). It has been restored from before
([`immich-restore-drill.md`](./immich-restore-drill.md)).

Revisit Velero if apps arrive whose data lives in Longhorn volumes with no
native backup and no way to stop them cleanly. Longhorn's own backups cover
that case today.

### 1.3 Two restore paths, one drill

| Path | Use it when | Uses | Section |
|---|---|---|---|
| **A. Rebuild from Git** | Both nodes lost; the cluster is broken beyond repair; **every drill** | Git, the keys, CloudNativePG, Longhorn and restic backups. Not etcd | 4 |
| **B. etcd snapshot onto a new `sirius`** | `sirius` died, `homelab` still runs; a k3s upgrade went wrong | The etcd snapshot, then A's data steps for what was on `sirius`'s disk | 5 |
| `homelab` lost | `homelab` died, `sirius` runs | A rejoin; nothing irreplaceable is on `homelab` | 6 |

Path A is the main one because it depends on nothing from the old cluster:
not its node names, addresses, certificates or volume records. That is also
why it can run on a separate cluster. **The drill is path A in drill mode**,
so every drill tests the procedure a real loss would use.

---

## 2. Backups: set up, and know they work

### 2.1 Where each backup is set up

| Backup | Set up in |
|---|---|
| etcd snapshots | [`homelab-k3s.md`](./homelab-k3s.md) section 4 |
| Longhorn volume backups (`nightly-b2`) | [`homelab-k3s.md`](./homelab-k3s.md) section 10.2 |
| Longhorn system backup (`nightly-system`) | [`homelab-k3s.md`](./homelab-k3s.md) section 10.2 |
| Off-site store contents | [`homelab-k3s.md`](./homelab-k3s.md) section 18 |
| Immich's database | [`immich-migration.md`](./immich-migration.md) section 5.2 |
| `coredb` | [`homelab-k3s.md`](./homelab-k3s.md) section 15.8 |
| `gitea-db` | [`homelab-k3s.md`](./homelab-k3s.md) section 16.4 |
| Every database's recovery form | Section 2.2 below |
| The restic jobs, on any machine | Section 2.5 below; the Feed's token, 2.6 |
| The daily check | Section 2.3 below |
| All of it at once, by hand | Section 2.4 below |
| Proving the scripts on another machine | Section 2.7 below |

### 2.2 Databases are kept in their recovery form

A CloudNativePG `Cluster` reads its `bootstrap` block only when it is
created, and changing the block later is allowed and ignored. So **once a
database's first base backup is in B2**, change its manifest in Git from
`initdb` to `bootstrap.recovery`, and leave it so. A cluster created from
Git then recovers from B2 by itself, in a real restore or a drill, with no
edit at the worst moment.

Each archive in the bucket is a lineage, named by `serverName`. The
lineages are counted: `coredb`, then `coredb-g2`, `coredb-g3` (Immich's:
`immich-database`, `immich-database-g2`, as in
[`immich-k3s-backup-restore.md`](./immich-k3s-backup-restore.md) section 6.2):

```yaml
# apps/coregateway/coredb.yaml, in its recovery form (Immich's database.yaml has the same shape)
spec:
  bootstrap:
    recovery:
      source: origin
      database: coredb                # or the default name, `app`, is assumed
      owner: neondb_owner
      secret: {name: coredb-owner}
  externalClusters:
    - name: origin
      plugin:
        name: barman-cloud.cloudnative-pg.io
        parameters:
          barmanObjectName: coredb-b2
          serverName: coredb            # the lineage to read from
  plugins:
    - name: barman-cloud.cloudnative-pg.io
      isWALArchiver: true
      parameters:
        barmanObjectName: coredb-b2
        serverName: coredb              # the lineage it writes: the same, while this cluster lives
```

A new cluster refuses to archive into a lineage that already has files
("Expected empty archive"), which protects the history it recovers from.
So a **real** path A restore first moves the write side to the next
lineage, and afterwards the read side follows (4.8 and 4.10). A drill never
writes, so it changes neither (4.1).

`kubectl apply --dry-run=server` rejects this change ("Only one bootstrap method"),
because it keeps the old `initdb`. Flux replaces it. Test it the way Flux applies:
add `--server-side --field-manager=kustomize-controller --force-conflicts`.

**Verify**, after switching each database:

```sh
grep -A2 'bootstrap:' apps/coregateway/coredb.yaml apps/immich/database.yaml apps/gitea/database.yaml   # all: recovery
flux get kustomization apps                         # Ready: the change was accepted and ignored
```

### 2.3 The daily backup check

A backup nobody checks stops silently. A systemd timer checks every layer at
06:00 and posts to ntfy only when something is wrong. It runs on the machine that
`scripts/backup-check/jobs` names (`sirius`), on the host, so it needs no image. ntfy runs in the
cluster, so it retries a post for about two minutes, and an outside check
listens for its silence (the heartbeat, below).

| Check | Fails when |
|---|---|
| etcd | `k3s etcd-snapshot ls` has no `s3` snapshot newer than 7 hours |
| CloudNativePG | For `coredb`, Immich and `gitea-db`: no `Backup` in phase `completed` newer than 26 hours, or the cluster's `ContinuousArchiving` condition is not `True` |
| Gateway dumps | The newest finished dump of `coredb` in the gateway's `/backups`, nightly or manual, is older than 26 hours. The volume's own check below says nothing about the dumps in it |
| Longhorn volumes | Any volume's newest backup is older than 26 hours (`kubectl -n longhorn-system get backups.longhorn.io`) |
| Longhorn system | No `SystemBackup` in state `Ready` newer than 26 hours |
| restic | For any line in `jobs`: the newest snapshot of that job **from that machine** is older than 26 hours. A copy made by hand somewhere else doesn't count |
| Syncthing | On the machine that backs up the vault: `syncthing@<user>` isn't running, the vault's folder is missing, paused, in error or has files that didn't sync, or no other device was seen for 48 hours (`ST_MAX_H`). `backup-vault` can't tell: it proves only what reached the disk. `homelab`'s always-on copy counts as a device, so this doesn't notice a phone that alone stopped syncing. Counts only, never a file's name |
| restic data | Sundays only: `restic check --read-data-subset=5%` fails |

It lives in `core-infra/scripts/backup-check`, with the jobs of 2.5, and is
installed with them:

| What | Where |
|---|---|
| Script | `/usr/local/bin/backup-check`, a link into `/usr/local/lib/homelab-backup`, run as root by `backup-check.service` |
| Timer | `backup-check.timer`, daily at 06:00, `Persistent=true` (a missed run happens at boot) |
| Settings | `/etc/backup-check/env`, `root:root`, mode `600`: it holds the token and the heartbeat's URL. Not in Git. `sudo backup-credentials check` writes it. Nothing in it has to be saved elsewhere: the token can be made again, and the URL is on Healthchecks.io |
| ntfy login | User `backup-check`, **write-only** to `homelab-backups` and nothing else, with one token |

CloudNativePG is skipped, not failed, until its first `Cluster` appears. A
missing `RESTIC_ENV` fails the check; `RESTIC_ENV=skip` leaves restic out on
purpose. The CloudNativePG times are read from the `Backup` objects, not from the
`Cluster` status: with the Barman Cloud plugin, the `Cluster`'s
`lastSuccessfulBackup` fields are deprecated and stop updating.

The address is in the env file: `https://ntfy.lab.ejsadiarin.com`, the ntfy in
the cluster (build guide, section 16.1). `NTFY_RESOLVE` was for the Compose
ntfy and is no longer needed.

<a id="heartbeat"></a>**The heartbeat.** The check says nothing when all is well, so by itself a
stopped timer, `sirius` being off or a revoked ntfy token looks the same as good
news. When everything is fresh **and** ntfy still takes the token, it pings
`HEARTBEAT_URL`. The service there emails when no ping came for a day, so it also
emails when a backup is stale. Without a `HEARTBEAT_URL` the log says so and
nothing listens. **Set since 2026-12-29; the email (step 6) proven on 2026-12-30.**
The cluster's own alerts have a second, separate check: build guide,
[section 17.3](./homelab-k3s.md#173-alerts-to-ntfy-and-a-dead-man-check), with what to do when an email comes.

1. The scripts on `sirius` must be the ones of 2026-12-29 or later:
   `scripts/,backup-install --status` says "up to date". If not, `scripts/,backup-install`.
2. Make a free account at Healthchecks.io, with an email address you read. Under
   the project's **Integrations**, email is on. Save the login in the password manager.
3. **Add Check** (ignore the sample check, if there is one): name `homelab-backups`, schedule **Simple**, period **1 day**, grace
   **2 hours**. Copy its ping URL (`https://hc-ping.com/…`). It is a secret: whoever
   has it can fake a ping.
4. `ssh -t sirius 'sudo backup-credentials check'`, and paste it. It is not shown. It
   ends with `SAVED: the token works; heartbeat: set`. To change the URL later, add
   `--replace`: it then asks for the ntfy token too.
5. `ssh -t sirius 'sudo systemctl start backup-check'`, and see the ping arrive on the
   site: the check turns green. No `HEARTBEAT_URL` or `FAIL` line in
   `journalctl -u backup-check -n 20` means the ping was accepted.
6. Prove the email, on the site; the timer stays on. Set the schedule to period **1 minute**,
   grace **1 minute**: the last ping is then too old, and the check goes down. Wait for the
   email that says **down**; the one that says "up" proves nothing. On 2026-12-30 it came some minutes
   after the site showed the check as down, so give it time. Then set **1 day** and **2 hours** again, and
   repeat step 5: the check must be green.

**Install.** Make the token once, on the laptop, then give it to the machine
that runs the check, which asks for it and tries it. The ntfy CLI writes to
stderr, hence the `2>&1`:

```sh
kubectl -n ntfy exec deploy/ntfy -- sh -c 'NTFY_PASSWORD="$(head -c 24 /dev/urandom | base64)" ntfy user add backup-check'
kubectl -n ntfy exec deploy/ntfy -- ntfy access backup-check homelab-backups write-only
kubectl -n ntfy exec deploy/ntfy -- ntfy token add backup-check 2>&1 | grep -o 'tk_[a-z0-9]*' | wl-copy   # to the clipboard, not the screen
ssh -t sirius 'sudo bash ~/backup-install/backup-credentials check'       # paste it here
```

Then install it with the other jobs (2.5). The check can run on any machine: on
one that isn't a k3s server, put a kubeconfig that root can read in
`/etc/backup-check/env` (`KUBECONFIG=…`). By hand, from any machine with a
kubeconfig, changing and sending nothing: `scripts/backup-check/backup-check --dry-run`.

To change the script later, use `,backup-install` (2.5); the env file stays.
`scripts/backup-check/test-backup-check` tests the script against a made-up
cluster and ntfy: run it after a change.

**Verify**

```sh
ssh sirius 'systemctl list-timers backup-check.timer'        # next run 06:00
ssh -t sirius 'sudo systemctl start backup-check; sudo journalctl -u backup-check -n 10'   # "all backups fresh"
```

Then make it fail on purpose, on `sirius`. Age limits of zero make every
backup too old, and the alert must reach the phone:

```sh
sudo env MAX_H=0 ETCD_MAX_H=0 /usr/local/bin/backup-check; echo "rc=$?"
#   a FAIL line for every backup, rc=1, and "Backup check failed on sirius" in homelab-backups
```

### 2.4 Every backup now: `,backup-now`

The nightly jobs each run by themselves, so one that fails does not stop the
others, and 2.3 checks them all in one place. `,backup-now`
(`core-infra/scripts/,backup-now`) starts the same backups by hand, waits, and
prints one pass/fail list. Run it before anything risky, from any machine with
`kubectl`, `jq`, a kubeconfig of the cluster and SSH to the machines in 2.5. It
knows the cluster by what Flux runs on it, so it refuses the drill's:

```sh
,backup-now               # everything
,backup-now --no-restic   # the cluster only, a few minutes
,backup-now --check       # starts nothing: the age of every cluster backup, and of the files' where restic has its credentials
```

| Part | What it does |
|---|---|
| Databases | A CloudNativePG base backup of every `Cluster` |
| Volumes | Longhorn's `nightly-b2`, a check that every volume has a new backup, then `nightly-system` |
| Host files | The restic jobs of 2.5, each on its machine, over SSH |
| etcd | Only its age: k3s snapshots it every 6 hours |

It stops nothing: the apps stay in use while it runs (16 minutes on 2026-12-30). It
doesn't make new logical dumps: it takes along the newest ones that CORE and Immich made
at 02:00. For a fresh one of CORE's, use its Backups page first. Let photo uploads finish
before you start, and run migrations after it, not during.

Each run counts towards what Longhorn keeps (14 volume and 7 system backups),
so every extra run shortens that history by a night. It is not a restore
script: that is section 7's `homelab-restore`, written after the first full
drill.

### 2.5 Files, every night: photos, vault, Feed, settings

Four restic jobs, each a script with a systemd timer on the machine that holds
the files. They don't need the cluster, so they also run while it is down.

**Which machine backs up what is in one file, `scripts/backup-check/jobs`.** The
installer, the jobs, the daily check, `,backup-now` and `homelab-restore` all read it.
Nothing else names a machine. Today:

| Time | Script | On | What | restic tag |
|---|---|---|---|---|
| 03:00 | `backup-photos` | `sirius` | The Immich library, with the database dump Immich made at 02:00 | `photos` |
| 03:20 | `backup-settings` | `homelab` | The settings of the services still on Compose, and the old Compose files of what moved | `settings` |
| 03:40 | `backup-vault` | `sirius` | `~/vault`, without Syncthing's old versions | `vault` |
| 04:00 | `backup-feed` | `sirius` | The images and videos in CORE's Feed, copied from R2 first (2.6) | `feed` |

Each one then proves its snapshot: nothing on disk is missing from it, and
random files (for the settings, every file) come back from B2 intact. They print
totals, never the name of a file in the vault. By hand: run the script by its name.

A failure is reported twice:

- **At once:** the failed service starts `backup-alert@`, which posts to
  `homelab-backups` from the machine that has the check's token (`sirius`), and to
  `backups` from any other. It never sends
  the log, which can hold file names.
- **At 06:00:** the daily check (2.3) finds no fresh snapshot. This also catches
  a timer that never ran.

Without the restic password or the access keys they stop and say which one is
missing; both come from the off-site store.

**Install or update**, on the laptop. Needed after a change in
`scripts/backup-check/`, not on a schedule. Safe to run again; credentials are
never touched:

```sh
scripts/,backup-install --status   # changes nothing: which machines are up to date?
scripts/,backup-install            # every machine in jobs; asks for each one's sudo password
```

It copies the folder to `~/backup-install` on each machine and runs `install` there,
which puts the scripts in `/usr/local/lib/homelab-backup`, links them in
`/usr/local/bin`, sets up the timers of that machine's jobs, and takes off those that
moved away. It names what a job still lacks ("NOT READY").

**A new machine, or a job that moves:**

1. On it, install `restic` (0.16 or newer: Debian 12's is too old), `jq`, `curl`, and
   `rclone` for the Feed.
2. Change the job's line in `jobs`, push, and run `scripts/,backup-install <old> <new>`.
   The first time it says what is missing.
3. Give it the credentials. Each asks, tries the values, prints none, and leaves what
   works alone:

   ```sh
   bash ~/backup-install/backup-credentials restic       # from the off-site store
   bash ~/backup-install/backup-credentials feed         # only for the Feed: 2.6
   sudo bash ~/backup-install/backup-credentials check   # only for the daily check: 2.3
   ```

4. Run `,backup-install <new>` again, then the job by its name: `BACKUP OK`. The first
   run reads every file, but uploads only what the repository lacks.

| By hand | |
|---|---|
| `backup-vault --check` | Only proves the newest snapshot |
| `backup-vault --here` | On a machine that `jobs` doesn't give the job to. Without it, it stops: that copy may be older. Such a snapshot carries that machine's name, so the daily check still notices when the nightly one stops, and a restore doesn't take it by mistake |
| `backup-vault --path <folder>` | The files are somewhere else |

A failed upload is tried three times, a few minutes apart. Two runs of one job
never overlap: the second waits.
`scripts/backup-check/test-backup-jobs` runs all of this in throwaway Debian,
Ubuntu and Fedora containers: run it after a change.

**Verify**, on the machine:

```sh
sudo systemctl start backup-vault.service; journalctl -u backup-vault -n 8 -o cat   # BACKUP OK; the same for each job
sudo systemctl start backup-alert@test.service           # the phone: "test failed on <machine>"
sudo systemctl start backup-check.service; journalctl -u backup-check -n 17 -o cat  # on the check's machine: four "restic, …" lines, all fresh
```

`backup-gitea`, Gitea's own export, ran until Gitea moved to the cluster on
2026-12-26. Its snapshots stay in the repository, tag `gitea`.

`,backup-homelab`, in the vault, did all of this by hand until 2026-12-25. Its old
snapshots stay in the repository.

### 2.6 The Feed's images and videos

They live in Cloudflare R2, not in the cluster. `backup-feed` copies them to
`~/services/coreban-attachments` on the machine `jobs` names (`sirius`), then restic
takes that folder to B2:

| | |
|---|---|
| R2 token | Its own, **read-only**, on that machine only: `~/services/restic/feed-r2-env`, mode `600`. CORE's own token, which can write, stays in the cluster |
| Deleted in the Feed | Gone from the folder the next night; still in the older snapshots |
| More than half of the files gone from R2 | It stops and alerts, and copies nothing. If you deleted them yourself: `backup-feed --accept-deletions` |
| Proof, each night | The folder equals R2; every file is in the snapshot; 20 random files come back from B2 intact |

**Set up**, once, and again after losing `sirius`. The token is not in the
off-site store: make a new one.

1. Cloudflare → R2 → **Manage API tokens** → **Create API token**: name
   `feed-backup`, **Object Read only**, **Apply to specific buckets only** →
   `coreban-attachments`, TTL forever.
2. On the Feed's machine (`sirius`); it asks for the three values that page shows, and prints none:

   ```sh
   sudo apt install rclone
   bash ~/backup-install/backup-credentials feed
   sudo bash ~/backup-install/install
   sudo systemctl start backup-feed.service; journalctl -u backup-feed -n 8 -o cat --no-pager   # BACKUP OK
   ```

**Restore.** Losing the homelab does not touch R2: the restored CORE finds its
files there, and nothing needs doing. Only when R2 lost files, on any machine with
restic's credentials (`--host` is the machine in the `feed` line of `jobs`):

```sh
set -a; . ~/services/restic/restic-env; set +a
restic snapshots --host sirius --tag feed                      # pick one from before the loss
restic restore <id> --target ~/feed-restore --verify
```

Then make a temporary R2 token with **Object Read & Write** on the bucket, and
copy back only what R2 lacks (`--ignore-existing`; never `sync`, which deletes):

```sh
printf 'Endpoint: '; read -r E; printf 'Access key ID: '; read -r K; printf 'Secret access key: '; read -rs S; echo
export RCLONE_CONFIG_R2_TYPE=s3 RCLONE_CONFIG_R2_PROVIDER=Cloudflare RCLONE_CONFIG_R2_REGION=auto RCLONE_CONFIG_R2_NO_CHECK_BUCKET=true \
  RCLONE_CONFIG_R2_ENDPOINT="$E" RCLONE_CONFIG_R2_ACCESS_KEY_ID="$K" RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$S"
rclone copy --ignore-existing --dry-run ~/feed-restore/home/ejs/services/coreban-attachments r2:coreban-attachments   # then without --dry-run
```

Open the Feed and look, then delete the temporary token and `~/feed-restore`.
Files of notes deleted on purpose come back too if the snapshot is older than
the deletion: they take space, and no note shows them.

### 2.7 Prove the scripts on another machine

**Passed on 2026-12-29/30, every check in the table** (run log), the last one being a full
`,backup-now` on production: `ALL GOOD` in 16 minutes. Before that, the scripts passed
`test-backup-jobs` in Debian 13, Ubuntu 24.04 and Fedora containers. **Installed on `sirius`
and `homelab` on 2026-12-29**; all four file jobs ran by their timers in the night of
2026-12-30, each `BACKUP OK`, and the 06:00 check that followed found `all backups fresh`.

Do it on `drill`, after a restore, so there are real photos and
a real vault to back up. **It must never write to production's repository**, so it
gets one of its own, on its own disk. The vault holds the journal: ask the owner
first, and show totals only.

The laptop's system disk is **not encrypted**; its 1 TB disk is. So restore with the whole
library, which puts the photos and the vault on the 1 TB disk, and keep the throwaway
repository there too. It is a second copy of both: look at the free space first.

```sh
[ "$(hostname)" = drill ] || echo "STOP: this is not drill"
B=/mnt/bigdisk/restore-drill                   # set it again in a new terminal
mountpoint -q /mnt/bigdisk && mountpoint -q ~/vault || echo "STOP: the 1 TB disk is not mounted"
df -h /mnt/bigdisk; du -sh ~/services/immich/library
# 1. The scripts, from orion:  tar -C scripts/backup-check -cf - . | ssh drill 'mkdir -p ~/backup-try && tar -C ~/backup-try -xf -'
# 2. A throwaway repository. backup-credentials asks: /mnt/bigdisk/restore-drill/restic-try, Enter, Enter, the password "try"
sudo apt install -y restic jq rclone
printf 'try\n' > ~/try-pw && restic init -r $B/restic-try --password-file ~/try-pw
```

`backup-credentials` asks questions, so paste it alone: it would take the next lines as answers.

```sh
bash ~/backup-try/backup-credentials restic
```

```sh
# 3. STOP here unless this prints /mnt/bigdisk/restore-drill/restic-try, not s3:…
( . ~/services/restic/restic-env; echo "$RESTIC_REPOSITORY" )
# 4. This machine's jobs, then install
printf 'photos drill ~/services/immich/library\nvault drill ~/vault\n' > ~/backup-try/jobs
sudo bash ~/backup-try/install                 # INSTALLED on drill: photos vault
sudo bash ~/backup-try/install                 # the same again
```

| Check | Passes when |
|---|---|
| Each job, by its timer's service | `sudo systemctl start backup-vault`, then `sudo systemctl start --no-block backup-photos` (hours for the whole library: it reads and writes the same disk); `journalctl -u backup-photos -u backup-vault -o cat --no-pager`: `BACKUP OK` twice, no file name |
| Twice in a row | The second run is `BACKUP OK` too, and quick |
| It comes back | `restic restore` of the photos to another folder on the 1 TB disk (one year of them if space is short), then `diff -rq` with the library: no difference |
| A failure is loud | Rename `$B/restic-try` and start one job: three tries, then failed, after 6 minutes. Then put the name back. The alert starts but can't reach the phone from a drill (a certificate error on 2026-12-30): look at `systemctl status backup-alert@backup-vault` |
| The wrong machine | With `drill` changed to another name in `jobs` and installed: refused without `--here`, `BACKUP OK` with it |
| The wrong cluster | On `orion`, `KUBECONFIG=~/.kube/drill.yaml scripts/,backup-now --check` says `STOP: this kubeconfig is for ./clusters/drill`. **Never work around that**: the drill's Longhorn writes to production's store |
| On production, from `orion` | `scripts/,backup-install --status` up to date on both; a full `scripts/,backup-now`: `ALL GOOD` |

Afterwards, on `drill`, **before the teardown** (4.10), which locks the 1 TB disk. Delete
the folder of the "It comes back" test too:

```sh
[ "$(hostname)" = drill ] || echo "STOP: this is not drill"
sudo bash ~/backup-try/install --remove
rm -rf /mnt/bigdisk/restore-drill/restic-try ~/try-pw ~/backup-try ~/services/restic ~/.cache/homelab-backup
```

Write the result in the run log, and correct the first paragraph here.

---

## 3. The pass bar

A restore is done when every line passes. Each one is a command with a
yes-or-no answer, so a script can run them all (section 7). In a drill,
replace `*.lab` URLs with requests to the drill cluster's `internal` Gateway
(`curl -k --resolve core.lab.ejsadiarin.com:443:<ADDRESS>` from a pod; `-k`
because a drill has the staging certificate).

| # | Check | Passes when |
|---|---|---|
| 1 | Platform | Every node `Ready`; `flux get kustomizations` and `flux get helmreleases -A` all `Ready` |
| 2 | `coredb` recovered | The `coredb` cluster has a ready primary. Load the newest gateway `pg_dump` (in the restored `coregateway-backups` volume) into a scratch database on the same cluster: every table's row count in `coredb` is at least the scratch copy's, minus 1 % or 2 rows, whichever is more (rows deleted since the dump), and no table lost all its rows. Drop the scratch database |
| 3 | `coredb` fresh | The recovery ended within 15 minutes of the loss (real), or of the newest WAL in B2 (drill): the `recovery` log line in the first instance. The recovery pod and its log are gone within hours: read it straight after stage 6 |
| 4 | Immich's database | The same check against the newest nightly dump in `library/backups`, for the asset, album and face tables |
| 5 | Immich's library | Every original matches its stored SHA-1 ([`immich-k3s-backup-restore.md`](./immich-k3s-backup-restore.md) section 8.2). In a sample drill, every restored original does |
| 6 | The vault | The file count under the restored `~/vault` equals the count in the restic snapshot it came from: `restic --no-lock ls <id> --recursive /home/ejs/vault --json \| jq -r 'select(.type=="file") \| .type' \| wc -l`. Count the folder before `apps` starts: the vault worker adds files |
| 7 | Longhorn volumes | Every restored volume attached and `Healthy` (or `Degraded` on a one-node drill) |
| 8 | Services answer | `core.lab.ejsadiarin.com` returns 200, and logging in through `/api/auth/` with the admin account works; Immich `/api/server/ping` answers `pong`; ntfy `/v1/health` is healthy; Gitea `/api/healthz` reports `pass`; coreban's Settings → Vault reports the worker running |
| 9 | Gitea | Its database (from B2) and its files (from Longhorn) name the same repositories, and `git fsck --connectivity-only` passes on each |
| 10 | Backups resume (real only) | The section 2.3 check passes the next morning |

For checks 2 and 4 a scratch database is not needed: count the rows of each
`COPY` block in the dump (`pg_restore --data-only -f -` for the gateway's,
`gunzip` for Immich's) and compare them with the live tables' counts.

Two independent copies of each database must agree (checks 2 and 4). That
catches the failure that matters most: a restore that "works" but brings
back an empty or partial database.

---

## 4. Path A: rebuild from Git

### 4.1 Modes: real and drill

| | `real` | `drill` |
|---|---|---|
| Machines | `sirius` and `homelab` | One separate machine, prepared as in the build guide's section 18, "The drill machine" (sizes and options; a spare laptop here). Host name `drill`; k3s `node-name: sirius`, so pins to `sirius` still match |
| Flux path | `clusters/homelab` | `clusters/drill`: `clusters/homelab` with the patches below |
| etcd snapshots | As in [`homelab-k3s.md`](./homelab-k3s.md) section 4 | Local only: no `etcd-s3*` lines. S3 retention prunes the whole folder, so a drill uploading to `etcd/` would delete production's snapshots |
| `tls-san` | As production | `<DRILL_TS_IP>` only. The `k3s.lab` record is not touched |
| API address | `k3s.lab.ejsadiarin.com`, in Cilium's `k8sServiceHost` and in `~/.kube/homelab.yaml` | `<DRILL_TS_IP>` (`100.75.182.39` for the drill laptop), never `k3s.lab`: that name is production's `sirius`. Cilium gets `k8sServiceHost: <DRILL_TS_IP>`, by `--set` in the manual install and as a `HelmRelease` patch in `clusters/drill`. The kubeconfig goes to its own file, `~/.kube/drill.yaml` (section 4's copy, with `sed "s/127.0.0.1/<DRILL_TS_IP>/"`), and every drill command runs with `KUBECONFIG=~/.kube/drill.yaml`. Check before each `flux` or `kubectl` write: `kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}'` prints `https://<DRILL_TS_IP>:6443`. `kubectl get nodes` cannot tell the two apart: the drill's node is also named `sirius` |
| Network card | Each node's wired card, matched by Cilium's `devices: ["!enp1s0", "en+", tailscale0]` ([`homelab-k3s.md`](./homelab-k3s.md) section 5.2) | The drill laptop is on Wi-Fi, `wlp2s0`, which `en+` does not match (its wired port is `enp1s0`, the name production's list excludes). So `<DRILL_NIC>` is `wlp2s0`: Cilium gets `devices: [wlp2s0, tailscale0]`, by `--set` in the manual install and as a `HelmRelease` patch in `clusters/drill`, and section 3.1's `<NIC>` (`accept_local`, the LAN guard) is `wlp2s0`. Check it with `ip -br -4 addr` before each drill |
| CloudNativePG | Recovers from B2, archives to the next lineage (2.2) | Recovers from B2; `plugins`, `ScheduledBackup`s and the retention removed, so nothing is archived or deleted. `coredb` and its pooler with `instances: 1` |
| Longhorn | Restores, then backs up as usual | Restores; `RecurringJob`s deleted from Git and from the restored set (4.7). The same B2 store as production, read and written by the same key: never delete a `Backup`, `BackupVolume` or `SystemBackup` there (rule 3 above) |
| restic | Restore, then the timers resume (`,backup-install`) | Production's repository: restore only, never `backup`, `forget` or `prune`. To try the backup scripts, a repository of the drill's own (2.7) |
| Library | All of it | A sample (4.4), or all of it on the quarterly full drill |
| `cloudflared` | Runs | Removed: it would join the production tunnel and serve real visitors |
| Tailnet routes | Every node advertises `172.31.255.1/32` and `.2/32` ([`homelab-k3s.md`](./homelab-k3s.md) section 13.2), once it is `Ready` | **Never.** If the drill machine carries `tag:server`, its routes would be approved at once and tailnet devices could be sent to the drill. Its `*.lab` checks run from a pod with `--resolve <name>:443:172.31.255.1` |
| Certificates | `letsencrypt-prod` | `letsencrypt-staging`, so drills never touch production's rate limits |
| coreban attachments | The real R2 token | A read-only R2 token: the attachment cleaner cannot delete production files |
| Anything the apps send out | Sent | Nothing leaves the cluster: `clusters/drill/no-outside.yaml`, below. The restored data holds the Web Push keys, the devices' subscriptions, the ntfy topics and the R2 token, and the drill has internet: it would send every missed reminder, late, to the owner's phone |
| CronJobs | Run | Suspended (`corefinance-worker` and anything else with outside effects) |
| Syncthing | Runs on `sirius` | Never installed |
| Names in DNS and Tailscale | Updated (4.9) | Unchanged |

`clusters/drill/` holds the same three Kustomizations as `clusters/homelab/`,
with Flux `patches` that make these changes. It is
written once, next to the real one, and every drill uses it unchanged.

The block on outgoing traffic is one extra manifest,
[`clusters/drill/no-outside.yaml`](../clusters/drill/no-outside.yaml): two
cluster-wide Cilium policies that deny every app pod the world outside the
cluster, and CORE the drill's own ntfy. A deny wins over the allow rules in
`apps/`. The database pods are left out, because they recover from B2.
Attachments then fail to load in the drill, which the drill accepts.

Check it before resuming `apps` (4.8), and again once the pods run:

```sh
kubectl get ciliumclusterwidenetworkpolicies            # both VALID True
kubectl -n immich exec deploy/immich-server -- bash -c 'timeout 5 bash -c "</dev/tcp/1.1.1.1/443" && echo OPEN || echo closed'   # closed
```

### 4.2 Stage 0: preflight

Needed in hand before anything else. From the off-site store:

- the cluster age key (`cluster.agekey`);
- restic: the restic repository (`s3:…`), its password, the access key ID and
  the secret access key (Backblaze calls them `keyID` and `applicationKey`);
- real mode only: the k3s server token is **not** needed (path A makes a new
  cluster with a new token). Store the new one when stage 3 prints it.

Access needed: GitHub (`core-infra`, a **new** fine-grained token for this
run's bootstrap, as in [`homelab-k3s.md`](./homelab-k3s.md) section 2,
expiring in 7 days and deleted in stage 8), the Cloudflare dashboard, the
Tailscale admin console.

The age key never goes to disk: paste it into a hidden prompt, on any machine
with `age` (the cluster key's recipient is the first one in `core-infra`'s
`.sops.yaml`; the second is the personal key):

```sh
printf 'Cluster age key (AGE-SECRET-KEY-1…): '; read -rs K; echo
R=$(printf '%s\n' "$K" | age-keygen -y 2>&1); unset K
[ "$R" = "$(grep -o 'age1[0-9a-z]*' core-infra/.sops.yaml | head -1)" ] && echo "age key matches" || echo "NO MATCH: $R"
unset R

printf 'Restic repository: '; read -rs RESTIC_REPOSITORY; echo
printf 'Restic password: '; read -rs RESTIC_PASSWORD; echo
printf 'Access key ID: '; read -rs AWS_ACCESS_KEY_ID; echo
printf 'Secret access key: '; read -rs AWS_SECRET_ACCESS_KEY; echo
export RESTIC_REPOSITORY RESTIC_PASSWORD AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
restic --no-lock snapshots --latest 1 --compact      # keep this terminal: stage 2 uses the same four
```

The names are `AWS_…` because the repository is an `s3:` address: with
`B2_ACCOUNT_ID` and `B2_ACCOUNT_KEY`, restic says `no credentials found`.

**Verify:** the key matches, and restic lists a `photos` and a
`vault` snapshot from the last two days.

### 4.3 Stage 1: hosts

[`homelab-k3s.md`](./homelab-k3s.md) section 3.1 on each machine, Tailscale
signed in.

- **real:** the replaced machines keep their host names. In the Tailscale
  admin console, remove the old devices of the same names first, so the new
  ones get them.
- **drill:** host name `drill`, its own Tailscale device. Note its tailnet
  address as `<DRILL_TS_IP>`.

**Verify:** `hostname` and `tailscale ip -4` on each machine.

### 4.4 Stage 2: host data (start it first: it is the long one)

On `sirius` (real) or `drill`, in `tmux`, with the restic env from stage 0:

```sh
[ "$(hostname)" = sirius ] || [ "$(hostname)" = drill ] || echo "STOP: wrong machine"
# Each job has its own snapshots, under the name of the machine that "jobs" gives it to (sirius)
snap() { sudo -E restic snapshots --host sirius --tag "$1" --json | jq -r 'max_by(.time).short_id'; }
sudo -E restic restore "$(snap vault)" --target / --verify
SNAP=$(snap photos)
sudo -E restic restore "$SNAP" --target / --include /home/ejs/services/immich --verify   # real, and full drills
```

restic prints a file's name when something fails, so send the vault restore's
output to a private file, and show only its exit code and `Summary` line.

If a photo backup ran after the snapshot you restored, fetch only what is new
before stage 6, so the files match the newer database (20 seconds on
2026-12-26):

```sh
sudo -E restic --no-lock restore <newest photos id> --target / --include /home/ejs/services/immich --overwrite if-changed
```

**All of the library on the drill laptop** needs its 1 TB disk: the system disk
is too small. The disk is encrypted and the owner's; the owner unlocks it, and
nothing on it outside `restore-drill` is touched. Bind mounts put it at the
paths the apps expect:

```sh
[ "$(hostname)" = drill ] || echo "STOP: this is not drill"
sudo cryptsetup open /dev/sda1 bigdisk && sudo mount /dev/mapper/bigdisk /mnt/bigdisk
sudo mkdir -p /mnt/bigdisk/restore-drill/{immich,vault} && sudo chown -R ejs:ejs /mnt/bigdisk/restore-drill
mkdir -p ~/services/immich ~/vault
sudo mount --bind /mnt/bigdisk/restore-drill/immich ~/services/immich
sudo mount --bind /mnt/bigdisk/restore-drill/vault ~/vault && chmod 750 ~/vault
findmnt -o TARGET,SOURCE | grep -c 'bigdisk'          # 3, before any restore
```

A reboot locks the disk again: mount all three before restoring or starting
anything.

Sample drill instead of the whole library: restore the six `.immich` markers,
`backups/`, and one year of originals:

```sh
L=/home/ejs/services/immich/library
sudo -E restic restore "$SNAP" --target / --verify \
  --include "$L/backups" --include "$L/library/admin/2024" \
  $(for d in library upload profile thumbs encoded-video backups; do echo --include "$L/$d/.immich"; done)
```

Snapshots from before 2026-12-25 have no tag and hold everything together:
find them with `--host homelab`. `homelab-restore` reads the machine names from
`scripts/backup-check/jobs`; `RESTORE_FROM=<machine>` in front of it names another.

The vault, by mode:

- **real:** skip the restic restore of `~/vault` when the laptop or `homelab`
  has a good copy. Install Syncthing ([`homelab-k3s.md`](./homelab-k3s.md)
  section 3.2 step 1) and let it fill the folder; on `homelab`, switch the
  folder to **Send & Receive** until `sirius` is **Up to Date**, then back to
  **Receive Only**. Restore from restic only when no device has a good copy,
  and before Syncthing starts, so the two never merge.
- **drill:** restic only. No Syncthing, ever. The restored vault stays on
  `drill`.

**Verify:** pass bar check 6 (drill, or a restic restore), and
`find <library> -maxdepth 2 -name .immich | wc -l` is 6.

### 4.5 Stage 3: cluster

[`homelab-k3s.md`](./homelab-k3s.md) sections 4, 5 and 6, with the mode's
`config.yaml` (4.1). Real mode joins `homelab` as an agent; a drill has one
node. In real mode, first point the `k3s.lab` `A` record at the new
`<SIRIUS_TS_IP>`: Cilium reaches the API by that name. Store the new server
token in the off-site store as soon as section 4 prints it.

**Two CoreDNS replicas need two nodes.** With one node the second never
starts, after 10 minutes Kubernetes marks the Deployment as failed, and Flux
may then give up on the release and hold everything back. So a drill installs
CoreDNS with `--set replicaCount=1`, and in real mode `homelab` joins **before**
stage 4. With one server only, set `replicaCount: 1` for CoreDNS and
`instances: 1` for `coredb` in Git first.

**Verify:** the Verify blocks of sections 4, 5 and 6 (a drill skips the second
CoreDNS replica and section 6).

### 4.6 Stage 4: Flux, with storage held back

Apps must not create volumes before Longhorn restores the old ones (4.7).
`apps` waits for `infra-configs`, which takes minutes, so suspend it
straight after bootstrap:

```sh
# drill: export KUBECONFIG=~/.kube/drill.yaml, and check it first (4.1, "API address")
kubectl create namespace flux-system
printf 'Cluster age key: '; read -rs K; echo
printf '%s\n' "$K" | kubectl -n flux-system create secret generic sops-age --from-file=age.agekey=/dev/stdin; unset K
printf 'GitHub token: '; read -rs GITHUB_TOKEN; echo; export GITHUB_TOKEN
flux bootstrap github --owner=ejsadiarin --repository=core-infra --personal \
  --branch=main --path=clusters/homelab                      # drill: clusters/drill
flux suspend kustomization apps                              # never kubectl patch: see below
unset GITHUB_TOKEN                                           # delete it on GitHub too
```

**Verify**

```sh
flux get kustomizations                     # infra-controllers, infra-configs Ready; apps suspended
kubectl get pvc -A                          # real: only monitoring's three. drill: none, it has no monitoring
```

**Pause with `flux suspend` only.** Flux removes what `kubectl patch` or `edit`
set, at its next refresh: within 10 minutes, or at the next push to `main`. On
2026-12-26 that started the apps before their volumes were back, and ntfy and
the gateway got new, empty ones. A drill follows the same `main` as
production, so every push reaches it too, unless `apps` is suspended.

Check the result (`flux get kustomization apps`): `flux suspend` exits `0` even
when `apps` does not exist yet.

Monitoring's claims are on `local-path` and start empty. Any Longhorn claim here was
created too early.
Find its claim, delete the claim and the volume (they are new and empty),
and check again.

### 4.7 Stage 5: Longhorn data

A system restore brings back every Longhorn volume with its PV and PVC, each
**from the volume backup that was newest when that system backup was
made**, not from the newest in B2 (measured on 1.13.1, 2026-12-23: a system
backup from before a volume's last backup restored the older one). Nightly
that is the same thing, because `nightly-system` (03:15) runs after
`nightly-b2` (02:30). To restore something newer, take a system backup
after the volume backup first (`SystemBackup` with `volumeBackupPolicy:
if-not-present`), or restore that volume alone from its backup in the
Longhorn UI. Longhorn never restores over a volume that already exists.

PVCs need their namespaces. The restore also brings back the
`RecurringJob`s, which on a drill would back up into production's store as
soon as their time comes (in the 2026-12-23 drill, within the hour). The
loop deletes them while the restore runs, and once more at the end:

```sh
kubectl -n longhorn-system get systembackup                   # newest Ready one: <SB>
for ns in coregateway ntfy immich; do kubectl create namespace "$ns" --dry-run=client -o yaml | kubectl apply -f -; done
R=restore-$(date +%Y%m%d)
kubectl apply -f - <<EOF
apiVersion: longhorn.io/v1beta2
kind: SystemRestore
metadata: {name: $R, namespace: longhorn-system}
spec: {systemBackup: <SB>}
EOF
for i in $(seq 1 60); do
  kubectl -n longhorn-system delete recurringjobs.longhorn.io --all --ignore-not-found   # drill only
  st=$(kubectl -n longhorn-system get systemrestore "$R" -o jsonpath='{.status.state}')
  echo "$(date +%T) $st"
  if [ "$st" = Completed ] || [ "$st" = Error ]; then break; fi
  sleep 10
done
kubectl -n longhorn-system delete recurringjobs.longhorn.io --all --ignore-not-found     # drill only
```

In real mode leave out the two `delete` lines: production needs its jobs.
Flux adopts the namespaces when `apps` resumes.

Check which backup each volume came from:
`kubectl -n longhorn-system get volumes.longhorn.io -o custom-columns=NAME:.metadata.name,FROM:.spec.fromBackup`.

**Verify**

```sh
kubectl get pvc -A                 # ntfy-data, coregateway-backups, gitea-data, the ML cache: Bound
kubectl -n longhorn-system get volumes.longhorn.io    # all present; detached until their pods start
kubectl -n longhorn-system get recurringjobs.longhorn.io   # drill: No resources found
```

### 4.8 Stage 6: databases and apps

**real:** first move each database's write side to the next lineage
(2.2): under `plugins`, `serverName: coredb-g<n+1>`,
`immich-database-g<n+1>` and `gitea-db-g<n+1>`. Commit and push. Then:

```sh
flux resume kustomization apps
kubectl -n coregateway get cluster coredb -w           # recovers from B2, then "Cluster in healthy state"
kubectl -n immich get cluster immich-database -w       # the same
kubectl -n gitea get cluster gitea-db -w               # the same
```

The databases recover by themselves, because Git holds them in recovery
form (2.2). Immich binds its static volume to the library restored in stage
2; `coreban-journal` and the vault worker find the vault there.

**Verify:** pass bar checks 2, 3, 4 and 7.

### 4.9 Stage 7: names (real only)

| What | Change |
|---|---|
| `k3s.lab` | Done **before stage 3** (4.5), because Cilium needs the name to start |
| `*.lab` | Nothing in DNS: the address is fixed in Git. On each node, once it is `Ready`, [`homelab-k3s.md`](./homelab-k3s.md) section 13.2's `tailscale set --advertise-routes` |
| Section 3.1's LAN rule | If a node's LAN address changed, update the `cluster` set in `/etc/k3s-lan-guard.nft` on every node |
| `*.ejsadiarin.com` | Nothing: `cloudflared` reconnects to the same tunnel with the credentials in Git |
| Phone and laptop | Nothing: the names are the same |

**Verify:** `dig +short k3s.lab.ejsadiarin.com` returns the new address; from a laptop on the tailnet, `curl -sI https://immich.lab.ejsadiarin.com` answers ([`homelab-k3s.md`](./homelab-k3s.md) section 13.2's checks).

### 4.10 Stage 8: verify, then finish

Run the whole pass bar (section 3).

**real**, once it passes:

1. The database lineages (2.2): set each database's read side
   (`externalClusters…serverName`) to the lineage its write side has used
   since stage 6. Commit.
2. The nightly file backups, the daily check and the failure alert: 2.5, "A new
   machine, or a job that moves", steps 1, 3 and 4. If the files now live on a machine
   with another name, its line in `jobs` first. `,backup-install` names what is still
   missing: restic's credentials, the check's ntfy token, or the Feed's new R2 token
   (2.6). The ntfy login came back with ntfy's data; only its token is typed again, or
   a new one made (2.3). The same command asks for the heartbeat's URL: Healthchecks.io
   shows it, under `homelab-backups`. Then 2.5's Verify.
3. The run log.

**drill**, once it passes, or when it is abandoned:

1. The run log, with each stage's time.
2. Tear down: delete the VM or wipe the machine. The homelab's drill laptop
   has other systems on its disk, so it is not wiped: remove k3s and what
   the drill restored instead, and keep the machine for the next drill:

   ```sh
   scripts/restore/homelab-restore --mode drill --teardown      # on the laptop; asks first
   ```

   First close every terminal on the laptop whose folder is on the 1 TB disk: it can keep
   the disk from locking. It works in an order that matters
   ([`remote/teardown.sh`](../scripts/restore/remote/teardown.sh)):

   1. Stop k3s, then detach **every** mount of the 1 TB disk, the pods' too.
      `k3s-killall.sh` runs `umount && rm -rf` on pod folders, and the library
      is mounted inside one. If a mount is left, it stops before deleting.
   2. End the containers and lock the disk. The restored photos and vault stay
      on it, in `restore-drill`, until the owner deletes them.
   3. Move `k3s-lan-guard.service` aside, uninstall k3s, put it back: the
      uninstaller quits early, with exit code `0`, when another `k3s*.service`
      exists.
   4. Delete `/var/lib/longhorn`, Cilium's CNI files, and the restored folders on
      the system disk. It fails if anything is still there.

   Reboot the laptop afterwards: that clears Cilium's interfaces and firewall
   rules.

   Then remove the deploy key bootstrap
   added to `core-infra` (GitHub → Settings → Deploy keys), the GitHub
   token, and the `drill` device in Tailscale.

---

## 5. Path B: `sirius` lost, `homelab` alive

The fast path when only the server died: the cluster comes back as it was,
from the newest etcd snapshot, and `homelab`'s running pods never stop.
`sirius`'s disk held the library, the vault, the Immich database and
`coredb`'s primary, so those come back with path A's data steps.

### 5.1 Restore etcd onto a new `sirius`

A new machine takes `sirius`'s place, with the same node name.

1. **The machine.** Debian, host name `sirius`,
   [`homelab-k3s.md`](./homelab-k3s.md) section 3.1. In the Tailscale admin
   console, remove the old `sirius` device first, so the new one gets the
   name. Note its new tailnet address: the new `<SIRIUS_TS_IP>`. Don't
   advertise its tailnet routes yet: `homelab` serves `*.lab` meanwhile.
   Run [`homelab-k3s.md`](./homelab-k3s.md) section 13.2 once the node is
   `Ready`. If its LAN address changed, update the `cluster` set in
   `/etc/k3s-lan-guard.nft` on `homelab` too.
2. **Start the slow part now:** stage 2 of path A (4.4), real mode.
3. **The API record.** In Cloudflare, point `k3s.lab` at the new
   `<SIRIUS_TS_IP>`. Nothing else needs the address: `homelab`, Cilium and
   the laptop all use the name.
4. **The config.** Put `config.yaml` from the off-site store at
   `/etc/rancher/k3s/config.yaml` (mode `0600`). Change `<SIRIUS_TS_IP>` and
   `<SIRIUS_IP>` under `tls-san` if they changed, and add the server token
   from the off-site store, which decrypts the snapshot:

   ```yaml
   token: <server token from the off-site store>   # must be the original value
   ```

5. **Find the snapshot.** In the Backblaze web UI, bucket
   `<B2_CLUSTER_BUCKET>`, folder `etcd/`: the newest file name. Only the name
   is needed: k3s downloads it with the S3 settings in `config.yaml`.
6. **Restore:**

   ```sh
   [ "$(hostname)" = sirius ] || echo "STOP: this is not sirius"
   # INSTALL_K3S_VERSION: the version that took the snapshot
   curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION='v1.36.8+k3s1' \
     INSTALL_K3S_SKIP_START=true sh -s - server
   sudo k3s server --cluster-reset --cluster-reset-restore-path=<snapshot file name>
   #   ends with: "Managed etcd cluster membership has been reset, restart without --cluster-reset flag now."
   sudo systemctl start k3s
   ```

   `--cluster-reset` runs once: k3s leaves a `reset-flag` file that stops a
   second reset by accident, and removes it on the next normal start.
7. **Old node records.** On the laptop, whose kubeconfig still works (the
   cluster's certificate authority comes back from the snapshot):
   `kubectl get nodes`. If `sirius` logs "Node password rejected"
   (`journalctl -u k3s`), its old record came back with the snapshot:
   `kubectl -n kube-system delete secret sirius.node-password.k3s`, then
   `sudo systemctl restart k3s`.

**Verify**

```sh
kubectl get nodes                                   # sirius Ready
sudo k3s etcd-snapshot save && sudo k3s etcd-snapshot ls   # snapshots work again
flux get kustomizations                             # all Ready, after a few minutes
```

### 5.2 Bring back what was on `sirius`'s disk

1. **`homelab` reconnects by itself.** Its `config.yaml` names
   `k3s.lab.ejsadiarin.com`, and the token is the same. If it is still
   `NotReady` after five minutes: `sudo systemctl restart k3s-agent` on
   `homelab`.
2. **The vault:** as stage 2 of path A says for real mode (4.4). Keep the
   vault worker and `coreban-journal` scaled to 0 until the folder is **Up to
   Date**: an almost empty vault folder archives pages
   ([`coreban-vault.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/deploy/coreban-vault.md) section 6.4).
3. **Immich:** [`immich-k3s-backup-restore.md`](./immich-k3s-backup-restore.md)
   section 6.4 steps 4–6. The library came back in step 2.
4. **`coredb`.** Its `homelab` instance survived, and the operator promotes
   it. The `sirius` instance's volume pointed at the old disk: delete that
   instance's PVC and pod, and CloudNativePG clones a new replica from the
   primary. Then move the primary back
   ([`homelab-k3s.md`](./homelab-k3s.md) section 15.8).
5. **Longhorn** rebuilds `sirius`'s replicas from `homelab`'s copies. Every
   volume returns to **Healthy**. If **Node → sirius** shows the old disk as
   missing, remove it and add `/var/lib/longhorn` again.
6. **The nightly file backups and the daily check** on `sirius` (4.10 real, step 2).

**Verify:** the pass bar (section 3).

---

## 6. `homelab` lost

`sirius` and the control plane are up, and `homelab`'s pods are rescheduled
onto `sirius` within about five minutes. Nothing irreplaceable is on
`homelab` once Immich, the vault and restic have moved to `sirius`. Until
they have, use [`immich-k3s-backup-restore.md`](./immich-k3s-backup-restore.md)
section 6.4.

1. Replace the machine: Debian, host name `homelab`,
   [`homelab-k3s.md`](./homelab-k3s.md) section 3.1.
2. Clear the old node record, then rejoin with
   [`homelab-k3s.md`](./homelab-k3s.md) section 6:

   ```sh
   kubectl delete node homelab
   kubectl -n kube-system delete secret homelab.node-password.k3s --ignore-not-found
   ```

3. `coredb`: delete the `homelab` instance's PVC and pod; CloudNativePG
   clones a new replica there.
4. Longhorn rebuilds the second replica of each volume by itself.
5. If `scripts/backup-check/jobs` has a line for `homelab`: `backup-credentials restic`
   there, then `scripts/,backup-install homelab` (2.5).
6. Syncthing on the new `homelab`: add it back as a **Receive Only** copy
   with versioning ([`homelab-k3s.md`](./homelab-k3s.md) section 3.2 step 4).

**Verify:** every node `Ready`, every Longhorn volume `Healthy`, and
`kubectl cnpg status coredb -n coregateway` shows two instances streaming.

---

## 7. Automation

Section 4 as one command, run from the laptop, from
[`scripts/restore`](../scripts/restore):

```sh
scripts/restore/homelab-restore --mode drill      # on the laptop "drill"
scripts/restore/homelab-restore --mode real       # on a new, empty sirius
scripts/restore/homelab-restore --mode drill --teardown
```

It asks for the secrets at the start: the target's sudo password, restic's four
values, the cluster age key, a new GitHub token and, for a full drill, the
passphrase of the 1 TB disk. The age key opens every other secret in Git. Then it
runs alone, and stops at the first stage that does not verify. Run the same
command again to continue from there.

| Script | What it does |
|---|---|
| `homelab-restore` | Stages 0 to 8 of section 4. The files download in the background while the cluster is built |
| `homelab-verify --mode drill\|real` | The pass bar (section 3). Also runs on its own against production, where it only reads; `--no-photos` leaves out the slow check |
| `drill-browser` | A separate browser window that shows the drill's apps |
| `remote/` | What runs as root on the target |

| Rule | How |
|---|---|
| A drill cannot reach production | It checks the host name, the API address and `clusters/drill` before it changes anything |
| Real mode cannot run over a living cluster | It stops when `k3s.lab` answers, when k3s is on `sirius`, or when the library there is not empty |
| No secret on a disk or in a command line | They go through `ssh`'s input; restic's stay in memory (`/run`) and are removed when its job starts |
| Versions are not repeated | They are read from the build guide and from the `HelmRelease`s |
| The journal stays private | Only totals are shown and stored |

Progress, times and logs: `~/.local/state/homelab-restore/<mode>` on the laptop.

**Real mode has never run.** It shares the code of drill mode for stages 1 to 6;
its own parts (the checks above, the etcd settings, the tailnet routes) are
untested. By hand in real mode, and the script says when: the `k3s.lab` record,
the next database lineage (2.2), `homelab`'s join, Syncthing and the nightly
backup jobs. Not covered: what still runs on Compose (Traefik, `aurelith`).
Gitea is covered since 2026-12-26, Glance and BentoPDF since 2026-12-28: they keep
no data, so Flux alone brings them back.

---

## 8. Drill schedule

| When | What | Library | Proves |
|---|---|---|---|
| Once, at build step 4 | The platform drill: path A stages 0, 1 and 3–5 in drill mode, with one test volume (the build guide's 10.2 probe, backed up and kept) | None | The keys, Git and Flux rebuild the platform, and Longhorn restores a volume with its claim |
| Once, at build step 8 | The first full drill: all of path A, drill mode | Sample | Everything below, the first time |
| Monthly | Path A, drill mode, on a separate cluster | Sample (4.4) | Git, the keys, every database, every volume, the vault: the whole procedure |
| Quarterly | The same | All of it | The library restore and its time, for real |
| Yearly | [`immich-restore-drill.md`](./immich-restore-drill.md), Compose, no cluster | All of it | The way out of Kubernetes still works |
| After every major change | The monthly drill | Sample | The change did not break restores |

Until a drill passes, nothing about the cluster can be called backed up.
The platform drill runs before any service moves in; the full drill once
the databases, the library and the vault are in place (build guide, order
of work steps 4 and 8).

---

## 9. Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `SystemRestore` stuck or a volume missing | A volume with the same name already existed, or one was attached | 4.6's check: delete the early claim and volume, then restore again |
| A restored volume holds older data than its newest backup | The system backup was made before that backup: the restore uses the backups that were newest then (4.7) | Delete the restored claim, PV and Longhorn volume (never a `Backup`), then restore a newer system backup, or that one volume from its backup in the UI |
| `k3s-uninstall.sh` exits `0` but k3s's files stay | Another `k3s*.service` exists (the LAN guard), so it printed "skipping uninstall" and quit | 4.10's script moves it aside. By hand: `mv` the unit to `/root`, run the uninstaller again, put the unit back |
| A drill's Cilium cannot reach the API, or pods have no internet | Cilium was given `k3s.lab` or production's `devices` | 4.1, "API address" and "Network card": `clusters/drill` sets both; the manual install needs the same two `--set`s |
| `apps` starts before stage 5: ntfy waits for `user.db`, `/backups` is empty | The pause was lost (4.6), so the apps made new volumes | `flux suspend kustomization apps`; check that both volumes are empty and have no `spec.fromBackup`; scale `ntfy` and `coregateway-api` to 0; delete the two claims, PVs and Longhorn volumes (never a `Backup`); run 4.7. The databases can stay: they recover from B2 by themselves |
| A drill's Settings → Vault says the worker isn't running | R2 is blocked in a drill, and the worker waits for each attachment (coregateway#249) | Nothing: check that its pod is `Running` |
| `backup-…`: "is backed up from X, not from Y" | `jobs` gives that job to another machine, whose copy is the newest | Run it there; or `--here`, knowing that this copy may be older; or move the job (2.5) |
| `backup-…`: "restic … is too old" | The distribution's restic is older than 0.16 (Debian 12) | The binary from restic's releases page in `/usr/local/bin` |
| `install` or `,backup-install`: "NOT READY" | A tool or a credential is missing on that machine: the line names it | Do what it says, then run it again. The other jobs are installed already |
| `,backup-now`: "this kubeconfig is for ./clusters/drill" | It is pointed at the drill | `KUBECONFIG=~/.kube/homelab.yaml`. Never make it run on the drill: it shares production's store |
| restic: `no credentials found` | `B2_ACCOUNT_*` set, but the repository is an `s3:` address | Set `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` (4.2) |
| PVC restore fails: namespace not found | The namespace did not exist before `SystemRestore` | 4.7 creates them; restore again |
| A HelmRelease fails with "exists and cannot be imported" on a PVC | A chart's own claim (Grafana, ML cache) came back without Helm's ownership | That data rebuilds itself: delete the claim and reconcile the release |
| A database recovery fails: "Expected empty archive" | The write side's lineage already has files | 4.8: move the write side to the next lineage. In a drill, `plugins` was not removed |
| A database recovery finds no backup | The read-side `serverName` is not the lineage in the bucket | Look in the bucket: `cnpg/<db>/<serverName>/base/` |
| `homelab-restore`: "context deadline exceeded" for `helm.cilium.io` or `coredns.github.io` | One of GitHub Pages' four addresses does not answer (`185.199.111.153` from home on 2026-12-29), and Helm picked it | Wait: it tries 5 times, about 2 minutes each. If it stops, run it again. If it stops again, put an address that answers in the laptop's `/etc/hosts` for both names, and take it out afterwards |
| `homelab-restore`: "connectivity test: check-log-errors" | A Cilium pod restarted, for example `hubble-relay` while CoreDNS came late. The end of the `connectivity` file names it | If that is the only failed test and the restart is explained, run it again with `--skip-connectivity` |
| Pass bar check 2 fails on a few rows of one table | They were deleted in production after the dump | Count that table in production: the same number means the restore is right |
| Pass bar check 2 or 4 fails | The recovered database is behind or partial | Compare its recovery end time with the newest WAL in B2; recover again with an explicit target |
| Production's `*.lab` answers from the drill, or stalls, during a drill | The drill machine advertised the tailnet routes | On the drill: `sudo tailscale set --advertise-routes=` at once; check `tailscale debug prefs \| jq .AdvertiseRoutes` is `null` |
| `cloudflared` running in a drill | The overlay did not remove it | Delete the namespace at once: it is serving production traffic |
| `homelab` logs "Node password rejected" | Old node record still exists | Section 6 step 2 |

---

## Run log

| Date | Mode | Path | Result | Time | Notes |
|---|---|---|---|---|---|
| 2026-12-22/23 | drill (platform: section 8, first row) | A, stages 0, 1, 3–5 | **PASS** | Stage 0 19:25, stage 1 19:33, stage 3 01:20 (k3s, Cilium, CoreDNS, connectivity test: about 30 min of work; the rest was waiting), stage 4 about 01:30, stage 5 01:56; second restore 02:17 | Spare laptop `drill`, Ubuntu 26.04, dual-boot, on Wi-Fi (`wlp2s0`). Connectivity 80/80. Flux `clusters/drill`: 0 `RecurringJob`s, no `cloudflared`, staging certificate. First restore (system backup of 2026-12-22 03:15) gave the `probe` backup of 2026-12-20: a system restore uses the volume backups newest *when the system backup was made* (4.7 corrected). A fresh `test-b2` (02:06) and system backup (02:10) restored the marker written 2026-12-22T09:09:15Z intact. Found and fixed: Cilium's `devices` and API name do not fit a drill (4.1); `allow-recurring-job-while-volume-detached` was off, so idle volumes were never backed up (build guide 10.2); deleting a `Backup` on a drill deletes it in B2 (rule 3) |
| 2026-12-25/26 | drill (full, **all** of the library) | A, stages 0–6 and 8 | **PASS**, check 3 not measured | Vault 7 min (6.4 GB). Photos 3 h 34 min (213 GB, 46 min of it `--verify`), on Wi-Fi. Cilium and CoreDNS 1 min, connectivity test about 13 min, stage 4 6 min, stage 5 4 min, databases 4 min (alongside stage 6), SHA-1 of every original 51 min | Paused overnight after stage 3. `coredb`: 50 tables, 3,042 rows in the dump, 3,051 restored, none behind. Immich: 89 tables, 589,980 rows in both. Originals: 52,996 of 52,996 match. Vault: 4,522 files in both. Connectivity 80/80. The owner logged in to CORE and Immich. Nothing left the cluster, and no backup was written. Check 3: the rows newer than the 02:00 dump came back, but the recovery's log was gone before its end time was read. Found and fixed: restic's variable names (4.2); the pause (4.6: `apps` started early once, and its two empty volumes were replaced); unmounting before teardown (4.10); check 6's command. Not tested, by design: a second node, backups starting again, names and the tunnel. Gitea is not on the cluster yet |
| 2026-12-26 | drill, by `homelab-restore`, all of the library | A, stages 0–6 and 8 | **PASS**, all 9 lines, but not in one go: it stopped three times and was fixed in between | 88 min of work: stage 1 1, files 1 (already on the 1 TB disk, so compared, not downloaded), stage 3 13, stage 4 5, stage 5 3, stage 6 17, checks 49. 179 min with the stops | `coredb`: 50 tables, its last change 1 min old when the recovery ended (check 3, measured for the first time). Immich: 89 tables, 589,980 rows in both. Originals: 52,996 of 52,996. Vault: 4,524 files. Stops, all by the script's own checks: `apps` was not paused (`flux suspend` exits `0` when `apps` does not exist yet), and again when resuming; then Wi-Fi resets during the checks. Also found: Flux gave up on CoreDNS, whose second replica had no node; `homelab-verify` passed an Immich dump that was cut short (71 of 89 tables), and now needs the dump's last line. Next: one run without a stop |
| 2026-12-26 | drill, by `homelab-restore`, all of the library, Gitea for the first time | A, stages 0–6 and 8 | One run without a stop; **one check failed** (1, platform), repaired by a fix in Git an hour later: then **PASS** | 96 min: stages 1 to 3 14, stage 4 6, stage 5 12 (Gitea's first 4 GB), stage 6 7, checks 57 | Everything came back: `coredb` 50 tables, last change 4 min old; Immich 589,980 rows in both; originals 52,996 of 52,996; vault 4,524 files; Gitea 6 repositories, all whole. The failure: the `HelmRelease` `immich` gave up after Helm's 5 minutes, while Immich waited for its database. Now `timeout: 30m` and `RetryOnFailure`; the drill's Immich then repaired itself. `homelab-restore` now also waits until Flux reports everything ready. Next: one run with no failure |
| 2026-12-26 | drill, by `homelab-restore`, all of the library, Gitea included | A, stages 0–6 and 8 | **PASS, the first clean run**: one start, no stop, 0 failed, 0 not checked | 98 min unattended (21:34 to 23:12): stages 1 to 3 15, stage 4 6, stage 5 13, stage 6 8, checks 56. The library was already on the 1 TB disk: a real loss adds about 3 h to download it | `coredb` 50 tables, last change 3 min old; Immich 589,980 rows in both; originals 52,996 of 52,996; vault 4,524 files; Gitea 6 repositories, all whole. One download of Cilium's chart timed out and was retried by the script. Checked again the next morning: `homelab-verify` reported one expired login that CORE had deleted since; it no longer counts sessions as lost rows. Still never run: real mode |
| 2026-12-29 | drill, by `homelab-restore`, all of the library, Gitea included | A, stages 0–6 and 8 | **PASS, with one false alarm** in check 2, and one stop | 110 min with the stop (19:41 to 21:31): stage 1 under 1, first connectivity test 11, stage 3 again 7, stage 4 5, stage 5 13, stage 6 8, checks 57. The library was already on the 1 TB disk | The first restore since the scripts read `jobs`. Originals 52,995 of 52,995; vault 4,538 files; Immich 590,187 rows in the dump, 591,081 restored; `coredb` 50 tables, last change 5 min old; Gitea 6 repositories, all whole. The stop: one GitHub Pages address did not answer, CoreDNS came 3 minutes late, `hubble-relay` restarted twice, and `check-log-errors` fails on any restart (79 of 80 passed); continued with `--skip-connectivity`. The false alarm: `corefinance.income_tags` 25 -> 24, a row deleted in production after the dump; production had the same 24. Fixed: small tables may lose 2 rows, and `hubble-relay` is renewed before the test (not run on a cluster yet). Still never run: real mode |
| 2026-12-29/30 | the backup scripts on `drill` (2.7), with a repository of its own on the encrypted disk | none | **PASS** | Photos, first run 4 h 24 min (216 GB, read and written on one spinning disk); second, by its timer, 1.5 min. Vault 4 min 42 s, then 35 s | Photos: 171,254 files, none missing, 40 of 40 random ones intact, both runs. Vault: 4,539 files, 20 of 20. All of 2020 restored and compared: 6,385 files, no difference. Repository hidden: three tries, then `STOP` and a failed service; the alert started but could not reach ntfy from the drill. Vault given to another machine: its timer taken off, refused without `--here`, `BACKUP OK` with it. `,backup-now` refused the drill's cluster. Not tested here: the Feed's and the settings' jobs, which passed on production the same night |

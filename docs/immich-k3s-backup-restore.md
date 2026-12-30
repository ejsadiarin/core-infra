# Immich in k3s: backup and restore

Runbook for Immich once it runs in the cluster, as set up by
[`immich-migration.md`](./immich-migration.md) on the platform from
[`homelab-k3s.md`](./homelab-k3s.md). For the Compose install, use
[`immich-restore-drill.md`](./immich-restore-drill.md) instead.

- [1. Where the data lives](#1-where-the-data-lives)
- [2. What backs it up](#2-what-backs-it-up)
- [3. Weekly check](#3-weekly-check)
- [4. Before a risky change](#4-before-a-risky-change)
- [5. Which restore do I need](#5-which-restore-do-i-need)
- [6. Restores](#6-restores)
- [7. Drills](#7-drills)
- [8. Verify after any restore](#8-verify-after-any-restore)
- [9. Secrets a restore needs](#9-secrets-a-restore-needs)
- [10. Troubleshooting](#10-troubleshooting)

Names used throughout, all from the migration guide:

| Thing | Name |
|---|---|
| Namespace | `immich` |
| Helm release, server Deployment | `immich`, `immich-server` |
| Database cluster, its pod, its Service | `immich-database`, `immich-database-1`, `immich-database-rw` |
| Backup store definition | `ObjectStore` `immich-b2` → `s3://<B2_CLUSTER_BUCKET>/cnpg/immich` |
| Library on `sirius` | `/home/ejs/services/immich/library`, mounted in the pod at `/data` |
| Manifests | `core-infra/apps/immich/` |

---

## 1. Where the data lives

| Data | Where | If it is lost |
|---|---|---|
| Originals, sidecars, motion-photo videos | Plain files under the library directory on `sirius`'s NVMe | Gone unless restored from restic. **The only irreplaceable part** |
| Thumbnails, previews, transcodes | Same directory (`thumbs/`, `encoded-video/`) | Immich can regenerate them; hours of CPU |
| Albums, faces, favourites, users, every file's path | Postgres, on a `local-path-retain` volume on `sirius` | Photos survive as files, with no albums and no timeline until the database is restored |
| Nightly database dumps | `library/backups/` (inside the library directory) | Only a convenience copy |
| Machine-learning models, Valkey queue | Longhorn volume, memory | Download and rebuild themselves |
| Everything that defines the install | Git (`core-infra`), secrets encrypted with sops | Re-applied by Flux |

Library and database sit on the same disk of the same node. One dead NVMe
takes both. Everything below exists because of that sentence.

---

## 2. What backs it up

| What | How | Where | When | Keeps |
|---|---|---|---|---|
| Library directory, all of it | restic on `sirius` (`backup-photos`) | The restic B2 bucket | 03:00 by timer | Everything, until you prune |
| Database, continuous | CloudNativePG + Barman Cloud plugin: base backup plus every WAL segment | `<B2_CLUSTER_BUCKET>/cnpg/immich` | Base at 03:45, WAL within minutes | 30 days, any second in that window |
| Database, portable dump | Immich's own job | `library/backups/`, then B2 through restic | 02:00 | Last 14 |
| Manifests and encrypted secrets | Git | GitHub | Every push | Full history |

Three independent copies of the database, two tools, two buckets. The dump at
02:00 is the one that still works with no cluster at all: it is a plain SQL
file that any Postgres 19 with VectorChord can load.

The library's backup runs on `sirius`:
[`backup-photos`](../scripts/backup-check/backup-photos), every night and by hand
(`backup-photos`; `backup-photos --check` only checks). Which machine it runs on is a
line in [`jobs`](../scripts/backup-check/jobs). It then checks itself:
every file on disk is in the snapshot, and 40 random originals come back from
B2 identical. How it is installed, and how it reports a failure:
[`homelab-backup-restore.md`](./homelab-backup-restore.md) section 2.5.

What is **not** backed up, on purpose: the raw Postgres volume under
`/opt/local-path-provisioner` (copying live database files gives a corrupt
copy; the two database backups above replace it) and the model cache.

---

## 3. Weekly check

Five commands. Each one has a single right answer.

```sh
# 1. Database healthy
kubectl -n immich get cluster immich-database
#    STATUS: Cluster in healthy state

# 2. Last night's base backup finished
kubectl -n immich get backup --sort-by=.metadata.creationTimestamp | tail -3
#    newest row: PHASE completed, dated today

# 3. WAL archiving is flowing
kubectl -n immich get cluster immich-database \
  -o jsonpath='{.status.conditions[?(@.type=="ContinuousArchiving")].status}{"\n"}'
#    True

# 4. Last night's dump exists
ssh sirius 'ls -lt ~/services/immich/library/backups | head -2'
#    immich-db-backup-<today>T020000-...-pg19.x.sql.gz, about 60 MB

# 5. Last night's restic run happened
ssh sirius '. ~/services/restic/restic-env && restic --no-lock snapshots --host sirius --tag photos --latest 1'
#    a snapshot from today, 03:00
```

A failed or missing answer is a broken backup, even though Immich itself
looks fine. Fix it the same day.

---

## 4. Before a risky change

Before an Immich upgrade, a chart bump, or anything that touches the database
image:

```sh
STAMP=$(date +%Y%m%d-%H%M)

# 1. On-demand base backup to B2
kubectl apply -f - <<EOF
apiVersion: postgresql.cnpg.io/v1
kind: Backup
metadata:
  name: immich-pre-change-$STAMP
  namespace: immich
spec:
  cluster: {name: immich-database}
  method: plugin
  pluginConfiguration:
    name: barman-cloud.cloudnative-pg.io
EOF
kubectl -n immich get backup immich-pre-change-$STAMP -w      # wait for: completed

# 2. Write this down. It is the point to return to if the change goes wrong.
date -u +%Y-%m-%dT%H:%M:%SZ
```

Then, in the web UI: **Administration → Job Queues → Create job → Create
Database Dump**. That gives a dump made by the old version, which section 6.1
can load.

Make the change only after both exist.

### 4.1 Which versions go together

The chart does not bring the database: VectorChord and Postgres are set on their own, but
Immich accepts only some versions of them. Checked on 2026-12-30:

| Part | We run | Immich v4.0.1 accepts | Set in |
|---|---|---|---|
| Chart | 0.14.0 | | `apps/immich/release.yaml`, `ref` |
| Immich | v4.0.1, over the chart's v4.0.0 | | `apps/immich/release.yaml`, `image: {tag: …}` |
| Postgres | 19.0 | 14 to 19 | `apps/immich/database.yaml`, `imageName` |
| VectorChord | 1.5.0, built for Postgres 19 | 0.4 up to, not including, 2 | `apps/immich/database.yaml`, `reference` |

- **Immich leads.** Leave VectorChord alone unless Immich needs a newer one, or it fixes a
  problem we have.
- **One part at a time**, each with the backup and the dump above, then section 8.
- **A big jump goes on `drill` first:** a new major of Immich or Postgres, any new VectorChord.
- **An unsupported VectorChord:** Immich refuses to start, before it changes anything. Its
  log names the version and the range. Revert the commit.
- **A Postgres that is too new:** Immich does not stop it. It refuses only versions below 14;
  the upper limit is in its docs alone. So check the docs, not only the source.
- **A newer, supported VectorChord:** Immich updates the extension in the database when it
  starts. From then on it refuses the older one, so a revert is not enough: revert, and
  restore the database to the time noted above (6.2).
- The photos are files outside the database. None of this touches them.

**The block.** Two `allowedVersions` rules in `renovate.json` allow only VectorChord 1.x built
for Postgres 19, and only Postgres 19 for Immich. Renovate does not show what they block.

**Before each new Immich version, and to lift the block:** read its release notes and the range
in its [Postgres guide](https://docs.immich.app/administration/postgres-standalone), and in its
source (put the new version in `ref`):

```sh
gh api 'repos/immich-app/immich/contents/server/src/constants.ts?ref=v4.0.1' \
  -H 'Accept: application/vnd.github.raw' | grep VERSION_RANGE
```

If the range changed, change the two rules, their copy in the build guide (section 19) and the
table above. Postgres and VectorChord's `-19` move together: a new Postgres major needs a
VectorChord built for it.

---

## 5. Which restore do I need

| What happened | Go to | Downtime | Data lost |
|---|---|---|---|
| An upgrade or a mistake damaged the database; files are fine | 6.1 (last dump) or 6.2 (exact time) | 15 min | Database changes after the chosen point |
| The database volume is gone or corrupt; files are fine | 6.2, no target time | 30 min | Nothing: WAL is replayed to the last archived segment |
| Photos were deleted or damaged on disk; database is fine | 6.3 | Minutes to hours | Files added after the last restic snapshot |
| `sirius` died (its disk held both, and it is the cluster's server) | 6.4, with [`homelab-backup-restore.md`](./homelab-backup-restore.md) section 5 | Hours (181 GB download) | Files added after the last restic snapshot |
| `homelab` died | Nothing: Immich does not run there | None | Nothing |
| Both nodes are gone | 6.5 | A day | Same |
| You want out of Kubernetes | 6.6 | An evening | Nothing |

"Files added after the last restic snapshot" are usually still on the phone.
After any restore, open the phone app and let it run a backup.

---

## 6. Restores

Every restore starts by stopping Immich, so nothing writes while data is
being replaced, and ends with section 8.

```sh
# Stop Immich
flux suspend helmrelease -n immich immich
kubectl -n immich scale deploy/immich-server --replicas=0
kubectl -n immich get pods                    # no immich-server pod left

# Start Immich
flux resume helmrelease -n immich immich
kubectl -n immich scale deploy/immich-server --replicas=1
kubectl -n immich logs deploy/immich-server -f
```

### 6.1 Roll the database back to a nightly dump

For "the upgrade broke it" and "I deleted the wrong album". Uses a dump from
`library/backups/`.

First take an on-demand backup (section 4, step 1), so this restore can
itself be undone.

**Option A: in the web UI.** Immich stays running.

1. **Administration → Maintenance → Restore database backup**.
2. Pick the dump. A green mark means it was written by the running version.
3. **Restore**, confirm. Immich makes a restore point first and rolls back to
   it if the restore fails.

**Option B: by command.** Use it when the web UI does not load. Stop Immich
first.

```sh
DUMP=<file name from: ssh sirius 'ls -t ~/services/immich/library/backups'>

kubectl -n immich exec immich-database-1 -c postgres -- psql \
  -c 'DROP DATABASE immich WITH (FORCE);' \
  -c 'CREATE DATABASE immich OWNER immich;'

{ echo 'SET ROLE immich;'
  ssh sirius "sudo cat ~/services/immich/library/backups/$DUMP" | gunzip --stdout \
  | sed -e "s/SELECT pg_catalog.set_config('search_path', '', false);/SELECT pg_catalog.set_config('search_path', 'public, pg_catalog', true);/g" \
        -e '/ OWNER TO [^ ]*;$/d'
} | kubectl -n immich exec -i immich-database-1 -c postgres -- \
    psql --dbname=immich --single-transaction --set ON_ERROR_STOP=on
echo "psql exit=$?"                           # 0
```

The second `sed` expression drops the dump's ownership lines, so every table
belongs to `immich` whichever user wrote the dump. This exact pipeline was
run on 2026-11-15 against the live nightly dump and a Postgres 18.6 +
VectorChord 1.1.1 container: 17 seconds, no errors, 49,215 assets. Run
section 7.2 for the same check on Postgres 19.

Start Immich. The dump must come from the same Immich version that is
running, or an older one; Immich migrates an older database forward on start
and cannot go backwards.

### 6.2 Restore the database from B2

For a lost database volume, or to return to an exact second within the last
30 days. CloudNativePG never restores in place: it builds a new cluster from
the base backup and replays WAL. The cluster keeps its name; its volume is
new.

1. Stop Immich, and stop Flux from applying `apps` until step 3:

   ```sh
   flux suspend kustomization apps
   ```

   This matters. If Flux applied the edited file to the cluster that is still
   running, that cluster would start writing under the new name, and the new
   name would no longer be empty.

2. In `core-infra/apps/immich/database.yaml`, change the `Cluster` in three
   places:

   ```yaml
   spec:
     bootstrap:                       # replaces the whole initdb block
       recovery:
         source: origin
         database: immich
         owner: immich
         secret: {name: immich-db-owner}
         # Only to stop at an exact time. Leave out to replay everything.
         recoveryTarget:
           targetTime: "2026-12-01T14:30:00Z"

     externalClusters:                # new block: where to read from
       - name: origin
         plugin:
           name: barman-cloud.cloudnative-pg.io
           parameters:
             barmanObjectName: immich-b2
             serverName: immich-database        # the name the backups were written under

     plugins:
       - name: barman-cloud.cloudnative-pg.io
         isWALArchiver: true
         parameters:
           barmanObjectName: immich-b2
           serverName: immich-database-g2       # NEW name to write under from now on
   ```

   The restored cluster must write its backups under a name that has never
   been used: it refuses to archive into a folder that already has files.
   Count up on each restore (`-g2`, `-g3`, …). The **next** restore then reads
   from the name you set here: `externalClusters…serverName` becomes
   `immich-database-g2`. Write the current name in a comment in that file.

3. Commit, push, and swap the cluster:

   ```sh
   kubectl -n immich delete cluster immich-database     # pod and claim go; see below
   flux resume kustomization apps
   flux reconcile kustomization apps --with-source
   kubectl -n immich get cluster immich-database -w
   #   Setting up primary → Cluster in healthy state
   ```

   Deleting the cluster deletes its claim, not its data: the storage class is
   `local-path-retain`, so the old database files stay on `sirius` under
   `/opt/local-path-provisioner/` as a `Released` volume. That is your undo
   until you remove it in step 5.

4. Check, then start Immich:

   ```sh
   kubectl -n immich exec immich-database-1 -c postgres -- psql -d immich -Atc \
     'SELECT count(*) FROM asset;'
   kubectl -n immich get cluster immich-database \
     -o jsonpath='{.status.conditions[?(@.type=="ContinuousArchiving")].status}{"\n"}'   # True
   ```

5. A week later, remove the old volume:

   ```sh
   kubectl get pv | grep Released                       # the old immich-database-1 volume
   kubectl delete pv <name>
   ssh sirius 'sudo ls /opt/local-path-provisioner/'    # delete the matching directory
   ```

Leave the `recovery` block in Git afterwards. It is read only when a cluster
is created, so it does nothing to the running one, and it is what a rebuild
from Git needs anyway (section 6.5).

If B2 has no usable backup, fall back to the dump: keep the original `initdb`
block (still give `plugins…serverName` a new value), let the empty cluster
come up, and load the newest dump with 6.1 option B. Do not start Immich in
between: it would create a fresh schema in the empty database.

### 6.3 Restore photos and videos

For files deleted or damaged on disk while the database is intact. On
`sirius`, with Immich stopped:

```sh
source ~/services/restic/restic-env
sudo -E restic snapshots --host sirius --tag photos    # pick one from before the damage
SNAP=<snapshot ID>

# Everything:
sudo -E restic restore "$SNAP" --target / \
  --include /home/ejs/services/immich/library --verify

# Or one folder:
sudo -E restic restore "$SNAP" --target / \
  --include /home/ejs/services/immich/library/library/admin/2024 --verify
```

Restoring over an existing library is safe: restic rewrites only files whose
content differs from the snapshot and leaves the rest alone.

The database is now newer than the files. Photos uploaded after the snapshot
are in the database and missing on disk. Section 8.2 lists exactly which
ones; they are usually still on the phone. Start Immich and let the phone
back up again.

### 6.4 `sirius` is lost

The node's disk held the library and the database, and `sirius` is also the
cluster's only server: the control plane went with it. `homelab` keeps its
running pods but cannot schedule anything. This section is the Immich part
of [`homelab-backup-restore.md`](./homelab-backup-restore.md) section 5, which brings the cluster back.

1. **Replace the machine.** Debian, then the main guide's section 3.1. The
   hostname must be `sirius`: the library volume and the database are pinned
   to that node name.

2. **Restore the library first.** It is the long step; start it before
   anything else. Follow [`immich-restore-drill.md`](./immich-restore-drill.md)
   sections 3, 5 and 6 on the new machine, restoring the whole of
   `/home/ejs/services/immich`. Leave it running in `tmux`.

3. **Bring the cluster back** on the new `sirius` from the newest etcd
   snapshot: [`homelab-backup-restore.md`](./homelab-backup-restore.md) section 5.1. `sirius` is the server, so it is
   restored, not rejoined; `homelab` reconnects by itself.

4. **Keep Immich stopped** until the library restore has finished and
   verified:

   ```sh
   flux suspend helmrelease -n immich immich
   kubectl -n immich scale deploy/immich-server --replicas=0
   ```

5. **Restore the database** with section 6.2, no target time. Database
   changes are replayed up to the last WAL segment that reached B2, normally
   within minutes of the failure. The old claim points at a disk that no
   longer exists; deleting the cluster in 6.2 step 3 clears it. If the delete
   hangs, remove the stuck volume by hand:
   `kubectl get pv | grep immich-database`, then `kubectl delete pv <name>`.

6. **Check the library volume bound**, then start Immich:

   ```sh
   kubectl get pv immich-library                        # Bound
   ssh sirius 'find ~/services/immich/library -maxdepth 2 -name .immich | wc -l'   # 6
   ```

7. **Put the backup back.** The restic credentials and the timer lived on
   the dead disk. [`homelab-backup-restore.md`](./homelab-backup-restore.md) section 2.5, "A new machine, or a
   job that moves": `backup-credentials` asks for the values in the off-site
   store, `,backup-install` puts the jobs back. Then run `backup-photos` the
   same day.

Longhorn, `coredb` and the vault: [`homelab-backup-restore.md`](./homelab-backup-restore.md) section
5.2.

### 6.5 The whole cluster is lost

The whole cluster comes back with [`homelab-backup-restore.md`](./homelab-backup-restore.md) section 4,
which restores Immich with everything else: the library from restic (its
stage 2) and the database from B2 (its stage 6).

That works only if `database.yaml` in Git is already in its `recovery` form
(section 6.2; why, in the same runbook's section 2.2). With an `initdb`
block, a fresh cluster creates an empty database, and Immich would start as
a brand-new install on top of your restored library. Check before you start:
`grep -A2 'bootstrap:' database.yaml` shows `recovery`.

### 6.6 Leave the cluster

The library is plain files and the nightly dump is plain SQL, so Compose is
always a way out. Stop Immich in the cluster, then on `sirius` follow
[`immich-restore-drill.md`](./immich-restore-drill.md) section 8 with the
files already in place. Two differences from the Compose-era drill:

- The dump is from Postgres 19 (`…-pg19.x.sql.gz`). The Compose database
  image must be a Postgres 19 build of `ghcr.io/immich-app/postgres`, not the
  `14-…` tag in the old Compose file.
- The paths in the database start with `/data/`, so the Compose file must
  mount the library at `/data`, as the current release file does.

---

## 7. Drills

A backup that has never been restored is a guess.

### 7.1 Database from B2: every three months, 15 minutes, no downtime

Builds a second, throwaway cluster from the B2 backup, next to the live one.
It has no `plugins` block, so it cannot write to the archive.

```sh
kubectl apply -f - <<'EOF'
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: immich-drill
  namespace: immich
spec:
  instances: 1
  imageName: ghcr.io/cloudnative-pg/postgresql:19.0-standard-trixie   # same as the live cluster
  storage:
    storageClass: local-path          # the deleting class: cleans up after itself
    size: 20Gi
  postgresql:
    shared_preload_libraries: ["vchord.so"]
    extensions:                       # same as the live cluster
      - name: vchord
        image:
          reference: ghcr.io/pgsty/cnpg/vchord:1.5.0-19
  bootstrap:
    recovery:
      source: origin
  externalClusters:
    - name: origin
      plugin:
        name: barman-cloud.cloudnative-pg.io
        parameters:
          barmanObjectName: immich-b2
          serverName: immich-database          # the name currently written under
EOF

kubectl -n immich get cluster immich-drill -w          # Cluster in healthy state

for c in immich-database immich-drill; do
  kubectl -n immich exec $c-1 -c postgres -- psql -d immich -Atc \
    "select '$c', count(*) from asset;"
done
#   the two counts match, give or take uploads from the last few minutes

kubectl -n immich delete cluster immich-drill
```

Use the `imageName`, `extensions` and `serverName` that `database.yaml` has at the time.

### 7.2 Nightly dump: every three months, 2 minutes

Proves the plain-SQL copy loads. Run on any machine with Docker; it starts a
database with no network and removes it afterwards.

```sh
DUMP=$(ls -t ~/services/immich/library/backups/immich-db-backup-*.sql.gz | head -1)
IMG=ghcr.io/immich-app/postgres:19-vectorchord1.5.0     # the live cluster's Postgres major and VectorChord

docker run -d --rm --name immich-dump-drill --network none --shm-size 256mb \
  --user postgres --entrypoint bash $IMG -c \
  'initdb -D /tmp/pg -U postgres >/dev/null && exec postgres -D /tmp/pg -c shared_preload_libraries=vchord.so -c listen_addresses= -k /tmp'
until docker exec immich-dump-drill psql -h /tmp -U postgres -Atc 'select 1' >/dev/null 2>&1; do sleep 2; done
docker exec immich-dump-drill psql -h /tmp -U postgres -q \
  -c 'CREATE ROLE immich LOGIN SUPERUSER' -c 'CREATE DATABASE immich OWNER immich'

{ echo 'SET ROLE immich;'
  gunzip --stdout "$DUMP" \
  | sed -e "s/SELECT pg_catalog.set_config('search_path', '', false);/SELECT pg_catalog.set_config('search_path', 'public, pg_catalog', true);/g" \
        -e '/ OWNER TO [^ ]*;$/d'
} | docker exec -i immich-dump-drill psql -h /tmp -U postgres --dbname=immich \
      --single-transaction --set ON_ERROR_STOP=on >/dev/null
echo "psql exit=$?"                                    # 0

docker exec immich-dump-drill psql -h /tmp -U postgres -d immich -Atc 'select count(*) from asset;'
docker stop immich-dump-drill
```

### 7.3 Photos from restic: every month, 5 minutes

Restores one album to a scratch folder and compares it with the live files.

```sh
# sirius
source ~/services/restic/restic-env
ALBUM=/home/ejs/services/immich/library/library/admin/2024      # any folder
sudo -E restic restore latest --host sirius --tag photos --target /tmp/restic-drill --include "$ALBUM" --verify
sudo diff -rq "$ALBUM" "/tmp/restic-drill$ALBUM" && echo "identical"
sudo rm -rf /tmp/restic-drill
```

Files added since the last snapshot show as "Only in"; that is expected.

### 7.4 Everything: once a year

The full [`immich-restore-drill.md`](./immich-restore-drill.md) on another
machine, using section 6.6's two differences. It is the only drill that
proves the off-box credentials still work.

---

## 8. Verify after any restore

### 8.1 Counts

```sh
kubectl -n immich exec immich-database-1 -c postgres -- psql -d immich -At -c "
  select 'assets',  count(*) from asset
  union all select 'albums', count(*) from album
  union all select 'faces',  count(*) from asset_face
  union all select 'users',  count(*) from \"user\";"
```

### 8.2 Database and files agree

Immich stores a SHA-1 of every original at upload. Recompute them all:

```sh
# laptop
kubectl -n immich exec immich-database-1 -c postgres -- psql -d immich -At -c \
  "select encode(checksum,'hex') || '  ' || \"originalPath\" from asset where not \"isExternal\";" \
  | sed 's#  /data/#  /home/ejs/services/immich/library/#' > immich-sha1.txt
scp immich-sha1.txt sirius:/tmp/
ssh sirius 'sudo sha1sum --quiet -c /tmp/immich-sha1.txt; echo "exit=$?"'
```

| Output | Meaning |
|---|---|
| Nothing, `exit=0` | Every photo and video is present and identical to what was uploaded |
| `…: FAILED open or read` | In the database, missing on disk. Expected after 6.3 and 6.4 for uploads newer than the restic snapshot. Re-upload from the phone, or delete the entries in Immich |
| `…: FAILED` | The file exists and its content changed: damage. Restore that file from an older snapshot (6.3) |

### 8.3 In the app

Timeline loads with thumbnails; an old photo opens at full size; a video
plays; albums are there; search returns results; the phone app connects and
its backup runs.

---

## 9. Secrets a restore needs

| Secret | Needed for | Lives in |
|---|---|---|
| restic: the restic repository, its password, access key ID, secret access key | The library (6.3, 6.4) | `sirius`, **and** the off-site store (main guide, section 2) |
| Cluster age key | Decrypting every secret in Git, including the two below | The off-site store (main guide, sections 2 and 7) |
| `b2-cnpg` (B2 key for the cluster bucket) | The database from B2 (6.2) | Git, sops-encrypted |
| `immich-db-owner` (database password) | Immich reaching a restored database | Git, sops-encrypted |

With the restic values and the age key in hand, and Git reachable, everything
in this document can be done from bare machines. Without either one, it
cannot. Both must exist somewhere that is not `sirius` and not the cluster.

---

## 10. Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `ContinuousArchiving` is `False` | B2 key expired or revoked, or the bucket is unreachable | `kubectl -n immich logs immich-database-1 -c plugin-barman-cloud`; renew `b2-cnpg` |
| Restored cluster stuck with "Expected empty archive" | It is archiving under a `serverName` that already has files | Give `plugins…serverName` a new value (6.2, step 2) |
| Recovery pod fails because it finds no backup | `externalClusters…serverName` is not the name the backups were written under | Look in the bucket: `cnpg/immich/<serverName>/base/` |
| Recovery ends before the time you asked for | Target is newer than the last archived WAL | Use an earlier time, or leave `recoveryTarget` out |
| Immich pod: "password authentication failed" after a restore | The role's password in the restored data differs from `immich-db-owner` | `kubectl -n immich exec immich-database-1 -c postgres -- psql -c "ALTER ROLE immich PASSWORD '<value from the Secret>'"` |
| Immich pod crash-loops on ".immich" | The library is not mounted or a folder is empty | `ssh sirius 'ls -la ~/services/immich/library'`; finish the restic restore |
| `immich-library` volume stays `Available` or `Pending` | Node is not named `sirius`, or the claim was recreated and the volume still references the old one | `kubectl get nodes`; `kubectl patch pv immich-library --type json -p '[{"op":"remove","path":"/spec/claimRef/uid"}]'` |
| The rebuilt `sirius` logs "Node password rejected" | Its old password record came back with the etcd snapshot | [`homelab-backup-restore.md`](./homelab-backup-restore.md) section 5.1 step 7 |
| Nightly dump missing after the move to the cluster | The `immich` role is not a superuser, or the dump job is disabled | `\du immich` in `psql`; **Administration → Settings → Database Dump Settings** |
| Search errors after a database restore | Vector indexes need rebuilding | `REINDEX INDEX clip_index; REINDEX INDEX face_index;` in `psql -d immich` |

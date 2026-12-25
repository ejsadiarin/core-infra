# Immich: Docker Compose to k3s

Moves the existing Immich install on `homelab` (the N100) into the cluster
built in [`homelab-k3s.md`](./homelab-k3s.md), on `sirius` (the i5). The photos
and videos are copied once, file for file, to the same path on `sirius`, and
the cluster mounts that directory. `homelab`'s copy stays untouched until the
move is proven, so it is also the way back. The database is dumped from
Compose and loaded into the cluster's Postgres.

Node names are host names: `ssh homelab` and `ssh sirius` below mean a shell
on that machine. Why Immich goes to `sirius`: the main guide, section 1
("Where things run").

**Done on 2026-12-25:** Immich runs on the cluster. The sections below are the
plan as written; ["What was done"](#11-what-was-done) has where the move
differed and what it taught.

Prerequisites:

1. The restore drill in [`immich-restore-drill.md`](./immich-restore-drill.md)
   has passed. Do not change how Immich runs before you have proved the backup
   can rebuild it.
2. Sections 1–13 of the main guide are done and verified (CloudNativePG,
   `local-path-retain`, the internal Gateway, tailnet access and DNS).
3. `sirius` has room for the library (its 512 GB disk does: main guide,
   section 10.2), and the restic env file is on `sirius` (main guide,
   section 3.2 step 2).

Once Immich runs in the cluster, backups and every kind of restore are in
[`immich-k3s-backup-restore.md`](./immich-k3s-backup-restore.md).

- [1. What changes and what does not](#1-what-changes-and-what-does-not)
- [2. Your files are not locked in](#2-your-files-are-not-locked-in)
- [3. Preflight on the Compose install](#3-preflight-on-the-compose-install)
- [4. Library volume](#4-library-volume)
- [5. Database cluster](#5-database-cluster)
- [6. Cutover](#6-cutover)
- [7. Install Immich](#7-install-immich)
- [8. Verify](#8-verify)
- [9. Rollback](#9-rollback)
- [10. After the move](#10-after-the-move)
- [11. What was done](#11-what-was-done)

---

## 1. What changes and what does not

| Piece | Compose today | In the cluster |
|---|---|---|
| Photos and videos | `/home/ejs/services/immich/library` on `homelab`'s NVMe, about 209 GB (2026-12-13) | The same path on `sirius`, copied with `rsync` (section 4.1), mounted through a static local volume |
| Server | `immich_server` container | Official Helm chart, pinned to `sirius` |
| Machine learning | `immich_machine_learning` | Same chart, prefers `sirius` |
| Redis | `redis:6.2` container | Valkey from the chart, no persistence |
| Database | `immich_postgres`, Postgres 14.19 + VectorChord 0.4.3, superuser `postgres`, 341 MB | CloudNativePG, Postgres 19 + VectorChord 1.5.0, on `sirius`'s SSD |
| Library mount inside the container | `/usr/src/app/upload` (Compose file from an older release) | `/data` (fixed by the chart) |
| URL | `immich.local.ejsadiarin.com` via Traefik (tailnet address, public DNS record) | `immich.lab.ejsadiarin.com` via the internal Gateway (tailnet devices only) |
| Media backup | restic on `homelab`, run by hand | Same job, on `sirius`, on a timer |
| Database backup | Immich's nightly dump into `library/backups` | That, plus continuous backup to B2 |

Versions, checked 2026-12-20:

| | Today (Compose) | In the cluster |
|---|---|---|
| Immich | `v3.4.1` | `<IMMICH_VERSION>`: the `v4.0.x` that Compose runs by then (section 3.8) |
| Chart | none | `0.14.0`, made for v4 |
| Postgres | 14.19 | 19.0. CloudNativePG 1.30 supports 15 to 19 |
| VectorChord | 0.4.3 | 1.5.0. Immich v4 accepts 0.4 up to, not including, 2 (`v4.0.1` dropped 0.3) |

The move and an Immich upgrade never happen together, so there are three
steps, each proven before the next:

1. **Now:** pin Compose to `v3.4.1`, the version it runs (section 3.3).
2. **Before the move:** upgrade Compose to a settled `v4.0.x`, still on
   Postgres 14 (section 3.8). `v4.0.0` came out on 2026-12-18 and upgrade bugs
   were still open two days later.
3. **The move:** the same Immich version, with the database loaded into
   Postgres 19 (sections 4 to 8).

Why not the older pair, `v3.4.1` with Postgres 18: chart `0.13.4` does not
render on Helm 4.3.3
([immich-charts#428](https://github.com/immich-app/immich-charts/issues/428)),
which Flux `v2.10.2` ships, and it would leave a major Postgres upgrade for
later. VectorChord now comes from the
[pgsty fork](https://github.com/pgsty/vchord), which Immich's own images and
chart example use; tensorchord's combined image has no Postgres 19 build.

Immich's one-step Postgres upgrade (the `-upgrade` image) is for Compose. It
is not used here: a dump loads into a new, empty Postgres 19, and the
Postgres 14 directory stays untouched as the way back.

The riskiest step is loading that dump. Postgres 14 into 18.6 with VectorChord
1.1.1 was rehearsed on 2026-11-15: 17 seconds, no errors, all 49,215 assets and
both search indexes. **Postgres 14 into 19 has not been rehearsed yet**;
section 3.9 does it, and the cutover waits for it.

---

## 2. Your files are not locked in

The storage template is on (`{{y}}/{{album}}/{{filename}}`), so nearly every
original is a normal file under a readable path:

```
/home/ejs/services/immich/library/
├── library/admin/<year>/<album>/IMG_1234.jpg   ← originals (49,040). Open these with anything
├── upload/<user-id>/…                          ← mobile uploads in flight
├── profile/<user-id>/…                         ← avatars
├── thumbs/…                                    ← generated previews, can be rebuilt
├── encoded-video/…                             ← generated transcodes, plus motion-photo videos
└── backups/…                                   ← nightly database dumps
```

Two things in that tree are not what the folder names suggest (2026-11-15):

- `encoded-video/` also holds the video halves of 144 motion photos. Immich
  tracks them as assets, so the folder is not purely "can be rebuilt". Back
  it up with the rest.
- `upload/` still holds 31 assets the template has not moved, and 109 files
  (5.6 GB) the database does not reference at all: leftovers from interrupted
  uploads. They are harmless. Do not clean them up during the migration.

- Any photo viewer, file manager, `rsync` or restic can read `library/`
  directly on the host. That stays true in the cluster, on `sirius`, because
  the volume is a plain directory, not a copy inside a storage system.
- What lives **only** in the database: albums, people and face tags, shared
  links, favourites, descriptions and edited dates. The files carry their own
  EXIF data; album membership does not survive without the database.
- Treat `library/` as **read-only from outside Immich**. Renaming, moving or
  deleting files there leaves the database pointing at paths that no longer
  exist. Viewing and copying out is always safe.
- To bring in folders that other tools manage, use Immich's **External
  Libraries**: Immich indexes them in place and never moves them.

The volume in section 4 is deliberately not on Longhorn. Longhorn stores data
inside its own block-device images, which no photo viewer can open.

---

## 3. Preflight on the Compose install

All on `homelab`, in the Immich Compose directory.

### 3.1 Confirm the library path

`<LIBRARY_PATH>` below is `/home/ejs/services/immich/library`. It sits on the
root NVMe; no data drives are attached to this machine today.

```sh
cd ~/services/immich
docker inspect immich_server \
  --format '{{range .Mounts}}{{.Source}} -> {{.Destination}}{{println}}{{end}}'
#   /home/ejs/services/immich/library -> /usr/src/app/upload   (today)
df -h /home/ejs/services/immich/library            # the root filesystem
```

If you later move the library to a separate drive, that drive must be in
`/etc/fstab` (main guide, section 3) and `<LIBRARY_PATH>` changes with it.

### 3.2 Confirm a fresh backup exists

```sh
ls -lt ~/services/immich/library/backups | head -3     # a dump from the last 24 h
source ~/services/restic/restic-env
sudo -E restic snapshots --latest 1                    # from the last 24 h
```

Do not continue without both. If the snapshot is older, run `,backup-homelab`
now.

### 3.3 Pin the version and replace the Compose file

Compose runs `v3.4.1` through a floating tag (`release`), so the next
`docker compose pull` would bring v4. Pin it. This changes the file only: the
running containers are already `v3.4.1` and are not restarted.

```sh
cd ~/services/immich
grep -q '^IMMICH_VERSION=' .env \
  && sed -i 's/^IMMICH_VERSION=.*/IMMICH_VERSION=v3.4.1/' .env \
  || echo 'IMMICH_VERSION=v3.4.1' >> .env
grep '^IMMICH_VERSION=' .env                           # IMMICH_VERSION=v3.4.1
docker compose config --images | grep immich-app/immich   # both end in :v3.4.1
```

The `docker-compose.yml` in `core-infra` is from an older release. It differs
from the `v3.4.1` file in three ways that matter:

| | Yours | `v3.4.1` release file |
|---|---|---|
| Library mount | `${UPLOAD_LOCATION}:/usr/src/app/upload` | `${UPLOAD_LOCATION}:/data` |
| Cache | `redis:6.2-alpine` | `valkey/valkey:9` |
| Database image | Same tag, no digest | Same tag, pinned by digest |

Replace the file with the release's, then put back what is yours: the Traefik
labels on `immich-server`, `networks: [proxy]` on all four services, and the
top-level `networks:` block.

```sh
cp docker-compose.yml docker-compose.old.yml
curl -L -o docker-compose.new.yml \
  https://github.com/immich-app/immich/releases/download/v3.4.1/docker-compose.yml
diff docker-compose.old.yml docker-compose.new.yml     # merge labels and networks by hand
mv docker-compose.new.yml docker-compose.yml
docker compose up -d --remove-orphans
docker compose logs -f immich-server
```

Changing the mount to `/data` changes where Immich looks for every file.
Immich notices at startup and rewrites the paths in the database itself. In
the log, expect:

```
Media location changed (from=/usr/src/app/upload, to=/data)
Detected a change to media location, performing an automatic migration of file paths ...
```

Why it has not happened already: when both `/data` and `/usr/src/app/upload`
exist in the container, Immich keeps using the old one. Today both exist (the
image always has `/data`; your Compose file adds the other). Once the library
is mounted at `/data`, only that path exists and Immich switches.

Take a new database dump afterwards (**Administration → Job Queues → Create
job → Create Database Dump**) and run `,backup-homelab`, so the newest backup
matches the new paths.

### 3.4 Check the paths stored in the database

```sh
docker exec immich_postgres psql -U postgres -d immich -Atc \
  'SELECT "originalPath" FROM asset LIMIT 3;'
```

- Paths start with `/data/` → good. Open the web UI and view a photo and a
  video before going on.
- Paths still start with `/usr/src/app/upload/` → the automatic rewrite did
  not run. Check that the mount is `/data` (the `docker inspect` command in
  3.1), then run it by hand and restart:

  ```sh
  docker exec -it immich_server immich-admin change-media-location
  #   previous value: /usr/src/app/upload      new value: /data
  docker compose restart immich-server
  ```

If you skip 3.3 altogether, the cluster's first start performs the same
rewrite, because the chart mounts the library at `/data`. Doing it on Compose
first keeps the two changes apart, and keeps rollback (section 9) trivial.

### 3.5 Check the extensions

```sh
docker exec immich_postgres psql -U postgres -d immich -c '\dx'
```

Checked 2026-11-15: `vchord` 0.4.3, `vector`, `earthdistance`, `cube`,
`pg_trgm`, `unaccent`, `uuid-ossp`. The old **`vectors`** extension
(pgvecto.rs, with an "s") is gone, which is what the new database needs. An
empty schema named `vectors` is still there and is carried over by the dump;
it does no harm.

If `vectors` ever shows up in `\dx` again, remove it before dumping:

```sh
docker exec immich_postgres psql -U postgres -d immich -c 'DROP EXTENSION vectors;'
```

### 3.6 Record ownership

```sh
stat -c '%u:%g' ~/services/immich/library/library      # 0:0
```

Checked 2026-11-15: `0:0`. Compose runs Immich as root, and so does the chart
by default, so new files will match old ones with no extra setting.

### 3.7 Record a baseline

Section 8 compares against these numbers.

```sh
docker exec immich_postgres psql -U postgres -d immich -At -c "
  select 'assets',  count(*) from asset
  union all select 'albums', count(*) from album
  union all select 'faces',  count(*) from asset_face
  union all select 'users',  count(*) from \"user\";"
```

On 2026-11-15: 49,215 assets, 44 albums, 1,941 faces, 1 user.

### 3.8 Upgrade Compose to v4

Do this once a `v4.0.x` has settled, at least a week before the move. Read
the [v4 migration guide](https://immich.app/blog/v4-migration) and the release
notes of every version up to `<IMMICH_VERSION>` first. What matters here:

- **Keep the Postgres image as it is.** The v4 release's Compose file names
  `postgres:19-vectorchord1.5.0`, which cannot start on a Postgres 14
  directory. v4 still supports Postgres 14, so do not copy that line.
- **The phone app must be v3 or v4.** v2 cannot talk to a v4 server.
- **Going back means restoring the dump** below with `v3.4.1`: an older Immich
  does not run on a newer version's database.
- The machine-learning container downloads new models on first use.

1. Take a database dump (**Administration → Job Queues → Create job → Create
   Database Dump**), then run `,backup-homelab`.
2. In `docker-compose.yml`, add `- ./cache:/cache` to `immich-server`'s volumes,
   and `immich/cache/` to the repository's `.gitignore`. Change nothing else.
3. Upgrade:

   ```sh
   cd ~/services/immich
   sed -i 's/^IMMICH_VERSION=.*/IMMICH_VERSION=<IMMICH_VERSION>/' .env
   docker compose config --images      # immich at <IMMICH_VERSION>; postgres still 14-vectorchord0.4.3-...
   docker compose pull && docker compose up -d
   docker compose logs -f immich-server
   ```

**Verify:** the timeline, an old photo, an old video, a search by content, an
upload from the phone, and the next night's dump in `library/backups`. Then
take the baseline in 3.7 again.

### 3.9 Rehearse Postgres 14 into 19

Run the database drill in
[`immich-k3s-backup-restore.md`](./immich-k3s-backup-restore.md) section 7.2
with the newest dump Compose wrote after 3.8. It uses a throwaway Postgres 19
container with no network. Before its last line (`docker stop`), also run:

```sh
docker exec immich-dump-drill psql -h /tmp -U postgres -d immich -c '\dx'
#   vchord 1.5.0, vector, earthdistance, cube; no "vectors"
docker exec immich-dump-drill psql -h /tmp -U postgres -d immich -Atc \
  "SELECT indexname FROM pg_indexes WHERE indexdef ILIKE '%vchordrq%';"
#   clip_index and face_index
```

`psql exit=0`, the asset count from 3.7 and both indexes: go on. Anything else:
stop, and do not start section 6.

---

## 4. Library volume

### 4.1 Copy the library to `sirius`

The first copy runs while Compose keeps serving; it takes hours for 209 GB.
The cutover (section 6.2) repeats it, and then only moves what changed.

**SSH from `sirius` to `homelab` first.** There is none today (the
2026-12-13 restore drill found no SSH between the servers). `sirius`'s root
pulls, so give root on `sirius` a key for this move only, and let `homelab`'s
`ejs` accept it:

```sh
# sirius
sudo ssh-keygen -t ed25519 -N '' -C immich-move -f /root/.ssh/immich-move
sudo cat /root/.ssh/immich-move.pub        # a public key: safe to copy
```

Append that one line to `~/.ssh/authorized_keys` on `homelab` (through the
laptop, or by pasting it), then check from `sirius`:
`sudo ssh -i /root/.ssh/immich-move ejs@<HOMELAB_IP> hostname` prints
`homelab`. "Decommission Compose" removes both.

The files are owned by root (3.6), so `rsync` runs as root on both ends. On
`homelab`, allow that one command without a password prompt for the move, in
`sudo visudo -f /etc/sudoers.d/immich-move`:

```
ejs ALL=(root) NOPASSWD: /usr/bin/rsync
```

Then on `sirius`, in `tmux`:

```sh
[ "$(hostname)" = sirius ] || echo "STOP: run this on sirius"
sudo install -d -o ejs -g ejs /home/ejs/services /home/ejs/services/immich
sudo rsync -aHAX --numeric-ids --info=progress2 --rsync-path='sudo rsync' \
  -e 'ssh -i /root/.ssh/immich-move' ejs@<HOMELAB_IP>:/home/ejs/services/immich/library/ /home/ejs/services/immich/library/
```

The LAN address is faster than the tailnet. `--numeric-ids` keeps the owner
`0:0` exactly as on `homelab`. The trailing slashes matter: they copy the
directory's contents, not a directory inside it.

**Verify**

```sh
ssh homelab 'sudo du -sb /home/ejs/services/immich/library'
ssh sirius  'sudo du -sb /home/ejs/services/immich/library'      # same, give or take today's uploads
ssh sirius  'find /home/ejs/services/immich/library -maxdepth 2 -name .immich | wc -l'   # 6
```

### 4.2 The volume

A static local volume: Kubernetes is told "this directory on `sirius` is a
volume" and never provisions, formats or deletes anything.

`core-infra/apps/immich/library.yaml`:

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: immich
---
apiVersion: v1
kind: PersistentVolume
metadata:
  name: immich-library
spec:
  capacity:
    storage: 1Ti                         # informational for local volumes
  accessModes: [ReadWriteOnce]
  persistentVolumeReclaimPolicy: Retain
  storageClassName: static-local         # a label only; no provisioner behind it
  local:
    path: /home/ejs/services/immich/library      # <LIBRARY_PATH>
  nodeAffinity:
    required:
      nodeSelectorTerms:
        - matchExpressions:
            - {key: kubernetes.io/hostname, operator: In, values: [sirius]}
  claimRef:                              # only this claim may bind
    namespace: immich
    name: immich-library
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: immich-library
  namespace: immich
spec:
  accessModes: [ReadWriteOnce]
  storageClassName: static-local
  volumeName: immich-library
  resources:
    requests:
      storage: 1Ti
```

The path is on `sirius`'s root disk, so it is always there when the node is
up. The node name in `nodeAffinity` must match `kubectl get nodes` exactly.
It comes from `node-name` in the k3s config (main guide, section 4).

Guards against writing to the wrong place:

1. Immich keeps a hidden `.immich` marker file in each of the six folders and
   refuses to start if one is gone.
2. If the library later moves to a separate drive, `<LIBRARY_PATH>` must be a
   directory **inside** the mounted filesystem, not the mount point itself.
   With the drive missing, the path then does not exist and the pod fails to
   start instead of writing to the root disk.

The library shares `sirius`'s disk with the OS, the database volume and
Longhorn's replicas (main guide, section 10.2). Check the space before
section 4.1, not after.

**Verify**

```sh
kubectl get pv immich-library          # Available, then Bound once the claim exists
kubectl -n immich get pvc              # immich-library Bound
```

---

## 5. Database cluster

One CloudNativePG instance on `sirius`, beside the server, on local SSD.

### 5.1 Credentials

`apps/immich/secrets.sops.yaml` (encrypt before committing):

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: immich-db-owner
  namespace: immich
type: kubernetes.io/basic-auth
stringData:
  username: immich
  password: <long random, A-Za-z0-9 only>
---
apiVersion: v1
kind: Secret
metadata:
  name: b2-cnpg
  namespace: immich
stringData:
  ACCESS_KEY_ID: <B2 keyID>
  ACCESS_SECRET_KEY: <B2 applicationKey>
```

### 5.2 Cluster and backups

`apps/immich/database.yaml`:

```yaml
apiVersion: barmancloud.cnpg.io/v1
kind: ObjectStore
metadata:
  name: immich-b2
  namespace: immich
spec:
  retentionPolicy: 30d
  configuration:
    destinationPath: s3://<B2_CLUSTER_BUCKET>/cnpg/immich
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
  name: immich-database
  namespace: immich
spec:
  instances: 1
  imageName: ghcr.io/cloudnative-pg/postgresql:19.0-standard-trixie   # includes pgvector

  storage:
    storageClass: local-path-retain
    size: 20Gi

  affinity:
    nodeSelector:
      kubernetes.io/hostname: sirius

  postgresql:
    shared_preload_libraries: ["vchord.so"]
    extensions:                        # VectorChord, mounted from its own image
      - name: vchord
        image:
          reference: ghcr.io/pgsty/cnpg/vchord:1.5.0-19   # <VectorChord>-<Postgres major>

  bootstrap:
    initdb:
      database: immich
      owner: immich
      secret: {name: immich-db-owner}
      dataChecksums: true

  # Immich expects a superuser by default: it creates and updates extensions
  # itself and its built-in nightly dump needs it. This database serves only
  # Immich.
  managed:
    roles:
      - name: immich
        ensure: present
        login: true
        superuser: true
        passwordSecret: {name: immich-db-owner}

  plugins:
    - name: barman-cloud.cloudnative-pg.io
      isWALArchiver: true
      parameters:
        barmanObjectName: immich-b2

  resources:
    requests: {memory: 512Mi, cpu: 100m}
    limits: {memory: 2Gi}
---
apiVersion: postgresql.cnpg.io/v1
kind: ScheduledBackup
metadata:
  name: immich-database-daily
  namespace: immich
spec:
  schedule: "0 0 3 * * *"            # six fields: seconds first
  cluster: {name: immich-database}
  method: plugin
  pluginConfiguration:
    name: barman-cloud.cloudnative-pg.io
```

A single instance has no failover. If `sirius` is down, Immich is down anyway,
because the library is on that node.

This is the setup in the chart's own example: the stock CloudNativePG image,
with VectorChord mounted from an extension image. That needs Kubernetes 1.35,
containerd 2.1 and Postgres 18, or later; this cluster has all three. The
`-19` in the extension's tag must match the Postgres major version. The
restore in section 6.3 creates the extensions, so nothing else does.

**Verify**

```sh
kubectl -n immich get cluster immich-database      # "Cluster in healthy state", 1/1
kubectl -n immich get svc immich-database-rw       # the address Immich connects to
kubectl -n immich exec immich-database-1 -c postgres -- psql -c '\du immich'
#   attributes include Superuser
kubectl -n immich exec immich-database-1 -c postgres -- \
  psql -d immich -c "SELECT name, default_version FROM pg_available_extensions WHERE name IN ('vchord','vector');"
#   both listed, vchord at 1.5.0
```

If `immich` is not a superuser, the operator did not apply the managed role to
the bootstrap owner. Grant it by hand
(`psql -c 'ALTER ROLE immich SUPERUSER;'`) and keep going.

There is no `immich-database-app` Secret. The operator generates one only
when it invents the password itself; here the password comes from
`immich-db-owner`, which lives in Git (encrypted). That is deliberate: the
password survives a rebuild of the cluster, so a restored database and a
reinstalled Immich still agree. Section 7 reads the credentials from
`immich-db-owner` for that reason.

The database must stay **empty** until the restore. Do not install the Immich
chart yet: its first start would create a fresh schema and the restore would
then conflict.

---

## 6. Cutover

Immich is offline from the first command until section 8 passes. Budget an
hour; most of it is the restore rebuilding search indexes. The final library
copy adds minutes: only what changed since section 4.1.

### 6.1 Stop writers, keep the database up

```sh
# homelab
cd ~/services/immich
docker compose stop immich-server immich-machine-learning
```

### 6.2 Dump

```sh
docker exec immich_postgres pg_dump --clean --if-exists \
  --no-owner --no-privileges \
  --dbname=immich --username=postgres \
  | gzip > ~/immich-cutover.sql.gz
ls -lh ~/immich-cutover.sql.gz                    # about 60 MB
gunzip -t ~/immich-cutover.sql.gz && echo archive ok
```

`--no-owner` makes everything belong to whoever restores it. Without it, every
table would be owned by `postgres` in the new cluster and not by `immich`.

Keep this file until the decommission in section 10. Together with the
untouched `postgres` directory it is your way back.

Then stop the rest, so nothing can write to the library:

```sh
docker compose stop
```

Final library copy, on `sirius`: the section 4.1 command again, now with
`--delete` so files Immich removed since then go on `sirius` too:

```sh
[ "$(hostname)" = sirius ] || echo "STOP: run this on sirius"
sudo rsync -aHAX --numeric-ids --delete --info=progress2 --rsync-path='sudo rsync' \
  -e 'ssh -i /root/.ssh/immich-move' ejs@<HOMELAB_IP>:/home/ejs/services/immich/library/ /home/ejs/services/immich/library/
```

From here on, `homelab`'s library is frozen as it was at cutover. Remove the
sudoers file from 4.1 on `homelab`: `sudo rm /etc/sudoers.d/immich-move`.

### 6.3 Restore

From the laptop:

```sh
scp homelab:immich-cutover.sql.gz .

{ echo 'SET ROLE immich;'
  gunzip --stdout immich-cutover.sql.gz \
  | sed "s/SELECT pg_catalog.set_config('search_path', '', false);/SELECT pg_catalog.set_config('search_path', 'public, pg_catalog', true);/g"
} | kubectl -n immich exec -i immich-database-1 -c postgres -- \
    psql --dbname=immich --single-transaction --set ON_ERROR_STOP=on
```

The `sed` line is from Immich's own restore procedure. `--single-transaction`
with `ON_ERROR_STOP` means a failure leaves the database empty rather than
half-loaded; fix the cause and run it again. Expect it to finish in under a
minute (17 seconds into Postgres 18 in the 2026-11-15 rehearsal).

**Verify**

```sh
kubectl -n immich exec immich-database-1 -c postgres -- psql -d immich -Atc \
  'SELECT count(*) FROM asset;'                       # matches the baseline from 3.7
kubectl -n immich exec immich-database-1 -c postgres -- psql -d immich -c '\dx'
#   vchord at 1.5.0, vector, earthdistance, cube; no "vectors"
kubectl -n immich exec immich-database-1 -c postgres -- psql -d immich -Atc \
  "SELECT tableowner, count(*) FROM pg_tables WHERE schemaname='public' GROUP BY 1;"
#   every table owned by immich
```

---

## 7. Install Immich

`apps/immich/release.yaml`:

```yaml
apiVersion: source.toolkit.fluxcd.io/v1
kind: OCIRepository
metadata:
  name: immich
  namespace: immich
spec:
  interval: 12h
  url: oci://ghcr.io/immich-app/immich-charts/immich
  ref:
    tag: 0.14.0
---
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: immich
  namespace: immich
spec:
  interval: 30m
  chartRef:
    kind: OCIRepository
    name: immich
  values:
    # Applied to every Immich component.
    controllers:
      main:
        containers:
          main:
            image:
              tag: <IMMICH_VERSION>            # same as Compose (3.8); bump deliberately
            env:
              TZ: Asia/Manila
              DB_HOSTNAME: immich-database-rw    # Service created by CloudNativePG
              DB_DATABASE_NAME: immich
              DB_USERNAME:
                valueFrom: {secretKeyRef: {name: immich-db-owner, key: username}}
              DB_PASSWORD:
                valueFrom: {secretKeyRef: {name: immich-db-owner, key: password}}

    immich:
      persistence:
        library:
          existingClaim: immich-library

    valkey:
      enabled: true

    server:
      controllers:
        main:
          strategy: Recreate                   # one writer on the library volume
          pod:
            nodeSelector:
              kubernetes.io/hostname: sirius   # where the library is
          containers:
            main:
              resources:
                requests: {cpu: 200m, memory: 512Mi}
                limits: {memory: 3Gi}

    machine-learning:
      controllers:
        main:
          pod:
            affinity:
              nodeAffinity:
                preferredDuringSchedulingIgnoredDuringExecution:
                  - weight: 100
                    preference:
                      matchExpressions:
                        - {key: lab.ejsadiarin.com/class, operator: In, values: [compute]}
          containers:
            main:
              resources:
                requests: {cpu: 200m, memory: 1Gi}
                limits: {memory: 4Gi}
      persistence:
        cache:
          enabled: true
          type: persistentVolumeClaim
          size: 10Gi
          accessMode: ReadWriteOnce            # longhorn: follows the pod between nodes
```

The chart is built on the bjw-s common library, and where pod-level settings
go depends on that library's version. Before pushing, render it and check the
three things that matter:

```sh
helm template immich oci://ghcr.io/immich-app/immich-charts/immich --version 0.14.0 \
  -n immich -f values.yaml > /tmp/immich.yaml
grep -n -A3 'nodeSelector' /tmp/immich.yaml          # server pinned to sirius
grep -n -B2 -A2 'mountPath: /data' /tmp/immich.yaml  # library mounted at /data
grep -n 'DB_HOSTNAME' /tmp/immich.yaml               # present on the server
```

The chart mounts the library claim at `/data` by default. If the rendered
output shows anything else, stop: the paths in the database (section 3.4)
must match the mount. Rendered on 2026-12-20 with chart `0.14.0` and these
values: the server is pinned to `sirius`, the library is at `/data`, and the
Service is `immich-server` on 2283.

The chart sets the machine-learning address through
`IMMICH_CONFIG_MACHINE_LEARNING_URLS`, so that one field is read-only in the
web UI. The server's `/cache` is an `emptyDir`: what it holds is downloaded
again when needed.

The route, `apps/immich/route.yaml`:

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: immich
  namespace: immich
spec:
  parentRefs: [{name: internal, namespace: gateway, sectionName: https}]
  hostnames: [immich.lab.ejsadiarin.com]
  rules:
    - backendRefs: [{name: immich-server, port: 2283}]
      timeouts:
        request: 0s                # no cap: large video uploads take minutes
```

Check the Service name with `kubectl -n immich get svc` after the first
reconcile and adjust the `backendRefs` if the chart named it differently.

Commit and push. Flux applies the release; the first start runs any pending
schema migrations against the restored database.

```sh
flux reconcile kustomization apps --with-source
kubectl -n immich get pods -w
kubectl -n immich logs deploy/immich-server -f
```

---

## 8. Verify

```sh
kubectl -n immich get pods -o wide
#   immich-server, machine-learning and immich-database-1 on sirius; valkey anywhere
kubectl -n immich exec deploy/immich-server -- ls /data
#   library upload profile thumbs encoded-video backups
curl -sI https://immich.lab.ejsadiarin.com | head -1          # 200
kubectl -n immich exec immich-database-1 -c postgres -- psql -d immich -Atc \
  'SELECT "originalPath" FROM asset LIMIT 1;'                 # starts with /data/
```

Then prove the cluster's database and the files on disk still agree. Immich
stores a SHA-1 of every original at upload; recompute them all on `sirius`.
This also proves the copy from `homelab` is complete and intact:

```sh
# laptop
kubectl -n immich exec immich-database-1 -c postgres -- psql -d immich -At -c \
  "select encode(checksum,'hex') || '  ' || \"originalPath\" from asset where not \"isExternal\";" \
  | sed 's#  /data/#  /home/ejs/services/immich/library/#' > immich-sha1.txt
wc -l < immich-sha1.txt                                       # the asset count from 3.7
scp immich-sha1.txt sirius:/tmp/
ssh sirius 'sudo sha1sum --quiet -c /tmp/immich-sha1.txt; echo "exit=$?"'
#   no output and exit=0: every photo and video is present and unchanged
```

In the web UI at `https://immich.lab.ejsadiarin.com`:

1. Log in with your existing account. The timeline shows every photo with
   thumbnails.
2. Open an old photo and an old video at full size: proves originals are read
   from the mounted library.
3. Albums, people and shared links are all present: proves the database.
4. Search for something by content ("beach"): proves the search index and the
   machine-learning pod.
5. **Administration → Settings → Server → External domain**: set it to
   `https://immich.lab.ejsadiarin.com` so shared links use the new name.
6. **Administration → Settings → Storage Template**: still enabled, same
   template.
7. Upload one photo from the web. On `sirius`:

   ```sh
   find "<LIBRARY_PATH>/library" -newermt '-10 minutes' -type f
   ```

   The new file appears under your template's folders with the same ownership
   as its neighbours.
8. Phone app: log out, set the server URL to `https://immich.lab.ejsadiarin.com`,
   log in, and let a backup run. The phone must have Tailscale on, at home
   and away: the internal Gateway is tailnet-only.

If search returns errors about indexes after the version jump:

```sh
kubectl -n immich exec immich-database-1 -c postgres -- psql -d immich \
  -c 'REINDEX INDEX face_index;' -c 'REINDEX INDEX clip_index;'
```

---

## 9. Rollback

Compose and `homelab`'s library are untouched until you remove them, so going
back takes minutes.

```sh
# 1. Stop the cluster copy, so only one Immich ever serves
flux suspend helmrelease -n immich immich
kubectl -n immich scale deploy --all --replicas=0

# 2. Start Compose again on homelab
cd ~/services/immich && docker compose up -d
```

The old database directory (`DB_DATA_LOCATION`) and `homelab`'s library were
never modified after the cutover; they are exactly as they were.

Anything uploaded to the cluster since the cutover exists only on `sirius`,
and the old database does not know it. Find those files on `sirius` with the
`find -newermt` command from section 8, copy them to the laptop, and upload
them through Compose Immich.

**Never run both at once.**

---

## 10. After the move

### Backups

| Data | Covered by |
|---|---|
| Everything under `<LIBRARY_PATH>` | The restic job, now on `sirius` (main guide, section 3.2). The path is the same as on `homelab`, so the target list does not change |
| Database, continuous | CloudNativePG to `b2://<B2_CLUSTER_BUCKET>/cnpg/immich`, 30-day retention, point-in-time recovery |
| Database, portable dump | Immich's nightly job still writes into `library/backups`, which restic carries offsite |

Confirm the first scheduled CNPG backup and the first nightly dump written
from the cluster:

```sh
kubectl -n immich get backup                     # phase: completed
kubectl -n immich get cluster immich-database -o jsonpath='{.status.conditions}' | jq
#   ContinuousArchiving: True
ssh sirius 'ls -lt ~/services/immich/library/backups | head -2'
#   a dump named ...-pg19.x.sql.gz from last night
```

Day-to-day checks and every restore path (one bad day, a lost database
volume, a lost library, a lost node) are in
[`immich-k3s-backup-restore.md`](./immich-k3s-backup-restore.md). Run its
database drill (section 7) once before decommissioning Compose.

### Decommission Compose

After two weeks without problems, one successful restic run **from
`sirius`**, one successful CNPG backup and one passed database drill:

0. Stop backing up from `homelab`, so one machine backs up the library, not
   two: it has no timer (2026-12-13), so stop running `,backup-homelab` there
   by hand (and if a timer was added since,
   `sudo systemctl disable --now backup-homelab.timer`). Remove the move's
   SSH access too: the `immich-move` line from `homelab`'s
   `~/.ssh/authorized_keys`, and `sudo rm /root/.ssh/immich-move*` on
   `sirius`.

1. Remove the Immich containers and leave a note in `core-infra/immich/` that
   the Compose file is retired:

   ```sh
   cd ~/services/immich && docker compose down
   ```

   Copy `docker-compose.yml` and `.env` to `~/services/immich/` on `sirius`,
   where restic now backs them up: they are the way back to Compose if you
   ever leave the cluster.
2. Delete the old database directory. `~/immich-cutover.sql.gz` (60 MB) is
   the archive of it; copy that file into `~/services/immich/` on `sirius` so
   restic keeps a copy, then, on `homelab`:

   ```sh
   sudo rm -rf ~/services/immich/postgres
   ```

3. Remove the `immich_model-cache` Docker volume. The `immich.local` Traefik
   labels go away with the containers.

4. `homelab`'s library is now a stale copy. Delete it to free 209 GB, which
   the main guide's section 10.2 counts on, only after the checks above:

   ```sh
   [ "$(hostname)" = homelab ] && sudo rm -rf /home/ejs/services/immich/library
   ```

**Never delete the library on `sirius`.** It is the live one.

### Upgrading Immich from now on

1. Read the release notes.
2. Change `image.tag` in `apps/immich/release.yaml`. Bump the chart version
   only when its notes say the new Immich version needs it.
3. Push, watch `kubectl -n immich logs deploy/immich-server -f` through the
   migration.

Renovate will open the pull request; do not automerge Immich.

### Optional: hardware acceleration

Off today, and off here. Both nodes have Intel graphics with Quick Sync. To
use it, install the Intel GPU device plugin, request
`gpu.intel.com/i915: 1` on the server (transcoding) or use the `-openvino`
machine-learning image, and enable it under **Administration → Settings →
Video Transcoding**. Worth doing only if transcoding or face detection queues
are slow.

### If DNS lookups fail inside Immich pods

Immich's documentation notes a resolver problem on clusters whose nodes have a
`search` domain in `/etc/resolv.conf`. If the server cannot resolve the
database or machine-learning names, remove the `search` line on the nodes or
set `dnsConfig.options: [{name: ndots, value: "1"}]` on the pods.

---

## 11. What was done

On 2026-12-25, from `v3.4.3` on Compose straight to `v4.0.1` on the cluster,
skipping v4 on Compose (3.8). The whole path was tested first, so the old
install could stay exactly as it was, as the way back.

| Step | Result |
|---|---|
| Rehearsal on `orion`, on copies | Postgres 14 into 19, then v4.0.1: no column lost, no original changed |
| The same on the `drill` laptop: plain k3s, CloudNativePG, the chart, the full library | Passed. The test server had no way out (a `NetworkPolicy`), so it could not mail, sync or upload anything |
| Copy to `sirius` (4.1), Compose still running | 34 minutes for 213 GiB; every original matched its stored SHA-1 |
| `apps/immich` without `release.yaml` and `route.yaml` | An empty database, backed up to B2, with no downtime |
| Stop Compose, dump, final copy, load (6) | Loaded in under a minute; 12 totals equal before and after |
| `release.yaml` and `route.yaml` | v4.0.1 up; it rewrote the paths to `/data` by itself |

Differences from the plan above:

- **No `sudo` on `homelab`.** Every file in the library is readable by `ejs`, so
  the sudoers file of 4.1 is not needed. The key was limited to `sirius`'s
  address (`from="…",restrict`) and removed after the move.
- **Machine learning is off** in `release.yaml`, because it is off in Immich's
  own settings. Content search and face recognition need both turned on.
- **Compose restarts by itself** (`restart: always`), even after
  `docker compose stop`, when Docker or the machine restarts. So:
  `docker update --restart=no immich_server immich_machine_learning immich_postgres immich_redis`.
  To go back for good, `docker compose up -d --force-recreate` restores it.

**"Extract Metadata" on "All" can move files.** A photo with no date inside
gets the oldest date Immich knows, usually the file's own, and the storage
template then moves it to that year's folder. v3 and v4 do the same, and an
upgrade never starts it. It was run on purpose here after a fresh backup, to
undo a bulk upload that had put thousands of photos on one day. Copies must
keep file times (`rsync -a`), or those dates are lost.

**Piping into `kubectl exec`:** a lone `cat > file` whose input arrives late, as
through `ssh`, wrote 0 bytes and still returned 0. Let the same command print
something after it, such as a checksum, and compare it.

Still to do:

1. A nightly timer for `scripts/backup-photos` on `sirius`, and restic in the
   daily check. `,backup-homelab` stays on `homelab` for Gitea, without Immich.
2. `database.yaml` in its recovery form, so that a rebuild restores from B2
   ([`homelab-backup-restore.md`](./homelab-backup-restore.md) section 2.2).
   Today it would create an empty database.
3. After two weeks: section 10, "Decommission Compose".

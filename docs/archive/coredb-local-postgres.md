# coredb: the local Postgres (archived)

> **Archived.** This is the Compose database on `homelab`, stopped since
> 2026-12-23. Production is `coredb` in the cluster
> ([build guide](../homelab-k3s.md) section 15.8). The data stays in
> `~/services/coregateway/pgdata`, and this page stays correct for going back,
> until the first full restore drill passes. Commands run from a coregateway
> checkout.

Since 2026-11-30 the shared database `coredb` (every service's schema) runs
in the compose stack's own `postgres` service on the homelab instead of on
Neon ([ADR-0010](https://github.com/ejsadiarin/coregateway/blob/main/docs/adr/0010-shared-database-runs-on-the-homelab.md)). This
runbook covers how it is set up, how to rebuild it from nothing, how to
check that a backup restores, and how to go back to Neon.

Taking and restoring backups is in
[`coredb-backup-restore.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/deploy/coredb-backup-restore.md); the gateway's
nightly backup did not change.

- [1. What runs, and where](#1-what-runs-and-where)
- [2. Connecting](#2-connecting)
- [3. Migrations](#3-migrations)
- [4. Restore drill: is last night's backup restorable?](#4-restore-drill-is-last-nights-backup-restorable)
- [5. Rebuild from nothing](#5-rebuild-from-nothing)
- [6. Going back to Neon](#6-going-back-to-neon)
- [7. The cutover, 2026-11-30](#7-the-cutover-2026-11-30)
- [8. Postgres 18 without extensions, 2026-11-30](#8-postgres-18-without-extensions-2026-11-30)

---

## 1. What runs, and where

| | |
|---|---|
| Service | `postgres` in `compose.yml` |
| Image | `postgres:18`, stock: no extension is needed (section 8) |
| Data | `~/services/coregateway/pgdata`, mounted at `/var/lib/postgresql`; the cluster is in `18/docker` under it (owned by UID 999, the image's `postgres`) |
| Old data | `~/services/coregateway/postgres`: the Postgres 17 cluster from before section 8, no longer mounted |
| Port | `5433`, in the container and on `127.0.0.1` (the host's own Debian Postgres 15 keeps `5432`) |
| Name | `coredb` on the compose network (an alias of the service) |
| Owner | `neondb_owner`, a superuser, kept from Neon so the dumps and every repo's `bootstrap.sql` work unchanged |
| Runtime roles | `coregateway_role`, `corefinance_role`, `coredraw_role`, `coreban_role`, each DML-only on its schema with `search_path` set on the role |
| Backups | The gateway's own, unchanged: `~/services/coregateway/backups` ([`coredb-backup-restore.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/deploy/coredb-backup-restore.md)) |

The passwords are only in the `.env` files: the owner's in each
`MIGRATION_URL`, each role's in its repo's `DATABASE_URL`. `compose.yml`
carries none. The image reads `POSTGRES_PASSWORD` only when it creates a
cluster in an empty folder, which happens once (section 5).

The data folder is the live cluster. A file-level copy of it taken while it
runs (by restic, say) is not a consistent backup. The gateway's dumps are the
backups.

## 2. Connecting

Every URL has the same shape and works from the containers:

```text
DATABASE_URL=postgresql://<service>_role:<password>@coredb:5433/coredb?sslmode=disable
MIGRATION_URL=postgresql://neondb_owner:<password>@coredb:5433/coredb?options=-c%20search_path%3D<service>&sslmode=disable
```

To use the same URLs from the homelab itself (`make migrate-*`, `psql
"$MIGRATION_URL"`), the host has to resolve `coredb` to itself. Once per
host:

```sh
echo '127.0.0.1 coredb' | sudo tee -a /etc/hosts
getent hosts coredb     # 127.0.0.1  coredb
```

Without that line, use a shell in the container instead:

```sh
docker compose exec postgres psql -p 5433 -U neondb_owner -d coredb
```

There is no pooler. The Neon-era notes about `-pooler` hosts and PgBouncer
transaction mode no longer apply; the role-level `search_path` still does.

## 3. Migrations

Unchanged: `make migrate-up` in the repo being released, before its new
image goes out. It needs the `/etc/hosts` line from section 2 to run on the
homelab. Without it, give the host-side URL on the command line:

```sh
make migrate-up MIGRATION_URL="$(sed -n 's/^MIGRATION_URL=//p' .env | sed 's/@coredb:/@127.0.0.1:/')"
```

## 4. Restore drill: is last night's backup restorable?

`scripts/coredb-restore.sh` restores one backup into a database, then checks
that every table's row count matches the dump and that each runtime role has
its grants. Into a scratch database, it is safe while the stack runs:

```sh
cd ~/personal/coregateway
F=$(ls ~/services/coregateway/backups | grep '^coredb-nightly-' | tail -1)
docker compose cp coregateway-api:/backups/"$F" /tmp/"$F"   # the files are 0600 for UID 10001
scripts/coredb-restore.sh /tmp/"$F" coredb_drill
docker compose exec postgres psql -p 5433 -U neondb_owner -d postgres -c 'drop database coredb_drill'
rm /tmp/"$F"
```

It reads the owner password from `MIGRATION_URL` in `./.env`, or from
`PGPASSWORD`. A passing run ends with:

```text
rows match: 29 tables, 1945 rows
coregateway: coregateway_role grants ok
...
== coredb_drill restored and verified
```

On 2026-11-30, the nightly `coredb-nightly-20261129T180000Z-pg17.dump` and
the manual `coredb-manual-20261130T055252Z-pg17.dump` both passed this drill.

A backup from before corefinance's migration 00022 (any `pg17` file from
Neon or from before section 8) creates the `pg_uuidv7` extension, which
stock Postgres 18 does not have, so it stops on the `EXTENSION` entry. Restore
such a file into the extension's image instead, then migrate it forward:

```sh
docker run -d --name old17 -e POSTGRES_USER=neondb_owner -e POSTGRES_PASSWORD=old \
  -e POSTGRES_DB=coredb -p 127.0.0.1:55433:5432 ghcr.io/fboulnois/pg_uuidv7:1.6.0
# roles as in section 5 step 2, pg_restore as in coredb-backup-restore.md
# section 5 (PGPORT=55433), then from services/corefinance (00023 needs 18):
#   goose -dir internal/db/migrations postgres 'postgresql://neondb_owner:old@127.0.0.1:55433/coredb?options=-c%20search_path%3Dcorefinance&sslmode=disable' up-to 22
# pg_dump it again with Postgres 18's client, restore that, and run
# corefinance's `make migrate-up` against the 18 database for 00023.
```

The script leaves out two entries every Neon dump has: default privileges in
`public` from Neon's `cloud_admin` role to `neon_superuser`. Neither role
exists outside Neon and nothing of ours uses them, and `--exit-on-error`
would stop on them.

## 5. Rebuild from nothing

Use this on a new host, or when the data folder is lost. You need the newest
backup file (section 2 of [`coredb-backup-restore.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/deploy/coredb-backup-restore.md))
and the passwords from the `.env` files.

1. **Create the cluster** in an empty folder. The image's entrypoint runs
   `initdb`, creates `neondb_owner` and `coredb`, and stops:

   ```sh
   mkdir -p ~/services/coregateway/pgdata
   OWNER_PW=$(sed -n 's/^MIGRATION_URL=//p' .env | sed -E 's#^[^:]+://[^:]+:([^@]+)@.*#\1#')
   docker run -d --name coredb-init -e POSTGRES_USER=neondb_owner -e POSTGRES_DB=coredb \
     -e POSTGRES_PASSWORD="$OWNER_PW" \
     -v ~/services/coregateway/pgdata:/var/lib/postgresql postgres:18
   docker logs -f coredb-init    # wait for "init process complete", then Ctrl-C
   docker rm -f coredb-init; unset OWNER_PW
   docker compose up -d postgres
   ```

2. **Create the runtime roles.** Roles are not in a backup. Each password is
   the one in that repo's `DATABASE_URL`:

   ```sh
   pw() { sed -n 's/^DATABASE_URL=//p' "$1" | sed -E 's#^[^:]+://[^:]+:([^@]+)@.*#\1#'; }
   docker compose exec -T postgres psql -p 5433 -U neondb_owner -d coredb -v ON_ERROR_STOP=1 \
     -v gw="$(pw .env)" -v cf="$(pw services/corefinance/.env)" \
     -v cd="$(pw services/coredraw/.env)" -v cb="$(pw services/coreban/.env)" <<'SQL'
   CREATE ROLE coregateway_role LOGIN PASSWORD :'gw';
   CREATE ROLE corefinance_role LOGIN PASSWORD :'cf';
   CREATE ROLE coredraw_role   LOGIN PASSWORD :'cd';
   CREATE ROLE coreban_role    LOGIN PASSWORD :'cb';
   ALTER ROLE coregateway_role SET search_path = coregateway;
   ALTER ROLE corefinance_role SET search_path = corefinance;
   ALTER ROLE coredraw_role   SET search_path = coredraw;
   ALTER ROLE coreban_role    SET search_path = coreban;
   SQL
   ```

3. **Restore the backup** over the empty `coredb`, with every service
   stopped:

   ```sh
   docker compose stop web coregateway-api corefinance-api coredraw-api coreban-api corefinance-cron-worker
   scripts/coredb-restore.sh /path/to/coredb-nightly-...-pg18.dump coredb --replace
   docker compose up -d
   ```

   Grants, default privileges and each schema's `goose_db_version` come back
   from the backup, so migrations resume where the backup left off.

With no backup at all (a brand-new install), follow the schema and
migration steps in the README's [Setting up the database](https://github.com/ejsadiarin/coregateway/blob/main/README.md#setting-up-the-database).

## 6. Going back to Neon

The cutover kept the Neon-era `.env` files and Neon's last backup in
`~/services/coregateway/neon-final/` (mode `0700`). Neon itself still holds
everything up to the cutover, and nothing has written to it since.

1. Take a manual backup (**Back up now** on the **Backups** page). This is now
   a backup of the local database.
2. Stop everything that writes, then restore that backup into Neon with
   section 5 of [`coredb-backup-restore.md`](https://github.com/ejsadiarin/coregateway/blob/main/docs/deploy/coredb-backup-restore.md)
   (`--clean --if-exists` over the live Neon database). That carries every
   change made since the cutover.
3. Put the Neon `.env` files back and recreate the containers:

   ```sh
   K=~/services/coregateway/neon-final/env
   cp "$K/.env" .env
   for s in corefinance coredraw coreban; do cp "$K/services_${s}_.env" "services/$s/.env"; done
   docker compose up -d
   ```

Step 2 is the one that matters. Skip it and you lose every write made since
the cutover. Since section 8 the backups come from `pg_dump` 18, whose output
is only promised to restore into Postgres 18 or newer, so restore into a
Neon project on Postgres 18, not the old 17 one.

## 7. The cutover, 2026-11-30

On 2026-11-30 Neon emailed that the month's compute allowance (100
compute-hours on the Free plan) was used up, so the compute would be
suspended until the next month (ADR-0007). The move went like this:

1. Created the cluster and the four runtime roles (section 5, steps 1 and 2)
   with new passwords.
2. Restore drill (section 4) on the newest nightly and manual backups.
3. Stopped `web`, the three downstreams and the worker. The gateway took a
   final manual backup of Neon.
4. Stopped the gateway, restored that backup into `coredb`
   (`scripts/coredb-restore.sh ... coredb --replace`), and checked it.
5. Copied the Neon `.env` files to `neon-final/env`. Then rewrote every
   `DATABASE_URL` and `MIGRATION_URL` to `coredb:5433`, keeping each
   `options=` (`search_path`) and dropping Neon's `sslmode`/`channel_binding`.
6. `docker compose up -d`, then a manual backup of the local database,
   restored into `coredb_drill` and checked, so the nightly path is proven
   end to end.

## 8. Postgres 18 without extensions, 2026-11-30

The same day, the database moved from the `pg_uuidv7` image's Postgres 17 to
stock `postgres:18`. Immich's database is 18 in the cluster too, and with no
extension the same database runs on the official image here and on
CloudNativePG's standard image in k3s (`homelab-k3s.md` section 20).

The extension's `uuid_generate_v7()` was used only for seven corefinance id
defaults. corefinance's migration 00022 replaced it, on 17, with a plain SQL
function of the same name and output, and dropped the extension; 00023, on
18, moved the defaults to Postgres 18's built-in `uuidv7()` and dropped that
function. 00023 refuses to run on anything older than 18. The gateway's
first migration no longer creates the extension. The gateway image moved to Alpine 3.23 for
`postgresql18-client`, since `pg_dump` must be at least the server's major.

The upgrade, run as one script:

1. corefinance's 00022 on Postgres 17 (`goose ... up-to 22`), then checked
   that the extension was gone.
2. Rebuilt and restarted only the gateway, now with `pg_dump` 18.
3. Stopped the writers. The gateway took a final backup of Postgres 17,
   kept in `~/services/coregateway/pg17-final/`.
4. Stopped the gateway and Postgres 17. Created the Postgres 18 cluster in
   `pgdata` and the four runtime roles (section 5, steps 1 and 2, with the
   passwords already in the `.env` files), then restored and checked the
   backup with `scripts/coredb-restore.sh`.
5. corefinance's 00023 on Postgres 18, then checked that all seven id
   defaults were `uuidv7()`.
6. Started the stack. Took a backup from Postgres 18 and restored it into
   `coredb_drill`, checked, then dropped.

The script stopped once after creating the cluster, on a bug of its own
(`grep -q` in a pipe under `set -o pipefail` reports failure on a match),
and was resumed from there with the backup from step 3.

**Verified** on 2026-12-01 against a copy of the Postgres 17 data folder:
all 29 tables have the same rows, compared by a hash of every row; the
differences were the 00023 entry in `corefinance.goose_db_version`,
`last_used_at` on the admin key the script used, and `updated_at` on the
three built-in services, which the gateway sets at start. Constraints (105,
plus Postgres 18's new catalog rows for its 177 NOT NULL columns), the 80
index definitions, grants and sequences match; the only schema change is
the seven `uuidv7()` defaults. `amcheck` found no errors in any of the 80
btree indexes, and data checksums (on by default in 18) report no failures.

**Rollback:** in `compose.yml`, point `postgres` back at
`ghcr.io/fboulnois/pg_uuidv7:1.6.0` with
`~/services/coregateway/postgres:/var/lib/postgresql/data`, and run
`docker compose up -d`. That is the data as of step 3, with 00022
already applied (00023 is not), so it works with the code as it is. Writes made on 18 are
not in it: carry them over with a backup restored into it, as in section 6.

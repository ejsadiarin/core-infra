# Homelab restore: move every running service to another machine (Compose)

Rebuilds the homelab's running Docker Compose services on a second machine
from the restic repository in Backblaze B2, with the same configs and the
same data, then moves the `*.local.ejsadiarin.com` names over to it.

It is written for a person or an agent to follow top to bottom. Every block
that can destroy data starts with a hostname guard. Run `hostname` whenever
you're unsure which machine you're on. **Agents: read [For agents](#for-agents-running-this-procedure)
before running anything.**

Related runbooks: the first in [`docs/`](docs/), the second in
[`docs/archive/`](docs/archive/), the rest in coregateway's `docs/deploy/`. This document
uses their commands and links to them for the details:

| Runbook | Used for |
|---|---|
| `immich-restore-drill.md` | Immich in depth: the checks for every original file in §9 and the troubleshooting table in §13 |
| `coredb-local-postgres.md` §5 | Rebuilding the coregateway Postgres from nothing |
| `coredb-backup-restore.md` | How the gateway's `pg_dump` files work |
| `gateway-signing-key.md` | Permissions on the JWT key under Compose |
| `coreban-vault.md` | The vault worker. **Its rule for agents applies here too:** never read or list files under `~/vault` beyond `~/vault/core` |

- [For agents running this procedure](#for-agents-running-this-procedure)
- [Drill or move? Pick one first](#drill-or-move-pick-one-first)
- [The pass bar: what must come back](#the-pass-bar-what-must-come-back)
- [0. What runs today](#0-what-runs-today)
- [1. Rules](#1-rules)
- [2. Phase 0: close the gaps in the backup (on `homelab`, once)](#2-phase-0-close-the-gaps-in-the-backup-on-homelab-once)
- [3. Phase 1: prepare the target](#3-phase-1-prepare-the-target)
- [4. Phase 2: first restore pass (`homelab` still live)](#4-phase-2-first-restore-pass-homelab-still-live)
- [5. Phase 3: freeze `homelab` and take the final backup](#5-phase-3-freeze-homelab-and-take-the-final-backup)
- [6. Phase 4: final restore pass](#6-phase-4-final-restore-pass)
- [7. Phase 5: bring the services up](#7-phase-5-bring-the-services-up)
- [8. Phase 6: cut over](#8-phase-6-cut-over-cloudflare-dns)
- [9. Phase 7: verify](#9-phase-7-verify)
- [10. Rollback](#10-rollback)
- [11. After the move](#11-after-the-move)
- [12. Troubleshooting](#12-troubleshooting)
- [Run log](#run-log)

---

## For agents running this procedure

You are moving a person's live services and irreplaceable data (their photo
library, their app's database, their notes) to another machine. A
half-finished or improvised restore is worse than none: the old machine
stays the source of truth until §11. **When in doubt, stop and ask.**
Stopping is always safe before §8; guessing is not.

### A. Hard rules

1. **Follow this document; don't improvise on data.** Run only the commands
   written here. If a step fails, or reality differs from what the doc says
   (a path, a container name, a count, a file format, a version), **stop**,
   report what you expected and what you found, and wait. That is doc drift.
   Fixing it is the human's decision, and afterwards the doc gets updated.
   Never work around it with `rm`, `chown -R`, `--force`, editing compose
   files, or skipping a check.
2. **Check the machine before every block.** Run `hostname` and compare it
   with the Machine column in the [step map](#c-step-map). The source is
   `homelab`. Ask the human for the target's hostname at the start and write
   it in the state file (E).
3. **Never read or print secrets.** Don't `cat`, `less`, `head`, `grep` (for
   values), `docker inspect` (env) or `docker compose config` (it expands
   `.env`) on:
   - any `.env` file;
   - `restic/restic-env`, `restic/restic-password`, `/etc/restic/*`;
   - `jwt_ed25519.pem`, `traefik/data/acme.json`, `ntfy/etc/user.db`;
   - `gitea/data/ssh/*`, `.password-store/*`, `coregateway/neon-final/*`.

   To check that a variable exists, use `grep -o '^[A-Z_]*=' <file>`. The
   doc's commands that use a secret pass it straight into a process
   (`$(pw …)`, `set -a; . ./.env`) without printing it. Keep it that way. If
   a command's output ever shows a secret, stop and tell the human.
4. **Respect the vault rule.** Under `~/vault`, list or read nothing except
   `~/vault/core`. Restoring and verifying it with restic is fine, because
   restic doesn't show file contents. One exception: the preflight (D) greps
   the path definitions in `~/vault/wizardry/scripts-magic-spells/,backup-homelab`,
   and §7.6 checks with `ls -d` that the three mounted vault folders exist.
5. **Never ask for a password in chat, and never type one.** For `sudo`, see B.
6. **One machine writes at a time (§1).** Never start a container on the
   target before the human has confirmed that Phase 3 (the freeze) is
   finished.
7. **No `--delete` after Phase 4.** Never run a restore with `--delete`
   after any container has started on the target. It would delete the rebuilt
   databases (§6).
8. **Never run `docker compose pull`, `down -v`, `docker volume rm`, or
   `docker system prune`** unless a step here says so.

### B. sudo and approvals

Many steps need root. Before the first one on each machine:

```sh
sudo -n true 2>/dev/null && echo "sudo: ready" || echo "sudo: needs the human"
```

- **`ready`:** you may run the `sudo` commands this document gives, within
  the approval gates below.
- **`needs the human`:** stop and ask them to do one of these:
  1. Refresh sudo in your shell. In Claude Code they type `! sudo -v`; the
     `!` runs it in this session, so the cached credentials apply to your
     next commands for about 15 minutes. Then run `sudo -n true` again.
     Debian caches sudo per terminal by default, so this may not reach your
     shell. If `sudo -n true` still fails, use option 2 for every root step.
  2. Or run the exact command themselves: give it to them in a code block,
     ready to paste, and wait for its output.

**Approval gates.** Even with working sudo, ask for an explicit "yes" before
every step marked **APPROVE** in the step map. Say in one sentence what
happens and what it touches, for example: "This stops Immich and Core on
homelab, and downtime starts. Proceed?" One "yes" covers one gate, not the
next one.

Steps marked **HUMAN** can only be done by the person: logins, typing
secrets, web UIs, DNS, other devices. Give them the exact clicks or commands
from this doc, and wait for them to say it's done. Then run the step's
check yourself.

### C. Step map

In a **drill**, apply the changes in [Drill or move](#drill-or-move-pick-one-first):
D0 to D5 replace or skip the steps the table there names. D1 needs no
APPROVE (nothing stops). D5, the teardown, is **HUMAN**: the person runs
the script.

| Step | Machine | Who | Done when |
|---|---|---|---|
| Preflight (D) | homelab | Agent | Inventory matches §0, or the human has approved the differences |
| 2.4 Credentials available off-homelab | — | **HUMAN** | Human confirms |
| 2.5 Backup + snapshot check | homelab | Agent (`,backup-homelab` needs sudo) | All `ok`, all counts ≥ 1 |
| 3.1 Requirements | target | Agent, **HUMAN** for installs that need decisions (Docker, Tailscale login, creating the user) | Every row's check passes |
| 3.2 restic credentials | target | **HUMAN** types the secrets (`sudoedit`); Agent runs the check | `restic snapshots` lists the 2.5 snapshot |
| 3.3 Clone `~/services` | target | Agent | `git log -1` matches homelab |
| 4 First restore pass | target | Agent (root, long: run in the background) | Its checks pass |
| 5 Freeze homelab | homelab | **APPROVE** (downtime starts) | — |
| 5.1 Immich dump | homelab | **HUMAN** clicks "Create Database Dump"; Agent checks the file and records the baseline | New dump minutes old, baseline in the state file |
| 5.2 Core backup | homelab | Agent stops the writers, **HUMAN** clicks "Back up now", Agent checks and records the baseline | New `coredb-manual-*` file, baseline saved |
| 5.3 Final backup, stop the rest | homelab | Agent (sudo); **APPROVE** before stopping Syncthing | Final snapshot ID in the state file |
| 6 Final pass with `--delete` | target | **APPROVE** after showing the dry-run summary | Identity check prints `0` |
| 7.1–7.3 | target | Agent | Checks pass |
| 7.4 Gitea DB load | target | **APPROVE** | `psql exit=0`, `doctor check` clean |
| 7.5 Immich DB load | target | **APPROVE** | `psql exit=0`, server listening |
| 7.6 Core DB rebuild | target | **APPROVE** (step 3 uses `--replace`) | "restored and verified" |
| 7.7 Syncthing | target | **HUMAN** (pairing devices) | Human confirms |
| 8.1 Pre-cutover curl | laptop or target | Agent | Every name answers |
| 8.2 DNS change | Cloudflare | **HUMAN** | `dig` shows the new IP (8.3) |
| 8.4 Stop old Traefik | homelab | **APPROVE** | — |
| 9 Verify | target | Agent for command checks; **HUMAN** for browser and phone checks (4, 8, 10, 11, 15, 16) | Every row passes, or the human accepts a failure |
| 10 Rollback | both | **APPROVE**, only if the human decides | — |
| 11 Retire homelab | homelab | **HUMAN** decides, a week later at the earliest | — |

### D. Preflight: detect doc drift before touching anything

On `homelab`, compare reality with §0. Report any difference and wait for
the human before continuing:

```sh
docker compose ls --format json | python3 -c 'import json,sys;[print(p["Name"],p["Status"]) for p in json.load(sys.stdin)]'
#   expect: bentopdf, coregateway (8), gitea (2), glance, immich (4), ntfy, traefik
grep -A20 '^TARGETS=(' ~/vault/wizardry/scripts-magic-spells/,backup-homelab | grep -v '^ *#' | sed '/^)/q'
#   expect 12 variables ("$TRAEFIK", "$GITEA", … "$COREGATEWAY_SRC")
grep -oE '^[A-Za-z_]+="?(\$\{?[A-Za-z_]+\}?/|\$HOME|~|/)[^" ]*' ~/vault/wizardry/scripts-magic-spells/,backup-homelab
#   path definitions only (never values that aren't paths): each TARGETS
#   variable must be one of the 12 paths in §3.4's include list
#   (SERVICES_DIR="$HOME/services"; unused ones such as AUTHENTIK are fine)
git -C ~/services log --oneline -1               # the clone on the target must match
git -C ~/personal/coregateway log --oneline -1   # write it down for §7.6
restic version                    # ≥ 0.17
df -h /home | tail -1
```

A running stack that isn't in §0 means this doc doesn't know how to restore
it. Stop.

### E. Keep a state file

On the target, outside every restored path:

```sh
mkdir -p ~/restore-run && touch ~/restore-run/state.md
```

After each step, append: the step number, the time, the result, and any IDs
or numbers it produced. That includes the snapshot IDs, the Immich and
coredb baselines (counts only, never secrets) and the target's hostname and
tailnet IP. If the session ends, the next agent reads this file and
continues from the last finished step. Never redo a step marked done without
asking.

### F. Running commands without a terminal

The doc is written for a person at a terminal. For an agent:

- **Root blocks** (`sudo -i` … `exit`): run each as one non-interactive
  heredoc, and define `INC` inside it:

  ```sh
  sudo bash -euo pipefail <<'EOF'
  source /etc/restic/restic-env
  INC=(); for d in traefik ntfy glance bentopdf gitea immich restic coregateway; do INC+=(--include "/home/ejs/services/$d"); done
  INC+=(--include /home/ejs/personal/coregateway --include /home/ejs/vault --include /home/ejs/.password-store --include /home/ejs/dlsu)
  [ "$(hostname)" != homelab ]
  restic snapshots <snapshot ID from §2.5>
  EOF
  ```

- **Long runs** (the Phase 2 restore takes hours, Phase 4 and the checks in
  §9 take minutes): start them in the background with output going to a log
  in `~/restore-run/`. Check the log every few minutes, not every few
  seconds. A restore that's still running is not a failure.
- **No `-f` and no Ctrl-C.** Where the doc waits for a log line, use the
  `timeout … until …` form it gives.
- **`sudoedit` is always HUMAN** (3.2): it's how secrets get typed.

### G. When you finish or stop

Tell the human in plain words:
- which step you reached;
- what passed and what failed, with the command output for any failure;
- what is still running (and where its log is);
- what the next step is, and who does it.

After a full run, fill in the [run log](#run-log) and list every place where
the doc didn't match reality, so the human can fix the doc before the next
run.

---

## Drill or move? Pick one first

This document supports two runs. Decide before Phase 1, and write the choice
in the state file.

| | **Restore drill** | **Move** |
|---|---|---|
| Goal | Prove that the restore works, then delete the copy | Make the target the new home of the services |
| `homelab` | Keeps running the whole time. **Never stopped or changed**, so there's nothing to restore back afterwards | Frozen in Phase 3, kept as the rollback, retired in §11 |
| DNS | Unchanged. You reach the target through `/etc/hosts` on the laptop (D3) | Switched in §8 |
| Downtime | None | Phase 3 to §8 |
| Ends with | `scripts/,teardown-restore-drill` on the target (D5) | §11 |

### Restore drill: the differences

Follow the phases as written, with these changes:

| Step | In a drill |
|---|---|
| 3.1 | Also run **D0** before Phase 2 |
| 5 (freeze) | **Don't stop anything.** Run **D1** instead |
| 6 | Unchanged: the final pass uses D1's snapshot |
| 7.6 step 4 | Don't run `make stack-up`. Run **D2** instead (Core without coreban) |
| 7.7 Syncthing | **Skip.** Never start Syncthing on the target in a drill |
| 8 (DNS) | **Skip.** Use **D3** to reach the target |
| 9 | Run the checks listed in **D4** |
| 10, 11 | Don't apply. Finish with **D5** |

Why coreban stays off: its attachment cleaner and upload sweeper **delete
objects in the R2 bucket that `homelab` also uses**. The target's database
is a snapshot, so it can think a file is an abandoned upload when the live
Core has since attached it to a note. Deleting it would break the live
note. The vault worker also uploads to that bucket, and coreban sends
reminders through ntfy, which would reach your phone twice. Its data is
still verified: `coredb-restore.sh` checks every table in every schema,
coreban's included. Everything else is safe to run in parallel. Checked on
2026-12-12: Gitea has no push mirrors and no webhooks, corefinance only reads
exchange rates from outside, and the other services touch nothing outside
their own machine.

#### D0. Record what the restore will create (target, Phase 1)

The teardown script deletes only paths the restore created. Record them
before Phase 2:

```sh
mkdir -p ~/restore-run && : > ~/restore-run/created-paths
for p in /home/ejs/personal/coregateway /home/ejs/vault /home/ejs/.password-store /home/ejs/dlsu; do
  if [ -e "$p" ]; then echo "EXISTS: $p"; else echo "$p" >> ~/restore-run/created-paths; fi
done
cat ~/restore-run/created-paths
#   expected: all 4 paths, and no "EXISTS" line
```

An `EXISTS` line means the target already has your data at that path. Stop:
the restore would overwrite it. Move it away first, or use another machine.

#### D1. A fresh snapshot without a freeze (homelab)

Nothing is stopped. Don't use the services yourself (no uploads, no Core
edits, no pushes) from step 1 until step 4 finishes, about 30 minutes, so
the baselines and the snapshot agree.

1. Immich: **Create Database Dump** and record the baseline, as in §5.1
   steps 1–3. **Skip step 4**: don't run `docker compose down`.
2. Core: **Back up now** in the admin **Backups** page (nothing stopped),
   then check for the new file and save the baseline with the
   `\gexec` query from §5.2. **Skip both `docker compose stop` and
   `docker compose down`.**
3. Copy `/tmp/coredb-baseline.txt` to the target's `~/restore-run/` for
   §9 check 9. There is no SSH between the servers, and Taildrop refuses
   ("peer is owned by a different user"). It's small and holds no secrets
   (table names and counts), so print it with `cat` on homelab and have the
   agent write it on the target, or paste it into an editor there. A paste
   into `cat >` in a terminal joined and padded lines in 2026-12. Either way,
   `sha256sum` on both machines must match.
4. `,backup-homelab`, then `,verify-backup`. Its `snapshot under test`
   ID is the snapshot for Phase 4. It must end with `ALL … CHECKS PASSED`.

#### D2. Start Core without coreban (target, instead of 7.6 step 4)

```sh
cd ~/personal/coregateway
TAILSCALE_IP=$(tailscale ip -4 | head -1) docker compose up -d --build \
  postgres coregateway-api corefinance-api corefinance-cron-worker coredraw-api web
docker compose ps --format '{{.Service}} {{.Status}}'
#   6 services up; coreban-api and coreban-vault-worker are NOT listed
```

In Core, the Feed and Settings → Vault show errors on the target. That's
expected. Never start `coreban-api` or `coreban-vault-worker` in a drill: no
`make stack-up`, no plain `docker compose up -d`.

#### D3. Reach the target without touching DNS (laptop)

Send the real names to the target from your laptop only, with a marker so
they're easy to remove:

```sh
echo "<TARGET_TS_IP> immich.local.ejsadiarin.com gitea.local.ejsadiarin.com ntfy.local.ejsadiarin.com glance.local.ejsadiarin.com core.local.ejsadiarin.com bentopdf.local.ejsadiarin.com traefik-dashboard.local.ejsadiarin.com # restore-drill" \
  | sudo tee -a /etc/hosts
```

While that line exists, **that laptop's browser and git use the target, not
homelab.** Anything you change there is deleted at teardown, so test with
throwaway actions only. Your phone apps keep using homelab: leave them alone.

Use a private window. The Core web app keeps a local copy of your notes per
site name, so with this line it tries to sync them to the target
(`POST /api/coreban/notes/sync`, which fails there because coreban is off).
**Don't edit notes or Kanban cards while the line exists**: a queued edit
could sync to homelab after you remove it.

Check it with `getent hosts immich.local.ejsadiarin.com` (it must print
`<TARGET_TS_IP>`). `dig` and `nslookup` ignore `/etc/hosts`.

Remove it as soon as testing is done:

```sh
sudo sed -i '/# restore-drill$/d' /etc/hosts          # Linux
sudo sed -i '' '/# restore-drill$/d' /etc/hosts       # macOS
grep -c restore-drill /etc/hosts                      # 0
```

#### D4. Which checks apply in a drill

From §9: run checks **1, 3–9, 13, 14**. Changes:
- **1:** expect **16** containers, not 18: `coreban-api` and
  `coreban-vault-worker` never start in a drill.
- **3:** on the target, the real name resolves to homelab. Add
  `--resolve immich.local.ejsadiarin.com:443:127.0.0.1`, or run it from the
  laptop with D3's line.
- **10:** finance and draw only. The Feed, the Kanban and Settings → Vault
  need coreban: their `/api/coreban/*` calls return 502, as expected.
- **13:** the clone and push go to the target's Gitea through D3's hosts
  line. If SSH doesn't warn about a changed host key, §2.3 worked. Push a
  test branch only.
- **Skip 11, 12, 15, 16, 17.** They need coreban, change data that teardown
  deletes anyway, need the phone, or would make a backup from the target.

Add one check on homelab: `docker ps` there still shows all 18 containers
running, and your phone apps still work. The drill must not have touched
them.

#### D5. Tear down (target)

1. Remove the laptop's `/etc/hosts` lines (D3).
2. Fill in the [run log](#run-log) row and the doc drift from
   `~/restore-run/state.md`. Commit it to `RESTORE.md` on homelab.
3. Quit Claude Code on the target: its working folder is about to be deleted.
4. On the target, from your home folder:

   ```sh
   cd ~ && bash ~/services/scripts/,teardown-restore-drill
   ```

   It refuses to run on homelab, or on any machine that
   `homelab.local.ejsadiarin.com` points at. It prints its plan and asks you
   to type the hostname. Then it:
   - removes every stack with its containers, volumes, images and the
     `proxy` network;
   - deletes `~/services` and the paths in `~/restore-run/created-paths`;
   - shreds `/etc/restic` and clears the restic caches;
   - removes the `coredb` line from `/etc/hosts`;
   - re-clones `~/services` clean, ready for the k3s setup.

   It keeps `~/restore-run`.

Nothing needs doing on homelab afterwards: it was never stopped.

---

## The pass bar: what must come back

The goal is **identical data, not identical disks**. A Postgres data folder
can't be copied byte for byte from a running server (a dump is the correct
backup), and nobody needs the old machine's caches, logs or build output.
What matters is that every photo, database row and vault file comes back
exactly, and that the restore proves it.

| Priority | What | Comes back as | Proof (pass/fail) |
|---|---|---|---|
| **1** | Immich photos and videos (`~/services/immich/library`) | Restored file for file | `--verify` on the restore, then the SHA-1 of every original against the checksum Immich recorded at upload (§9 check 6) |
| **1** | Immich database | Immich's own dump, loaded into a fresh Postgres | Asset, album, face and user counts equal the freeze baseline (§9 check 5) |
| **1** | Core database (`coredb`) | The gateway's `pg_dump`, loaded into a fresh Postgres | `coredb-restore.sh` matches every table's row count and every role's grants (§7.6 step 3), and the counts equal the freeze baseline (§9 check 9) |
| **1** | Vault (`~/vault`, including `core`, `Personal/Journal`, `assets`) | Restored file for file | `--verify` on the restore. Syncthing on your other devices is a second copy |
| 2 | ntfy users, permissions and tokens (`ntfy/etc/user.db`) | Restored file | Your phone still receives a message (§9 check 15). Not stateless: if this is lost, you recreate the users and tokens by hand |
| 2 | Secrets and configs (`.env` files, Core's JWT key, Traefik's `acme.json`, glance config) | Restored files | The services start and the certificate is trusted. The certificate is the least critical piece: Traefik gets a new one over DNS-01 within minutes |
| 3 | Gitea repos and settings | The Gitea dump, loaded into a fresh Postgres | Clone and push work (§9 check 13). Lower priority: the repos also live on GitHub |
| — | bentopdf | Compose file only | Page loads. Stateless |

Core's attachments are not on this machine at all. They live in Cloudflare
R2, so they survive whatever happens to the homelab. That's also why only one
copy of Core may ever run (§1).

**Not restored, on purpose:** Postgres data folders (rebuilt from dumps),
the Immich model cache (downloads again), Docker images (pulled or built
again), `node_modules`/`dist`/build output (rebuilt), everything in your home
folder that isn't in §0, and system settings (§3 sets up the few that
matter). `~/services` itself comes back from git (§3.3), and restic adds the
secrets and data that git doesn't hold.

---

## 0. What runs today

Taken from `docker ps` on `homelab` on 2026-12-12. **Only these stacks are
in scope.** The other folders in `~/services` (authentik, portainer, beszel,
adguardhome, keeper, …) are not running and are not restored here.

| Stack | Compose project dir | Containers | State on disk | How the backup holds it | Restored by |
|---|---|---|---|---|---|
| traefik | `~/services/traefik` | `traefik` | `data/acme.json` (wildcard cert; can be issued again), `traefik.yml`, `config.yml`, `.env` (Cloudflare token, dashboard auth) | Files | Files only |
| ntfy | `~/services/ntfy` | `ntfy` | `etc/server.yml`, `etc/user.db` (users, ACLs, tokens; SQLite). **Has state**: the phone app and the backup script's notifications depend on `user.db` | Files | Files only |
| glance | `~/services/glance` | `glance` | `config/glance.yml` | Files | Files only |
| bentopdf | `~/services/bentopdf` | `bentopdf` | None (stateless) | Compose file (recreated 2026-12-12, §2.2) | Files only |
| gitea | `~/services/gitea` | `gitea-server`, `gitea-db` (postgres:14) | `data/git`, `data/gitea` and `gitea-db/` are **excluded**; `data/ssh` (the server's SSH host keys) is kept. `backups/gitea-dump-*.zip` (last 3, made by `,backup-homelab`) is the backup | Gitea dump zip + `data/ssh` + `.env` + compose file | Unzip the dump, import its SQL (§7.4) |
| immich | `~/services/immich` | `immich_server`, `immich_machine_learning`, `immich_redis`, `immich_postgres` | `library/` (209 GB, the irreplaceable part). `postgres/` is **excluded**. Immich's own dumps are in `library/backups/` | Files + Immich DB dump | Files, then load the dump with `psql` (§7.5) |
| coregateway | `~/personal/coregateway` (source tree, built locally) + `~/services/coregateway` (data) | `postgres` (pg18 on :5433), `coregateway-api`, `corefinance-api`, `corefinance-cron-worker`, `coredraw-api`, `coreban-api`, `coreban-vault-worker`, `web` | Secrets: `.env`, `services/{corefinance,coredraw,coreban}/.env`, `jwt_ed25519.pem`. Data: `~/services/coregateway/pgdata` (live cluster), `~/services/coregateway/backups` (gateway `pg_dump` files). Bind mounts: `~/vault/core`, `~/vault/Personal/Journal`, `~/vault/assets` | Both paths, minus `pgdata` (live cluster) and `node_modules` (added 2026-12-12, §2.1) | Rebuild the cluster, `pg_restore` the newest gateway dump, build the images (§7.6) |

Also in the backup and needed: `~/vault` (Obsidian vault + `,backup-homelab`
itself under `wizardry/scripts-magic-spells`), `~/services/restic`
(credentials), `~/.password-store`, `~/dlsu`.

### Images

The compose files keep their floating tags (`latest`, `release`), so a restore
pulls whatever is current that day. That's accepted. For reference, the
versions running on 2026-12-12: Traefik v3.7.18, Immich v3.4.1 (the Immich
dump's file name carries the version that wrote it), Gitea 1.23.4, Glance
v0.8.4, coredb Postgres 18.7, gitea-db Postgres 14.20, Immich Postgres 14.19.
The coregateway images are built from the restored source tree.

### Host facts the services depend on

| Fact | Value on `homelab` | Why it matters |
|---|---|---|
| OS / arch | Debian 12, x86_64 | Same images, same restic build |
| User | `ejs`, UID/GID 1000 | Restic restores numeric owners. ntfy, coreban and the gitea `git` user run as 1000 |
| Time zone | `Asia/Manila` (`/etc/timezone`, `/etc/localtime` are bind-mounted by gitea and glance) | The files must exist on the target |
| Docker | 29.9.3, Compose v5.7.0 | Compose `start_interval` and `bind.create_host_path` need a recent Compose |
| restic | 0.17.3 | `restore --overwrite if-changed --delete` needs ≥ 0.17 |
| Docker network | `proxy` (external, shared by every stack) | Must exist before any `up` |
| Tailscale | Tailnet IP `100.117.44.99` | coregateway `web` and `coregateway-api` also bind to it (`TAILSCALE_IP`) |
| DNS | `*.local.ejsadiarin.com` is a CNAME to `homelab.local.ejsadiarin.com`, an A record pointing at `100.117.44.99` (Cloudflare) | Cutover is **one record change** |
| `/etc/hosts` | `127.0.0.1 coredb` | `make migrate-*` and coregateway scripts from the host |
| Host ports | 80, 443, 222 (traefik), 2221 (gitea SSH); loopback 3000, 5433, 6969, 6971, 6972, 8080 | Must be free on the target. The host's own Debian Postgres has 5432, so coredb uses 5433 |
| Syncthing | `syncthing@ejs` (system unit), shares `~/vault` | The coreban vault worker relies on it to carry `~/vault/core` to other devices |

---

## 1. Rules

1. **Only one machine writes at a time.** Some services have effects outside
   the machine: coreban's attachment cleaner **deletes objects in the shared
   R2 bucket**, the vault worker uploads to it, the corefinance cron worker runs
   scheduled jobs, Syncthing pushes `~/vault` to your other devices, and the
   Immich phone app uploads to whichever server the DNS name points at. Two
   live copies at once can delete or fork data. So:
   - Phases 1, 2 and 4 only restore **files** on the target. Nothing starts.
   - Services start on the target (Phase 5) only after `homelab` is frozen
     (Phase 3).
   - Syncthing starts on the target only after it is stopped on `homelab`.
2. **Never run a restore or a database load on `homelab`.** The paths are
   the same on both machines. Blocks with a guard start with
   `[ "$(hostname)" != homelab ] &&`.
3. Do not print secrets. Never `cat` the `.env` files, `restic-env`,
   `restic-password`, `jwt_ed25519.pem`, `acme.json` or `ntfy/etc/user.db`.
   To check that a variable exists, use
   `grep -o '^[A-Z_]*=' <file>`.
4. Keep `homelab`'s data untouched until §11 says it can go. It is the
   rollback.

---

## 2. Phase 0: close the gaps in the backup (on `homelab`, once)

Until 2026-12-12 the backup **could not reproduce this machine**:
coregateway and bentopdf were missing. 2.1 to 2.3 were applied on
2026-12-12. They're recorded here so you know what the backup holds. Before
a move, only 2.4 and 2.5 need doing.

### 2.1 `,backup-homelab` backs up coregateway and bentopdf (done)

File: `~/vault/wizardry/scripts-magic-spells/,backup-homelab`. Three new
targets:

| Variable | Path | Why |
|---|---|---|
| `BENTOPDF` | `~/services/bentopdf` | Its compose file |
| `COREGATEWAY_DATA` | `~/services/coregateway` | `backups/` (the gateway's `pg_dump` files: the database backup) and `neon-final/` |
| `COREGATEWAY_SRC` | `~/personal/coregateway` | The source tree the images are built from, with `.env`, `services/*/.env` and `jwt_ed25519.pem` |

New excludes: `~/services/coregateway/pgdata` (the live cluster: copying its
files while it runs doesn't give a consistent backup, see
`coredb-local-postgres.md` §1), and anywhere in the coregateway source tree
(`~/personal/coregateway/**/<name>`): `node_modules`, `dist`, `build`,
`coverage`, `test-results`, `playwright-report`, `.playwright-mcp`. All of
those are rebuilt by `make stack-up` or the test runs. The patterns apply to
the source tree only: a global `dist` or `build` pattern could skip an Immich
album folder with that name.

The source tree is about 300 MB without them. That includes `.git`
and the three submodules' histories under `.git/modules`. Backing up the
whole tree, not only the secrets, gives the target the exact working tree
the running images were built from, uncommitted changes included.

### 2.2 bentopdf's compose file (done)

`~/services/bentopdf/compose.yml` had been deleted while the container kept
running. It was rebuilt from the container's settings: the image, the
`proxy` network, `restart: unless-stopped` and the Traefik labels for
`bentopdf.local.ejsadiarin.com`. It has no ports and no volumes. Commit it:
`git add bentopdf/compose.yml` in `~/services`.

`docker compose up --dry-run` says the container would be recreated. This
happens for every stack on `homelab`, even ones whose files haven't changed:
the containers were created by Compose 2.40.2 and the host now runs 5.7.0,
which computes the config hash differently. Their settings match.

### 2.3 Gitea's SSH host keys (done)

These are the **Gitea server's own** host keys for port 2221, in
`~/services/gitea/data/ssh`. They're not your user's `~/.ssh` keys. The
script used to exclude all of `gitea/data`. It now excludes only
`data/git` and `data/gitea` (both are in the Gitea dump), so `data/ssh` is
backed up. After a restore, clients connect to
`gitea.local.ejsadiarin.com:2221` without a "REMOTE HOST IDENTIFICATION HAS
CHANGED" warning.

### 2.4 Credentials that don't depend on `homelab`

`~/services/restic` and `~/.password-store` are **inside** the backup they
unlock. Before the move, make sure the four restic values (B2 key ID, B2
application key, `RESTIC_REPOSITORY`, repository password) are available on
the target or in a password manager that doesn't run on `homelab`.
`immich-restore-drill.md` §3 has the details.

### 2.5 Back up, and prove the snapshot is complete

```sh
,backup-homelab        # ends with "[SUCCESS] Restic backup successful." and a clean check
,verify-backup         # checks the newest snapshot; or: ,verify-backup <snapshot ID>
```

`,verify-backup` (next to `,backup-homelab` in
`~/vault/wizardry/scripts-magic-spells`) is read-only, and prints no secret
contents. It checks:
- there are no locks, and `restic check` is clean;
- every file the restore needs is in the snapshot;
- the newest Gitea, Immich and coredb dumps are there, plus Gitea's SSH host
  keys;
- the live database folders and `node_modules`/`dist` are absent;
- the Immich library is complete in size.

**Expected:** its second line is `snapshot under test: <ID>`, dated just
now, and the last line is `ALL 29 CHECKS PASSED`. **Write that ID down. It's
the snapshot every later step uses.** Never work out "the latest snapshot"
with `restic snapshots --latest 1`. That flag gives the newest snapshot of
*each* group of host and paths, and this repository has old groups (for
example, one from 2024 that only covered `/home/ejs/wizardry`) that come
first in the list.

---

## 3. Phase 1: prepare the target

Below, `<target>` is the new machine.

### 3.1 Requirements

| Need | Check |
|---|---|
| Linux x86_64. Debian 12 or newer recommended | `uname -m; . /etc/os-release; echo $PRETTY_NAME` |
| User `ejs` with UID/GID 1000 | `id ejs` → `uid=1000(ejs) gid=1000(ejs)` |
| **About 260 GB free** under `/home` (immich 209 G, vault 6.4 G, gitea dumps up to 11 G plus 4 G unzipped, coregateway 1 G with `node_modules` rebuilt, image layers ~15 G) | `df -h /home` |
| `/home/ejs/services` and `/home/ejs/personal/coregateway` don't exist yet. §3.3 creates `~/services` with `git clone` | `ls` fails on both |
| Ports free: 80, 443, 222, 2221 and loopback 3000, 5433, 6969, 6971, 6972, 8080 | `sudo ss -ltnp \| grep -E ':(80\|443\|222\|2221\|3000\|5433\|6969\|6971\|6972\|8080)\b'` prints nothing |
| Time zone `Asia/Manila`, and `/etc/timezone` exists as a file | `sudo timedatectl set-timezone Asia/Manila; [ -f /etc/timezone ] \|\| echo Asia/Manila \| sudo tee /etc/timezone; cat /etc/timezone`. Ubuntu 26.04 no longer creates `/etc/timezone`, and gitea and glance bind-mount it: if it's missing, Docker creates a root-owned folder there |
| Docker ≥ 29 with the Compose plugin ≥ 2.40 | `docker version -f '{{.Server.Version}}'; docker compose version` |
| restic ≥ 0.17.3 | `restic version`. Ubuntu 26.04: `sudo apt install restic` (0.18.1). Debian 12 ships 0.14: install the release build (below). The runbooks in `~/personal/coregateway` only arrive in Phase 2, so don't rely on them here |
| Tailscale joined to the tailnet | `tailscale ip -4`. Write the address down as `<TARGET_TS_IP>` |
| `unzip`, `git`, `make`, `tmux` | `sudo apt install -y unzip git make tmux bzip2` |
| `ejs` in the `docker` group | `id -nG ejs \| grep -w docker` |

restic release build (Debian 12, or any distribution whose package is older
than 0.17):

```sh
curl -fsSLO https://github.com/restic/restic/releases/download/v0.17.3/restic_0.17.3_linux_amd64.bz2
bunzip2 restic_0.17.3_linux_amd64.bz2
sudo install -m 755 restic_0.17.3_linux_amd64 /usr/local/bin/restic && rm restic_0.17.3_linux_amd64
restic version                                  # restic 0.17.3
```

### 3.2 restic credentials on the target

Keep them outside `/home/ejs/services`, so the restore never overwrites them
partway through:

```sh
[ "$(hostname)" != homelab ] || { echo "STOP: this is homelab"; exit 1; }
sudo install -d -m 700 /etc/restic
sudoedit /etc/restic/restic-env        # 4 lines, see below
sudoedit /etc/restic/restic-password   # one line: the repository password
sudo chmod 600 /etc/restic/restic-env /etc/restic/restic-password
```

```sh
export AWS_ACCESS_KEY_ID=<B2 key ID>
export AWS_SECRET_ACCESS_KEY=<B2 application key>
export RESTIC_REPOSITORY=<same value as on homelab>
export RESTIC_PASSWORD_FILE=/etc/restic/restic-password
```

Check (in a root shell):

```sh
sudo -i
source /etc/restic/restic-env
restic snapshots <snapshot ID from §2.5>     # lists it: proves the key, address and password
restic check                    # "no errors were found"
```

### 3.3 `~/services` from git

The backup holds only the service folders the script lists (§2.1), not
`~/services` as a whole. The rest of it (`.git`, `README.md`, `RESTORE.md`,
`scripts/`, `master_env.md.gpg`, the stacks that aren't running) lives in
git. Clone it first, then let restic add the secrets and data on top. The
repo's `.gitignore` already covers `.env`, `acme.json`, the Immich library,
the Gitea data, `restic/`, `ntfy/etc/user.db` and `coregateway/` (the last
two added 2026-12-13: before that they showed as untracked, one `git add -A`
away from the public repo).

```sh
[ "$(hostname)" != homelab ] || { echo "STOP: this is homelab"; exit 1; }
git clone https://github.com/ejsadiarin/core-infra.git /home/ejs/services   # public; renamed from core-k8s-homelab
cd /home/ejs/services
git remote set-url origin git@github.com:ejsadiarin/core-infra.git       # SSH for pushing later
git log --oneline -1                                                       # same commit as homelab's last push
```

`homelab` also pushes `~/services` to its own Gitea as a second push URL.
Add that again once Gitea runs on the target (§7.4), if you still want it:
`git remote set-url --add --push origin ssh://git@gitea.local.ejsadiarin.com:2221/ejs/homelab.git`
and `git remote set-url --add --push origin git@github.com:ejsadiarin/core-infra.git`.

After the restore, `git status` in `~/services` shows only what `homelab` had
uncommitted at the snapshot, such as local edits to a tracked config. That is
the old machine's real state, not damage.

### 3.4 What gets restored: the include list

Phases 2 and 4 restore exactly the paths the backup holds, **one folder per
service**, never `/home/ejs/services` as a whole. That matters in Phase 4:
`--delete` removes every file under an included path that the snapshot
doesn't have, so including all of `~/services` would delete the clone's
`.git` and the other tracked files.

Define this in the root shell before Phases 2 and 4:

```sh
INC=()
for d in traefik ntfy glance bentopdf gitea immich restic coregateway; do
  INC+=(--include "/home/ejs/services/$d")
done
INC+=(--include /home/ejs/personal/coregateway --include /home/ejs/vault \
      --include /home/ejs/.password-store --include /home/ejs/dlsu)
```

If `,backup-homelab` gains a target later, add it here too.

---

## 4. Phase 2: first restore pass (`homelab` still live)

This moves the 220+ GB while `homelab` keeps running. Phase 4 only fetches
what changed after this. Run it inside `tmux`. It takes hours at home
broadband speeds.

```sh
sudo -i
source /etc/restic/restic-env
# INC from §3.4
SNAP=<snapshot ID from §2.5>
[ "$(hostname)" != homelab ] && \
restic restore "$SNAP" --target / "${INC[@]}"
```

Always give the ID, never `latest`, so the snapshot you checked in §2.5 is
the one you restore.

**Check**

```sh
du -sh /home/ejs/services/immich/library                       # close to 209G
ls /home/ejs/services/immich/postgres /home/ejs/services/gitea/gitea-db \
   /home/ejs/services/coregateway/pgdata 2>&1 | grep -c 'No such'   # 3: all excluded, as expected
ls -l /home/ejs/services/traefik/data/acme.json                # -rw------- ejs ejs
ls -l /home/ejs/personal/coregateway/jwt_ed25519.pem
exit
```

---

## 5. Phase 3: freeze `homelab` and take the final backup

Downtime starts here and ends at §8. Do it in this order, **on `homelab`**.

### 5.1 Immich: fresh database dump, then stop

1. Web UI → **Administration → Job Queues → Create job → Create Database
   Dump**.
2. `ls -lt ~/services/immich/library/backups | head -2`: the newest dump is
   minutes old.
3. Record the baseline (`immich-restore-drill.md` §4 step 3):

   ```sh
   docker exec immich_postgres psql -U postgres -d immich -At -c "
     select 'assets', count(*) from asset union all select 'albums', count(*) from album
     union all select 'faces', count(*) from asset_face union all select 'users', count(*) from \"user\";"
   ```

4. `cd ~/services/immich && docker compose down`

   Use `down`, not `stop`: these containers have `restart: always`, and a
   stopped one comes back if Docker restarts. `down` keeps every bind-mounted
   file and the model cache.

### 5.2 coregateway: stop the writers, take a manual backup, stop the rest

```sh
cd ~/personal/coregateway
docker compose stop corefinance-api corefinance-cron-worker coredraw-api coreban-api coreban-vault-worker
```

In Core (`https://core.local.ejsadiarin.com`) → admin **Backups** → **Back up
now**. Then check for the new file:

```sh
sudo ls -lt ~/services/coregateway/backups | head -2     # coredb-manual-<now>-pg18.dump
```

Record the baseline: the exact row count of every table. Keep the file
outside the backup, and copy it to the target for §9 check 9:

```sh
docker compose exec -T postgres psql -p 5433 -U neondb_owner -d coredb -At > /tmp/coredb-baseline.txt <<'SQL'
select format('select %L, count(*) from %I.%I', schemaname||'.'||tablename, schemaname, tablename)
from pg_tables where schemaname like 'core%' order by 1 \gexec
SQL
wc -l /tmp/coredb-baseline.txt          # one line per table (41 on 2026-12-13)
docker compose down
```

### 5.3 The rest, then the final backup

Gitea must still be running: `,backup-homelab` makes its dump with
`docker exec`. Don't push to Gitea from now on.

```sh
cd ~/services/ntfy     && docker compose down
cd ~/services/glance   && docker compose down
cd ~/services/bentopdf && docker compose down
,backup-homelab                                   # gitea dump + restic backup + restic check
cd ~/services/gitea    && docker compose down
sudo systemctl stop syncthing@ejs
```

Leave traefik up for now. It only serves the old machine until DNS moves.

Check the final snapshot and write down its ID:

```sh
,verify-backup         # "snapshot under test: <ID>" ... "ALL 29 CHECKS PASSED"
```

---

## 6. Phase 4: final restore pass

On the target. `--overwrite if-changed` skips files whose size and mtime
match, so this pass downloads only what changed since Phase 2. `--delete`
removes files that no longer exist in the snapshot (for example Gitea dumps
that the script rotated out). Preview first:

```sh
sudo -i
source /etc/restic/restic-env
SNAP=<final snapshot ID from 5.3>
# INC from §3.4 (per-service folders, never all of /home/ejs/services)

[ "$(hostname)" != homelab ] && \
restic restore "$SNAP" --target / "${INC[@]}" --overwrite if-changed --delete --dry-run -vv \
  | grep -vE '^unchanged' | tail -40
```

If the list contains only what you expect (new dumps, changed configs, recent
photos), run it for real and verify it:

```sh
[ "$(hostname)" != homelab ] && \
restic restore "$SNAP" --target / "${INC[@]}" --overwrite if-changed --delete --verify
```

`--verify` re-reads every restored file and compares it with the repository.

**Check: the restored paths are identical to the snapshot.** Run the same
restore once more as a preview. Every file must come back `unchanged`.
restic always lists directories as `restored`, so leave those out:

```sh
[ "$(hostname)" != homelab ] && \
restic restore "$SNAP" --target / "${INC[@]}" --dry-run -vv \
  | grep -cE '^(updated|restored) .* with size '
#   0  → every file under the included paths matches the snapshot
```

Files print as `unchanged|updated|restored <path> with size <n>`;
directories print with no size, as `restored <path>`. Leaving the default
`--overwrite always` makes restic re-read every local file to compare its
contents, so this takes a while on the 209 GB library.

If the number isn't 0, drop the `-c` to see which files differ, and re-run
the real restore above. Then `exit` the root shell.

> **Run `--delete` only in this phase, before §7.** After §7 the included
> folders hold things the snapshot doesn't: `immich/postgres`,
> `gitea/gitea-db`, `gitea/data/git`, `coregateway/pgdata`. A restore with
> `--delete` would remove them. To fetch a file again later, restore it
> without `--delete`, with an `--include` for just that path.

---

## 7. Phase 5: bring the services up

Everything from here runs as `ejs` on the target, unless a command says `sudo`.

```sh
[ "$(hostname)" != homelab ] || { echo "STOP: this is homelab"; exit 1; }
```

### 7.1 Pull the images

The tags float (§0, Images), so this gets whatever is current today. Pull
everything first, so any registry or rate-limit problem shows up before a
stack is half started:

```sh
for d in traefik ntfy glance bentopdf gitea immich; do (cd ~/services/$d && docker compose pull); done
docker pull postgres:18
```

If Immich is now newer than the version that wrote the dump (in the dump's
file name, §7.5), that's fine: the server migrates the database forward when
it first starts. Never go the other way. An Immich **older** than the dump
won't start against it.

### 7.2 Network and Traefik

```sh
docker network create proxy
cd ~/services/traefik
docker compose up -d
docker exec traefik tail -n 20 /var/log/traefik/traefik.log   # no "unable to obtain ACME certificate"
curl -sS -o /dev/null -w '%{http_code} tls=%{ssl_verify_result}\n' \
  --resolve traefik-dashboard.local.ejsadiarin.com:443:127.0.0.1 \
  https://traefik-dashboard.local.ejsadiarin.com
#   401 tls=0  → Traefik answers with the restored wildcard cert
```

If `acme.json` isn't mode `600`, Traefik ignores it: `chmod 600 data/acme.json`.

### 7.3 ntfy, glance, bentopdf (files only)

```sh
for s in ntfy glance bentopdf; do (cd ~/services/$s && docker compose up -d); done
docker ps --filter name=ntfy --format '{{.Status}}'   # (healthy) within a minute
```

### 7.4 Gitea: load the dump

`data/` and `gitea-db/` are not in the backup. Both are rebuilt from the
newest `gitea-dump-*.zip`. The database must be loaded **before**
`gitea-server` starts, or Gitea creates an empty schema that collides with
the import.

```sh
cd ~/services/gitea
[ "$(hostname)" != homelab ] || exit 1
ls gitea-db 2>&1 | grep -c 'No such'             # 1: excluded, as expected
ls data                                          # only "ssh" (host keys, §2.3); git/ and gitea/ come from the dump

Z=$(ls -t backups/gitea-dump-*.zip | head -1); echo "$Z"
W=$(mktemp -d /var/tmp/gitea-restore.XXXX)      # on disk: /tmp may be a RAM tmpfs (7.5G on Ubuntu 26.04), the dump unpacks to ~3.7 GB
unzip -q "$Z" -d "$W"
ls "$W"                                         # app.ini  data  gitea-db.sql  repos  (maybe log, custom)

# 1. Database. Read the user and database name inside the container:
#    gitea/.env is written "KEY =value", which Compose accepts but `. ./.env` doesn't.
docker compose up -d db
until docker exec gitea-db pg_isready -q; do sleep 2; done; sleep 3
docker exec -i gitea-db sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 --single-transaction -q' \
  < "$W/gitea-db.sql" > /tmp/gitea-restore.log 2>&1
echo "psql exit=$?"                              # 0 (the log only holds setval output)

# 2. Files (paths for the Docker image: APP_DATA_PATH=/data/gitea, repos in /data/git/repositories).
#    Create log/ and .ssh/ now: on first start the image creates them as root
#    and skips its own chown, because data/gitea and data/git are already owned
#    by 1000. Then doctor check fails on both.
sudo mkdir -p data/gitea/conf data/gitea/log data/git/repositories data/git/.ssh
sudo chmod 700 data/git/.ssh
sudo cp -a "$W/data/."  data/gitea/
sudo cp -a "$W/repos/." data/git/repositories/
[ -d "$W/custom" ] && sudo cp -a "$W/custom/." data/gitea/
sudo cp "$W/app.ini" data/gitea/conf/app.ini
sudo chown -R 1000:1000 data/gitea data/git
sudo rm -rf "$W"

# 3. Start, then fix the hooks (required after a restore: they hold absolute paths)
#    and rebuild authorized_keys (needed for SSH push)
docker compose up -d server
docker exec -u git gitea-server gitea -c /data/gitea/conf/app.ini admin regenerate hooks
docker exec -u git gitea-server gitea -c /data/gitea/conf/app.ini admin regenerate keys
docker exec -u git gitea-server gitea -c /data/gitea/conf/app.ini doctor check
```

`doctor check` must end without `[E]` lines. If it reports
`/data/gitea/log … not writable` or `authorized_keys: permission denied`,
`sudo chown 1000:1000 data/gitea/log data/git/.ssh` and run it again.
This follows Gitea's documented restore for Docker (docs.gitea.com →
Backup and Restore).

### 7.5 Immich: load the dump, then start

The summary is below. For details and troubleshooting, see
`immich-restore-drill.md` §8. Skip its `sed` that renames the host: this is
the real instance.

```sh
cd ~/services/immich
[ "$(hostname)" != homelab ] || exit 1
ls postgres 2>&1 | grep -c 'No such'                         # 1: excluded, as expected
find library -maxdepth 2 -name .immich | wc -l               # 6 (sudo if permission denied)

DUMP=$(sudo ls -t library/backups/ | grep '^immich-db-backup-.*\.sql\.gz$' | head -1)
DUMP=library/backups/$DUMP
VER=$(basename "$DUMP" | sed -E 's/.*-(v[0-9.]+)-pg.*/\1/'); echo "$DUMP → $VER"   # v3.4.1
sudo gunzip -t "$DUMP" && echo "archive ok"
grep -o '^DB_[A-Z_]*=' .env                                  # DB_USERNAME / DB_DATABASE_NAME exist

docker compose create
docker start immich_postgres
until docker exec immich_postgres psql -U postgres -d immich -Atc 'select 1' >/dev/null 2>&1; do sleep 2; done; sleep 5

[ "$(hostname)" != homelab ] && \
sudo gunzip --stdout "$DUMP" \
  | sed "s/SELECT pg_catalog.set_config('search_path', '', false);/SELECT pg_catalog.set_config('search_path', 'public, pg_catalog', true);/g" \
  | docker exec -i immich_postgres psql --dbname=immich --username=postgres \
      --single-transaction --set ON_ERROR_STOP=on > /tmp/immich-restore.log 2>&1
echo "psql exit=$?"                                          # 0

docker compose up -d
timeout 600 sh -c 'until docker compose logs --tail 200 immich-server 2>&1 | grep -q "Immich Server is listening"; do sleep 5; done' \
  && echo "immich up" || docker compose logs --tail 50 immich-server
```

If `.env` has values other than `postgres` / `immich` for `DB_USERNAME` /
`DB_DATABASE_NAME`, use those in the commands above.

### 7.6 coregateway: rebuild the database, then build and start

Based on `coredb-local-postgres.md` §5. The restored tree is the exact
working tree from `homelab`, including the submodules.

```sh
cd ~/personal/coregateway
[ "$(hostname)" != homelab ] || exit 1
git log --oneline -1                      # same commit as homelab at the snapshot (preflight D; 42f8fa5 on 2026-12-13)
git submodule status                      # no leading '-' or '+'
ls ~/services/coregateway/pgdata 2>&1 | grep -c 'No such'       # 1
sudo ls -lt ~/services/coregateway/backups | head -3            # the 5.2 manual dump is newest

# Host setup the stack expects
grep -q ' coredb$' /etc/hosts || echo '127.0.0.1 coredb' | sudo tee -a /etc/hosts
sudo chgrp 10001 jwt_ed25519.pem && chmod 640 jwt_ed25519.pem   # gateway-signing-key.md
sudo chown 10001:10001 ~/services/coregateway/backups
ls -d ~/vault/core ~/vault/Personal/Journal ~/vault/assets      # all three exist; the containers refuse to create them
```

**Step 1: create the cluster** (an empty `pgdata`; the owner password comes
from `MIGRATION_URL` and isn't printed):

```sh
mkdir -p ~/services/coregateway/pgdata
OWNER_PW=$(sed -n 's/^MIGRATION_URL=//p' .env | sed -E 's#^[^:]+://[^:]+:([^@]+)@.*#\1#')
docker run -d --name coredb-init -e POSTGRES_USER=neondb_owner -e POSTGRES_DB=coredb \
  -e POSTGRES_PASSWORD="$OWNER_PW" \
  -v ~/services/coregateway/pgdata:/var/lib/postgresql postgres:18
unset OWNER_PW
timeout 300 sh -c 'until docker logs coredb-init 2>&1 | grep -q "PostgreSQL init process complete"; do sleep 2; done' \
  && echo "init done" || docker logs --tail 30 coredb-init
docker rm -f coredb-init
export TAILSCALE_IP=$(tailscale ip -4 | head -1)
docker compose up -d postgres
```

**Step 2: runtime roles.** Roles are not in a dump. Their passwords come
from each `DATABASE_URL`:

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

**Step 3: restore the newest dump** (the manual one from §5.2) and check it.
The script compares every table's row count with the dump and checks each
role's grants:

```sh
F=$(sudo ls -t ~/services/coregateway/backups | grep -E '^coredb-.*-pg18\.dump$' | head -1)
sudo cp ~/services/coregateway/backups/"$F" /tmp/"$F" && sudo chown "$USER" /tmp/"$F"
scripts/coredb-restore.sh /tmp/"$F" coredb --replace
#   ends with: rows match: N tables, M rows ... == coredb restored and verified
rm /tmp/"$F"
```

**Step 4: build and start everything.** `make stack-up` sets `TAILSCALE_IP`
to this machine's tailnet address and runs `docker compose up -d --build`:

```sh
make stack-up
docker compose ps        # 8 services up; postgres and coregateway-api (healthy)
```

The build fetches Go modules, npm packages and the Dockerfiles' base images
from the internet. The base images use floating tags, so the rebuilt layers
can differ slightly from `homelab`'s even though the source is identical.

### 7.7 Syncthing

Only after `homelab`'s Syncthing is stopped (§5.3):

```sh
sudo apt install -y syncthing
sudo systemctl enable --now syncthing@ejs
```

Pair the target as a new device with your other devices and share `~/vault`
with the same folder ID. The restored `~/vault` already matches the
snapshot, so Syncthing compares it and only transfers what changed. Don't
copy `homelab`'s Syncthing config: two machines with the same device ID
confuse every peer.

---

## 8. Phase 6: cut over (Cloudflare DNS)

How the names resolve today (checked 2026-12-12 with `dig @1.1.1.1`):

```text
*.local.ejsadiarin.com        CNAME  homelab.local.ejsadiarin.com   (TTL 300)
homelab.local.ejsadiarin.com  A      100.117.44.99                  (TTL 300, homelab's tailnet IP)
```

Every service name (`immich`, `gitea`, `ntfy`, `glance`, `core`, `bentopdf`,
`traefik-dashboard`, and Gitea SSH on port 2221) goes through that one A
record. **Moving the services means changing that one record's IP.** Leave
the wildcard CNAME alone.

The address is a Tailscale `100.x` address, so only devices on your tailnet
can reach it. That's why the record must stay **DNS only** (grey cloud):
Cloudflare's proxy can't reach a tailnet address.

### 8.1 Before you change it

1. Get the target's tailnet address. On the target:

   ```sh
   tailscale ip -4          # e.g. 100.x.y.z  →  <TARGET_TS_IP>
   ```

2. From the laptop (on the tailnet), check that the target already serves the
   names, without touching DNS: `--resolve` sends the request to the target
   for this one command only:

   ```sh
   for h in immich gitea ntfy glance core bentopdf; do
     printf '%-10s ' $h
     curl -sS -o /dev/null -w '%{http_code} tls=%{ssl_verify_result}\n' \
       --resolve $h.local.ejsadiarin.com:443:<TARGET_TS_IP> https://$h.local.ejsadiarin.com
   done
   #   every line: 200 (or 30x / 401) and tls=0
   ```

   For a look in the browser before the switch, add
   `<TARGET_TS_IP> immich.local.ejsadiarin.com` (and the other names) to the
   laptop's `/etc/hosts`. **Remove those lines afterwards**, or the laptop
   keeps going to that address whatever DNS says.

3. Write down the old value, `100.117.44.99`. You need it for a rollback
   (§10).

### 8.2 Change the record

1. Log in at <https://dash.cloudflare.com> → select **ejsadiarin.com** →
   **DNS** → **Records**.
2. In the search box, type `homelab.local`. Find the row **Type `A`, Name
   `homelab.local`, Content `100.117.44.99`**.
   - Don't edit the `*.local` CNAME row.
3. Click **Edit** on the A row:
   - **IPv4 address:** `<TARGET_TS_IP>`
   - **Proxy status:** DNS only (grey cloud). Leave it as it is.
   - **TTL:** Auto. Leave it as it is.
4. **Save**.

### 8.3 Wait for it, then check

The TTL is 300 s, so resolvers can serve the old address for up to five
minutes.

```sh
dig +short homelab.local.ejsadiarin.com @1.1.1.1      # <TARGET_TS_IP>
dig +short immich.local.ejsadiarin.com  @1.1.1.1      # homelab.local.ejsadiarin.com. / <TARGET_TS_IP>
dig +short immich.local.ejsadiarin.com                # same, through the laptop's own resolver
```

If the laptop's resolver still answers with the old IP after five minutes,
flush its cache. On systemd-resolved that's `resolvectl flush-caches`; on
macOS it's `sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder`.
Phones: toggle Wi-Fi or airplane mode once.

### 8.4 Retire the old address

1. On `homelab`, stop the old Traefik, so a client with a stale cache gets
   "connection refused" instead of the frozen old services:

   ```sh
   [ "$(hostname)" = homelab ] && cd ~/services/traefik && docker compose down
   ```

2. Gitea over SSH (port 2221) follows the same name. The host keys came back
   with the restore (§2.3), so clients don't get a warning. If one does
   anyway: `ssh-keygen -R '[gitea.local.ejsadiarin.com]:2221'`.

Downtime ends here.

### 8.5 The certificate is not affected

Traefik on the target renews the `*.local.ejsadiarin.com` wildcard over
DNS-01 with the Cloudflare API token in `traefik/.env`. DNS-01 only writes
`_acme-challenge` TXT records and doesn't care which IP the A record points
to. The token keeps working as long as it still has **Zone → DNS → Edit** on
`ejsadiarin.com`.

---

## 9. Phase 7: verify

| # | Check | Command / action | Pass |
|---|---|---|---|
| 1 | Containers | `docker ps --format '{{.Names}}\t{{.Status}}' \| sort` | The same 18 names as §0, none restarting (16 in a drill: D4) |
| 3 | TLS | `curl -sS -o /dev/null -w '%{http_code} %{ssl_verify_result}\n' https://immich.local.ejsadiarin.com` | `200 0` |
| 4 | Traefik routes | Open each one: `immich`, `gitea`, `ntfy`, `glance`, `core`, `bentopdf`, `traefik-dashboard` `.local.ejsadiarin.com` | Each loads, with no certificate warning |
| 5 | Immich rows | The SQL from §5.1 step 3 | Equal to the baseline |
| 6 | Immich originals | `immich-restore-drill.md` §9.2 (SHA-1 of every original) | `exit=0`, no output |
| 7 | Immich generated files | `immich-restore-drill.md` §9.3 | 0 missing |
| 8 | Immich app | Log in, open the oldest photo, play a video, open an album, search a known file name. Smart (context) search is disabled in Immich's settings, so "beach" finds nothing. Server Stats shows photos + videos without the trashed and hidden live-photo assets (52,222 of 52,369 rows on 2026-12-13) | All work |
| 9 | coredb | `coredb-restore.sh` output in §7.6 step 3, then the baseline query from §5.2 compared with `diff` against `/tmp/coredb-baseline.txt` copied from `homelab` | "restored and verified"; no differences except gateway session/`last_used_at` tables |
| 10 | Core app | Log in at `https://core.local.ejsadiarin.com`, open finance, draw, the feed, an attachment image | All load; attachments come from R2 |
| 11 | Core vault | Settings → Vault | No "The vault worker isn't running" and no problems listed |
| 12 | Core backups | Admin **Backups** → **Back up now** | A new `coredb-manual-*-pg18.dump` appears |
| 13 | Gitea | Log in; browse a repo; `git clone ssh://git@gitea.local.ejsadiarin.com:2221/ejs/homelab.git /tmp/t && rm -rf /tmp/t`; push a test branch and delete it | Clone and push work (the push proves the regenerated hooks) |
| 14 | ntfy | `curl -s https://ntfy.local.ejsadiarin.com/v1/health` | `{"healthy":true,…}` (newer ntfy adds `"role":"active"`) |
| 15 | ntfy auth | Your phone app still receives a test message sent with your token | Received (proves `user.db` came back) |
| 16 | Phone apps | Immich app: let it run a backup | Uploads anything taken during the downtime |
| 17 | Backup from the new host | `,backup-homelab --dry-run` | Finds `restic-env`, ends in a dry-run success |

Fill in the [run log](#run-log), whether it passed or not.

---

## 10. Rollback

`homelab` still holds all of its data, untouched.

1. In Cloudflare, edit the A record `homelab.local` back to `100.117.44.99` (same steps as §8.2), and wait for it (§8.3).
2. On the target: `docker compose down` in every stack, and stop Syncthing.
3. On `homelab`: `docker compose up -d` in traefik, gitea, ntfy, glance,
   bentopdf, immich, then `make stack-up` in `~/personal/coregateway`, then
   `sudo systemctl start syncthing@ejs`.

Anything written on the target after the cutover (photos, Core edits, pushes)
is lost in a rollback, unless you carry it back with the same procedure in
reverse.

---

## 11. After the move

1. **Back up the new host.** On the target, link `,backup-homelab` into
   `PATH` and give it a schedule. `homelab` never had one (see the systemd
   timer in `immich-restore-drill.md` §12). Run it once by hand and check
   that `restic snapshots` shows the new host name.
2. **Wait a week, then retire `homelab`.** Keep its disks as they are until
   one full nightly backup from the new host has succeeded and
   `restic check --read-data-subset=5%` passes. Then
   `sudo systemctl disable syncthing@ejs` there and remove the machine from
   the tailnet.
3. **Compare the first new snapshot with the last old one.** Once the target
   has taken its first backup:

   ```sh
   restic diff <final homelab snapshot from 5.3> <first target snapshot> | tail -30
   ```

   Expect only the rebuilt and new things: a new Gitea zip, new Immich and
   coredb dumps, `gitea/data/ssh` untouched, plus whatever you changed since.
   A removed photo under `immich/library/library` or `upload`, or a removed
   vault file, is a failure: investigate before retiring `homelab`.
4. **Feed the k3s docs.** Copy what this run found (timings, failed checks,
   surprises) into `immich-k3s-backup-restore.md` and `homelab-k3s.md`. In
   particular: the gitea and coregateway restores are new; the k3s docs only
   cover Immich and coredb.

---

## 12. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `restic restore` permission errors, or a root-owned `~/.cache/restic` later | restic run as root with `HOME=/home/ejs` | `,backup-homelab` now passes `--cache-dir /root/.cache/restic`; fix an existing cache with `sudo chown -R ejs:ejs ~/.cache/restic` |
| A compose `up` fails with `network proxy not found` | §7.2 skipped | `docker network create proxy` |
| Traefik serves its default certificate | `acme.json` mode isn't 600, or the cert expired and DNS-01 renewal failed | `chmod 600`, restart, read `/var/log/traefik/traefik.log` in the container |
| Gitea `psql` import: `relation ... already exists` | `gitea-server` ran before the import | `docker compose down`, `sudo rm -rf gitea-db data/gitea data/git`, redo §7.4 |
| Gitea: push fails with a hook error | Hooks not regenerated | `docker exec -u git gitea-server gitea -c /data/gitea/conf/app.ini admin regenerate hooks` |
| Gitea: no repos listed, but users exist | `repos/` copied to the wrong place | They belong in `data/git/repositories/<owner>/<repo>.git` |
| Immich won't start: `.immich` read failure | Part of the library is missing | `restic restore "$SNAP" --target / --include /home/ejs/services/immich/library --overwrite if-changed` (**no** `--delete`: it would remove `immich/postgres`) |
| `coregateway-api` exits: permission denied on `/run/secrets/jwt_private_key` | Key group/mode | `sudo chgrp 10001 jwt_ed25519.pem && chmod 640 jwt_ed25519.pem` |
| Gateway backups fail | `~/services/coregateway/backups` not owned by 10001 | `sudo chown 10001:10001 ~/services/coregateway/backups` |
| `coreban-api` or the vault worker won't start: bind source path does not exist | A `~/vault` folder is missing | `restic restore "$SNAP" --target / --include /home/ejs/vault --overwrite if-changed` (don't create it empty: the worker would treat the pages as deleted) |
| `coredb-restore.sh` stops on an `EXTENSION` entry | A pg17-era dump was used | Use the newest `-pg18` dump; see `coredb-local-postgres.md` §4 |
| `web` unreachable on `:3000` over the tailnet | `TAILSCALE_IP` was empty when compose ran | `make stack-down && make stack-up` (sets it) |
| Port 5433 already in use | Another Postgres on the target | Stop it; `compose.yml` expects 5433 on both sides |

---

## Run log

Add a row each time this runs, drill or real.

| Date | Source → target | Final snapshot | Phase 2 time | Phase 4 time | Downtime | Result | Notes / doc fixes |
|---|---|---|---|---|---|---|---|
| 2026-12-13 | homelab → sirius (drill; Ubuntu 26.04.1) | 32453227 (first pass eb9eddf5) | 3h42m (222.2 GiB) | 4m15s (3.58 GiB), identity check 17 min | none (drill) | PASS | Identity check 0 files differ; Immich rows = baseline, SHA-1 of all 52,369 originals OK, 115,165 generated files present; coredb 41/41 tables = baseline; Gitea doctor clean, SSH clone + push without host-key warning; 7 routes tls=0; homelab untouched (18 up). coreban not run (drill). Fixed in this doc afterwards: preflight path grep, restic install, /etc/timezone, baseline copy method, Gitea (/var/tmp, `.env` format, log/.ssh owners, `regenerate keys`), D3/D4 notes, checks 1/8/14, .gitignore |
| | homelab → | | | | | | |

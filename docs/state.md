# State: what is open

What waits for a decision or a date. Keep it short: remove a line when it is done. How things
work is in the guides, not here.

## Renovate's pull requests

- **Put off until:** not put off
- When the owner says "later", replace "not put off" with the date to mention them again: the next
  Saturday, unless they name another. Until then, no agent mentions them.
- The app runs since 2026-12-30. Its pull requests come on Saturdays before 09:00, the first
  ones on **2027-01-02**.

**When some are open**, one line with the number, once per session (`AGENTS.md`). The choices:

1. **One by one:** read the notes, say what changes and the risk, merge with a yes, check, next.
2. **All in one go:** read all the notes first, give one table, and merge what the owner
   approves in it. Still one merge at a time, each checked before the next. k3s, Cilium,
   Longhorn, CloudNativePG and Immich are never part of it: they go one by one.
3. **Later:** write the date above, push it, and drop the subject.

Read a pull request's notes only after the owner chose 1 or 2. How to merge and check: build guide,
[section 19](./homelab-k3s.md#19-upgrades). Immich: [its section 4](./immich-k3s-backup-restore.md#4-before-a-risky-change).

## Don't tick in the Dependency Dashboard

[Issue 2](https://github.com/ejsadiarin/core-infra/issues/2). Neither of the "Create all … at once" boxes, and not these:

| Entry | Why | Before it can go |
|---|---|---|
| `ghcr.io/cloudnative-pg/postgresql` to v19 | It moves **CORE's and Gitea's databases** (`coredb.yaml`, `apps/gitea/database.yaml`) from Postgres 18 to 19 together | A plan of its own, fresh backups, a test on `drill`, then one database at a time |
| `k3s-io/k3s` to 1.37 | Never while Cilium is 1.20 | A Cilium that supports it |
| `gitea/gitea` to 1.27 or 28 | From 1.23.4: several versions in one jump | Gitea's upgrade notes, a backup of its database and files |

## `sirius`'s SSD, and `zolt`

On 2026-12-31 at about 00:02 `sirius`'s only NVMe drive stopped answering and took the cluster
down. A power-off brought it back, with no data lost that we found. **The cause is not proven.** Its health data is
good (11 % used, no media errors), but before the heatsink one sensor
averaged 89 °C over a day and peaked at 101 °C.

- **The sleep-state setting does not work at run time.** Writing `1200` to the drive's
  `pm_qos_latency_tolerance_us` shows `1200`, but the drive refused it (kernel, 2026-12-31 04:48: `failed to set
  APST feature`). If the drive drops out again with the heatsink on, the next thing to try, with the owner's yes, is
  `nvme_core.default_ps_max_latency_us=0` on the kernel's command line. Not tested; then look for the same message.
- **Don't run long reads on `sirius`** (`homelab-verify` reads every photo; `--no-photos` skips them) until it is cooled.
- **Don't delete the old photo library on `homelab`** (build guide, 16.5): it is the only other copy at home.
- **Don't reinstall `drill`** until `sirius` is cooled and stable: it is the spare machine.

In this order, each with the owner's yes:

1. A heatsink on `sirius`'s SSD (arrived 2027-01-01). It sits under the 2.5-inch drive cage; leave the cage out.
   Goal: the hot sensor below 80 °C, the 03:00 backup included.
   **Fitted 2027-01-01, goal just missed:** during the backups of 2027-01-02 (02:30 to 06:00) the hot sensor peaked at
   83 °C and averaged 76 °C; the drive's overall temperature peaked at 65 °C. No external fan is in place
   (owner, 2027-01-02). The drive reports its own limits for the overall temperature as 110 °C (warning) and 80 °C
   (critical): that order makes no sense, so go by the lower one.
   2027-01-03, 02:30 to 05:11, all three backups done: peak 82 °C, average 76 °C, no fan, an air-conditioned room.
   Next: the owner adds a rechargeable fan once it is charged, then read the same hours again.
2. Alerts: done 2027-01-01. SSD temperature on every node, and Telegram for "cluster down" (build guide, 17.3).
3. **Put off, no date** (owner, 2027-01-02: not buying a drive now). A second copy of the photos at home, on a new external drive. `drill`'s 1 TB hard disk is not fit
   for it (2,776 reallocated sectors, 156 unrecoverable reads).
4. `drill` becomes `zolt` (build guide, 20.1), on a new SSD. First: clean its cooling (94 °C after 40 seconds of
   full load), test its memory overnight, and a USB gigabit adapter, because its own port is 100 Mbit/s. That port
   is also `enp1s0`, the name Cilium's `devices` leaves out: check the adapter's name against that list.
5. After some stable weeks, **the vault and the journal on shared storage** (the owner's choice, 2026-12-31), so
   CORE reaches them from any node:
   - One Longhorn volume (RWX) with a copy on each node, and a Syncthing pod that joins as one more device.
     `sirius`'s own folder, its Syncthing and `backup-vault` stay as they are.
   - `coreban-journal` and `coreban-vault-worker` mount that volume, without the pin to `sirius`. The journal is
     still read in place, never in the database (coreban ADR-0011).
   - Leave the volume out of Longhorn's nightly backup to B2: nobody checked that it is encrypted, and restic covers the files.
   - Syncthing may miss edits made through the shared volume: give the pod a short rescan interval.
   - Test before relying on it: stop a node, and time how long the journal is away.
   - The owner sets up Syncthing and copies the files (`AGENTS.md`, the vault's rules). Until then the way
     back is by hand, on `homelab`'s copy, which is receive-only.
6. **Immich** from `sirius` to `zolt`: a plan of its own.
7. A new machine for restore drills.

## Next

- **Not before 2027-01-08**, with the owner's yes: empty Compose on `homelab` (build guide, 16.5). Its photo library
  stays until step 3 above is done.
- Metrics from Cilium (build guide, 17.2). Then dashboards for Longhorn, cert-manager and the databases.
- Old restic snapshots: check what the bucket's Object Lock means for a prune (build guide, section 18, the known gaps).

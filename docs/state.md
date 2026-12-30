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

## Next

- **Not before 2027-01-08**, with the owner's yes: empty Compose on `homelab` (build guide, 16.5).
- Metrics from Cilium, cert-manager, Longhorn and CloudNativePG (build guide, 17.2).
- Old restic snapshots: check what the bucket's Object Lock means for a prune (build guide, section 18, the known gaps).

# Agent instructions: core-infra

The homelab: a k3s cluster run by Flux from this repository, and the Docker Compose services still on `homelab` until they move. **This repository is public**: no secrets, no email addresses, no private data, in files or commit messages.

## Where things are

| Path | What |
|---|---|
| `clusters/homelab` | Flux entry points. `clusters/drill` is the restore drill's copy |
| `infrastructure/` | Platform: Cilium, CoreDNS, cert-manager, Longhorn, CloudNativePG, Gateways. `monitoring/` and `upgrades/` are Flux Kustomizations of their own, not in the drill. **Changing `version` in `upgrades/k3s.yaml` upgrades the nodes** |
| `apps/` | What runs on the cluster. `apps/coregateway` is CORE |
| `docs/` | The guides (start at `README.md`). `docs/state.md`: what is open, and what not to update yet. `docs/templates/app` is the template for a new app, the rest of `docs/templates` holds manifests not applied yet; `docs/archive`, what is no longer used |
| `scripts/` | `,core-status` (CORE at a glance), `,sirius-status` (`sirius`'s heat, drive, disk, backups and alerts; needs SSH to it, so the owner runs it on `orion`), `,backup-now` (every backup, by hand), `backup-check/` (the nightly restic jobs, the daily check of every backup, the failure alert; its file `jobs` says which machine runs what), `,backup-install` (puts them on those machines), `restore/` (`homelab-restore`, the whole restore in one command; `homelab-verify`, its checks, read-only on production), `check-docs` (every link in the docs: run it after editing them) |
| Top-level folders (`immich/`, `gitea/`, `ntfy/`, …) | Compose services (Immich, ntfy, Gitea, Glance and BentoPDF run on the cluster now: never start their old containers). The live copy is `~/services` on `homelab`: don't pull, clean or edit it without asking |

Checkouts: `orion` (admin access, the secrets key) and `homelab` (`~/personal/core-infra`; its cluster access is `core-dev`, read-only, for deploying CORE). Work on the platform from `orion`.

`docs/homelab-k3s.md` is the build guide and the plan for the migration ("Order of work"); its section numbers are used in scripts, manifests and notes, so don't renumber it. `docs/homelab-backup-restore.md` is for backups and drills. CORE's code and its own docs are in the coregateway repository; how to deploy and watch CORE: its `docs/runbooks/core-on-k3s.md`.

## Rules

- **What is pushed to `main` goes live** within a minute or two (how to check: `README.md`, "Did my push go live?"). Test first: `kubectl apply --dry-run=server -f <file>` and `flux build kustomization apps --path ./apps --kustomization-file ./clusters/homelab/apps.yaml --dry-run`. After pushing, check that Flux applied the commit and the pods are ready.
- **Pull before you push.** CORE's agent pushes image tags to `main` here when it deploys. Start with `git pull --ff-only`; after committing, `git pull --rebase && git push`. Never force-push. On a conflict in `apps/coregateway`, keep the tags from `origin/main`. Leave no uncommitted changes behind: they stop CORE's deploy script.
- **Change the cluster through Git**, not `kubectl edit` or `apply`: Flux reverts those. Reading with `kubectl` is always fine.
- **The owner runs** what changes a machine, a database or an account, one step at a time: give the block, say what to expect, check the paste. **Ask first, each time,** before stopping or changing a running service, moving data, or deleting anything.
- **Never delete** a `Cluster`, a PVC, or a Longhorn `Backup`, `BackupVolume` or `SystemBackup` without the owner's yes. Never delete the `cilium` or `coredns` folders: Flux would uninstall them.
- **Secrets** are `*.sops.yaml` files, encrypted before they touch the disk. Never print one, never ask for one in the chat, never bypass the pre-commit guard with `--no-verify`.
- **Versions:** patch releases after reading their notes; minor or major ones only after a compatibility check. Never k3s 1.37 while Cilium is 1.20.
- **Updates are this repository's job.** When the owner says "continue" or asks what is next, run `grep "Put off until" docs/state.md; gh pr list --author app/renovate`, once per session. None open, or put off to a later date: say nothing. Otherwise add one line to your answer: "core-infra has 5 Renovate PRs: one by one, all in one go, or later?" Don't repeat it in that session, answered or not. "Later": write the date in `docs/state.md`. Never merge one without a yes.
- **Production CORE runs only here.** Never run `make stack-up` or `docker compose up` for coregateway on `homelab`: it would start a second CORE on the old database.
- **Docs ship with the change**, in the same push. Updating, committing and pushing documentation needs no permission (owner, 2026-12-27), here and in coregateway: only `*.md` files, only what was checked. Manifests, scripts and the vault rules below keep their own rules.

## The vault and the journal (strict)

- Agents may read and write **only inside `~/vault/core`**, and write only on `sirius`: `homelab`'s copy is receive-only (since 2026-12-25).
- `~/vault/Personal/Journal` and `~/vault/assets` hold the owner's personal journal. There, agents may only run scripts that print totals (counts, sizes, whether names match a pattern): **never print a file's name, never open, read, copy, write, move or delete a file**, and never send anything from them anywhere. Logs of `coreban-journal`, and lines about the journal in `coreban-api`'s, `coregateway-api`'s and `web`'s logs, can contain file names: filter them out. VictoriaLogs collects from CORE only the pods listed in `infrastructure/monitoring/release.yaml`: don't add these.
- Everything else under `~/vault` is off-limits, the restic scripts (`,backup-homelab`, `,verify-backup`) included: they may be run by the owner, not read or edited by agents. Don't change Syncthing's setup.

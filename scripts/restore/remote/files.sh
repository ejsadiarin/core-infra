# shellcheck shell=bash
# Starts the restic restores as a systemd unit, so a lost connection does not stop them.
# In: RESTIC_REPOSITORY RESTIC_PASSWORD AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY, WANT_VAULT (yes|no),
# PHOTOS_FROM and VAULT_FROM (the machines that backed them up), LIBRARY (all|sample), YEAR, NEED_MOUNT (yes|no). Prints and stores totals only: the vault holds a journal.
set -euo pipefail
D=/run/homelab-restore                        # in memory: a reboot forgets the credentials
if systemctl is-active -q homelab-restore-files; then echo "already running"; exit 0; fi
if [ "$NEED_MOUNT" = yes ]; then for p in /home/ejs/services/immich /home/ejs/vault; do
  mountpoint -q $p || { echo "STOP: $p is not mounted"; exit 1; }; done; fi
rm -rf $D; install -d -m 755 $D; umask 077
for v in RESTIC_REPOSITORY RESTIC_PASSWORD AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY; do printf 'export %s=%q\n' "$v" "${!v}"; done > $D/env
printf '%s=%q\n' WANT_VAULT "$WANT_VAULT" PHOTOS_FROM "$PHOTOS_FROM" VAULT_FROM "$VAULT_FROM" LIBRARY "$LIBRARY" YEAR "$YEAR" >> $D/env
cat > $D/job <<'X'
umask 077; D=/run/homelab-restore; . $D/env; rm -f $D/env; export RESTIC_CACHE_DIR=/root/.cache/restic HOME=/root
: > $D/status; chmod 644 $D/status
st() { echo "$(date +%FT%T) $*" >> $D/status; }
r() { restic --no-lock "$@"; }                # reads only: never backup, forget or prune
snap() { r snapshots --host "$2" --tag "$1" --json 2>>$D/log | jq -r 'max_by(.time).id[0:8]'; }
restore() {                                   # name, then restic's arguments. Safe to repeat
  local n name=$1; shift
  for n in 1 2 3 4 5; do
    r restore "$@" --target / --overwrite if-changed >>$D/log 2>&1 && return 0
    st "$name try $n of 5 failed"; sleep 60
  done; return 1
}
missing() {                                   # snapshot, path: how many of its files are not on disk
  r ls "$1" --recursive "$2" --json 2>>$D/log | jq -r 'select(.type=="file").path' > $D/list || return 1
  echo "files=$(wc -l < $D/list) missing=$(while IFS= read -r p; do [ -f "$p" ] || echo x; done < $D/list | wc -l)"; rm -f $D/list
}
fail() { st "FAILED $*"; exit 1; }
if [ "$WANT_VAULT" = yes ]; then
  s=$(snap vault "$VAULT_FROM"); [ -n "$s" ] && [ "$s" != null ] || fail "no vault snapshot"; st "vault start $s"
  restore vault "$s" --include /home/ejs/vault --verify || fail vault
  m=$(missing "$s" /home/ejs/vault) || fail "vault list"; st "vault ok $m"
fi
s=$(snap photos "$PHOTOS_FROM"); [ -n "$s" ] && [ "$s" != null ] || fail "no photos snapshot"; st "photos start $s"
L=/home/ejs/services/immich/library; inc=(--include /home/ejs/services/immich)
if [ "$LIBRARY" = sample ]; then
  inc=(--include $L/backups --include "$L/library/admin/$YEAR")
  for d in library upload profile thumbs encoded-video backups; do inc+=(--include $L/$d/.immich); done
fi
restore photos "$s" "${inc[@]}" || fail photos
n=$(find $L -maxdepth 2 -name .immich | wc -l); [ "$n" = 6 ] || fail "photos: $n of 6 markers"
if [ "$LIBRARY" = all ]; then m=$(missing "$s" /home/ejs/services/immich) || fail "photos list"; else m="sample=$YEAR"; fi
st "photos ok $m"; st DONE
X
systemd-run -q --unit=homelab-restore-files --collect -p Nice=5 bash $D/job
echo "started"

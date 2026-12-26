# shellcheck shell=bash
# The drill laptop's encrypted 1 TB disk, at the paths the apps expect. In: DISK, DISK_PASS.
# Touches only restore-drill/ on it.
set -euo pipefail
[ "$(hostname)" = drill ] || { echo "STOP: this is not drill"; exit 1; }
M=/mnt/bigdisk; R=$M/restore-drill
[ -e /dev/mapper/bigdisk ] || printf '%s' "$DISK_PASS" | cryptsetup open --key-file=- "$DISK" bigdisk
mkdir -p $M; mountpoint -q $M || mount /dev/mapper/bigdisk $M
install -d -o ejs -g ejs $R $R/immich /home/ejs/services /home/ejs/services/immich
install -d -o ejs -g ejs -m 750 $R/vault /home/ejs/vault
for p in immich:/home/ejs/services/immich vault:/home/ejs/vault; do
  to=${p#*:}; mountpoint -q "$to" && continue
  [ -z "$(ls -A "$to")" ] || { echo "STOP: $to is not empty and not mounted"; exit 1; }
  mount --bind "$R/${p%%:*}" "$to"
done
echo "disk mounted, $(df -h --output=avail $M | tail -1 | tr -d ' ') free"

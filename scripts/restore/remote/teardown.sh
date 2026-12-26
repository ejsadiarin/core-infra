# shellcheck shell=bash
# homelab-backup-restore.md 4.10, as root on drill. The 1 TB disk is unmounted and locked before anything is deleted.
set -euo pipefail
[ "$(hostname)" = drill ] || { echo "STOP: this is not drill"; exit 1; }
if systemctl is-active -q homelab-restore-files; then systemctl stop homelab-restore-files; fi
# Detach every mount of the disk first, the pods' too: k3s-killall.sh runs "umount && rm -rf" on pod
# folders, and the library is mounted inside one. After this it can only find empty folders.
if systemctl is-active -q k3s; then systemctl stop k3s; fi
findmnt -rn -o TARGET,SOURCE | awk '$2 ~ /bigdisk/ {print $1}' | sort -r | while IFS= read -r p; do umount -l "$p"; done
if [[ "$(findmnt -rn -o SOURCE)" == *bigdisk* ]]; then echo "STOP: the 1 TB disk is still mounted; nothing was deleted"; exit 1; fi
if [ -x /usr/local/bin/k3s-killall.sh ]; then /usr/local/bin/k3s-killall.sh >/dev/null 2>&1 || true; fi
for _ in 1 2 3 4 5 6 7 8 9 10; do
  [ -e /dev/mapper/bigdisk ] || break
  cryptsetup close bigdisk 2>/dev/null || sleep 3
done
if [ -e /dev/mapper/bigdisk ]; then echo "STOP: the 1 TB disk is unmounted but still unlocked: something holds it"; exit 1; fi
echo "1 TB disk unmounted and locked"
systemctl disable -q --now k3s-lan-guard 2>/dev/null || true
G=/etc/systemd/system/k3s-lan-guard.service
if [ -e $G ]; then mv $G /root/; fi            # k3s's uninstaller quits when another k3s*.service exists
if [ -x /usr/local/bin/k3s-uninstall.sh ]; then /usr/local/bin/k3s-uninstall.sh >/dev/null 2>&1 || true; fi
if [ -e /root/k3s-lan-guard.service ]; then mv /root/k3s-lan-guard.service $G; systemctl daemon-reload; systemctl enable -q k3s-lan-guard; fi
rm -f /etc/cni/net.d/05-cilium.conflist /opt/cni/bin/cilium-cni
rm -rf --one-file-system /var/lib/longhorn /home/ejs/vault /home/ejs/services /run/homelab-restore
left=0
for d in /etc/rancher/k3s /var/lib/rancher/k3s /var/lib/kubelet /usr/local/bin/k3s /var/lib/longhorn /home/ejs/vault /home/ejs/services; do
  if [ -e $d ]; then echo "STILL THERE: $d"; left=1; fi
done
[ $left = 0 ] || exit 1
echo "k3s and everything restored to the system disk are gone"

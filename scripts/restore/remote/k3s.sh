# shellcheck shell=bash
# homelab-k3s.md 4, as root on the target. In: CONFIG, K3S_VERSION.
set -euo pipefail
install -d -m 700 /etc/rancher/k3s
printf '%s\n' "$CONFIG" > /etc/rancher/k3s/config.yaml; chmod 600 /etc/rancher/k3s/config.yaml
for n in 1 2 3 4 5; do curl -sfL -m 60 https://get.k3s.io -o /run/k3s-install && break; [ $n != 5 ] || exit 1; sleep 5; done
for n in 1 2 3; do INSTALL_K3S_VERSION=$K3S_VERSION sh /run/k3s-install server && break; [ $n != 3 ] || exit 1; sleep 10; done
rm -f /run/k3s-install
for _ in $(seq 60); do [ -s /etc/rancher/k3s/k3s.yaml ] && systemctl is-active -q k3s && break; sleep 2; done
systemctl is-active -q k3s || { echo "STOP: k3s is not running"; exit 1; }
echo "$(/usr/local/bin/k3s --version | head -1)"

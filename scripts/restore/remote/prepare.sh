# shellcheck shell=bash
# homelab-k3s.md 3.1, as root on the target. In: NIC, NODE_IPS (comma-separated).
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a
if systemctl is-active -q docker; then echo "STOP: Docker is running here"; exit 1; fi
apt-get -q update >/dev/null
apt-get -qy install curl open-iscsi nfs-common cryptsetup dmsetup jq iptables nftables restic unattended-upgrades >/dev/null
systemctl enable -q --now iscsid
printf '%s\n' iscsi_tcp dm_crypt xt_socket xt_TPROXY > /etc/modules-load.d/k8s.conf
systemctl restart systemd-modules-load
cat > /etc/sysctl.d/90-k8s.conf <<X
fs.inotify.max_user_instances = 8192
fs.inotify.max_user_watches   = 524288
net.ipv4.ip_forward           = 1
X
cat > /etc/sysctl.d/91-cilium-tailscale.conf <<X
-net.ipv4.conf.lxc*.accept_local = 1
-net.ipv4.conf.$NIC.accept_local = 1
-net.ipv4.conf.tailscale0.accept_local = 1
X
sysctl -q -p /etc/sysctl.d/90-k8s.conf
sysctl -q -p /etc/sysctl.d/91-cilium-tailscale.conf
if systemctl is-active -q multipathd && ! grep -q 'devnode "^sd\[a-z0-9\]+"' /etc/multipath.conf 2>/dev/null; then
  printf 'blacklist {\n    devnode "^sd[a-z0-9]+"\n}\n' >> /etc/multipath.conf
  systemctl restart multipathd
fi
cat > /etc/k3s-lan-guard.nft <<X
add table inet k3s_lan_guard
delete table inet k3s_lan_guard
table inet k3s_lan_guard {
  set cluster {
    type ipv4_addr
    flags interval
    elements = { $NODE_IPS, 10.42.0.0/16 }
  }
  chain input {
    type filter hook input priority -10; policy accept;
    iifname "$NIC" tcp dport { 2379-2381, 6443, 10250, 10257, 10259 } ip saddr != @cluster drop
    iifname "$NIC" meta nfproto ipv6 tcp dport { 2379-2381, 6443, 10250, 10257, 10259 } drop
  }
}
X
cat > /etc/systemd/system/k3s-lan-guard.service <<X
[Unit]
Description=k3s ports answer only the other nodes on the LAN
Before=k3s.service k3s-agent.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/nft -f /etc/k3s-lan-guard.nft
ExecStop=/usr/sbin/nft delete table inet k3s_lan_guard

[Install]
WantedBy=multi-user.target
X
systemctl daemon-reload
systemctl enable -q k3s-lan-guard
systemctl restart k3s-lan-guard
[ "$(nft list table inet k3s_lan_guard | grep -c drop)" = 2 ] || { echo "STOP: the LAN guard has no rules"; exit 1; }
[ "$(cat "/proc/sys/net/ipv4/conf/$NIC/accept_local")" = 1 ] || { echo "STOP: accept_local is off on $NIC"; exit 1; }
[ "$(cat /proc/sys/net/ipv4/conf/tailscale0/accept_local)" = 1 ] || { echo "STOP: accept_local is off on tailscale0"; exit 1; }
echo "host ready: iscsid $(systemctl is-active iscsid), LAN guard $(systemctl is-active k3s-lan-guard)"

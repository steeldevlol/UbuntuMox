#!/bin/bash
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"

PUBLIC=0
YES=0
IP=
WAN=
NET=172.31.250
DEST=/opt/ubuntumox
PACKAGES="pve-manager pve-container qemu-server ifupdown2 postfix"

usage() {
  cat <<E
usage: sudo ./install.sh [options]

  --public          allow the web UI from any network (default: only through an SSH tunnel)
  --wan IFACE       internet interface (default: the one with the default route)
  --ip ADDRESS      address of this server (default: the address of that interface)
  --guest-net A.B.C first three parts of the private guest network (default: $NET)
  --yes             do not ask for confirmation
E
  exit 1
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

while [ $# -gt 0 ]; do
  case $1 in
    --public) PUBLIC=1; shift ;;
    --yes) YES=1; shift ;;
    --wan) WAN=${2:-}; shift 2 || usage ;;
    --ip) IP=${2:-}; shift 2 || usage ;;
    --guest-net) NET=${2:-}; shift 2 || usage ;;
    *) usage ;;
  esac
done

[ "$(id -u)" = 0 ] || die "run as root"
[ "$(. /etc/os-release; echo "$ID")" = ubuntu ] || die "needs Ubuntu"
RELEASE=$(. /etc/os-release; echo "$VERSION_ID")
[ -f "releases/$RELEASE.sh" ] || die "Ubuntu $RELEASE is not supported"
DIST=dist/$RELEASE
. "releases/$RELEASE.sh"
if [ -n "${MIN_KERNEL:-}" ] && dpkg --compare-versions "$(uname -r)" lt "$MIN_KERNEL"; then
  echo "Kernel $(uname -r) is too old, VM backups can hang on it. Install the newer Ubuntu kernel first:"
  echo "  sudo apt install $NEW_KERNEL"
  echo "  sudo reboot"
  exit 1
fi
[ "$(dpkg --print-architecture)" = amd64 ] || die "needs amd64"
[ -f "$DIST/repo/Packages" ] && [ -f "$DIST/port" ] || die "no packages found, run ./build.sh first"
! dpkg-query -W -f '${Status}' pve-manager 2>/dev/null | grep -q 'ok installed' || die "Proxmox VE is already installed here"
! systemd-detect-virt -cq || die "this looks like a container, UbuntuMox needs a real machine or a VM"
PORT=$(cat "$DIST/port")
VERSION=$(cat "$DIST/version")

WAN=${WAN:-$(ip -4 route show default | awk '{for (i = 1; i < NF; i++) if ($i == "dev") {print $(i + 1); exit}}')}
[ -n "$WAN" ] && ip link show "$WAN" >/dev/null 2>&1 || die "no internet interface found, use --wan"
IP=${IP:-$(ip -4 route get 1.1.1.1 oif "$WAN" 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "src") {print $(i + 1); exit}}')}
[ -n "$IP" ] || die "no address found on $WAN, use --ip"
ip -4 addr show | grep -qF "inet $IP/" || die "$IP is not an address of this server"
[[ $NET =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "--guest-net must look like 172.31.250"
[ -z "$(ip -4 route show root "$NET.0/24")" ] || die "$NET.0/24 is already in use, use --guest-net"
[ -z "$(ss -Htln "sport = :$PORT")" ] || die "port $PORT is already in use"
! ip link show vmbr0 >/dev/null 2>&1 || die "a vmbr0 interface already exists"
[ -e /dev/kvm ] || echo "WARNING: /dev/kvm is missing, containers will work but VMs will not start"

HOST=$(hostname -s)
echo "UbuntuMox $VERSION"
echo "  host:      $HOST ($IP on $WAN)"
echo "  web UI:    port $PORT, $([ $PUBLIC = 1 ] && echo "open to every network" || echo "SSH tunnel only")"
echo "  guest net: $NET.0/24 on vmbr0"
if [ $YES = 0 ]; then
  read -rp "Install? [y/N] " answer
  [[ $answer =~ ^[Yy]$ ]] || exit 1
fi

export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l APT_LISTCHANGES_FRONTEND=none
BACKUP=$DEST/backup-$(date +%Y%m%d-%H%M%S)
mkdir -p "$BACKUP" "$DEST/repo"
for f in /etc/hosts /etc/ssh/sshd_config /etc/issue /etc/network/interfaces /etc/lvm/lvm.conf; do
  [ ! -e "$f" ] || cp -a "$f" "$BACKUP/"
done
dpkg --get-selections > "$BACKUP/packages.txt"

cp "$DIST"/repo/* "$DEST/repo/"
chown -R root:root "$DEST"
chmod -R go-w "$DEST"
echo "deb [trusted=yes] file:$DEST/repo ./" > /etc/apt/sources.list.d/ubuntumox.list
printf 'Package: *\nPin: origin ""\nPin-Priority: 900\n' > /etc/apt/preferences.d/ubuntumox

undo_sources() {
  rm -f /etc/apt/sources.list.d/ubuntumox.list /etc/apt/preferences.d/ubuntumox
}
echo "Checking dependencies"
apt-get update -qq
apt-get -s install --no-install-recommends $PACKAGES > "$BACKUP/simulation.txt" || { undo_sources; die "dependencies cannot be satisfied"; }
if grep '^Remv' "$BACKUP/simulation.txt"; then
  undo_sources
  die "the install would remove the packages above, nothing was changed"
fi

if [ $PUBLIC = 1 ]; then
  CLOSED="25, 111, 3128"
  UI_RULE="IN ACCEPT -p tcp -dport $PORT -log nolog"
else
  CLOSED="25, 111, 3128, $PORT"
  UI_RULE=
fi
cat > /etc/ubuntumox.nft <<E
table inet ubuntumox
delete table inet ubuntumox
table inet ubuntumox {
  chain input {
    type filter hook input priority -10; policy accept;
    iifname "lo" accept
    tcp dport { $CLOSED } drop
    udp dport 111 drop
  }
  chain forward {
    type filter hook forward priority -10; policy accept;
    iifname "vmbr0" oifname != { "vmbr0", "$WAN" } drop
  }
  chain postrouting {
    type nat hook postrouting priority 100; policy accept;
    ip saddr $NET.0/24 oifname "$WAN" masquerade
  }
}
E
cat > /etc/systemd/system/ubuntumox-guard.service <<E
[Unit]
Description=UbuntuMox port guard and guest NAT
DefaultDependencies=no
After=local-fs.target
Before=network-pre.target pveproxy.service
Wants=network-pre.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/nft -f /etc/ubuntumox.nft

[Install]
WantedBy=multi-user.target
E
mkdir -p /etc/systemd/system/corosync.service.d
printf '[Unit]\nConditionPathExists=/etc/corosync/corosync.conf\n' > /etc/systemd/system/corosync.service.d/only-in-cluster.conf
cat > /etc/systemd/system/rrdcached.service <<'E'
[Unit]
Description=RRD cache daemon
After=local-fs.target

[Service]
Type=forking
PIDFile=/run/rrdcached.pid
EnvironmentFile=-/etc/default/rrdcached
ExecStartPre=/usr/bin/mkdir -p /var/lib/rrdcached/db /var/lib/rrdcached/journal
ExecStart=/usr/bin/rrdcached -B -F -b /var/lib/rrdcached/db/ -j /var/lib/rrdcached/journal/ -p /run/rrdcached.pid -l unix:/run/rrdcached.sock
Restart=on-failure

[Install]
WantedBy=multi-user.target
E
systemctl daemon-reload
systemctl enable --now ubuntumox-guard.service 2>/dev/null
systemctl mask rpcbind.service rpcbind.socket pvebanner.service 2>/dev/null

sed -i -E "/^127\.0\.1\.1[[:space:]]/{/[[:space:]]$HOST([[:space:]]|\$)/d}" /etc/hosts
grep -qE "^${IP//./\\.}[[:space:]](.*[[:space:]])?$HOST([[:space:]]|\$)" /etc/hosts || echo "$IP $HOST" >> /etc/hosts
echo "postfix postfix/main_mailer_type select Local only" | debconf-set-selections
echo "postfix postfix/mailname string $HOST" | debconf-set-selections
[ -e /etc/network/interfaces ] || printf 'auto lo\niface lo inet loopback\n\n' > /etc/network/interfaces
cat >> /etc/network/interfaces <<E
auto vmbr0
iface vmbr0 inet static
	address $NET.1/24
	bridge-ports none
	bridge-stp off
	bridge-fd 0
	post-up sysctl -qw net.ipv4.conf.vmbr0.forwarding=1 net.ipv4.conf.$WAN.forwarding=1
E

echo "Installing, log: $BACKUP/install.log"
if ! apt-get install -y -q --no-install-recommends -o Dpkg::Options::=--force-confold $PACKAGES > "$BACKUP/install.log" 2>&1; then
  tail -40 "$BACKUP/install.log"
  die "installation failed"
fi

postconf -e inet_interfaces=loopback-only
systemctl restart postfix
systemctl start networking
for _ in $(seq 10); do
  ip -4 addr show vmbr0 2>/dev/null | grep -qF "inet $NET.1/" && break
  ifup vmbr0 || sleep 2
done
ip -4 addr show vmbr0 | grep -qF "inet $NET.1/" || die "could not create vmbr0"
systemctl start lxcfs
if [ ! -e /etc/pve/corosync.conf ] && [ -e /etc/corosync/corosync.conf ]; then
  systemctl stop corosync
  mv /etc/corosync/corosync.conf "$BACKUP/"
fi
systemctl reset-failed corosync 2>/dev/null || true
echo br_netfilter > /etc/modules-load.d/ubuntumox.conf
modprobe br_netfilter
sysctl -q -p /usr/lib/sysctl.d/10-pve.conf
systemctl enable rrdcached 2>/dev/null
systemctl restart rrdcached pve-cluster
for _ in $(seq 20); do
  mountpoint -q /etc/pve && break
  sleep 1
done
pvesm set local --content iso,vztmpl,backup,images,rootdir,snippets
systemd-run --quiet --wait --collect --property=Wants=pve-guests.service --property=After=pve-guests.service true
systemctl is-active -q pve-guests || die "pve-guests did not start"
mkdir -p /etc/pve/firewall
if [ ! -e /etc/pve/firewall/cluster.fw ]; then
  cat > /etc/pve/firewall/cluster.fw <<E
[OPTIONS]

enable: 0

[ALIASES]

local_network $IP/32

[RULES]

IN SSH(ACCEPT) -log nolog
$UI_RULE

E
fi

echo
echo "Installed $(pveversion)"
echo "Backups of changed files: $BACKUP"
if [ $PUBLIC = 1 ]; then
  echo "Web UI: https://$IP:$PORT"
else
  echo "On your own computer run: ssh -L $PORT:localhost:$PORT YOUR_USER@$IP"
  echo "Then open: https://localhost:$PORT"
fi
[ "$(passwd -S root | awk '{print $2}')" = P ] || echo "Root has no password yet. Set one with: sudo passwd root"
echo "Log in as root with the realm \"Linux PAM standard authentication\"."

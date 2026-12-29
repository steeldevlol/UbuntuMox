#!/bin/bash
set -uo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
ROOT=$PWD
. ./versions.sh
[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }
[ -d build/root/qemu ] && [ -f dist/port ] || { echo "run ./build.sh first"; exit 1; }
[ -e /dev/kvm ] || { echo "needs /dev/kvm"; exit 1; }
PORT=$(cat dist/port)
SSH_PORT=${SSH_PORT:-22022}
UI_PORT=${UI_PORT:-22706}
PASSWORD=$(head -c 12 /dev/urandom | base64 | tr -d '+/=')
VM=$ROOT/build/root/qemu/vm
IMAGE=noble-server-cloudimg-amd64.img
URL=https://cloud-images.ubuntu.com/noble/current
export UM_BUILD=$ROOT/build UM_SCRIPTS=$ROOT/scripts SFX="+noble$REV" RUST DEBIAN_EXTRA
FAILED=0
PID=

vm_ssh() {
  timeout "${T:-200}" ssh -q -p "$SSH_PORT" -i "$VM/key" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=4 root@127.0.0.1 "$@"
}

check() {
  local name=$1
  shift
  if output=$("$@" 2>&1); then
    echo "PASS  $name"
  else
    echo "FAIL  $name"
    echo "$output" | tail -15 | sed 's/^/      /'
    FAILED=1
  fi
}

wait_for() {
  local tries=$1
  shift
  for _ in $(seq "$tries"); do
    "$@" >/dev/null 2>&1 && return 0
    sleep 2
  done
  return 1
}

vm_up() {
  T=6 vm_ssh true
}

ui_up() {
  curl -skf --max-time 3 -o /dev/null "https://127.0.0.1:$UI_PORT/"
}

stop_vm() {
  [ -z "$PID" ] || pkill -TERM -P "$PID" 2>/dev/null
}
trap stop_vm EXIT

echo "Preparing the test VM"
mkdir -p "$VM"
(cd "$VM" && curl -fsS -O "$URL/$IMAGE" -O "$URL/SHA256SUMS" && grep " \*$IMAGE\$" SHA256SUMS | sha256sum -c --quiet) || exit 1
rm -f "$VM"/key* "$VM/disk.qcow2"
ssh-keygen -q -t ed25519 -N '' -f "$VM/key"
cat > "$VM/user-data" <<E
#cloud-config
disable_root: false
users: [default, {name: root, ssh_authorized_keys: ["$(cat "$VM/key.pub")"]}]
E
printf 'instance-id: ubuntumox-test\nlocal-hostname: moxtest\n' > "$VM/meta-data"
scripts/inch build/root/qemu "set -e
apt-get install -y -qq --no-install-recommends genisoimage /out/pve-qemu-kvm_*.deb
cd /vm
genisoimage -quiet -o seed.iso -V cidata -J -r user-data meta-data
qemu-img create -q -f qcow2 -F qcow2 -b $IMAGE disk.qcow2 60G" >build/log/test-vm.log 2>&1 </dev/null || { tail build/log/test-vm.log; exit 1; }
scripts/inch build/root/qemu "cd /vm && exec qemu-system-x86_64 -name ubuntumox-test -machine q35,accel=kvm -cpu host -smp 8 -m 12G \
-display none -serial file:serial.log -drive file=disk.qcow2,if=virtio,cache=unsafe \
-drive file=seed.iso,if=virtio,format=raw,readonly=on -device virtio-net-pci,netdev=n0 \
-netdev user,id=n0,hostfwd=tcp:127.0.0.1:$SSH_PORT-:22,hostfwd=tcp:127.0.0.1:$UI_PORT-:$PORT" >build/log/test-qemu.log 2>&1 </dev/null &
PID=$!
wait_for 60 vm_up || { echo "the VM did not start"; tail build/log/test-qemu.log; exit 1; }

echo "Installing"
vm_ssh bash -s < test/snapshot.sh > build/log/before.txt
tar -cf - install.sh dist | vm_ssh 'mkdir -p /root/ubuntumox && tar -C /root/ubuntumox -xf -'
T=600 vm_ssh '/root/ubuntumox/install.sh --yes --public' >build/log/test-install.log 2>&1 || { tail -30 build/log/test-install.log; echo "FAIL  install"; exit 1; }
echo "root:$PASSWORD" | vm_ssh chpasswd
vm_ssh 'cat > /root/cloud.img' < "$VM/$IMAGE"

same_identity() {
  vm_ssh bash -s < test/snapshot.sh | diff build/log/before.txt -
}

guests() {
  T=300 vm_ssh bash -s <<'E'
set -e
pveam update
T=$(pveam available --section system | awk '{print $2}' | grep -E '^debian-13-standard.*amd64' | tail -1)
pveam download local "$T"
qm create 100 --name testvm --memory 1024 --cores 2 --cpu host --net0 virtio,bridge=vmbr0,firewall=1 --scsihw virtio-scsi-single --ostype l26 --onboot 1
qm importdisk 100 /root/cloud.img local --format qcow2
qm set 100 --scsi0 local:100/vm-100-disk-0.qcow2,iothread=1 --boot order=scsi0 --ide2 local:cloudinit --ipconfig0 ip=172.31.250.50/24,gw=172.31.250.1
qm create 101 --name uefi --memory 512 --bios ovmf --machine q35 --efidisk0 local:1,format=qcow2 --tpmstate0 local:1,version=v2.0,format=raw
qm start 100
qm start 101
qm stop 101
pct create 200 "local:vztmpl/$T" --hostname testct --memory 512 --unprivileged 1 --features nesting=1 --rootfs local:4 --onboot 1 --nameserver 1.1.1.1 --net0 name=eth0,bridge=vmbr0,ip=172.31.250.60/24,gw=172.31.250.1
pct start 200
E
}

guests_run() {
  vm_ssh bash -s <<'E'
set -e
for _ in $(seq 60); do ping -c1 -W1 172.31.250.50 >/dev/null && break; sleep 1; done
ping -c1 -W2 172.31.250.50
for _ in $(seq 60); do timeout 2 bash -c '</dev/tcp/172.31.250.50/22' 2>/dev/null && break; sleep 1; done
timeout 2 bash -c '</dev/tcp/172.31.250.50/22'
pct exec 200 -- ping -c1 -W3 1.1.1.1
pct exec 200 -- getent hosts deb.debian.org
test "$(pct exec 200 -- free -m | awk '/^Mem/{print $2}')" = 512
E
}

backup_restore() {
  T=300 vm_ssh 'set -e; qm snapshot 100 s1 --vmstate 1; vzdump 100 --mode snapshot --compress zstd --storage local; qmrestore $(ls /var/lib/vz/dump/vzdump-qemu-100-*.zst) 102 --storage local; qm destroy 102'
}

healthy() {
  vm_ssh 'systemctl --failed --no-legend; test "$(systemctl is-system-running)" = running && ! journalctl -b | grep "ordering cycle"'
}

stopped_cleanly() {
  vm_ssh bash -s <<'E'
set -e
for type in qmshutdown vzshutdown; do
  status=$(pvesh get /nodes/localhost/tasks --typefilter $type --limit 1 --output-format json | python3 -c 'import json, sys; print(json.load(sys.stdin)[0]["status"])')
  echo "$type: $status"
  test "$status" = OK
done
E
}

rebooted() {
  local id
  id=$(T=6 vm_ssh cat /proc/sys/kernel/random/boot_id) && [ -n "$id" ] && [ "$id" != "$BOOT_ID" ]
}

firewall_on() {
  vm_ssh "set -e; pvesh set /cluster/firewall/options --enable 1; for _ in \$(seq 30); do iptables-save | grep -q 'dport $PORT' && break; sleep 1; done; iptables-save | grep 'dport $PORT'; test \"\$(pve-firewall status)\" = 'Status: enabled/running'"
}

ports_closed() {
  vm_ssh 'ip netns add t; ip link add t0 type veth peer name t1; ip link set t1 netns t; ip link set t0 master vmbr0 up; ip -n t addr add 172.31.250.99/24 dev t1; ip -n t link set t1 up; sleep 2
try() { ip netns exec t timeout 3 bash -c "</dev/tcp/172.31.250.1/$1" 2>/dev/null; }
try 22 && ! try 3128 && ! try 111; r=$?; ip netns del t; exit $r'
}

check "Ubuntu identity, SSH, network and boot files unchanged" same_identity
check "create and start VMs and a container" guests
check "guests run and have network" guests_run
check "internal ports are closed" ports_closed
check "snapshot, backup and restore" backup_restore
check "web UI, login and consoles" python3 test/ui.py "127.0.0.1:$UI_PORT" "$PASSWORD" guests

echo "Rebooting"
BOOT_ID=$(vm_ssh cat /proc/sys/kernel/random/boot_id)
T=10 vm_ssh systemctl reboot
wait_for 120 rebooted || { echo "FAIL  the VM did not come back"; exit 1; }
wait_for 40 ui_up
sleep 15
check "no failed services after reboot" healthy
check "guests were shut down cleanly" stopped_cleanly
check "guests start again by themselves" guests_run
check "Proxmox firewall loads its rules" firewall_on
check "web UI works with the firewall on" python3 test/ui.py "127.0.0.1:$UI_PORT" "$PASSWORD" guests
check "SSH works with the firewall on" vm_up
check "Ubuntu files still unchanged" same_identity

[ $FAILED = 0 ] && echo "All tests passed" || echo "Some tests failed"
exit $FAILED

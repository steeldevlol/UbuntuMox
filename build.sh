#!/bin/bash
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"
. ./versions.sh

PORT=27841
JOBS=$(nproc)
CLEAN=0

usage() {
  echo "usage: sudo ./build.sh [--port N] [--jobs N] [--clean]"
  exit 1
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

step() {
  printf '\n[%(%H:%M:%S)T] %s\n' -1 "$*"
}

while [ $# -gt 0 ]; do
  case $1 in
    --port) PORT=${2:-}; shift 2 || usage ;;
    --jobs) JOBS=${2:-}; shift 2 || usage ;;
    --clean) CLEAN=1; shift ;;
    *) usage ;;
  esac
done

[ "$(id -u)" = 0 ] || die "run as root"
[ "$(. /etc/os-release; echo "$ID$VERSION_ID")" = ubuntu24.04 ] || die "needs Ubuntu 24.04"
[ "$(dpkg --print-architecture)" = amd64 ] || die "needs amd64"
[[ $PORT =~ ^[0-9]+$ ]] && [ "$PORT" -ge 1024 ] && [ "$PORT" -le 65535 ] || die "--port must be 1024 to 65535"
[ "$PORT" != 3128 ] || die "port 3128 is used by the SPICE proxy"
[ "$(df --output=avail -k . | tail -1)" -gt $((40 * 1024 * 1024)) ] || die "needs 40 GB of free disk space"

B=$PWD/build
if [ -e "$B" ]; then
  ! grep -q " $B" /proc/mounts || die "something is still mounted under $B"
  [ $CLEAN = 1 ] || die "$B already exists, pass --clean to delete it and start over"
  rm -rf --one-file-system "$B"
fi

missing=()
for p in mmdebstrap git curl; do
  command -v $p >/dev/null || missing+=("$p")
done
if [ ${#missing[@]} -gt 0 ]; then
  apt-get update -qq
  NEEDRESTART_MODE=l DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends "${missing[@]}" >/dev/null
fi

mkdir -p "$B"/{src,out,orig,plain,work,log,root}
export UM_BUILD=$B UM_SCRIPTS=$PWD/scripts JOBS RUST DEBIAN_EXTRA SFX="+noble$REV"

in_chroot() {
  scripts/inch "$B/root/$1" "$2" </dev/null
}

step "Creating the Ubuntu 24.04 build environment"
U=http://archive.ubuntu.com/ubuntu
mmdebstrap --quiet --variant=buildd --components=main,universe \
  --include=ca-certificates,git,devscripts,debhelper,dh-python,curl,pkg-config,cmake,quilt,rsync,fakeroot,apt-utils \
  noble "$B/root/base" \
  "deb $U noble main universe" \
  "deb $U noble-updates main universe" \
  "deb http://security.ubuntu.com/ubuntu noble-security main universe" >"$B/log/base.log" 2>&1 \
  || { tail "$B/log/base.log"; die "could not create the build environment"; }
K=/usr/share/keyrings/proxmox-archive-keyring.gpg
curl -fsS --retry 3 "$KEYRING_URL" -o "$B/root/base$K"
echo "$KEYRING_SHA256  $B/root/base$K" | sha256sum -c --quiet || die "the Proxmox signing key does not match versions.sh"
cat > "$B/root/base/etc/apt/sources.list.d/pve.list" <<E
deb [signed-by=$K] http://download.proxmox.com/debian/pve trixie pve-no-subscription
deb [signed-by=$K] http://download.proxmox.com/debian/devel trixie main
E
printf 'Package: *\nPin: origin download.proxmox.com\nPin-Priority: 100\n' > "$B/root/base/etc/apt/preferences.d/pve"

fetch_source() {
  git clone -q "https://git.proxmox.com/git/$1.git" "$B/src/$1"
  cd "$B/src/$1"
  git -c advice.detachedHead=false checkout -q "$2"
  [ "$1" != pve-qemu ] || git submodule --quiet update --init --depth 1
}

step "Fetching sources and packages"
pids=()
while read -r name commit; do
  [ -n "$name" ] || continue
  (set -e; fetch_source "$name" "$commit") >"$B/log/fetch-$name.log" 2>&1 &
  pids+=($!)
done <<< "$SOURCES"
in_chroot base "set -e; apt-get update -qq; mkdir -p /orig /plain; cd /orig; apt-get download -qq $REPACK; cd /plain; apt-get download -qq $(echo $UNMODIFIED)" \
  >"$B/log/fetch-packages.log" 2>&1 || { tail "$B/log/fetch-packages.log"; die "package download failed"; }
for p in "${pids[@]}"; do
  wait "$p" || { tail "$B"/log/fetch-*.log; die "source download failed"; }
done
mv "$B"/root/base/orig/*.deb "$B/orig/"
mv "$B"/root/base/plain/*.deb "$B/plain/"

compile() {
  local start=$SECONDS
  cp -a "$B/root/base" "$B/root/$1"
  if in_chroot "$1" "$2" >"$B/log/$1.log" 2>&1; then
    echo "  $1 done in $((SECONDS - start))s"
  else
    echo "  $1 FAILED, see build/log/$1.log"
    tail -25 "$B/log/$1.log"
    return 1
  fi
}

step "Compiling, logs are in build/log"
pids=()
compile rados 'bash /scripts/c-package.sh librados2-perl librados-dev' &
pids+=($!)
compile vncterm 'bash /scripts/c-package.sh vncterm "libglib2.0-dev libgnutls28-dev libjpeg-turbo8-dev libnsl-dev libpng-dev unifont zlib1g-dev"' &
pids+=($!)
{ compile rust 'bash /scripts/rust.sh' && compile cluster 'bash /scripts/cluster.sh'; } &
pids+=($!)
compile qemu 'bash /scripts/qemu.sh' &
pids+=($!)
ok=1
for p in "${pids[@]}"; do
  wait "$p" || ok=0
done
[ $ok = 1 ] || die "a build failed"

step "Applying patches, web UI port $PORT"
python3 scripts/repack.py "$B/orig" "$B/out" "$B/work" "$PORT" "$SFX"

step "Checking that Ubuntu accepts the result"
rm -rf dist
mkdir -p dist/repo
cp "$B"/out/*.deb "$B"/plain/*.deb dist/repo/
echo "$PORT" > dist/port
echo "$PVE_VERSION$SFX" > dist/version
cp -a "$B/root/base" "$B/root/check"
mkdir "$B/root/check/repo"
cp dist/repo/*.deb "$B/root/check/repo/"
in_chroot check 'set -e
cd /repo
apt-ftparchive packages . > Packages
rm /etc/apt/sources.list.d/pve.list
echo "deb [trusted=yes] file:/repo ./" > /etc/apt/sources.list.d/local.list
printf "Package: *\nPin: origin \"\"\nPin-Priority: 900\n" > /etc/apt/preferences.d/local
apt-get update -qq
apt-get -s install --no-install-recommends pve-manager pve-container qemu-server ifupdown2 postfix' \
  >"$B/log/check.log" 2>&1 || { tail -20 "$B/log/check.log"; die "Ubuntu cannot satisfy the dependencies"; }
! grep '^Remv' "$B/log/check.log" || die "the install would remove packages"
cp "$B/root/check/repo/Packages" dist/repo/
echo "  $(grep -c '^Inst' "$B/log/check.log") packages would be installed, none removed"

step "Done in $((SECONDS / 60)) min $((SECONDS % 60)) s. Next: sudo ./install.sh"

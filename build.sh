#!/bin/bash
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"
. ./versions.sh

HOST=$(. /etc/os-release; echo "$ID $VERSION_ID")
RELEASE=${HOST#* }
PORT=27841
JOBS=$(nproc)
CLEAN=0

usage() {
  echo "usage: sudo ./build.sh [--release VERSION] [--port N] [--jobs N] [--clean]"
  echo "releases: $(basename -s .sh releases/*.sh | xargs)"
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
    --release) RELEASE=${2:-}; shift 2 || usage ;;
    --port) PORT=${2:-}; shift 2 || usage ;;
    --jobs) JOBS=${2:-}; shift 2 || usage ;;
    --clean) CLEAN=1; shift ;;
    *) usage ;;
  esac
done

[ "$(id -u)" = 0 ] || die "run as root"
[ "${HOST% *}" = ubuntu ] || die "needs Ubuntu"
[ "$(dpkg --print-architecture)" = amd64 ] || die "needs amd64"
[ -f "releases/$RELEASE.sh" ] || die "Ubuntu $RELEASE is not supported, choose one of: $(basename -s .sh releases/*.sh | xargs)"
. "releases/$RELEASE.sh"
[[ $PORT =~ ^[0-9]+$ ]] && [ "$PORT" -ge 1024 ] && [ "$PORT" -le 65535 ] || die "--port must be 1024 to 65535"
[ "$PORT" != 3128 ] || die "port 3128 is used by the SPICE proxy"
[ "$(df --output=avail -k . | tail -1)" -gt $((40 * 1024 * 1024)) ] || die "needs 40 GB of free disk space"

B=$PWD/build/$RELEASE
DIST=$PWD/dist/$RELEASE
if [ -e "$B" ]; then
  ! grep -q " $B/" /proc/mounts || die "something is still mounted under $B"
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
export UM_BUILD=$B UM_SCRIPTS=$PWD/scripts JOBS RUST RUST_URL=${RUST_URL:-} RUST_SHA256=${RUST_SHA256:-} COMPILE DROP_DEPENDS PRIVATE_LIBS PVE_VERSION DEBIAN_KEYRING_URL=${DEBIAN_KEYRING_URL:-} DEBIAN_KEYRING_SHA256=${DEBIAN_KEYRING_SHA256:-} SFX="+$CODENAME$REV"

in_chroot() {
  scripts/inch "$B/root/$1" "$2" </dev/null
}

compiles() {
  [[ " $COMPILE " = *" $1 "* ]]
}

pinned() {
  local list=$1 name
  shift
  for name in "$@"; do
    grep -E "^$name=" <<< "$list"
  done
}

ORIG=$(grep -v '^libpve-rs-perl=' <<< "$PATCHED" | xargs)
PLAIN=$(xargs <<< "$UNMODIFIED")
REPOS=
if compiles rust; then
  ORIG="$ORIG $(pinned "$PATCHED" libpve-rs-perl)"
  REPOS="$REPOS proxmox-perl-rs"
else
  PLAIN="$PLAIN $(pinned "$PATCHED" libpve-rs-perl)"
fi
if compiles cluster; then
  ORIG=$(xargs -n1 <<< "$ORIG" | grep -v '^libpve-cluster-api-perl=' | xargs)
  REPOS="$REPOS pve-cluster"
else
  PLAIN="$PLAIN $(pinned "$COMPILED" pve-cluster libpve-cluster-perl libpve-notify-perl | xargs)"
fi
if compiles rados; then REPOS="$REPOS librados2-perl"; else PLAIN="$PLAIN $(pinned "$COMPILED" librados2-perl)"; fi
if compiles vncterm; then REPOS="$REPOS vncterm"; else PLAIN="$PLAIN $(pinned "$COMPILED" vncterm)"; fi
if compiles qemu; then REPOS="$REPOS pve-qemu"; else PLAIN="$PLAIN $(pinned "$COMPILED" pve-qemu-kvm)"; fi
if [ -z "$DROP_DEPENDS" ]; then
  ORIG=$(xargs -n1 <<< "$ORIG" | grep -v '^lxc-pve=' | xargs)
  PLAIN="$PLAIN $(pinned "$PATCHED" lxc-pve)"
fi

step "Creating the Ubuntu $RELEASE build environment"
U=http://archive.ubuntu.com/ubuntu
mmdebstrap --quiet --variant=buildd --components=main,universe \
  --include=ca-certificates,git,devscripts,debhelper,dh-python,curl,pkg-config,cmake,quilt,rsync,fakeroot,apt-utils \
  "$CODENAME" "$B/root/base" \
  "deb $U $CODENAME main universe" \
  "deb $U $CODENAME-updates main universe" \
  "deb http://security.ubuntu.com/ubuntu $CODENAME-security main universe" >"$B/log/base.log" 2>&1 \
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
  [ -n "$name" ] && [[ " $REPOS " = *" $name "* ]] || continue
  (set -e; fetch_source "$name" "$commit") >"$B/log/fetch-$name.log" 2>&1 &
  pids+=($!)
done <<< "$SOURCES"
in_chroot base "set -e; apt-get update -qq; mkdir -p /orig /plain; cd /orig; apt-get download -qq $ORIG; cd /plain; apt-get download -qq $PLAIN; . /scripts/debian.sh; trixie apt-get download -qq $DEBIAN_EXTRA" \
  >"$B/log/fetch-packages.log" 2>&1 || { tail "$B/log/fetch-packages.log"; die "package download failed"; }
for p in "${pids[@]}"; do
  wait "$p" || { tail "$B"/log/fetch-*.log; die "source download failed"; }
done
mv "$B"/root/base/orig/*.deb "$B/orig/"
mv "$B"/root/base/plain/*.deb "$B/plain/"

compile() {
  compiles "$1" || return 0
  local start=$SECONDS
  cp -a "$B/root/base" "$B/root/$1"
  if in_chroot "$1" "$2" >"$B/log/$1.log" 2>&1; then
    echo "  $1 done in $((SECONDS - start))s"
  else
    echo "  $1 FAILED, see build/$RELEASE/log/$1.log"
    tail -25 "$B/log/$1.log"
    return 1
  fi
}

if [ -n "$COMPILE" ]; then
  step "Compiling, logs are in build/$RELEASE/log"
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
fi

step "Applying patches, web UI port $PORT"
python3 scripts/repack.py "$B/orig" "$B/out" "$B/work" "$PORT" "$SFX"

mv "$B"/plain/*.deb "$B/out/"
if [ -n "$PRIVATE_LIBS" ]; then
  step "Adding private libraries"
  cp -a "$B/root/base" "$B/root/compat"
  in_chroot compat 'bash /scripts/compat.sh' >"$B/log/compat.log" 2>&1 || { tail -20 "$B/log/compat.log"; die "adding private libraries failed"; }
  grep '^  ' "$B/log/compat.log"
fi

step "Checking that Ubuntu $RELEASE accepts the result"
rm -rf "$DIST"
mkdir -p "$DIST/repo"
cp "$B"/out/*.deb "$DIST/repo/"
echo "$PORT" > "$DIST/port"
echo "$PVE_VERSION$SFX" > "$DIST/version"
cp -a "$B/root/base" "$B/root/check"
mkdir "$B/root/check/repo"
cp "$DIST"/repo/*.deb "$B/root/check/repo/"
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
cp "$B/root/check/repo/Packages" "$DIST/repo/"
echo "  $(grep -c '^Inst' "$B/log/check.log") packages would be installed, none removed"

step "Done in $((SECONDS / 60)) min $((SECONDS % 60)) s. Next: sudo ./install.sh"

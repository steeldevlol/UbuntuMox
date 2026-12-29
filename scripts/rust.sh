#!/bin/bash
set -e
apt-get install -y -qq --no-install-recommends debian-archive-keyring libperl-dev "rustc-$RUST" "cargo-$RUST" libapt-pkg-dev \
  libssl-dev uuid-dev libsystemd-dev libclang-dev clang nettle-dev libzstd-dev libacl1-dev libbz2-dev libgmp-dev >/dev/null

T=/trixie; K=/usr/share/keyrings
mkdir -p $T/etc/apt/{apt.conf.d,preferences.d,sources.list.d,trusted.gpg.d} $T/var/lib/apt/lists/partial $T/var/cache/apt/archives/partial $T/var/lib/dpkg
: > $T/var/lib/dpkg/status
cat > $T/etc/apt/sources.list <<E
deb [signed-by=$K/debian-archive-keyring.gpg] http://deb.debian.org/debian trixie main
deb [signed-by=$K/debian-archive-keyring.gpg] http://deb.debian.org/debian trixie-backports main
deb [signed-by=$K/proxmox-archive-keyring.gpg] http://download.proxmox.com/debian/pve trixie pve-no-subscription
deb [signed-by=$K/proxmox-archive-keyring.gpg] http://download.proxmox.com/debian/devel trixie main
E
cat > $T/apt.conf <<E
Dir "$T"; Dir::State::status "$T/var/lib/dpkg/status"; APT::Architecture "amd64"; APT::Install-Recommends "false"; APT::Sandbox::User "root";
E
trixie(){ APT_CONFIG=$T/apt.conf "$@"; }
trixie apt-get update -qq
(cd /out && trixie apt-get download -qq $DEBIAN_EXTRA)

mkdir -p /build/debs; cp -a /src/proxmox-perl-rs /build/; cd /build/proxmox-perl-rs/pve-rs
trixie apt-get build-dep --print-uris -qq ./ | grep -oE "'http[^']+'" | tr -d "'" \
  | grep -E '/(librust-|perlmod-bin|dh-cargo|proxmox-frr-templates|libproxmox-rs-perl)[^/]*\.deb$' > /build/uris
(cd /build/debs && xargs -P 12 -n 20 curl -fsS --retry 3 --remote-name-all < /build/uris)

trixie apt-cache dumpavail | awk '/^SHA256: /{print $2}' | sort -u > /build/okhash
(cd /build/debs && sha256sum *.deb) > /build/have
bad=$(awk 'NR==FNR{k[$1]=1;next} !($1 in k)' /build/okhash /build/have | wc -l)
echo "Rust source packages: $(wc -l < /build/have), failing verification: $bad"
[ "$bad" = 0 ] && [ -s /build/have ]

mkdir -p /reg /usr/share/cargo; (cd /build/debs && ls *.deb | xargs -P 16 -I{} dpkg-deb -x {} /reg)
ln -sfn /reg/usr/share/cargo/registry /usr/share/cargo/registry
ln -sfn /reg/usr/share/proxmox-frr /usr/share/proxmox-frr
cp -a /reg/usr/lib/perlmod /usr/lib/
for t in cargo rustc rustdoc; do ln -sf "/usr/bin/$t-$RUST" "/usr/local/bin/$t"; done

python3 - <<'P'
import glob
p,=glob.glob('/reg/usr/share/cargo/registry/zstd-safe-*/src/lib.rs'); s=open(p).read()
a='(ZSTD_c_targetCBlockSize, value as c_int)'; assert s.count(a)==1
open(p,'w').write(s.replace(a,'{ let _ = value; panic!("TargetCBlockSize needs libzstd >= 1.5.6") }'))
P

export PERLMOD_PRODUCT=PVE CARGO_BUILD_JOBS=$JOBS
make all BUILD_MODE=release
rm -rf /out/.rsroot; make install BUILD_MODE=release DESTDIR=/out/.rsroot
strip --strip-unneeded /out/.rsroot/usr/lib/x86_64-linux-gnu/perl5/5.38/auto/libpve_rs.so

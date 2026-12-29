#!/bin/bash
set -e
apt-get install -y -qq --no-install-recommends libperl-dev libapt-pkg-dev \
  libssl-dev uuid-dev libsystemd-dev libclang-dev clang nettle-dev libzstd-dev libacl1-dev libbz2-dev libgmp-dev >/dev/null

. /scripts/debian.sh
ABI=$(perl -MConfig -e 'print "$Config{PERL_REVISION}.$Config{PERL_VERSION}"')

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
bash /scripts/perl536.sh /usr/lib/perlmod /build/proxmox-perl-rs
if apt-cache show "cargo-$RUST" >/dev/null 2>&1; then
  apt-get install -y -qq --no-install-recommends "rustc-$RUST" "cargo-$RUST" >/dev/null
  for t in cargo rustc rustdoc; do ln -sf "/usr/bin/$t-$RUST" "/usr/local/bin/$t"; done
else
  curl -fsS --retry 3 -o /build/rust.tar.xz "$RUST_URL"
  echo "$RUST_SHA256  /build/rust.tar.xz" | sha256sum -c --quiet
  tar -C /build -xf /build/rust.tar.xz
  "/build/$(basename "$RUST_URL" .tar.xz)/install.sh" --prefix=/usr/local --components=rustc,cargo,rust-std-x86_64-unknown-linux-gnu >/dev/null
fi

if dpkg --compare-versions "$(dpkg-query -W -f '${Version}' libzstd-dev)" lt 1.5.6; then
  mkdir -p /zstd/debs /zstd/lib/pkgconfig
  (cd /zstd/debs && trixie apt-get download -qq libzstd-dev)
  dpkg-deb -x /zstd/debs/libzstd-dev_*.deb /zstd
  cp /zstd/usr/lib/x86_64-linux-gnu/libzstd.a /zstd/lib/
  sed 's|^prefix=.*|prefix=/zstd/usr|; s|^libdir=.*|libdir=/zstd/lib|; s|^includedir=.*|includedir=/zstd/usr/include|' \
    /zstd/usr/lib/x86_64-linux-gnu/pkgconfig/libzstd.pc > /zstd/lib/pkgconfig/libzstd.pc
  export PKG_CONFIG_PATH=/zstd/lib/pkgconfig
fi

if dpkg --compare-versions "$(dpkg-query -W -f '${Version}' libssl-dev)" ge 4; then
  apt-get install -y -qq --no-install-recommends libssl3t64 >/dev/null
  mkdir -p /ssl3/debs
  (cd /ssl3/debs && trixie apt-get download -qq libssl-dev)
  dpkg-deb -x /ssl3/debs/libssl-dev_*.deb /ssl3
  mkdir -p /ssl3/lib
  ln -s /usr/lib/x86_64-linux-gnu/libssl.so.3 /ssl3/lib/libssl.so
  ln -s /usr/lib/x86_64-linux-gnu/libcrypto.so.3 /ssl3/lib/libcrypto.so
  cp -a /ssl3/usr/include/x86_64-linux-gnu/openssl/. /ssl3/usr/include/openssl/
  export OPENSSL_LIB_DIR=/ssl3/lib OPENSSL_INCLUDE_DIR=/ssl3/usr/include OPENSSL_NO_PKG_CONFIG=1
fi

if [ "$(dpkg-query -W -f '${Version}' libclang-dev | sed 's/.*://; s/\..*//; s/-.*//')" -gt 21 ]; then
  apt-get install -y -qq --no-install-recommends libclang-21-dev clang-21 >/dev/null
  export LIBCLANG_PATH=/usr/lib/llvm-21/lib
fi

if ! perl -e 'exit($] >= 5.036 ? 0 : 1)'; then
  export CFLAGS=-DG_LIST=G_ARRAY
fi

export PERLMOD_PRODUCT=PVE CARGO_BUILD_JOBS=$JOBS
make all BUILD_MODE=release
rm -rf /out/.rsroot; make install BUILD_MODE=release DESTDIR=/out/.rsroot
so=/out/.rsroot/usr/lib/x86_64-linux-gnu/perl5/$ABI/auto/libpve_rs.so
strip --strip-unneeded "$so"
mkdir -p /build/shlibs/debian
cd /build/shlibs
printf 'Source: x\n\nPackage: x\nArchitecture: amd64\n' > debian/control
version=$(perl -MConfig -e 'print $Config{version}')
echo "perl (>= $version), perlapi-$version, $(dpkg-shlibdeps -O "$so" | sed -n 's/^shlibs:Depends=//p')" > /out/.rsdeps
cat /out/.rsdeps

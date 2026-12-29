#!/bin/bash
set -e
apt-get install -y -qq fakeroot >/dev/null
apt-get build-dep -y -qq --no-install-recommends /src/pve-qemu >/dev/null
mkdir -p /build; cp -a /src/pve-qemu /build/; cd /build/pve-qemu
git config --global --add safe.directory '*'
sed -i "1s/(\([^)]*\))/(\1$SFX)/" debian/changelog
sed -i 's/^\(\t*\)lintian.*/\1true/; s/clean -xdfi/clean -xdff/' Makefile
(cd qemu && meson subprojects download >/dev/null 2>&1) || true
make deb </dev/null
find /build -name "*$SFX*.deb" ! -name '*dbgsym*' -exec cp -v {} /out/ \;

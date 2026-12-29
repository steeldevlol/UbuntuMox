#!/bin/bash
set -e
pkg=$1
apt-get install -y -qq --no-install-recommends fakeroot libperl-dev $2 >/dev/null
[ -d "/build/$pkg" ] || { mkdir -p /build; cp -a "/src/$pkg" /build/; }
cd "/build/$pkg"
ch=$(find . -maxdepth 2 -path '*debian*' -name changelog | head -1)
sed -i "1s/(\([^)]*\))/(\1$SFX)/" "$ch"
sed -i 's/\(dpkg-buildpackage.*-b -us -uc\)/\1 -d/; s/^\(\t*\)lintian.*/\1true/' Makefile
make deb </dev/null
find /build -name "*$SFX*.deb" ! -name '*dbgsym*' -exec cp -v {} /out/ \;

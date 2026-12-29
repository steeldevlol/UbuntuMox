#!/bin/bash
set -e
apt-get install -y -qq --no-install-recommends patchelf binutils >/dev/null
. /scripts/debian.sh
mkdir -p /compat/{debs,root}
cd /compat
wanted=$(for p in $PRIVATE_LIBS; do dpkg-deb -f /out/"$p"_*.deb Pre-Depends Depends; done \
  | sed 's/^[A-Za-z-]*: //' | tr ',|' '\n\n' | awk '{print $1}' | sort -u)
trixie apt-cache depends --recurse --no-recommends --no-suggests --no-conflicts --no-breaks --no-replaces --no-enhances $wanted \
  | grep -E '^(lib|zlib1g$)' | grep -vE ':|-perl$' | sort -u > names
cd debs
trixie apt-get download -qq $(xargs < ../names) 2>/compat/skipped || {
  for p in $(xargs < ../names); do
    trixie apt-get download -qq "$p" 2>/dev/null || true
  done
}
ls ./*.deb | xargs -P 8 -I{} dpkg-deb -x {} /compat/root
python3 /scripts/compat.py /out /compat "$SFX" "$PVE_VERSION" "$PRIVATE_LIBS"

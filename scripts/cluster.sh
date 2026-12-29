#!/bin/bash
set -e
apt-get install -y -qq --no-install-recommends fakeroot libperl-dev asciidoc-base source-highlight xmlto check \
  libcmap-dev libcorosync-common-dev libcpg-dev libdigest-hmac-perl libfuse-dev libglib2.0-dev libqb-dev libquorum-dev \
  librrd-dev librrds-perl libsqlite3-dev libtest-mockmodule-perl libuuid-perl rrdcached sqlite3 libjson-perl \
  libanyevent-perl libwww-perl libnet-ip-perl libnetaddr-ip-perl libcrypt-openssl-rsa-perl libcrypt-openssl-random-perl \
  libnet-ssleay-perl libfilesys-df-perl libauthen-pam-perl libnet-ldap-perl libmime-base32-perl libdevel-cycle-perl \
  libnet-dbus-perl liblinux-inotify2-perl libstring-shellquote-perl libyaml-libyaml-perl libclone-perl >/dev/null
mkdir -p /boot-debs /build; cd /boot-debs
apt-get download -qq libpve-access-control libpve-apiclient-perl libpve-common-perl pve-doc-generator \
  libpve-cluster-perl pve-cluster libproxmox-rs-perl
for d in *.deb; do dpkg-deb -x "$d" /boot-debs/x; done
bash /scripts/perl536.sh /boot-debs/x /src/pve-cluster
cp -a /boot-debs/x/usr/share/. /usr/share/
cp -a /boot-debs/x/usr/bin/asciidoc-pve /usr/bin/
arch=/usr/lib/x86_64-linux-gnu/perl5
ABI=$(perl -MConfig -e 'print "$Config{PERL_REVISION}.$Config{PERL_VERSION}"')
(cd "/boot-debs/x$arch/5.40" && find . -name '*.pm' -exec cp --parents {} "$arch/$ABI/" \;)
cp -a /out/.rsroot/usr/. /usr/
apt-get install -y -qq --no-install-recommends $(tr ',' '\n' < /out/.rsdeps | awk '$1 ~ /^lib/ {print $1}') >/dev/null
cp -a /src/pve-cluster /build/
if ! pkg-config --atleast-version=2.76 glib-2.0; then
  grep -rl g_string_free_and_steal /build/pve-cluster/src | xargs sed -i -E 's/g_string_free_and_steal\((\w+)\)/g_string_free(\1, FALSE)/'
fi
make -C /build/pve-cluster/src/PVE IPCC.so
install -Dm644 /build/pve-cluster/src/PVE/IPCC.so "$arch/$ABI/auto/PVE/IPCC/IPCC.so"
make -C /build/pve-cluster/src/PVE clean
export DEB_CFLAGS_APPEND=-Wno-error=unused-result
exec bash /scripts/c-package.sh pve-cluster ""

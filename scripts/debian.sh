T=/trixie
K=/usr/share/keyrings

trixie() {
  APT_CONFIG=$T/apt.conf "$@"
}

if [ ! -e $T/apt.conf ]; then
  if [ -n "$DEBIAN_KEYRING_URL" ]; then
    curl -fsS --retry 3 -o /debian-keyring.deb "$DEBIAN_KEYRING_URL"
    echo "$DEBIAN_KEYRING_SHA256  /debian-keyring.deb" | sha256sum -c --quiet
    dpkg -i /debian-keyring.deb >/dev/null
  else
    apt-get install -y -qq --no-install-recommends debian-archive-keyring >/dev/null
  fi
  mkdir -p $T/etc/apt/{apt.conf.d,preferences.d,sources.list.d,trusted.gpg.d} $T/var/lib/apt/lists/partial $T/var/cache/apt/archives/partial $T/var/lib/dpkg
  : > $T/var/lib/dpkg/status
  cat > $T/etc/apt/sources.list <<S
deb [signed-by=$K/debian-archive-keyring.gpg] http://deb.debian.org/debian trixie main
deb [signed-by=$K/debian-archive-keyring.gpg] http://deb.debian.org/debian trixie-backports main
deb [signed-by=$K/proxmox-archive-keyring.gpg] http://download.proxmox.com/debian/pve trixie pve-no-subscription
deb [signed-by=$K/proxmox-archive-keyring.gpg] http://download.proxmox.com/debian/devel trixie main
S
  cat > $T/apt.conf <<S
Dir "$T"; Dir::State::status "$T/var/lib/dpkg/status"; APT::Architecture "amd64"; APT::Install-Recommends "false"; APT::Sandbox::User "root";
S
  trixie apt-get update -qq
fi

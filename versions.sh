PVE_VERSION=9.3.1
REV=3
KEYRING_URL=https://enterprise.proxmox.com/debian/proxmox-archive-keyring-trixie.gpg
KEYRING_SHA256=136673be77aba35dcce385b28737689ad64fd785a797e57897589aed08db6e45
RUST=1.97

SOURCES="
pve-cluster ba87ffa
librados2-perl a9f0d56
vncterm 5d5fc5a
proxmox-perl-rs ce97168
pve-qemu ce51aa7
"

PATCHED="
libpve-cluster-api-perl=9.1.18
libpve-rs-perl=0.16.9
lxc-pve=7.0.0-3
pve-container=6.1.30
pve-firewall=6.0.9
pve-manager=9.3.1
"

COMPILED="
libpve-cluster-perl=9.1.18
libpve-notify-perl=9.1.18
librados2-perl=1.5.1
pve-cluster=9.1.18
pve-qemu-kvm=11.1.3-7
vncterm=1.9.3
"

UNMODIFIED="
fonts-font-logos=1.0.1-3
ifupdown2=3.3.0-1+pmx14
libjs-extjs=7.0.0-9
libjs-qrcodejs=1.20230525-pve1
libproxmox-acme-perl=1.7.3
libproxmox-acme-plugins=1.7.3
libproxmox-backup-qemu0=2.0.4
libproxmox-rs-perl=0.4.4
libpve-access-control=9.2.6
libpve-apiclient-perl=3.4.3
libpve-common-perl=9.2.16
libpve-guest-common-perl=6.0.16
libpve-http-server-perl=6.0.7
libpve-network-api-perl=1.6.16
libpve-network-perl=1.6.16
libpve-storage-perl=9.1.26
libtpms0=0.10.2+pve1
novnc-pve=1.7.0-3
proxmox-backup-client=4.2.16-2
proxmox-backup-file-restore=4.2.16-2
proxmox-enterprise-support-keyring=1.2
proxmox-firewall-data=0.1
proxmox-mail-forward=1.2.1
proxmox-mini-journalreader=1.7
proxmox-termproxy=2.1.0
proxmox-websocket-tunnel=1.0.0
proxmox-widget-toolkit=5.2.24
pve-docs=9.3.1
pve-edk2-firmware-legacy=4.2026.08-1
pve-edk2-firmware-ovmf=4.2026.08-1
pve-ha-manager=5.2.8
pve-i18n=3.12.3
pve-lxc-syscalld=2.0.2
pve-notify-worker=1.2.1
pve-xtermjs=6.0.0-4
pve-yew-mobile-gui=0.8.0
pve-yew-mobile-i18n=3.12.3
qemu-server=9.2.26
spiceterm=3.4.3
swtpm-libs=0.10.2+pve3
swtpm-tools=0.10.2+pve3
swtpm=0.10.2+pve3
"

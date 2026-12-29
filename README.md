# UbuntuMox

Proxmox VE 9.3.1 running natively on Ubuntu 24.04 LTS.

It is not a container and not a nested VM. The Proxmox packages are installed on the Ubuntu host itself, next to whatever is already there. You get the normal web interface, virtual machines and LXC containers, and the host stays Ubuntu:

* `/etc/os-release`, the login screen, the MOTD and neofetch are not changed
* the Ubuntu kernel, GRUB, netplan and your SSH configuration are not changed
* no Ubuntu package is removed
* the web interface runs on port 27841 instead of 8006, or on any port you pick

UbuntuMox is an unofficial project. It is not affiliated with, endorsed by or supported by Proxmox Server Solutions GmbH or Canonical. Do not report problems with it to them.

## Requirements

* Ubuntu 24.04 on amd64, real hardware or a VM with nested virtualization
* root access
* 40 GB of free disk space for the build
* a CPU with virtualization enabled in the BIOS

Try it on a machine you can reinstall first.

## Install

```
git clone https://github.com/steeldevlol/UbuntuMox.git
cd UbuntuMox
sudo ./build.sh
sudo ./install.sh
```

The build takes about 3 minutes on a 128 thread EPYC with a fast connection. Expect much longer on a small machine, most of it is QEMU and Rust.

The installer finds your network interface and address, shows what it is going to do and asks before it changes anything.

Then set a root password if root does not have one, and log in as `root` with the realm "Linux PAM standard authentication":

```
sudo passwd root
```

By default the web interface can only be reached through an SSH tunnel. Run this on your own computer and open https://localhost:27841

```
ssh -L 27841:localhost:27841 YOUR_USER@YOUR_SERVER
```

The browser warns about the certificate because it is self signed.

### Build options

| Option | Meaning |
| --- | --- |
| `--port N` | port of the web interface, default 27841 |
| `--jobs N` | number of parallel compile jobs, default is all CPU threads |
| `--clean` | delete an earlier build and start over |

### Install options

| Option | Meaning |
| --- | --- |
| `--public` | open the web interface to every network |
| `--wan IFACE` | internet interface, default is the one with the default route |
| `--ip ADDRESS` | address of the server, default is the address of that interface |
| `--guest-net A.B.C` | first three parts of the guest network, default 172.31.250 |
| `--yes` | do not ask for confirmation |

If you use `--public`, use a strong password and turn on two factor authentication under Datacenter, Permissions, Two Factor.

## Guest network

Guests use the bridge `vmbr0`, a private network behind NAT. There is no DHCP server on it, so give each guest a static address:

* address: `172.31.250.10/24` up to `172.31.250.254/24`
* gateway: `172.31.250.1`
* DNS server: set one yourself, for example `1.1.1.1`. The "use host settings" default does not work for guests, because Ubuntu uses a local resolver at 127.0.0.53.

## How it works

Proxmox builds its packages for Debian 13. Most of them run on Ubuntu 24.04 as they are. The rest is handled by `build.sh`:

* `pve-cluster`, `librados2-perl`, `vncterm`, `pve-qemu-kvm` and the Rust library behind `libpve-rs-perl` are compiled from the Proxmox sources against Ubuntu's libraries and Perl 5.38
* `pve-manager`, `pve-firewall`, `lxc-pve`, `pve-container` and `libpve-cluster-api-perl` get small patches, all of them in `scripts/repack.py` and `scripts/patch_apt.py`
* `libfuse3-4` comes from Debian 13 and is installed beside Ubuntu's own version
* everything else is the original package from Proxmox

All versions and source commits are pinned in `versions.sh`. The build runs in a clean Ubuntu chroot, and it fails if a patch no longer fits or if installing the result would remove a package.

The Proxmox repository is never added to your system. Packages are installed from a local repository in `/opt/ubuntumox/repo`.

## What the installer changes

* installs the packages and adds `/etc/apt/sources.list.d/ubuntumox.list` and `/etc/apt/preferences.d/ubuntumox`
* adds `/etc/network/interfaces` with the `vmbr0` bridge, your existing interfaces stay with netplan
* adds an entry for the server to `/etc/hosts`
* adds `/etc/ubuntumox.nft` and `ubuntumox-guard.service`, which do the NAT for guests and close ports 25, 111 and 3128 to the network, plus the web interface port without `--public`
* installs postfix for local mail only and disables rpcbind
* loads the `br_netfilter` kernel module at boot

Copies of the files it changes are kept in `/opt/ubuntumox/backup-DATE`. There is no uninstaller.

## Limitations

* Clusters, Ceph and ZFS storage have not been tested
* `pveceph install` and adding repositories in the web interface are blocked, because they would add Debian packages to Ubuntu
* Container checkpoints do not work, Ubuntu 24.04 has no `criu` package
* Do not run `do-release-upgrade` on a server that uses this
* Security updates for Proxmox do not arrive by themselves, see below

## Updating

Ubuntu packages keep updating through apt as usual. For a new Proxmox version, change the versions and commits in `versions.sh`, raise `REV`, build with the same port and run the tests. Then:

```
sudo cp dist/repo/* /opt/ubuntumox/repo/
sudo apt update
sudo apt upgrade
```

## Tests

```
sudo ./build.sh
sudo ./test/run.sh
```

This starts a throwaway Ubuntu VM, installs UbuntuMox in it and checks VMs, UEFI and TPM, containers, networking, snapshots, backup and restore, the web interface, consoles, a reboot and the Proxmox firewall. It also compares the Ubuntu system files before and after. It needs `/dev/kvm` and does not install anything on the host.

## License

AGPL-3.0, see `LICENSE`. Proxmox VE is made by Proxmox Server Solutions GmbH and is also licensed under the AGPL-3.0. Its sources are at https://git.proxmox.com. QEMU, LXC and the other components have their own licenses.

This repository contains no Proxmox packages. The build downloads them from Proxmox.

Proxmox is a registered trademark of Proxmox Server Solutions GmbH. Ubuntu is a registered trademark of Canonical Ltd.

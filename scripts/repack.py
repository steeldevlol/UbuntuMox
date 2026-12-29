#!/usr/bin/env python3
import glob
import hashlib
import os
import re
import shutil
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.dont_write_bytecode = True
import patch_apt

ORIG, OUT, WORK, PORT, SFX = sys.argv[1:6]
PVE = '/usr/share/perl5/PVE'
CLUSTER_ONLY = " if -e '/etc/pve/corosync.conf';"


def read(path):
    with open(path) as f:
        return f.read()


def write(path, text):
    with open(path, 'w') as f:
        f.write(text)


def sub(path, old, new, count=1):
    text = read(path)
    found = text.count(old)
    if found != count:
        sys.exit(f'{path}: expected {count}x {old!r}, found {found}')
    write(path, text.replace(old, new))


def one(directory, name):
    found = glob.glob(f'{directory}/{name}_*.deb')
    if len(found) != 1:
        sys.exit(f'{name}: expected one package, found {found}')
    return found[0]


def md5sums(d):
    lines = []
    for root, _, files in os.walk(d):
        if root.startswith(d + '/DEBIAN'):
            continue
        for name in sorted(files):
            path = os.path.join(root, name)
            if os.path.islink(path):
                continue
            with open(path, 'rb') as f:
                lines.append(f'{hashlib.md5(f.read()).hexdigest()}  {path[len(d) + 1:]}\n')
    write(d + '/DEBIAN/md5sums', ''.join(lines))


def pack(deb, patch, bump=True):
    name = os.path.basename(deb).split('_')[0]
    d = f'{WORK}/{name}'
    shutil.rmtree(d, ignore_errors=True)
    subprocess.check_call(['dpkg-deb', '-R', deb, d])
    patch(d)
    if bump:
        control = d + '/DEBIAN/control'
        write(control, re.sub(r'(?m)^Version: (.*)$', lambda m: f'Version: {m[1]}{SFX}', read(control)))
    md5sums(d)
    subprocess.check_call(['dpkg-deb', '-Zzstd', '-b', d, OUT if bump else deb], stdout=subprocess.DEVNULL)
    print('  patched', name)


def pve_manager(d):
    sub(d + PVE + '/Service/pveproxy.pm', 'create_reusable_socket(8006,', f'create_reusable_socket({PORT},')
    for f in ('BulkAction/Guest.pm', 'Ceph.pm', 'MetricServer.pm'):
        sub(f'{d}{PVE}/API2/Cluster/{f}', 'port => 8006,', f'port => {PORT},')
    apt = d + PVE + '/API2/APT.pm'
    write(apt, patch_apt.apt(read(apt)))
    anchor = '        my $cephver = $param->{version}\n'
    refuse = "UbuntuMox: refusing to add Proxmox's Debian Ceph repository, it would break this Ubuntu system."
    sub(d + PVE + '/CLI/pveceph.pm', anchor, f'        die "{refuse}\\n";\n\n' + anchor)
    write(d + '/usr/bin/pvebanner', '#!/bin/sh\nexit 0\n')
    os.remove(d + '/etc/apt/sources.list.d/pve-enterprise.sources')
    sub(d + '/DEBIAN/conffiles', '/etc/apt/sources.list.d/pve-enterprise.sources\n', '')


def pve_firewall(d):
    sub(d + PVE + '/Firewall.pm', '--dport 8006', f'--dport {PORT}', 2)


def lxc_pve(d):
    sub(d + '/DEBIAN/control', 'criu (>= 1.5.2-1), ', '')


def pve_container(d):
    sub(d + PVE + '/LXC.pm', '\nuse warnings;\n', "\nuse warnings;\nno warnings 'experimental::for_list';\n")


def pve_rs(d):
    shutil.rmtree(d + '/usr/lib')
    shutil.rmtree(d + '/usr/share/perl5')
    subprocess.check_call(['cp', '-a', OUT + '/.rsroot/usr/.', d + '/usr/'])
    control = d + '/DEBIAN/control'
    sub(control, 'perl (>= 5.40.1-6+deb13u1), perlapi-5.40.1, libapt-pkg7.0 (>= 1.9~)',
        'perl (>= 5.38.2), perlapi-5.38.2, libapt-pkg6.0t64')
    sub(control, 'libgmp10 (>= 2:6.3.0+dfsg)', 'libgmp10')


def cluster_api(d):
    path = d + PVE + '/Cluster/Setup.pm'
    text = read(path)
    local_files = text.index('sub generate_local_files')
    update_certs = text.index('sub updatecerts_and_ssh')
    calls = (
        ('ssh_merge_keys()', update_certs),
        ('setup_ssh_keys()', update_certs),
        ('setup_rootsshconfig()', local_files),
    )
    for call, start in calls:
        if text[start:].count(call + ';') != 1:
            sys.exit(f'{path}: {call} moved')
        text = text[:start] + text[start:].replace(call + ';', call + CLUSTER_ONLY)
    write(path, text)


def vncterm(d):
    control = d + '/DEBIAN/control'
    write(control, re.sub(r'libjpeg62-turbo( \([^)]*\))?', 'libjpeg-turbo8', read(control)))


pack(one(ORIG, 'pve-manager'), pve_manager)
pack(one(ORIG, 'pve-firewall'), pve_firewall)
pack(one(ORIG, 'lxc-pve'), lxc_pve)
pack(one(ORIG, 'pve-container'), pve_container)
pack(one(ORIG, 'libpve-rs-perl'), pve_rs)
pack(one(OUT, 'libpve-cluster-api-perl'), cluster_api, bump=False)
pack(one(OUT, 'vncterm'), vncterm, bump=False)

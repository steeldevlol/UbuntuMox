#!/usr/bin/env python3
import glob
import hashlib
import os
import re
import shutil
import subprocess
import sys

OUT, WORK, SFX, PVE_VERSION, NAMES = sys.argv[1:6]
NAMES = NAMES.split()
MULTIARCH = '/usr/lib/x86_64-linux-gnu'
PRIVATE = MULTIARCH + '/ubuntumox'
LOADER = 'ld-linux-x86-64.so.2'
RUNTIME = 'ubuntumox-libs'
SKIP = ('proxmox-restore-daemon', 'init.lxc.static')
LOOP = 'for my ($restricted_key, $required_priv) ($options_with_restricted_read->%*) {'
LOOP_NEW = 'for my $restricted_key (keys $options_with_restricted_read->%*) { ' \
    'my $required_priv = $options_with_restricted_read->{$restricted_key};'


def run(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout


def read(path):
    with open(path) as f:
        return f.read()


def write(path, text):
    with open(path, 'w') as f:
        f.write(text)


def files(d):
    for root, _, names in os.walk(d):
        for name in sorted(names):
            path = os.path.join(root, name)
            if not os.path.islink(path) and not root.startswith(d + '/DEBIAN'):
                yield path


def is_elf(path):
    with open(path, 'rb') as f:
        return f.read(4) == b'\x7fELF'


def needed(path):
    return re.findall(r'\(NEEDED\).*\[(.*)\]', run('readelf', '-dW', path))


def has_loader(path):
    return 'INTERP' in run('readelf', '-lW', path)


def md5sums(d):
    lines = []
    for path in files(d):
        with open(path, 'rb') as f:
            lines.append(f'{hashlib.md5(f.read()).hexdigest()}  {path[len(d) + 1:]}\n')
    write(d + '/DEBIAN/md5sums', ''.join(lines))


def find_libraries():
    found = {}
    for path in sorted(glob.glob(f'{WORK}/root/**/*.so*', recursive=True), key=lambda p: (p.count('/'), p)):
        if os.path.exists(path):
            found.setdefault(os.path.basename(path), path)
    return found


def patch_text(d):
    changed = bool(run('bash', '/scripts/perl536.sh', d))
    for path in files(d):
        try:
            text = read(path)
        except UnicodeDecodeError:
            continue
        new = text.replace(LOOP, LOOP_NEW)
        if '/etc/apparmor.d/' in path:
            new = re.sub(r'(?m)^[ \t]*(allow )?(userns|mqueue|io_uring),\n', '', new)
        else:
            new = re.sub(r'(?m)^ *\$raw \.= "lxc\.apparmor\.raw = allow (mqueue|userns),\\n";$', '', new)
        if new != text:
            write(path, new)
            changed = True
    return changed


def patch_programs(d):
    libs = set()
    for path in files(d):
        if os.path.basename(path) in SKIP or not is_elf(path):
            continue
        libs.update(needed(path))
        old = run('patchelf', '--print-rpath', path).strip()
        rpath = ':'.join([PRIVATE] + ([old] if old else []))
        if has_loader(path):
            run('patchelf', '--set-interpreter', f'{PRIVATE}/{LOADER}', path)
        run('patchelf', '--force-rpath', '--set-rpath', rpath, path)
    return libs


def field(control, name):
    match = re.search(rf'(?m)^{name}: (.*)$', control)
    return match[1] if match else ''


def main():
    debs = {os.path.basename(p).split('_')[0]: p for p in glob.glob(OUT + '/*.deb')}
    missing = [n for n in NAMES if n not in debs]
    if missing:
        sys.exit(f'packages not found: {missing}')

    available = find_libraries()
    unpacked, bumped, wanted = {}, set(), set()
    os.makedirs(WORK + '/pkg')
    for name, deb in sorted(debs.items()):
        d = f'{WORK}/pkg/{name}'
        subprocess.check_call(['dpkg-deb', '-R', deb, d])
        changed = patch_text(d)
        if name in NAMES:
            wanted |= patch_programs(d)
            changed = True
        if changed and SFX not in field(read(d + '/DEBIAN/control'), 'Version'):
            bumped.add(name)
        if changed:
            unpacked[name] = d

    own = {os.path.basename(p) for d in unpacked.values() for p in glob.glob(f'{d}/usr/lib/**/*.so*', recursive=True)}
    runtime = f'{WORK}/pkg/{RUNTIME}'
    os.makedirs(runtime + '/DEBIAN')
    os.makedirs(runtime + PRIVATE)
    queue, copied, packages = list(wanted | {LOADER}), set(), set()
    while queue:
        lib = queue.pop()
        if lib in copied or lib in own:
            continue
        if lib not in available:
            sys.exit(f'no private copy of {lib}')
        copied.add(lib)
        target = f'{runtime}{PRIVATE}/{lib}'
        shutil.copy(os.path.realpath(available[lib]), target)
        os.chmod(target, 0o755 if lib == LOADER else 0o644)
        queue += needed(target)
        if lib != LOADER and not lib.startswith('libc.so'):
            run('patchelf', '--force-rpath', '--set-rpath', PRIVATE, target)

    owners = {}
    for deb in glob.glob(WORK + '/debs/*.deb'):
        package = os.path.basename(deb).split('_')[0]
        for line in run('dpkg-deb', '-c', deb).splitlines():
            owners.setdefault(os.path.basename(line.split(' -> ')[0].split()[-1]), package)
    for lib in copied:
        packages.add(owners[lib])
    for package in sorted(packages):
        source = f'{WORK}/root/usr/share/doc/{package}/copyright'
        if os.path.exists(source):
            target = f'{runtime}/usr/share/doc/{RUNTIME}/{package}'
            os.makedirs(target)
            shutil.copy(source, target)
    write(runtime + '/DEBIAN/control', f'''Package: {RUNTIME}
Version: {PVE_VERSION}{SFX}
Architecture: amd64
Maintainer: UbuntuMox <root@localhost>
Section: libs
Priority: optional
Description: Private Debian libraries for Proxmox VE programs
''')
    md5sums(runtime)
    subprocess.check_call(['dpkg-deb', '--root-owner-group', '-Zzstd', '-b', runtime, OUT], stdout=subprocess.DEVNULL)

    for name, d in unpacked.items():
        control = read(d + '/DEBIAN/control')
        if name in NAMES:
            for key in ('Pre-Depends', 'Depends'):
                deps = [dep for dep in field(control, key).split(', ') if dep and dep.split()[0] not in packages]
                if key == 'Depends':
                    deps.append(f'{RUNTIME} (= {PVE_VERSION}{SFX})')
                value = f'{key}: {", ".join(deps)}\n' if deps else ''
                control = re.sub(rf'(?m)^{key}: .*\n', lambda m: value, control)
            if not field(control, 'Depends'):
                control = control.rstrip('\n') + f'\nDepends: {RUNTIME} (= {PVE_VERSION}{SFX})\n'
        for other in bumped:
            control = re.sub(rf'((?:^|[ ,]){re.escape(other)} \(= [^)]*)\)', lambda m: f'{m[1]}{SFX})', control)
        if name in bumped:
            control = re.sub(r'(?m)^Version: (.*)$', lambda m: f'Version: {m[1]}{SFX}', control)
        write(d + '/DEBIAN/control', control)
        md5sums(d)
        os.remove(debs[name])
        subprocess.check_call(['dpkg-deb', '-Zzstd', '-b', d, OUT], stdout=subprocess.DEVNULL)
        print('  adapted', name)
    print(f'  {len(copied)} private libraries from {len(packages)} Debian packages')


main()

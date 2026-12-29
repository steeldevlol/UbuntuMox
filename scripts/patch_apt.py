import re
HELPER = r'''
my $ubuntu_port_msg = "This is Ubuntu: adding Proxmox's Debian repositories would break the system."
    . " Manage package sources in /etc/apt instead.\n";

my sub ubuntu_repositories {
    my ($files, $errors, $infos, $all) = ([], [], [], '');
    for my $path ('/etc/apt/sources.list', sort glob('/etc/apt/sources.list.d/*')) {
        my ($type) = $path =~ m/\.(list|sources)$/ or next;
        next if !-f $path;
        my $raw = eval { PVE::Tools::file_get_contents($path) };
        if (my $err = $@) { chomp $err; push @$errors, { path => $path, error => $err }; next; }
        $all .= "$path\0$raw\0";
        my $repos = [];
        if ($type eq 'list') {
            for my $line (split(/\n/, $raw)) {
                next if $line !~ m/^\s*(#?)\s*(deb|deb-src)\s+(?:\[([^\]]*)\]\s+)?(\S+:\S+)\s+(\S+)\s*([^#]*)/;
                my ($off, $t, $opts, $uri, $suite, $comps) = ($1, $2, $3, $4, $5, $6);
                push @$repos, {
                    Types => [$t], URIs => [$uri], Suites => [$suite],
                    Components => [split(' ', $comps // '')],
                    Options => [map { my ($k, $v) = split(/=/, $_, 2); { Key => $k, Values => [split(/,/, $v // '')] } } split(' ', $opts // '')],
                    FileType => $type, Enabled => $off ? 0 : 1,
                };
            }
        } else {
            for my $stanza (split(/\n[ \t]*\n/, $raw)) {
                my ($d, $key) = ({}, undef);
                for my $line (grep { !m/^#/ } split(/\n/, $stanza)) {
                    if ($line =~ m/^([A-Za-z0-9-]+):\s*(.*)$/) { $key = $1; $d->{$key} = $2; }
                    elsif (defined($key) && $line =~ m/^\s+(.*)$/) { $d->{$key} .= " $1"; }
                }
                next if !$d->{Types} || !$d->{URIs};
                push @$repos, {
                    (map { $_ => [split(' ', $d->{$_} // '')] } qw(Types URIs Suites Components)),
                    Options => [map { { Key => $_, Values => [split(' ', $d->{$_})] } } grep { !m/^(Types|URIs|Suites|Components|Enabled)$/ } sort keys %$d],
                    FileType => $type, Enabled => ($d->{Enabled} // 'yes') =~ m/^\s*(no|false|0|off|without|disable)\s*$/i ? 0 : 1,
                };
            }
        }
        next if !@$repos;
        for my $i (0 .. $#$repos) {
            my $uri = $repos->[$i]->{URIs}->[0] // '';
            my $origin = $uri =~ m!/opt/ubuntumox/! ? 'Proxmox VE (UbuntuMox, local)' : $uri =~ m/ubuntu/ ? 'Ubuntu' : 'Other';
            push @$infos, { path => $path, index => "$i", kind => 'origin', message => $origin };
        }
        push @$files, { path => $path, 'file-type' => $type, repositories => $repos, digest => [unpack('C*', Digest::SHA::sha256($raw))] };
    }
    return { files => $files, errors => $errors, infos => $infos, digest => Digest::SHA::sha256_hex($all), 'standard-repos' => [] };
}
'''
def apt(s):
    def one(a,b):
        nonlocal s; assert s.count(a)==1,(a,s.count(a)); s=s.replace(a,b)
    one('use Proxmox::RS::APT::Repositories;\n','use Digest::SHA;\n')
    one('return Proxmox::RS::APT::Repositories::repositories("pve");','return ubuntu_repositories();')
    s,n=re.subn(r'Proxmox::RS::APT::Repositories::add_repository\(.*?\);','die $ubuntu_port_msg;',s,flags=re.S); assert n==1
    s,n=re.subn(r'Proxmox::RS::APT::Repositories::change_repository\(.*?\);','die $ubuntu_port_msg;',s,flags=re.S); assert n==1
    one('use base qw(PVE::RESTHandler);\n','use base qw(PVE::RESTHandler);\n'+HELPER)
    return s

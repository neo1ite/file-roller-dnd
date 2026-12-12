package FrDnd::Source;
# FrDnd::Source - Ubuntu source packages: which versions exist (apt), download one from Launchpad, check every file
# against the SHA-256 sums of its .dsc, unpack with dpkg-source.
use strict;
use warnings;
use utf8;
use Exporter qw(import);
use File::Path qw(make_path);
use HTTP::Tiny;
# JSON: the XS module when it is there (faster), the core one otherwise - the replies are small either way
my $JSON = eval { require JSON::XS; JSON::XS->new } || do { require JSON::PP; JSON::PP->new };
use Digest::SHA;

our $VERSION = '1.0.0';
our @EXPORT_OK = qw(apt_versions newest_upstream installed_version compare_versions fetch_source);

my $LP = 'https://api.launchpad.net/devel/ubuntu/+archive/primary';

# Version comparison as dpkg does it: -1, 0, 1.
sub compare_versions {
	my ($x, $y) = @_;

	return 0 if $x eq $y;
	return system('dpkg', '--compare-versions', $x, 'lt', $y) == 0 ? -1 : 1;
}

# Versions of a binary package the configured apt sources offer (apt-cache madison), newest first.
sub apt_versions {
	my ($pkg) = @_;
	my %seen;
	my @v = grep { !$seen{$_}++ } map { (split /\s*\|\s*/)[1] // () } `apt-cache madison '$pkg' 2>/dev/null`;

	return sort { compare_versions($b, $a) } @v;
}

# The newest version from Ubuntu itself - not one of ours (+dndN).
sub newest_upstream {
	my ($pkg) = @_;
	my ($v) = grep { !/\+dnd\d+$/ } apt_versions($pkg);

	return $v;
}

sub installed_version {
	my ($pkg) = @_;
	my $v = `dpkg-query -W -f='\${Version}' '$pkg' 2>/dev/null`;

	return length $v ? $v : undef;
}

# fetch_source(source package, version, directory) -> (path of the unpacked tree) or dies with a reason.
# The .dsc comes from Launchpad over HTTPS; the other files must match its Checksums-Sha256.
sub fetch_source {
	my ($src, $ver, $dir) = @_;
	my $http = HTTP::Tiny->new(timeout => 120, verify_SSL => 1, agent => "file-roller-dnd/$VERSION");

	make_path($dir);
	(my $qver = $ver) =~ s{([^A-Za-z0-9._~-])}{sprintf "%%%02X", ord $1}ge;    # "+" in Ubuntu versions
	my $q = "$LP?ws.op=getPublishedSources&source_name=$src&version=$qver&exact_match=true";
	my $r = $http->get($q);
	$r->{success} or die "Launchpad: $r->{status} $r->{reason} ($q)\n";
	my ($entry) = @{ $JSON->decode($r->{content})->{entries} // [] };
	$entry or die "Launchpad has no source $src $ver\n";
	$r = $http->get("$entry->{self_link}?ws.op=sourceFileUrls");
	$r->{success} or die "Launchpad: $r->{status} $r->{reason} (file list of $src $ver)\n";
	my @urls = @{ $JSON->decode($r->{content}) };
	my ($dsc_url) = grep { /\.dsc$/ } @urls;
	$dsc_url or die "no .dsc among the files of $src $ver\n";

	my %file;
	for my $u (@urls) {
		(my $name = $u) =~ s{.*/}{};
		$name =~ s/%7E/~/gi;
		$r = $http->mirror($u, "$dir/$name");
		$r->{success} or die "download $u: $r->{status} $r->{reason}\n";
		$file{$name} = "$dir/$name";
	}
	(my $dsc = $dsc_url) =~ s{.*/}{};
	$dsc =~ s/%7E/~/gi;
	open my $fh, '<', $file{$dsc} or die "$file{$dsc}: $!\n";
	my $in = 0;
	my %want;
	while (<$fh>) {
		if (/^Checksums-Sha256:/) { $in = 1; next }
		last if $in && /^\S/;
		$want{$3} = $1 if $in && /^\s+([0-9a-f]{64})\s+(\d+)\s+(\S+)/;
	}
	close $fh;
	%want or die "$dsc has no Checksums-Sha256\n";
	for my $name (sort keys %want) {
		$file{$name} or die "$name is listed in $dsc but was not downloaded\n";
		my $got = Digest::SHA->new(256)->addfile($file{$name})->hexdigest;
		$got eq $want{$name} or die "SHA-256 of $name: $got, $dsc says $want{$name}\n";
	}

	(my $upver = $ver) =~ s/^\d+://;
	$upver =~ s/-[^-]+$//;
	my $tree = "$dir/$src-$upver";
	system("rm -rf '$tree'") == 0 or die "cannot clean $tree\n";
	system('sh', '-c', "cd '$dir' && dpkg-source -x '$dsc' >/dev/null 2>&1") == 0 or die "dpkg-source -x $dsc failed\n";
	-d $tree or die "no $tree after unpacking\n";

	return $tree;
}

1;

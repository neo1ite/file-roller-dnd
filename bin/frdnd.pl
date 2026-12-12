#!/usr/bin/perl
# frdnd.pl - build Ubuntu's File Roller and GVFS with the file-roller-dnd patches, and keep them rebuilt when Ubuntu
# updates these packages. Help: frdnd.pl --help
use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::RealBin/../lib";
use Getopt::Long qw(:config no_ignore_case bundling);
use Pod::Usage;
use File::Path qw(make_path);
use File::Basename qw(basename);
use Time::HiRes qw(time);
use FrDnd::Source qw(newest_upstream installed_version compare_versions fetch_source);
use FrDnd::Build qw(diff_report apply_patches missing_build_deps add_changelog build_debs);
use FrDnd::Notify qw(notify);

our $VERSION = '1.0.0';

# Source packages we patch: the patches, the changelog text, the binary package that shows the installed version.
my %PKG = (
	'file-roller' => { bin => 'file-roller', text => 'Drag files out of the archive into the file manager again, extracting on drop through the GVFS archive backend (dnd-gvfs.patch; upstream issue #4).' },
	'gvfs'        => { bin => 'gvfs-backends', text => 'Archive backend: libarchive seek callback, so 7z archives mount (archive-seek-callback.patch).' },
);

my %o = (
	workdir => $ENV{FRDND_WORKDIR} // ($ENV{XDG_DATA_HOME} // "$ENV{HOME}/.local/share") . '/file-roller-dnd',
	telegram => $ENV{FRDND_TELEGRAM} // ($ENV{XDG_CONFIG_HOME} // "$ENV{HOME}/.config") . '/file-roller-dnd/telegram.conf',
	jobs => 8,
);
GetOptions(\%o, 'workdir|w=s', 'telegram=s', 'version=s', 'jobs|j=i', 'quiet|q', 'help|h', 'usage', 'version-info|V')
	or pod2usage(-exitval => 2, -verbose => 99, -sections => [qw(SYNOPSIS)], -output => \*STDERR);
pod2usage(-exitval => 0, -verbose => 2, -noperldoc => 1) if $o{help};
pod2usage(-exitval => 0, -verbose => 99, -sections => [qw(SYNOPSIS)]) if $o{usage};
if ($o{'version-info'}) {
	print "frdnd.pl (file-roller-dnd) $VERSION\nThis is free software, GNU GPL version 2 or later.\n";
	exit 0;
}
my $cmd = shift // pod2usage(-exitval => 2, -verbose => 99, -sections => [qw(SYNOPSIS)], -output => \*STDERR);

my $t0 = time;
my $rc = $cmd eq 'status' ? cmd_status()
	: $cmd eq 'build' ? cmd_build(shift // usage_error('build: which package? ' . join(', ', sort keys %PKG)), $o{version})
	: $cmd eq 'watch' ? cmd_watch()
	: usage_error("unknown command: $cmd");
printf "%9.6f  total\n", time - $t0 unless $o{quiet};
exit $rc;

sub usage_error { print STDERR "frdnd.pl: $_[0]\n"; pod2usage(-exitval => 2, -verbose => 99, -sections => [qw(SYNOPSIS)], -output => \*STDERR) }

sub patches_of { my ($src) = @_; return sort glob "$FindBin::RealBin/../patches/$src/*.patch" }

sub state_file { return "$o{workdir}/state.tsv" }

# state: source package -> version of the last build (the tree kept for the next diff)
sub read_state {
	my %s;
	open my $h, '<', state_file() or return %s;
	while (<$h>) { chomp; my ($k, $v) = split /\t/; $s{$k} = $v if defined $v }
	close $h;

	return %s;
}

sub write_state {
	my (%s) = @_;
	make_path($o{workdir});
	open my $h, '>', state_file() . '.new' or die state_file() . ": $!\n";
	print {$h} "$_\t$s{$_}\n" for sort keys %s;
	close $h;
	rename state_file() . '.new', state_file() or die state_file() . ": $!\n";

	return;
}

sub cmd_status {
	my %s = read_state();
	for my $src (sort keys %PKG) {
		my ($inst, $up) = (installed_version($PKG{$src}{bin}), newest_upstream($PKG{$src}{bin}));
		printf "%-12s installed %-34s Ubuntu %-30s built %s\n", $src, $inst // '-', $up // '-', $s{$src} // '-';
	}

	return 0;
}

# build: download Ubuntu's source of the version, report what changed against the last built one, put our patches
# on top, build. Returns 0, or dies with what to do.
sub build_one {
	my ($src, $ver) = @_;
	my %s = read_state();
	my $dir = "$o{workdir}/$src/$ver";
	my $t = time;
	my $tree = fetch_source($src, $ver, $dir);
	printf "%9.6f  %s %s: source downloaded, SHA-256 checked, unpacked\n", time - $t, $src, $ver unless $o{quiet};

	my $prev = $s{$src} ? (glob "$o{workdir}/$src/$s{$src}/$src-*")[0] : undef;
	my $summary = diff_report($prev, $tree, "$dir/changes.txt");
	my @patches = patches_of($src) or die "no patches for $src in patches/$src/\n";
	apply_patches($tree, @patches);
	my @missing = missing_build_deps($tree);
	@missing and die "build dependencies missing: sudo apt install " . join(' ', @missing) . "\n";
	my $new = add_changelog($tree, $PKG{$src}{text});
	$t = time;
	my @debs = build_debs($tree, "$dir/build.log", $o{jobs});
	printf "%9.6f  %s %s built: %d packages\n", time - $t, $src, $new, scalar @debs unless $o{quiet};
	$s{$src} = $ver;
	write_state(%s);

	# install only what is installed now: their versions must stay in step
	my @inst = grep { my $n = basename($_) =~ s/_.*//r; defined installed_version($n) } @debs;

	return ($new, $summary, "$dir/changes.txt", @inst);
}

sub install_cmd { return 'sudo apt install ' . join(' ', map { "'$_'" } @_) }

sub cmd_build {
	my ($src, $ver) = @_;
	$PKG{$src} or usage_error("build: unknown package $src (" . join(', ', sort keys %PKG) . ')');
	$ver //= newest_upstream($PKG{$src}{bin}) // die "apt knows no version of $PKG{$src}{bin}\n";
	my ($new, $summary, $report, @inst) = build_one($src, $ver);
	print "$src $new: $summary\nread first: $report\ninstall: ", install_cmd(@inst), "\n";

	return 0;
}

# watch (timer): a new Ubuntu version of a patched package -> build it and send the report and the install command.
# A failure (patch no longer applies, missing build dependencies) is sent too: that is the moment to act.
sub cmd_watch {
	my %s = read_state();
	my $rc = 0;
	for my $src (sort keys %PKG) {
		my $up = newest_upstream($PKG{$src}{bin}) // next;
		next if $s{$src} && compare_versions($up, $s{$src}) <= 0;
		my ($ok, @r) = eval { (1, build_one($src, $up)) };
		my $text = $ok
			? "file-roller-dnd: Ubuntu updated $src to $up - rebuilt with our patches as $r[0].\n$r[1].\nRead before installing: $r[2]\nInstall:\n" . install_cmd(@r[3 .. $#r])
			: "file-roller-dnd: Ubuntu updated $src to $up - rebuild failed: $@";
		$rc = 1 unless $ok;
		my ($sent, $why) = notify($o{telegram}, $text);
		print $text, ($sent ? "\n(sent to Telegram)\n" : "\n(not sent: $why)\n");
	}

	return $rc;
}

__END__

=encoding utf8

=head1 NAME

frdnd.pl - build File Roller and GVFS for Ubuntu with the file-roller-dnd patches, and rebuild them on Ubuntu updates

=head1 SYNOPSIS

frdnd.pl [--workdir DIR] [--telegram FILE] [--jobs N] status | build file-roller|gvfs [--version V] | watch

=head1 DESCRIPTION

B<status> - installed, newest Ubuntu and last built versions of each patched package.

B<build> PACKAGE - downloads Ubuntu's source of the newest version apt offers (or B<--version>) from Launchpad, checks
every file against the SHA-256 sums of the .dsc, writes F<changes.txt> (Ubuntu's new changelog entries and the full
diff against the last built version - read it before installing), adds the patches from F<patches/PACKAGE/> and a
changelog entry (version + C<+dnd1>), builds the binary packages and prints the install command for those of them that
are installed now.

B<watch> - for a timer: a package Ubuntu updated since the last build is built as above, and the result (or the reason
it failed: a patch that no longer applies, missing build dependencies) is sent to Telegram.

=head1 OPTIONS

=over

=item B<--workdir>, B<-w> DIR

Sources, builds and F<state.tsv> (default: F<~/.local/share/file-roller-dnd>, or C<FRDND_WORKDIR>).

=item B<--telegram> FILE

Bot settings, C<token = ...> and C<chat_id = ...>, mode 0600 (default: F<~/.config/file-roller-dnd/telegram.conf>, or
C<FRDND_TELEGRAM>).

=item B<--version> V

B<build>: this version instead of the newest.

=item B<--jobs>, B<-j> N

Parallel build jobs (default 8).

=item B<--help>, B<-h>; B<--usage>; B<--version-info>, B<-V>

=back

=head1 EXIT STATUS

0 - done; 1 - a build failed (watch); 2 - wrong usage; other - error (the message says what to do).

=head1 REQUIREMENTS

Ubuntu with dpkg-dev, devscripts, quilt; the build dependencies of the package (the error names the missing ones).

=head1 LICENSE

GNU GPL version 2 or later, as File Roller and GVFS.

=cut

package FrDnd::Build;
# FrDnd::Build - what changed in a new Ubuntu source against the last version we checked, our patch on top of it,
# a changelog entry (version + "+dndN") and the binary packages (dpkg-buildpackage -b).
use strict;
use warnings;
use utf8;
use Exporter qw(import);
use File::Basename qw(basename);
use File::Copy qw(copy);
use POSIX qw(strftime setlocale LC_TIME);
use Text::Wrap qw(wrap $columns);

our $VERSION = '1.0.0';
our @EXPORT_OK = qw(diff_report apply_patches missing_build_deps add_changelog build_debs);

sub slurp { my ($f) = @_; open my $h, '<', $f or return; local $/; my $t = <$h>; close $h; return $t }

# diff_report(old tree or undef, new tree, report file) -> one-line summary. The report has Ubuntu's new changelog
# entries first (what they say they changed: CVE fixes and so on), then the full diff of the trees - what a person
# reads before the new version is built and installed.
sub diff_report {
	my ($old, $new, $file) = @_;
	my $log = slurp("$new/debian/changelog") // q{};
	my $old_ver = $old && (slurp("$old/debian/changelog") // q{}) =~ /^\S+ \(([^)]+)\)/ ? $1 : undef;
	my $entries = q{};

	for my $e (split /(?=^\S+ \([^)]+\) )/m, $log) {
		last if defined $old_ver && $e =~ /^\S+ \(\Q$old_ver\E\)/;
		$entries .= $e;
		last unless defined $old_ver;    # no previous version: the newest entry is enough
	}
	my $diff = $old ? scalar `diff -ruN --exclude=.pc --exclude=.git '$old' '$new' 2>/dev/null` : q{};
	my $files = () = $diff =~ /^diff -ruN /mg;
	my ($plus, $minus) = (scalar(() = $diff =~ /^\+(?!\+\+)/mg), scalar(() = $diff =~ /^-(?!--)/mg));

	open my $h, '>', $file or die "$file: $!\n";
	print {$h} "# Ubuntu changelog since ", $old_ver // 'nothing checked before', "\n\n$entries\n";
	print {$h} $old ? "# Diff $old -> $new: $files files, +$plus -$minus lines\n\n$diff" : "# No checked version to compare with: read the whole source.\n";
	close $h;

	return $old ? sprintf('%d files changed, +%d -%d lines since %s', $files, $plus, $minus, $old_ver // basename($old))
		: 'first version: no diff, read the whole source';
}

# Our patches for this source package: copied into debian/patches and listed last in the series, after a dry run
# against the tree as Ubuntu ships it (their patches applied). Dies naming the patch that does not apply.
sub apply_patches {
	my ($tree, @patches) = @_;

	-f "$tree/debian/patches/series" or die "$tree: no debian/patches/series (not a 3.0 (quilt) source?)\n";
	system('sh', '-c', "cd '$tree' && QUILT_PATCHES=debian/patches quilt push -a >/dev/null 2>&1 </dev/null; true");
	for my $p (@patches) {
		my $name = basename($p);
		system('sh', '-c', "cd '$tree' && patch -p1 --dry-run --silent < '$p' >/dev/null 2>&1") == 0
			or die "$name does not apply to $tree: the code it changes moved - the patch needs updating\n";
		copy($p, "$tree/debian/patches/$name") or die "copy $p: $!\n";
		my $series = slurp("$tree/debian/patches/series");
		if ($series !~ /^\Q$name\E$/m) {
			open my $h, '>>', "$tree/debian/patches/series" or die "series: $!\n";
			print {$h} "$name\n";
			close $h;
		}
	}
	system('sh', '-c', "cd '$tree' && QUILT_PATCHES=debian/patches quilt pop -a >/dev/null 2>&1 </dev/null; true");

	return;
}

# Build dependencies that are not installed (dpkg-checkbuilddeps), as package names for apt.
sub missing_build_deps {
	my ($tree) = @_;
	my $out = `cd '$tree' && dpkg-checkbuilddeps 2>&1`;

	return () if $? == 0;
	my ($list) = $out =~ /Unmet build dependencies: (.*)/i or return ('(dpkg-checkbuilddeps: ' . ($out =~ s/\s+$//r) . ')');
	$list =~ s/\([^)]*\)//g;    # versions
	$list =~ s/\[[^\]]*\]//g;   # architectures

	return map { (split /\s*\|\s*/)[0] } grep { length } split /\s+/, $list;
}

# A changelog entry "<version>+dndN" on top of Ubuntu's one, same distribution. Returns the new version.
sub add_changelog {
	my ($tree, $text, $n) = @_;
	my $log = slurp("$tree/debian/changelog") // die "$tree: no debian/changelog\n";
	my ($pkg, $ver, $dist) = $log =~ /^(\S+) \(([^)]+)\) (\S+);/ or die "$tree: cannot read debian/changelog\n";
	return $ver if $ver =~ /\+dnd\d+$/;    # already ours (a rebuild of the same tree)
	my $new = "$ver+dnd" . ($n // 1);
	my $old_locale = setlocale(LC_TIME);
	setlocale(LC_TIME, 'C');    # RFC 2822 date: English day and month names whatever the locale
	my $date = strftime('%a, %d %b %Y %H:%M:%S %z', localtime);
	setlocale(LC_TIME, $old_locale);
	my $name = $ENV{DEBFULLNAME} // 'file-roller-dnd';
	my $mail = $ENV{DEBEMAIL} // 'nobody@localhost';

	local $columns = 79;
	$text = wrap('  * ', '    ', $text);    # changelog lines: at most 80 columns
	open my $h, '>', "$tree/debian/changelog" or die "changelog: $!\n";
	print {$h} "$pkg ($new) $dist; urgency=medium\n\n$text\n\n -- $name <$mail>  $date\n\n$log";
	close $h;

	return $new;
}

# dpkg-buildpackage -us -uc -b in the tree; the log next to it. Returns the .deb files it made.
sub build_debs {
	my ($tree, $log, $jobs) = @_;
	(my $parent = $tree) =~ s{/[^/]+/?$}{};
	my %before = map { ($_ => 1) } glob "$parent/*.deb";

	system('sh', '-c', "cd '$tree' && dpkg-buildpackage -us -uc -b -j" . ($jobs || 4) . " > '$log' 2>&1 </dev/null") == 0
		or die "dpkg-buildpackage failed: see $log\n";

	return grep { !$before{$_} || -M $_ < 0.01 } glob "$parent/*.deb";
}

1;

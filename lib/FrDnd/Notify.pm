package FrDnd::Notify;
# FrDnd::Notify - a message to Telegram from your own bot. Settings: a "key = value" file with token and chat_id,
# readable by its owner only (0600). No settings - the message goes to standard output only, with the reason.
use strict;
use warnings;
use utf8;
use Exporter qw(import);
use HTTP::Tiny;
use File::Basename qw(dirname);

our $VERSION = '1.0.1';
our @EXPORT_OK = qw(notify);

sub read_config {
	my ($file) = @_;

	return (undef, "no $file (token = BOT_TOKEN, chat_id = CHAT)") unless -e $file;
	my @st = stat $file;
	return (undef, "$file is readable by others -> chmod 600 $file") if $st[2] & 077;
	return (undef, "$file belongs to someone else") if $st[4] != $<;
	open my $h, '<', $file or return (undef, "$file: $!");
	my %c;
	while (<$h>) {
		next if /^\s*(#|$)/;
		$c{$1} = $2 if /^\s*(\w+)\s*=\s*(\S+)\s*$/;
	}
	close $h;
	return (undef, "$file has no token or chat_id") unless $c{token} && $c{chat_id};

	return (\%c);
}

# notify(settings file, text) -> (1) or (0, reason). The text is plain (no markup): commands are sent as they are.
sub notify {
	my ($file, $text) = @_;
	my ($c, $why) = read_config($file);

	return (0, $why) unless $c;
	# HTTP::Tiny encodes form values to UTF-8 itself: text that is still UTF-8 bytes (a literal without "use utf8",
	# output of a program) would be encoded twice and arrive as mojibake, so it is decoded to characters first
	utf8::decode($text) unless utf8::is_utf8($text);
	my $r = HTTP::Tiny->new(timeout => 30, verify_SSL => 1)->post_form(
		"https://api.telegram.org/bot$c->{token}/sendMessage",
		{ chat_id => $c->{chat_id}, text => $text, disable_web_page_preview => 'true' });

	return $r->{success} ? (1) : (0, "Telegram: $r->{status} $r->{reason}");
}

1;

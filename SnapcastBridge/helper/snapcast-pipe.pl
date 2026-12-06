#!/usr/bin/env perl
# Runs squeezelite and forwards its stdout PCM (16-bit stereo) to a Snapserver
# tcp:// stream, paced to real time so no audio piles up in kernel buffers.
use strict;
use warnings;
use Getopt::Long;
use POSIX ();
use IO::Socket::INET;
use Socket qw(SOL_SOCKET SO_SNDBUF IPPROTO_TCP TCP_NODELAY);
use Time::HiRes qw(time sleep);

my ($host, $port, $rate, $leadMs) = ('127.0.0.1', 4960, 44100, 100);
GetOptions('host=s' => \$host, 'port=i' => \$port, 'rate=i' => \$rate, 'lead=i' => \$leadMs)
	or die "bad options\n";
die "usage: $0 --host H --port P --rate R -- squeezelite [args]\n" unless @ARGV;

my $bytesPerSec = $rate * 4;          # 16 bit * 2 channels
my $lead        = $leadMs / 1000;     # how far ahead of real time we may run

$SIG{PIPE} = 'IGNORE';

my $pid = open(my $src, '-|', @ARGV) or die "cannot start $ARGV[0]: $!\n";
binmode $src;
fcntl($src, 1031, 16384) if $^O eq 'linux';   # F_SETPIPE_SZ: keep the pipe small

# Stop squeezelite and never leave it orphaned. Close our end of the pipe
# first: squeezelite may be blocked writing to it and would otherwise never
# notice the TERM. Escalate to KILL if it has not gone after 3 s.
sub shutdown_child {
	kill 'TERM', $pid;
	POSIX::close(fileno($src));   # plain close() would wait for the child

	for (1 .. 30) {
		return if waitpid($pid, POSIX::WNOHANG()) != 0;
		sleep 0.1;
	}
	kill 'KILL', $pid;
	waitpid $pid, 0;
}

for my $sig (qw(TERM INT HUP)) {
	$SIG{$sig} = sub { shutdown_child(); exit 0 };
}

my ($sock, $retryAt, $buf) = (undef, 0, '');
my ($t0, $sent) = (0, 0);

sub connectSnap {
	my $s = IO::Socket::INET->new(PeerAddr => $host, PeerPort => $port, Proto => 'tcp', Timeout => 3) or return;
	binmode $s;
	setsockopt($s, SOL_SOCKET, SO_SNDBUF, 16384);
	setsockopt($s, IPPROTO_TCP, TCP_NODELAY, 1);
	warn "snapcast-pipe: connected to $host:$port\n";
	return $s;
}

while (1) {
	my $n = sysread($src, $buf, 4096);
	if (!defined $n) { next if $!{EINTR}; last }
	last if $n == 0;    # squeezelite exited

	if (!$sock && time >= $retryAt) {
		$sock = connectSnap() or $retryAt = time + 5;
		($t0, $sent) = (0, 0);
	}

	# pace to real time; restart the clock after gaps (pause, track change)
	my $now = time;
	if (!$t0 || $now - ($t0 + $sent / $bytesPerSec) > 0.5) {
		($t0, $sent) = ($now, 0);
	}
	my $ahead = ($t0 + $sent / $bytesPerSec) - $now;
	sleep($ahead - $lead) if $ahead > $lead;
	$sent += $n;

	next unless $sock;    # no Snapserver: drop audio so squeezelite keeps running

	my $off = 0;
	while ($off < $n) {
		my $w = syswrite($sock, $buf, $n - $off, $off);
		if (!defined $w) {
			next if $!{EINTR};
			warn "snapcast-pipe: lost connection to $host:$port\n";
			close $sock; undef $sock; $retryAt = time + 2;
			last;
		}
		$off += $w;
	}
}

waitpid $pid, 0;
exit($? >> 8);

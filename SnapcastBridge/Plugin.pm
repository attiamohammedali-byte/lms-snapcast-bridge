package Plugins::SnapcastBridge::Plugin;

# Snapcast Bridge for Lyrion Music Server.
# Every Snapcast group becomes a Lyrion player: one squeezelite instance per
# group, whose PCM output is piped into a dedicated Snapserver TCP stream.

use strict;
use warnings;
use base qw(Slim::Plugin::Base);

use Digest::MD5 qw(md5);
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Spec::Functions qw(catdir catfile);
use JSON::XS::VersionOneAndTwo;
use POSIX ();
use Proc::Background;

use Slim::Control::Request;
use Slim::Networking::SimpleAsyncHTTP;
use Slim::Utils::Log;
use Slim::Utils::Misc;
use Slim::Utils::Prefs;
use Slim::Utils::Timers;

use constant POLL_INTERVAL    => 30;
use constant RETRY_ADD_STREAM => 60;

my $prefs = preferences('plugin.snapcastbridge');

my $log = Slim::Utils::Log->addLogCategory({
	category     => 'plugin.snapcastbridge',
	defaultLevel => 'WARN',
	description  => 'PLUGIN_SNAPCASTBRIDGE',
});

$prefs->init({
	host        => '127.0.0.1',
	rpcport     => 1780,
	baseport    => 4960,
	rate        => 44100,
	squeezelite => '',
	extra       => '',
	exclude     => '',
	autoswitch  => 1,
	zonemap     => {},   # zone key => { port, stream }
});

$prefs->setValidate({ validator => 'intlimit', low => 1,    high => 65535 }, qw(rpcport baseport));
$prefs->setValidate({ validator => 'intlimit', low => 8000, high => 384000 }, 'rate');

my %zones;            # zone key => zone hashref
my %byMac;            # lc mac  => zone key
my $rpcId     = 0;
my $lastError = '';
my $helper    = catfile(dirname(__FILE__), 'helper', 'snapcast-pipe.pl');

sub initPlugin {
	my $class = shift;
	$class->SUPER::initPlugin(@_);

	if (main::WEBUI) {
		require Plugins::SnapcastBridge::Settings;
		Plugins::SnapcastBridge::Settings->new;
	}

	Slim::Control::Request::subscribe(\&_onPlayerEvent, [['playlist'], ['newsong']]);
	Slim::Control::Request::subscribe(\&_onPlayerEvent, [['play', 'pause']]);

	$prefs->setChange(sub { __PACKAGE__->restart }, qw(host rpcport squeezelite extra baseport));
	$prefs->setChange(sub { __PACKAGE__->restart(removeStreams => 1) }, 'rate');
	$prefs->setChange(sub { poll() }, 'exclude');

	$log->warn('Snapcast Bridge started, squeezelite: ' . squeezeliteInfo());
	_nameDir();

	Slim::Utils::Timers::setTimer(undef, time() + 5, \&poll);
}

sub shutdownPlugin {
	Slim::Utils::Timers::killTimers(undef, \&poll);
	Slim::Control::Request::unsubscribe(\&_onPlayerEvent);
	_stopZone($_) for keys %zones;
}

sub restart {
	my ($class, %args) = @_;
	for my $key (keys %zones) {
		my $zone = $zones{$key};
		_rpc('Stream.RemoveStream', { id => $zone->{streamId} }, sub {}, sub {}) if $args{removeStreams};
		_stopZone($key);
	}
	Slim::Utils::Timers::killTimers(undef, \&poll);
	Slim::Utils::Timers::setTimer(undef, time() + 2, \&poll);
}

sub poll {
	Slim::Utils::Timers::killTimers(undef, \&poll);
	_rpc('Server.GetStatus', {},
		sub { $lastError = ''; _onStatus(shift) },
		sub { $lastError = "Cannot reach Snapserver: $_[0]"; $log->warn($lastError) },
	);
	Slim::Utils::Timers::setTimer(undef, time() + POLL_INTERVAL, \&poll);
}

sub _rpc {
	my ($method, $params, $cb, $ecb) = @_;
	my $url  = sprintf('http://%s:%d/jsonrpc', $prefs->get('host'), $prefs->get('rpcport'));
	my $body = to_json({ id => ++$rpcId, jsonrpc => '2.0', method => $method, params => $params || {} });

	main::DEBUGLOG && $log->is_debug && $log->debug("RPC -> $url $body");

	Slim::Networking::SimpleAsyncHTTP->new(
		sub {
			my $res = eval { from_json(shift->content) };
			if ($@ || ref $res ne 'HASH') { $ecb->("invalid JSON response") }
			elsif ($res->{error})          { $ecb->($res->{error}{message} || 'RPC error') }
			else                           { $cb->($res->{result}) }
		},
		sub { $ecb->($_[1] || 'connection failed') },
		{ timeout => 10 },
	)->post($url, 'Content-Type' => 'application/json', $body);
}

sub _onStatus {
	my $result = shift;
	my $server = ($result && $result->{server}) or return;

	my %streams = map { $_->{id} => $_ } @{ $server->{streams} || [] };
	my %exclude = map { lc($_) => 1 } grep { length } map { s/^\s+|\s+$//gr } split /,/, ($prefs->get('exclude') || '');
	my %seen;

	for my $group (@{ $server->{groups} || [] }) {
		my @clients = @{ $group->{clients} || [] };
		next unless grep { $_->{connected} } @clients;

		my $name = _zoneName($group);
		next if $exclude{lc $name};

		my $key  = _zoneKey($group);
		my $zone = $zones{$key} ||= _newZone($key, $name);
		$seen{$key} = 1;

		$zone->{name}         = $name;
		$zone->{groupId}      = $group->{id};
		$zone->{groupStream}  = $group->{stream_id} // '';
		$zone->{streamStatus} = $streams{ $zone->{streamId} } ? $streams{ $zone->{streamId} }{status} : 'missing';

		_ensureStream($zone) if $zone->{streamStatus} eq 'missing';
		_ensureProcess($zone);
	}

	_stopZone($_) for grep { !$seen{$_} } keys %zones;
}

# Named groups are keyed by name (survive regrouping); unnamed ones by members.
sub _zoneKey {
	my $group = shift;
	return 'name:' . lc $group->{name} if defined $group->{name} && length $group->{name};
	return 'clients:' . join(',', sort map { $_->{id} } @{ $group->{clients} || [] });
}

sub _zoneName {
	my $group = shift;
	return $group->{name} if defined $group->{name} && length $group->{name};
	my @names = map { ($_->{config} && $_->{config}{name}) || ($_->{host} && $_->{host}{name}) || $_->{id} }
	            @{ $group->{clients} || [] };
	return join(' + ', @names) || 'Snapcast';
}

sub _newZone {
	my ($key, $name) = @_;
	my $map = { %{ $prefs->get('zonemap') || {} } };

	unless ($map->{$key}) {
		my %used = map { $_->{port} => 1 } values %$map;
		my $port = $prefs->get('baseport');
		$port++ while $used{$port};

		(my $sid = "Lyrion_$name") =~ s/[^A-Za-z0-9_\-]+/_/g;
		$sid .= "_$port" if grep { $_->{stream} eq $sid } values %$map;

		$map->{$key} = { port => $port, stream => $sid };
		$prefs->set('zonemap', $map);
	}

	my $mac = join(':', '02', map { sprintf '%02x', $_ } unpack('C5', md5("snapcastbridge:$key")));
	$byMac{$mac} = $key;

	return {
		key      => $key,
		name     => $name,
		port     => $map->{$key}{port},
		streamId => $map->{$key}{stream},
		mac      => $mac,
	};
}

sub _streamUri {
	my $zone = shift;
	return sprintf('tcp://0.0.0.0:%d?name=%s&mode=server&sampleformat=%d:16:2',
		$zone->{port}, $zone->{streamId}, $prefs->get('rate'));
}

sub _ensureStream {
	my $zone = shift;
	return if $zone->{addPending} || time() - ($zone->{addTried} || 0) < RETRY_ADD_STREAM;

	$zone->{addTried}   = time();
	$zone->{addPending} = 1;
	my $uri = _streamUri($zone);

	_rpc('Stream.AddStream', { streamUri => $uri },
		sub {
			delete $zone->{addPending};
			$zone->{streamError}  = '';
			$zone->{streamStatus} = 'idle';
			$log->info("Added Snapcast stream $zone->{streamId}");
		},
		sub {
			delete $zone->{addPending};
			$zone->{streamError} = $_[0];
			$log->warn("Could not add Snapcast stream $zone->{streamId} ($_[0]). "
				. "Add this to snapserver.conf instead: source = $uri");
		},
	);
}

# Built-in static squeezelite for this machine's CPU, if we ship one.
sub _bundledSqueezelite {
	my $machine = (POSIX::uname())[4] || '';
	my $arch = $machine =~ /^(x86_64|amd64)$/i   ? 'x86_64-linux'
	         : $machine =~ /^(aarch64|arm64)$/i  ? 'aarch64-linux'
	         : $machine =~ /^arm/i               ? 'armhf-linux'
	         : return;

	my $bin = catfile(dirname(__FILE__), 'squeezelite', $arch, 'squeezelite');
	return unless -f $bin;
	chmod 0755, $bin unless -x $bin;   # zip tools sometimes drop the exec bit
	return -x $bin ? $bin : undef;
}

# Custom path from settings wins, then the built-in binary, then one on the PATH.
sub _squeezelite {
	my $path = $prefs->get('squeezelite');
	return $path if $path && -x $path;
	return _bundledSqueezelite() || Slim::Utils::Misc::findbin('squeezelite');
}

sub squeezeliteInfo {
	my $bin = _squeezelite() or return 'not found';
	my $bundled = _bundledSqueezelite() || '';
	return $bin eq $bundled ? "built-in ($bin)" : $bin;
}

sub _nameDir {
	my $dir = catdir(preferences('server')->get('cachedir'), 'SnapcastBridge');
	make_path($dir) unless -d $dir;
	return $dir;
}

sub _nameFile { catfile(_nameDir(), join('', split(/:/, $_[0]->{mac})) . '.name') }

# squeezelite -N keeps the name in this file and updates it when the player is
# renamed in Lyrion. We only seed it with the Snapcast name the first time.
sub _playerName {
	my $zone = shift;
	my $file = _nameFile($zone);

	if (open(my $fh, '<', $file)) {
		my $name = <$fh>;
		close $fh;
		if (defined $name) { chomp $name; return $name if length $name }
	}

	if (open(my $fh, '>', $file)) {
		print $fh $zone->{name};
		close $fh;
	}
	else {
		$log->warn("Cannot write $file: $!");
	}

	return $zone->{name};
}

sub _ensureProcess {
	my $zone = shift;

	return if $zone->{proc} && $zone->{proc}->alive;

	my $bin = _squeezelite() or do {
		$lastError = 'no usable squeezelite: the built-in one does not support this CPU, so install squeezelite or set its path in the plugin settings';
		$log->error($lastError);
		return;
	};

	# Leave squeezelite's own output buffer at its default: Lyrion will not
	# start playback until 1-5 s of audio is buffered there. Pause, skip and
	# volume act on that buffer instantly; the helper keeps everything after
	# it (pipe, TCP) to ~0.2 s.
	my $rate = $prefs->get('rate');

	_playerName($zone);

	my @cmd = (
		$^X, $helper, '--host', $prefs->get('host'), '--port', $zone->{port}, '--rate', $rate, '--',
		$bin,
		'-N', _nameFile($zone),
		'-m', $zone->{mac},
		'-M', 'SnapcastBridge',
		'-s', '127.0.0.1',
		'-o', '-',
		'-a', '16',
		'-r', $rate,
		split(' ', $prefs->get('extra') || ''),
	);

	main::INFOLOG && $log->is_info && $log->info('Starting: ' . join(' ', @cmd));

	$zone->{proc} = Proc::Background->new(@cmd) or $log->error("Failed to start squeezelite for $zone->{name}");
}

sub _kill {
	my $zone = shift;
	if (my $proc = delete $zone->{proc}) {
		$proc->die if $proc->alive;
	}
}

sub _stopZone {
	my $key  = shift;
	my $zone = delete $zones{$key} or return;
	_kill($zone);
	delete $byMac{ $zone->{mac} };
}

# Pressing play on a bridge player switches its Snapcast group to that player's stream.
sub _onPlayerEvent {
	my $request = shift;
	return unless $prefs->get('autoswitch');

	my $client = $request->client or return;
	return if $request->isCommand([['pause']]) && !$client->isPlaying;

	for my $c ($client, $client->syncedWith) {
		my $key  = $byMac{ lc $c->id } or next;
		my $zone = $zones{$key}        or next;
		next if !$zone->{groupId} || $zone->{groupStream} eq $zone->{streamId};

		_rpc('Group.SetStream', { id => $zone->{groupId}, stream_id => $zone->{streamId} },
			sub { $zone->{groupStream} = $zone->{streamId} },
			sub { $log->warn("Could not switch group $zone->{name} to $zone->{streamId}: $_[0]") },
		);
	}
}

sub zoneInfo {
	return [ map {
		my $z = $zones{$_};
		{
			name         => _playerName($z),
			group        => $z->{name},
			streamId     => $z->{streamId},
			port         => $z->{port},
			mac          => $z->{mac},
			uri          => _streamUri($z),
			streamStatus => $z->{streamStatus} || '?',
			streamError  => $z->{streamError}  || '',
			running      => ($z->{proc} && $z->{proc}->alive) ? 1 : 0,
		}
	} sort { lc $zones{$a}{name} cmp lc $zones{$b}{name} } keys %zones ];
}

sub lastError { $lastError }

1;

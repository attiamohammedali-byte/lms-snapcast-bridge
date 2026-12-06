package Plugins::SnapcastBridge::Settings;

use strict;
use warnings;
use base qw(Slim::Web::Settings);

use Slim::Utils::Prefs;

my $prefs = preferences('plugin.snapcastbridge');

sub name { 'PLUGIN_SNAPCASTBRIDGE' }
sub page { 'plugins/SnapcastBridge/settings/basic.html' }

sub prefs {
	return ($prefs, qw(host rpcport baseport rate squeezelite extra exclude autoswitch));
}

sub handler {
	my ($class, $client, $params, @args) = @_;

	# unchecked checkboxes are not submitted
	$params->{pref_autoswitch} ||= 0 if $params->{saveSettings};

	$params->{zones}     = Plugins::SnapcastBridge::Plugin->zoneInfo;
	$params->{lastError} = Plugins::SnapcastBridge::Plugin->lastError;
	$params->{binary}    = Plugins::SnapcastBridge::Plugin->squeezeliteInfo;

	return $class->SUPER::handler($client, $params, @args);
}

1;

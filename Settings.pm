package Plugins::SoloistBrowse::Settings;

use strict;
use warnings;

use base qw(Slim::Web::Settings);

use Slim::Utils::Prefs;

my $prefs = preferences('plugin.soloistbrowse');

sub name { return 'PLUGIN_SOLOISTBROWSE' }
sub page { return 'plugins/SoloistBrowse/settings/basic.html' }

sub prefs {
    return ($prefs, qw(soloistBinary pcmShimDir apiKey idleTimeout diagnosticMode));
}

sub handler {
    my ($class, $client, $params, $callback, @args) = @_;

    require Plugins::SoloistBrowse::API::Credentials;
    my ($imported, $import_result) =
        Plugins::SoloistBrowse::API::Credentials->intakeDiscoverFolder();
    $params->{credentialImport} = $import_result
        if $import_result && $import_result ne 'none';

    if ($params->{saveSettings}) {
        my $timeout = $params->{pref_idleTimeout};
        $params->{pref_idleTimeout} = 20
            unless defined $timeout && $timeout =~ /^\d+$/ && $timeout >= 0 && $timeout <= 3600;
        $params->{pref_diagnosticMode} = $params->{pref_diagnosticMode} ? 1 : 0;
    }

    my $accounts = $prefs->get('accounts') || {};
    $params->{accounts} = [
        map { { id => $_, name => $accounts->{$_}{displayName} || $_ } }
        sort keys %$accounts
    ];

    return $callback->(
        $client,
        $params,
        $class->SUPER::handler($client, $params),
        @args,
    );
}

1;

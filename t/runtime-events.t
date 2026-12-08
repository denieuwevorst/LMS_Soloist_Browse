use strict;
use warnings;

use Test::More;
use FindBin;

BEGIN {
    package Slim::Utils::Log;
    sub logger { return bless {}, __PACKAGE__ }
    sub import {
        no strict 'refs';
        *{caller() . '::logger'} = \&logger;
    }
    sub info { }
    sub warn { }
    sub error { }
    $INC{'Slim/Utils/Log.pm'} = __FILE__;

    package Slim::Utils::Prefs;
    sub import {
        no strict 'refs';
        *{caller() . '::preferences'} = \&preferences;
    }
    sub preferences { return bless {}, __PACKAGE__ }
    sub get { return '' }
    $INC{'Slim/Utils/Prefs.pm'} = __FILE__;

    package Slim::Utils::Timers;
    sub import { }
    sub setTimer { }
    sub killTimers { }
    $INC{'Slim/Utils/Timers.pm'} = __FILE__;

    sub main::INFOLOG () { 0 }

    require "$FindBin::Bin/../WsPortFile.pm";
    $INC{'Plugins/SoloistBrowse/WsPortFile.pm'} = __FILE__;
}

require "$FindBin::Bin/../Runtime.pm";

my $runtime = Plugins::SoloistBrowse::Runtime->new();
my $ws = bless({ sent => [] }, 'TestRuntimeWS');
my $daemon = {
    state => 'ready',
    ws => $ws,
    cache_dir => '/tmp',
    fifo => '/tmp/audio.pcm',
};
$runtime->{daemons}{acct} = $daemon;

my @callback;
$runtime->play(
    account_id => 'acct',
    uri => 'spotify:track:abc',
    position_ms => 1234,
    callback => sub { push @callback, [@_] },
);

is_deeply(
    $ws->{sent}[0],
    ['play', uri => 'spotify:track:abc'],
    'Soloist play command contains URI only',
);

$runtime->_on_event('acct', {
    type => 'track_changed',
    item => { uri => 'spotify:track:abc' },
});

is_deeply(
    $ws->{sent}[1],
    ['seek', position_ms => 1234],
    'nonzero offset follows the track confirmation as seek',
);
is_deeply($callback[0], [1, undef], 'LMS open waits for confirmed play');
ok(!exists $daemon->{pending}, 'confirmed play clears pending command');

my $timeout_callback;
delete $daemon->{first_audio_at};
$runtime->play(
    account_id => 'acct',
    uri => 'spotify:episode:def',
    position_ms => 0,
    callback => sub { $timeout_callback = [@_] },
);
$runtime->_play_timeout('acct');
is($timeout_callback->[0], 0, 'missing track echo fails LMS play explicitly');
like($timeout_callback->[1], qr/did not echo/, 'missing echo names the failure boundary');

done_testing();

package TestRuntimeWS;

sub sendCommand {
    my ($self, @args) = @_;
    push @{ $self->{sent} }, \@args;
    return 1;
}

1;

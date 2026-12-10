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

        package Plugins::SoloistBrowse::Diagnostics;
        sub stage { push @main::DIAGNOSTICS, ['stage', shift, @_]; }
        sub failure { push @main::DIAGNOSTICS, ['failure', shift, @_]; }
        $INC{'Plugins/SoloistBrowse/Diagnostics.pm'} = __FILE__;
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

eval {
    $runtime->play(
        account_id => 'missing', uri => 'spotify:track:none',
        callback => sub { },
    );
};
like($@, qr/not running/, 'daemon-not-running fails explicitly');
ok(
    grep({ $_->[0] eq 'failure' && $_->[1] eq 'runtime-play-enter' } @main::DIAGNOSTICS),
    'daemon-not-running emits a stage failure',
);

eval {
    $runtime->play(
        account_id => 'missing-callback-shape',
        uri => 'spotify:track:none',
        callback => 0,
    );
};
like($@, qr/CODE reference/, 'scalar zero play callback is rejected');
ok(
    grep({ $_->[0] eq 'failure' && $_->[1] eq 'runtime-play-enter' } @main::DIAGNOSTICS),
    'scalar zero callback rejection is logged at its stage',
);

my $rejecting = bless({ sent => [] }, 'RejectingRuntimeWS');
$runtime->{daemons}{rejected} = {
    state => 'ready', ws => $rejecting, cache_dir => '/tmp', fifo => '/tmp/rejected.pcm',
};
eval {
    $runtime->play(
        account_id => 'rejected', uri => 'spotify:track:reject',
        callback => sub { },
    );
};
like($@, qr/refused play/, 'command rejection fails explicitly');
ok(
    grep({ $_->[0] eq 'failure' && $_->[1] eq 'play-command-sent' } @main::DIAGNOSTICS),
    'command rejection emits a stage failure',
);

{
    my @errors;
    $runtime->{daemons}{failed} = {
        state => 'starting', errors => [sub { push @errors, $_[0] }],
        ready => [], cache_dir => '/tmp', fifo => '/tmp/failed.pcm',
    };
    $runtime->_start_failed('failed', 'startup timeout');
    is($errors[0], 'startup timeout', 'startup failure reaches LMS callback');
    ok(
        grep({ $_->[0] eq 'failure' && $_->[1] eq 'runtime-start-failed' } @main::DIAGNOSTICS),
        'startup failure emits a stage failure',
    );
}

{
    my @errors;
    $runtime->{daemons}{wsfailed} = {
        state => 'starting', errors => [sub { push @errors, $_[0] }],
        ready => [], cache_dir => '/tmp', fifo => '/tmp/wsfailed.pcm',
    };
    $runtime->_on_event('wsfailed', {
        type => '_transport', state => 'closed',
    });
    like($errors[0], qr/control socket closed/, 'WebSocket failure reaches startup callback');
    ok(
        grep({ $_->[0] eq 'failure' && $_->[1] eq 'ws-transport' } @main::DIAGNOSTICS),
        'WebSocket failure emits a transport stage',
    );
}

{
    my @errors;
    $runtime->{daemons}{starttimeout} = {
        state => 'starting',
        errors => [sub { push @errors, $_[0] }],
        ready => [],
        proc => bless({}, 'DeadProcess'),
        data_dir => '/tmp',
        cache_dir => '/tmp',
        fifo => '/tmp/starttimeout.pcm',
        spawned_at => 0,
    };
    $runtime->_poll_start('starttimeout');
    like($errors[0], qr/exited before/, 'process exit is reported as start failure');
    ok(
        grep({ $_->[0] eq 'failure' && $_->[1] eq 'runtime-start-failed' } @main::DIAGNOSTICS),
        'process exit records a start failure stage',
    );
}

$runtime->{daemons}{audio} = {
    state => 'ready', cache_dir => '/tmp/audio-cache', fifo => '/tmp/audio.pcm',
};
$runtime->_audio_timeout('audio');
ok(
    grep({ $_->[0] eq 'failure' && $_->[1] eq 'no-pcm' } @main::DIAGNOSTICS),
    'no PCM timeout emits a stage failure',
);

my $callbackfail = $runtime->{daemons}{callbackfail} = {
    state => 'ready',
    cache_dir => '/tmp',
    fifo => '/tmp/callbackfail.pcm',
    pending => {
        uri => 'spotify:track:callback',
        callback => sub { die "consumer failed\n" },
    },
};
$runtime->_finish_pending($callbackfail, undef);
ok(
    grep({ $_->[0] eq 'failure' && $_->[1] eq 'runtime-play-callback' } @main::DIAGNOSTICS),
    'throwing async consumer is logged instead of escaping the event loop',
);

done_testing();

package TestRuntimeWS;

sub sendCommand {
    my ($self, @args) = @_;
    push @{ $self->{sent} }, \@args;
    return 1;
}

package RejectingRuntimeWS;

sub sendCommand { return 0 }

package DeadProcess;

sub alive { 0 }

1;

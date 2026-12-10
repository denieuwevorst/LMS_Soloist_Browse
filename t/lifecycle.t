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
    sub warn { }
    $INC{'Slim/Utils/Log.pm'} = __FILE__;
}

require "$FindBin::Bin/../Diagnostics.pm";
$INC{'Plugins/SoloistBrowse/Diagnostics.pm'} = __FILE__;
require "$FindBin::Bin/../Lifecycle.pm";

sub driver {
    return bless({
        starts => [],
        plays => [],
        pauses => 0,
        stops => 0,
    }, 'TestDriver');
}

sub timered_lifecycle {
    my ($driver, $timers) = @_;
    return Plugins::SoloistBrowse::Lifecycle->new(
        driver => $driver,
        idle_timeout => 5,
        timer => sub {
            my ($delay, $code) = @_;
            my $id = scalar(@$timers) + 1;
            push @$timers, { id => $id, delay => $delay, code => $code, alive => 1 };
            return $id;
        },
        cancel_timer => sub {
            my ($id) = @_;
            for my $timer (@$timers) {
                $timer->{alive} = 0 if $timer->{id} == ($id // -1);
            }
        },
    );
}

{
    my $driver = driver();
    my @timers;
    my $life = timered_lifecycle($driver, \@timers);
    my @answers;
    $life->acquire(
        account_id => 'acct-one',
        player_id => 'player-a',
        uri => 'spotify:track:abc123',
        position_ms => 7000,
        callback => sub { push @answers, [@_] },
    );
    is(scalar @{ $driver->{starts} }, 1, 'first selection starts one account daemon');
    is($life->stateFor('acct-one')->{state}, 'starting', 'startup is explicit');

    $life->acquire(
        account_id => 'acct-one',
        player_id => 'player-b',
        uri => 'spotify:episode:def456',
        position_ms => 0,
        callback => sub { push @answers, [@_] },
    );
    is(scalar @{ $driver->{starts} }, 1, 'concurrent selections share the startup');

    $driver->ready('acct-one');
    is(scalar @{ $driver->{plays} }, 1, 'startup burst dispatches once');
    is($driver->{plays}[0]{uri}, 'spotify:episode:def456', 'newest selection wins');
    is($driver->{plays}[0]{position_ms}, 0, 'episode position is forwarded');
    is($answers[0][1], 'superseded by newer player request', 'stale selection is rejected');
    is($answers[1][0], 'acct-one', 'winning selection is accepted');
}

{
    my $driver = driver();
    my @timers;
    my $life = timered_lifecycle($driver, \@timers);
    my @answers;
    $life->acquire(
        account_id => 'acct-two',
        player_id => 'player-a',
        uri => 'spotify:track:one',
        callback => sub { push @answers, [@_] },
    );
    $driver->fail('acct-two', 'binary missing');
    is($answers[0][1], 'binary missing', 'start failure reaches LMS callback');
    is($life->stateFor('acct-two')->{state}, 'stopped', 'failed start is not retained');
}

{
    my $driver = driver();
    my @timers;
    my $life = timered_lifecycle($driver, \@timers);
    $life->acquire(
        account_id => 'acct-three',
        player_id => 'player-a',
        uri => 'spotify:track:one',
        callback => sub { },
    );
    $driver->ready('acct-three');
    $life->acquire(
        account_id => 'acct-three',
        player_id => 'player-b',
        uri => 'spotify:track:two',
        position_ms => 1234,
        callback => sub { },
    );
    is($driver->{pauses}, 1, 'player transfer pauses the account stream first');
    is($life->stateFor('acct-three')->{owner}, 'player-b', 'ownership transfers');
    is($driver->{plays}[-1]{position_ms}, 1234, 'seek offset survives transfer');

    $life->release('acct-three', 'player-b');
    is($driver->{pauses}, 2, 'owner stop pauses the account');
    is($timers[0]{delay}, 5, 'idle stop uses configured timeout');
    $timers[0]{code}->();
    is($driver->{stops}, 1, 'idle expiry stops the warm daemon');
    is($life->stateFor('acct-three')->{state}, 'stopped', 'idle state is terminal');
}

{
    my $driver = driver();
    my @timers;
    my $life = timered_lifecycle($driver, \@timers);
    $life->acquire(
        account_id => 'acct-four',
        player_id => 'player-a',
        uri => 'spotify:track:one',
        callback => sub { },
    );
    $driver->ready('acct-four');
    $life->release('acct-four', 'player-a');
    $life->acquire(
        account_id => 'acct-four',
        player_id => 'player-c',
        uri => 'spotify:track:three',
        callback => sub { },
    );
    is($timers[0]{alive}, 0, 'new play cancels idle stop');
    is(scalar @{ $driver->{starts} }, 1, 'warm daemon is reused');
}

{
    my $driver = driver();
    my @timers;
    my $life = timered_lifecycle($driver, \@timers);
    $life->acquire(
        account_id => 'acct-a', player_id => 'player-a',
        uri => 'spotify:track:a', callback => sub { },
    );
    $driver->ready('acct-a');
    $life->acquire(
        account_id => 'acct-b', player_id => 'player-b',
        uri => 'spotify:track:b', callback => sub { },
    );
    $driver->ready('acct-b');
    is($driver->{pauses}, 1, 'switching accounts pauses the previous stream');
    is($life->stateFor('acct-a')->{state}, 'idle', 'old account is warm but not active');
    ok(!defined $life->stateFor('acct-a')->{owner}, 'old account loses global ownership');
    is($life->stateFor('acct-b')->{owner}, 'player-b', 'new account owns the sole stream');
}

eval {
    Plugins::SoloistBrowse::Lifecycle->new(driver => driver())->acquire(
        account_id => 'x', player_id => 'p',
        uri => 'spotify:album:not-playable',
    );
};
like($@, qr/uri is invalid/, 'non-playable Spotify URI is refused');

{
    my $driver = driver();
    $driver->{play_result} = 0;
    my @timers;
    my $life = timered_lifecycle($driver, \@timers);
    my @answer;
    $life->acquire(
        account_id => 'acct-failed-play', player_id => 'player',
        uri => 'spotify:track:x', callback => sub { push @answer, [@_] },
    );
    $driver->ready('acct-failed-play');
    is($life->stateFor('acct-failed-play')->{state}, 'stopped', 'refused play is restartable');
    like($answer[0][1], qr/refused/, 'refused play reports a concrete failure');
}

done_testing();

package TestDriver;

sub start {
    my ($self, %args) = @_;
    push @{ $self->{starts} }, \%args;
    return 1;
}

sub ready {
    my ($self, $account) = @_;
    for my $start (@{ $self->{starts} }) {
        $start->{success_cb}->() if $start->{account_id} eq $account;
    }
}

sub fail {
    my ($self, $account, $message) = @_;
    for my $start (@{ $self->{starts} }) {
        $start->{error_cb}->($message) if $start->{account_id} eq $account;
    }
}

sub play {
    my ($self, %args) = @_;
    push @{ $self->{plays} }, \%args;
    my $result = exists $self->{play_result} ? $self->{play_result} : 1;
    $args{callback}->($result, $result ? undef : 'Soloist refused play command')
        if $args{callback};
    return 1;
}

sub pause { $_[0]->{pauses}++; return 1 }
sub stop { $_[0]->{stops}++; return 1 }

1;

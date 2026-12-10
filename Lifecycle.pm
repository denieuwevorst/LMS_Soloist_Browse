package Plugins::SoloistBrowse::Lifecycle;

# Account-scoped coordinator. This module deliberately knows nothing about
# LMS, processes, sockets, or Spotify: the injected driver owns that boundary.

use strict;
use warnings;

use Carp ();
use Scalar::Util qw(looks_like_number);
use Plugins::SoloistBrowse::Diagnostics;

sub new {
    my ($class, %args) = @_;
    Carp::croak('driver is required') unless $args{driver};
    return bless {
        driver       => $args{driver},
        idle_timeout => defined $args{idle_timeout} ? $args{idle_timeout} : 20,
        timer        => $args{timer} || sub {
            my ($delay, $code) = @_;
            $code->();
        },
        cancel_timer => $args{cancel_timer} || sub { },
        now          => $args{now} || sub { time() },
        accounts     => {},
    }, $class;
}

sub stateFor {
    my ($self, $account_id) = @_;
    return $self->{accounts}{$account_id};
}

sub activeAccountCount {
    my ($self) = @_;
    return scalar grep { $_->{state} ne 'stopped' } values %{ $self->{accounts} };
}

sub acquire {
    my ($self, %args) = @_;
    my $account_id = $args{account_id} // '';
    my $player_id  = $args{player_id} // '';
    my $uri        = $args{uri} // '';
    my $position   = defined $args{position_ms} ? int($args{position_ms}) : 0;
    my $callback   = exists $args{callback} ? $args{callback} : sub { };

    Plugins::SoloistBrowse::Diagnostics::stage(
        'lifecycle-acquire',
        account => $account_id, player => $player_id, uri => $uri,
        position_ms => $position,
    );
    unless (ref($callback) eq 'CODE') {
        Plugins::SoloistBrowse::Diagnostics::failure(
            'lifecycle-acquire', 'callback is not a CODE reference',
            account => $account_id, player => $player_id,
        );
        Carp::croak('callback must be a CODE reference');
    }

    Carp::croak('account_id is required') unless length $account_id;
    Carp::croak('player_id is required') unless length $player_id;
    Carp::croak('uri is invalid')
        unless $uri =~ /\Aspotify:(?:track|episode):[A-Za-z0-9]+\z/;
    Carp::croak('position_ms must be non-negative')
        if $position < 0 || (defined $args{position_ms} && !looks_like_number($args{position_ms}));

    my $state = $self->{accounts}{$account_id} ||= {
        state   => 'stopped',
        generation => 0,
        waiters => [],
    };
    $self->{cancel_timer}->($state->{idle_timer}) if $state->{idle_timer};
    $state->{idle_timer} = undef;

    push @{ $state->{waiters} }, {
        player_id => $player_id,
        uri => $uri,
        position_ms => $position,
        callback => $callback,
    };

    if ($state->{state} eq 'starting') {
        return 1;
    }

    if ($state->{state} eq 'running' || $state->{state} eq 'idle') {
        $self->_dispatch_waiters($account_id);
        return 1;
    }

    $state->{state} = 'starting';
    my $generation = ++$state->{generation};
    Plugins::SoloistBrowse::Diagnostics::stage(
        'runtime-start-call',
        account => $account_id, player => $player_id,
    );
    eval {
        $self->{driver}->start(
            account_id => $account_id,
            success_cb => sub {
                Plugins::SoloistBrowse::Diagnostics::stage(
                    'runtime-start-callback',
                    account => $account_id, result => 'ready',
                );
                $self->_started($account_id, $generation);
            },
            error_cb => sub {
                Plugins::SoloistBrowse::Diagnostics::failure(
                    'runtime-start-callback', $_[0] || 'unknown startup error',
                    account => $account_id,
                );
                $self->_failed($account_id, $generation, @_);
            },
        );
        1;
    } or do {
        my $error = $@ || 'start failed';
        Plugins::SoloistBrowse::Diagnostics::failure(
            'runtime-start-call', $error, account => $account_id,
        );
        $self->_failed($account_id, $generation, $error);
    };
    return 1;
}

sub release {
    my ($self, $account_id, $player_id) = @_;
    my $state = $self->{accounts}{$account_id} or return;
    return unless ($state->{owner} // '') eq ($player_id // '');

    $state->{owner} = undef;
    $self->{driver}->pause($account_id);
    $state->{state} = 'idle' if $state->{state} eq 'running';
    $self->_arm_idle($account_id);
}

sub shutdown {
    my ($self, $account_id) = @_;
    my $state = $self->{accounts}{$account_id} or return;
    $self->{cancel_timer}->($state->{idle_timer}) if $state->{idle_timer};
    my @waiters = splice @{ $state->{waiters} || [] };
    $_->{callback}->(undef, 'account lifecycle stopped') for @waiters;
    $self->{driver}->stop($account_id) if $state->{state} ne 'stopped';
    $state->{state} = 'stopped';
    $state->{owner} = undef;
}

sub _started {
    my ($self, $account_id, $generation) = @_;
    my $state = $self->{accounts}{$account_id} or return;
    return unless $state->{generation} == $generation;
    $state->{state} = 'running';
    Plugins::SoloistBrowse::Diagnostics::stage(
        'lifecycle-started', account => $account_id,
    );
    $self->_dispatch_waiters($account_id);
}

sub _failed {
    my ($self, $account_id, $generation, $error) = @_;
    my $state = $self->{accounts}{$account_id} or return;
    return unless $state->{generation} == $generation;
    $state->{state} = 'stopped';
    my @waiters = splice @{ $state->{waiters} || [] };
    $_->{callback}->(undef, $error || 'Soloist start failed') for @waiters;
}

sub _dispatch_waiters {
    my ($self, $account_id) = @_;
    my $state = $self->{accounts}{$account_id} or return;
    my @waiters = splice @{ $state->{waiters} || [] };
    return unless @waiters;

    # Coalesce a startup burst. The newest selection owns the stream.
    my $request = $waiters[-1];
    if (@waiters > 1) {
        for my $stale (@waiters[0 .. $#waiters - 1]) {
            $stale->{callback}->(undef, 'superseded by newer player request');
        }
    }
    $self->_suspend_other_accounts($account_id);
    if (defined $state->{owner} && $state->{owner} ne $request->{player_id}) {
        $self->{driver}->pause($account_id);
    }

    my $completed = 0;
    Plugins::SoloistBrowse::Diagnostics::stage(
        'runtime-play-call',
        account => $account_id, player => $request->{player_id}, uri => $request->{uri},
        position_ms => $request->{position_ms},
    );
    my $ok = eval {
        $self->{driver}->play(
            account_id => $account_id,
            uri => $request->{uri},
            position_ms => $request->{position_ms},
            callback => sub {
                my ($accepted, $error) = @_;
                return if $completed;
                $completed = 1;
                if (!$accepted) {
                    Plugins::SoloistBrowse::Diagnostics::failure(
                        'runtime-play-callback', $error || 'Soloist did not accept play',
                        account => $account_id, player => $request->{player_id},
                    );
                    $state->{state} = 'stopped';
                    $state->{owner} = undef;
                    $request->{callback}->(undef, $error || 'Soloist did not accept play');
                    return;
                }
                $state->{state} = 'running';
                $state->{owner} = $request->{player_id};
                $state->{uri} = $request->{uri};
                $state->{position_ms} = $request->{position_ms};
                Plugins::SoloistBrowse::Diagnostics::stage(
                    'runtime-play-callback',
                    account => $account_id, player => $request->{player_id}, result => 'ready',
                );
                $request->{callback}->($account_id, undef);
            },
        );
    };
    if (!$ok) {
        Plugins::SoloistBrowse::Diagnostics::failure(
            'runtime-play-call', $@ || 'Soloist refused play command',
            account => $account_id, player => $request->{player_id},
        );
        $state->{state} = 'stopped';
        $state->{owner} = undef;
        $completed = 1;
        $request->{callback}->(undef, $@ || 'Soloist refused play command');
        return;
    }
}

sub _suspend_other_accounts {
    my ($self, $active_account) = @_;
    for my $account_id (keys %{ $self->{accounts} }) {
        next if $account_id eq $active_account;
        my $state = $self->{accounts}{$account_id};
        next unless defined $state->{owner};
        $self->{driver}->pause($account_id);
        $state->{owner} = undef;
        $state->{state} = 'idle';
        $self->_arm_idle($account_id);
    }
}

sub _arm_idle {
    my ($self, $account_id) = @_;
    my $state = $self->{accounts}{$account_id} or return;
    $self->{cancel_timer}->($state->{idle_timer}) if $state->{idle_timer};
    my $generation = ++$state->{generation};
    $state->{idle_timer} = $self->{timer}->(
        $self->{idle_timeout},
        sub { $self->_idle_expired($account_id, $generation) },
    );
}

sub _idle_expired {
    my ($self, $account_id, $generation) = @_;
    my $state = $self->{accounts}{$account_id} or return;
    return if $state->{generation} != $generation;
    return if defined $state->{owner};
    $self->{driver}->stop($account_id);
    $state->{state} = 'stopped';
    $state->{idle_timer} = undef;
}

1;

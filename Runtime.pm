package Plugins::SoloistBrowse::Runtime;

use strict;
use warnings;

use Carp ();
use File::Path qw(make_path);
use File::Spec::Functions qw(catdir catfile);
use POSIX qw(mkfifo);
use Slim::Utils::Log;
use Slim::Utils::Prefs;
use Slim::Utils::Timers;
use Time::HiRes ();

use Plugins::SoloistBrowse::WsPortFile ();
use Plugins::SoloistBrowse::Diagnostics;

my $log = logger('plugin.soloistbrowse');
my $prefs = preferences('plugin.soloistbrowse');
my $server_prefs = preferences('server');

sub new {
    my ($class, %args) = @_;
    return bless {
        daemons => {},
        start_timeout => $args{start_timeout} || 15,
        auth_timeout => $args{auth_timeout} || 60,
        poll_interval => $args{poll_interval} || 0.1,
    }, $class;
}

sub start {
    my ($self, %args) = @_;
    my $account_id = $args{account_id};
    my $success = exists $args{success_cb} ? $args{success_cb} : sub { };
    my $error = exists $args{error_cb} ? $args{error_cb} : sub { };
    Plugins::SoloistBrowse::Diagnostics::stage(
        'runtime-start-enter', account => $account_id,
    );
    unless (ref($success) eq 'CODE' && ref($error) eq 'CODE') {
        Plugins::SoloistBrowse::Diagnostics::failure(
            'runtime-start-enter', 'start callbacks are not CODE references',
            account => $account_id,
        );
        Carp::croak('start callbacks must be CODE references');
    }

    my $old = $self->{daemons}{$account_id};
    if ($old && $old->{state} eq 'ready') {
        Plugins::SoloistBrowse::Diagnostics::stage(
            'runtime-start-reuse', account => $account_id, result => 'ready',
        );
        $success->();
        return 1;
    }
    if ($old && $old->{state} eq 'starting') {
        Plugins::SoloistBrowse::Diagnostics::stage(
            'runtime-start-coalesce', account => $account_id, result => 'waiting',
        );
        push @{ $old->{ready} }, $success;
        push @{ $old->{errors} }, $error;
        return 1;
    }

    my ($config, $config_error) = $self->_config($account_id);
    if ($config_error) {
        Plugins::SoloistBrowse::Diagnostics::failure(
            'runtime-config', $config_error, account => $account_id,
        );
        $error->($config_error);
        return 0;
    }

    my $daemon = {
        %$config,
        state => 'starting',
        ready => [$success],
        errors => [$error],
        spawned_at => Time::HiRes::time(),
    };
    $self->{daemons}{$account_id} = $daemon;
    Plugins::SoloistBrowse::Diagnostics::stage(
        'runtime-start',
        account => $account_id, fifo => $config->{fifo},
    );

    my @args = (
        $config->{binary},
        '-n', $config->{device_name},
        '-k', $config->{api_key},
        '-D', $config->{data_dir},
        '-C', $config->{cache_dir},
        '-z', 1024,
        '-w', '127.0.0.1:0',
        '-i', 100,
    );
    my $shim = catfile($config->{shim_dir}, 'libpulse.so.0');
    my %saved = %ENV;
    local %ENV = %saved;
    $ENV{LD_PRELOAD} = join(':', grep { length } ($shim, ($ENV{LD_PRELOAD} // '')));
    $ENV{LD_LIBRARY_PATH} = join(':', grep { length } (
        $config->{shim_dir}, ($ENV{LD_LIBRARY_PATH} // '')
    ));
    $ENV{SOLOIST_SHIM_OUT} = $config->{fifo};
    $ENV{SOLOIST_SHIM_FORMAT} = 's16';
    $ENV{SOLOIST_SHIM_RATE} = '44100';
    $ENV{SOLOIST_SHIM_MODE} = 'live-ring';
    $ENV{SOLOIST_SHIM_RING_MS} = '200';
    $ENV{SOLOIST_SHIM_LOG} = $prefs->get('diagnosticMode') ? '1' : '0';
    Plugins::SoloistBrowse::Diagnostics::stage(
        'shim-preload',
        account => $account_id,
        shim => $shim,
        fifo => $config->{fifo},
        format => 's16le-44100-stereo',
        preload => 'set',
    );

    my $log_path = catfile($config->{cache_dir}, 'soloist.log');
    open(my $child_log, '>>', $log_path)
        or return $self->_start_failed(
            $account_id, "cannot open Soloist log '$log_path': $!"
        );
    $daemon->{log_fh} = $child_log;
    my $had_stderr_tie = defined tied(*STDERR);
    untie *STDERR if $had_stderr_tie;
    my $spawn_error;
    eval {
        require Proc::Background;
        $daemon->{proc} = Proc::Background->new(
            {
                die_upon_destroy => 1,
                stdout => $child_log,
                stderr => $child_log,
            },
            @args,
        );
        die "could not spawn Soloist\n" unless $daemon->{proc};
        1;
    } or $spawn_error = $@ || 'could not spawn Soloist';
    tie *STDERR, 'Slim::Utils::Log::Trapper' if $had_stderr_tie;
    return $self->_start_failed($account_id, $spawn_error) if $spawn_error;
    my $pid = eval { $daemon->{proc}->pid } || 'unknown';
    Plugins::SoloistBrowse::Diagnostics::stage(
        'process-spawned', account => $account_id, pid => $pid,
        binary => $config->{binary}, log => $log_path,
    );

    Slim::Utils::Timers::setTimer(
        $daemon,
        Time::HiRes::time() + $self->{poll_interval},
        sub { $self->_poll_start($account_id) },
    );
    return 1;
}

sub play {
    my ($self, %args) = @_;
    Plugins::SoloistBrowse::Diagnostics::stage(
        'runtime-play-enter',
        account => $args{account_id}, uri => $args{uri},
    );
    my $callback = exists $args{callback} ? $args{callback} : sub { };
    unless (ref($callback) eq 'CODE') {
        Plugins::SoloistBrowse::Diagnostics::failure(
            'runtime-play-enter', 'callback is not a CODE reference',
            account => $args{account_id},
        );
        Carp::croak('callback must be a CODE reference');
    }
    my $daemon = $self->{daemons}{$args{account_id}};
    unless ($daemon) {
        Plugins::SoloistBrowse::Diagnostics::failure(
            'runtime-play-enter', 'Soloist account daemon is not running',
            account => $args{account_id}, uri => $args{uri},
        );
        die "Soloist account is not running\n";
    }
    my $ws = $daemon->{ws};
    unless ($ws) {
        Plugins::SoloistBrowse::Diagnostics::failure(
            'runtime-play-enter', 'Soloist control socket is not ready',
            account => $args{account_id}, uri => $args{uri},
        );
        die "Soloist control socket is not ready\n";
    }
    $self->_finish_pending($daemon, 'superseded by newer play request')
        if $daemon->{pending};
    $daemon->{pending} = {
        uri => $args{uri},
        position_ms => int($args{position_ms} || 0),
        callback => $callback,
        sent_at => Time::HiRes::time(),
    };

    # This is SpotOn's tested wire contract. position_ms is sent only after
    # the matching track_changed echo as a separate seek command.
    my $sent = $ws->sendCommand('play', uri => $args{uri});
    unless ($sent) {
        delete $daemon->{pending};
        Plugins::SoloistBrowse::Diagnostics::failure(
            'play-command-sent', 'control socket rejected play',
            account => $args{account_id}, uri => $args{uri},
        );
        die "Soloist control socket refused play\n";
    }
    Plugins::SoloistBrowse::Diagnostics::stage(
        'play-command-sent',
        account => $args{account_id}, uri => $args{uri},
        position_ms => int($args{position_ms} || 0),
    );
    Slim::Utils::Timers::setTimer(
        $daemon,
        Time::HiRes::time() + 10,
        sub { $self->_play_timeout($args{account_id}) },
    );
    return 1;
}

sub pause {
    my ($self, $account_id) = @_;
    my $daemon = $self->{daemons}{$account_id} or return 1;
    if (my $ws = $daemon->{ws}) {
        $ws->sendCommand('pause');
    }
    return 1;
}

sub stop {
    my ($self, $account_id) = @_;
    my $daemon = delete $self->{daemons}{$account_id} or return;
    Slim::Utils::Timers::killTimers($daemon);
    $daemon->{ws}->disconnect if $daemon->{ws};
    $self->_finish_pending($daemon, 'Soloist account stream stopped');
    close $daemon->{log_fh} if $daemon->{log_fh};
    $daemon->{proc}->die if $daemon->{proc} && $daemon->{proc}->alive;
    unlink $daemon->{fifo} if $daemon->{fifo} && -p $daemon->{fifo};
    return 1;
}

sub fifoFor {
    my ($self, $account_id) = @_;
    my $daemon = $self->{daemons}{$account_id} or return;
    return $daemon->{fifo};
}

sub streamInfo {
    my ($self, $account_id) = @_;
    my $daemon = $self->{daemons}{$account_id} or return;
    return {
        fifoPath => $daemon->{fifo},
        contentType => 'pcm',
        codec => 's16le',
        samplesize => 16,
        samplerate => 44100,
        channels => 2,
        bitrate => 1_411_200,
    };
}

sub shutdown {
    my ($self) = @_;
    $self->stop($_) for keys %{ $self->{daemons} };
}

sub _config {
    my ($self, $account_id) = @_;
    unless (defined $account_id && length $account_id) {
        return $self->_config_failure($account_id, 'account id is missing');
    }
    unless ($account_id =~ /\A[A-Za-z0-9_.-]{1,128}\z/) {
        return $self->_config_failure($account_id, 'invalid account id');
    }

    my $binary = $prefs->get('soloistBinary') || '';
    my $shim_dir = $prefs->get('pcmShimDir') || '';
    my $api_key = $prefs->get('apiKey') || '';
    return $self->_config_failure($account_id, 'Soloist binary is not configured')
        unless -f $binary && -x $binary;
    my $shim = catfile($shim_dir, 'libpulse.so.0');
    return $self->_config_failure(
        $account_id, 'PCM shim libpulse.so.0 is missing or unreadable'
    ) unless -f $shim && -r $shim;
    return $self->_config_failure($account_id, 'Soloist API key is not configured')
        unless length $api_key;

    my $root = catdir(
        $server_prefs->get('cachedir'),
        'soloistbrowse',
        $account_id,
    );
    # Keep Soloist's data directory at the account root. SpotOn-compatible
    # credentials intake writes credentials.json there, and Soloist owns the
    # ws.port/soloist.pid siblings in the same account scope.
    my $data_dir = $root;
    my $cache_dir = catdir($root, 'cache');
    my $fifo = catfile($root, 'audio.pcm');
    eval {
        make_path($root, $cache_dir);
        unlink catfile($data_dir, 'ws.port');
        unlink catfile($data_dir, 'ws.addr');
        unlink catfile($data_dir, 'soloist.pid');
        if (-e $fifo) {
            unlink $fifo or die "cannot replace FIFO '$fifo': $!\n";
        }
        mkfifo($fifo, 0660) == 0 or die "cannot create FIFO '$fifo': $!\n";
        1;
    } or return $self->_config_failure(
        $account_id, $@ || 'cannot initialize account runtime directories'
    );

    Plugins::SoloistBrowse::Diagnostics::stage(
        'runtime-config',
        account => $account_id, result => 'valid',
        binary => $binary, shim => $shim, fifo => $fifo,
    );
    return ({
        account_id => $account_id,
        binary => $binary,
        shim_dir => $shim_dir,
        api_key => $api_key,
        data_dir => $data_dir,
        cache_dir => $cache_dir,
        fifo => $fifo,
        device_name => 'SoloistBrowse ' . substr($account_id, 0, 8),
    }, undef);
}

sub _config_failure {
    my ($self, $account_id, $error) = @_;
    Plugins::SoloistBrowse::Diagnostics::failure(
        'runtime-config', $error, account => $account_id,
    );
    return (undef, $error);
}

sub _poll_start {
    my ($self, $account_id) = @_;
    my $daemon = $self->{daemons}{$account_id} or return;
    return unless $daemon->{state} eq 'starting';

    if (!$daemon->{proc}->alive) {
        return $self->_start_failed($account_id, 'Soloist exited before announcing its control port');
    }
    my $port_file = catfile($daemon->{data_dir}, 'ws.port');
    my ($port) = Plugins::SoloistBrowse::WsPortFile::readPort($port_file);
    if ($port) {
        Plugins::SoloistBrowse::Diagnostics::stage(
            'ws-port', account => $account_id, port => $port,
        );
        require Plugins::SoloistBrowse::SoloistWS;
        $daemon->{view} = bless({
            name => $daemon->{device_name},
            data_dir => $daemon->{data_dir},
            proc => $daemon->{proc},
        }, 'Plugins::SoloistBrowse::Runtime::DaemonView');
        $daemon->{ws} = Plugins::SoloistBrowse::SoloistWS->new(
            daemon => $daemon->{view},
            mac => $account_id,
            port => $port,
        );
        $daemon->{ws}->onEvent(sub { $self->_on_event($account_id, @_) });
        my $connected = eval {
            $daemon->{ws}->connect;
            1;
        };
        unless ($connected) {
            return $self->_start_failed(
                $account_id, $@ || 'WebSocket connect call failed'
            );
        }
        Plugins::SoloistBrowse::Diagnostics::stage(
            'ws-connect-call', account => $account_id, port => $port, result => 'ok',
        );
        Slim::Utils::Timers::setTimer(
            $daemon,
            Time::HiRes::time() + $self->{auth_timeout},
            sub { $self->_auth_timeout($account_id) },
        );
        return;
    }

    if (Time::HiRes::time() - $daemon->{spawned_at} > $self->{start_timeout}) {
        return $self->_start_failed(
            $account_id,
            'Soloist did not announce a control port within the startup timeout: '
            . Plugins::SoloistBrowse::WsPortFile::describe(
                $port_file, $daemon->{spawned_at}
            ),
        );
    }
    Slim::Utils::Timers::setTimer(
        $daemon,
        Time::HiRes::time() + $self->{poll_interval},
        sub { $self->_poll_start($account_id) },
    );
}

sub _on_event {
    my ($self, $account_id, $event) = @_;
    my $daemon = $self->{daemons}{$account_id} or return;
    return unless ref($event) eq 'HASH';
    if (($event->{type} // '') eq '_transport' && ($event->{state} // '') eq 'open') {
        Plugins::SoloistBrowse::Diagnostics::stage(
            'ws-connected', account => $account_id, result => 'open',
        );
    }
    if (($event->{type} // '') eq '_transport' && ($event->{state} // '') eq 'closed') {
        Plugins::SoloistBrowse::Diagnostics::failure(
            'ws-transport', 'control connection closed',
            account => $account_id, daemon_state => $daemon->{state},
        );
        return $self->_start_failed($account_id, 'Soloist control socket closed during startup')
            if $daemon->{state} eq 'starting';
        $daemon->{state} = 'down';
    }
    if (($event->{type} // '') eq 'auth_state') {
        unless ($event->{logged_in}) {
            Plugins::SoloistBrowse::Diagnostics::stage(
                'ws-auth-wait',
                account => $account_id, result => 'logged_out',
            );
            return;
        }
        return if $daemon->{state} eq 'ready';
        Slim::Utils::Timers::killTimers($daemon, \&_auth_timeout);
        $daemon->{state} = 'ready';
        Plugins::SoloistBrowse::Diagnostics::stage(
            'ws-authenticated', account => $account_id, result => 'logged_in',
        );
        my @ready = splice @{ $daemon->{ready} || [] };
        @{ $daemon->{errors} } = ();
        $self->_invoke_callback(
            'runtime-start-success-callback', $account_id, $_
        ) for @ready;
        Slim::Utils::Timers::setTimer(
            $daemon, Time::HiRes::time() + 5,
            sub { $self->_watch_process($account_id) },
        );
    }
    if (my $pending = $daemon->{pending}) {
        my $type = $event->{type} // '';
        my $uri = ref($event->{item}) eq 'HASH' ? ($event->{item}{uri} // '') : '';
        if ($type eq 'track_changed' && $uri eq $pending->{uri}) {
            Plugins::SoloistBrowse::Diagnostics::stage(
                'track-confirmed', account => $account_id, uri => $uri,
            );
            if ($pending->{position_ms} > 0) {
                unless ($daemon->{ws}->sendCommand(
                    'seek', position_ms => $pending->{position_ms}
                )) {
                    return $self->_finish_pending(
                        $daemon, 'Soloist refused the post-start seek'
                    );
                }
            }
            $self->_finish_pending($daemon, undef);
            delete $daemon->{first_audio_at};
            Slim::Utils::Timers::setTimer(
                $daemon,
                Time::HiRes::time() + 10,
                sub { $self->_audio_timeout($account_id) },
            );
            return;
        }
        if ($type eq 'error') {
            $self->_finish_pending(
                $daemon,
                'Soloist rejected ' . ($event->{command} // 'play') . ': '
                . ($event->{message} // 'unknown error'),
            );
        }
    }
}

sub _auth_timeout {
    my ($self, $account_id) = @_;
    my $daemon = $self->{daemons}{$account_id} or return;
    return if $daemon->{state} eq 'ready';
    $self->_start_failed(
        $account_id,
        "Soloist never reported logged_in=true within $self->{auth_timeout} seconds; "
        . 'credentials.json is for LMS '
        . 'browse APIs, while Soloist requires its Connect device to be '
        . 'authorized in the Spotify app at least once'
    );
}

sub _watch_process {
    my ($self, $account_id) = @_;
    my $daemon = $self->{daemons}{$account_id} or return;
    if (!$daemon->{proc} || !$daemon->{proc}->alive) {
        $log->warn(
            'Soloist process for account ' . _mask($account_id) . ' exited; inspect '
            . catfile($daemon->{cache_dir}, 'soloist.log')
        );
        $self->stop($account_id);
        return;
    }
    Slim::Utils::Timers::setTimer(
        $daemon, Time::HiRes::time() + 5,
        sub { $self->_watch_process($account_id) },
    );
}

sub _start_failed {
    my ($self, $account_id, $message) = @_;
    my $daemon = $self->{daemons}{$account_id};
    return 0 unless $daemon;
    $message =~ s/\s+\z// if defined $message;
    Plugins::SoloistBrowse::Diagnostics::failure(
        'runtime-start-failed', $message, account => $account_id,
    );
    $daemon->{state} = 'failed';
    my @errors = splice @{ $daemon->{errors} || [] };
    $self->_invoke_callback(
        'runtime-start-error-callback',
        $account_id,
        $_,
        $message || 'Soloist start failed',
    ) for @errors;
    $self->stop($account_id);
    return 0;
}

sub noteFirstAudio {
    my ($self, $account_id, $bytes) = @_;
    my $daemon = $self->{daemons}{$account_id} or return;
    return if $daemon->{first_audio_at};
    $daemon->{first_audio_at} = Time::HiRes::time();
    Slim::Utils::Timers::killTimers($daemon, \&_audio_timeout);
    Plugins::SoloistBrowse::Diagnostics::stage(
        'first-pcm',
        account => $account_id, bytes => $bytes, fifo => $daemon->{fifo},
    );
}

sub _play_timeout {
    my ($self, $account_id) = @_;
    my $daemon = $self->{daemons}{$account_id} or return;
    return unless $daemon->{pending};
    $self->_finish_pending(
        $daemon,
        'Soloist did not echo the requested track within 10 seconds',
    );
}

sub _audio_timeout {
    my ($self, $account_id) = @_;
    my $daemon = $self->{daemons}{$account_id} or return;
    return if $daemon->{first_audio_at};
    Plugins::SoloistBrowse::Diagnostics::failure(
        'no-pcm', 'no FIFO PCM arrived within 10 seconds',
        account => $account_id, fifo => $daemon->{fifo},
        log => catfile($daemon->{cache_dir}, 'soloist.log'),
    );
}

sub _finish_pending {
    my ($self, $daemon, $error) = @_;
    my $pending = delete $daemon->{pending} or return;
    Slim::Utils::Timers::killTimers($daemon, \&_play_timeout);
    unless (ref($pending->{callback}) eq 'CODE') {
        Plugins::SoloistBrowse::Diagnostics::failure(
            'play-callback', 'pending callback is not a CODE reference',
        );
        return;
    }
    $self->_invoke_callback(
        'runtime-play-callback',
        $daemon->{account_id},
        $pending->{callback},
        $error ? 0 : 1,
        $error,
    );
}

sub _invoke_callback {
    my ($self, $stage, $account_id, $callback, @args) = @_;
    unless (ref($callback) eq 'CODE') {
        Plugins::SoloistBrowse::Diagnostics::failure(
            $stage, 'callback is not a CODE reference', account => $account_id,
        );
        return 0;
    }
    my $ok = eval { $callback->(@args); 1 };
    unless ($ok) {
        Plugins::SoloistBrowse::Diagnostics::failure(
            $stage, $@ || 'callback threw',
            account => $account_id,
        );
        return 0;
    }
    return 1;
}

sub _mask {
    my ($account_id) = @_;
    return 'unknown' unless defined $account_id && length $account_id;
    return substr($account_id, 0, 4) . '****';
}

package Plugins::SoloistBrowse::Runtime::DaemonView;

use strict;
use warnings;

sub name { return $_[0]->{name} }
sub dataDir { return $_[0]->{data_dir} }
sub alive { return $_[0]->{proc} && $_[0]->{proc}->alive }

1;

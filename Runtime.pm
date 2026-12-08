package Plugins::SoloistBrowse::Runtime;

use strict;
use warnings;

use File::Path qw(make_path);
use File::Spec::Functions qw(catdir catfile);
use POSIX qw(mkfifo);
use Scalar::Util qw(looks_like_number);

use Slim::Utils::Log;
use Slim::Utils::Prefs;
use Slim::Utils::Timers;
use Time::HiRes ();

use Plugins::SoloistBrowse::WsPortFile ();

my $log = logger('plugin.soloistbrowse');
my $prefs = preferences('plugin.soloistbrowse');
my $server_prefs = preferences('server');

sub new {
    my ($class, %args) = @_;
    return bless {
        daemons => {},
        start_timeout => $args{start_timeout} || 15,
        poll_interval => $args{poll_interval} || 0.1,
    }, $class;
}

sub start {
    my ($self, %args) = @_;
    my $account_id = $args{account_id};
    my $success = $args{success_cb} || sub { };
    my $error = $args{error_cb} || sub { };

    my $old = $self->{daemons}{$account_id};
    if ($old && $old->{state} eq 'ready') {
        $success->();
        return 1;
    }
    if ($old && $old->{state} eq 'starting') {
        push @{ $old->{ready} }, $success;
        push @{ $old->{errors} }, $error;
        return 1;
    }

    my ($config, $config_error) = $self->_config($account_id);
    if ($config_error) {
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

    eval {
        require Proc::Background;
        $daemon->{proc} = Proc::Background->new({ die_upon_destroy => 1 }, @args);
        die "could not spawn Soloist\n" unless $daemon->{proc};
        1;
    } or return $self->_start_failed($account_id, $@ || 'could not spawn Soloist');

    Slim::Utils::Timers::setTimer(
        $daemon,
        Time::HiRes::time() + $self->{poll_interval},
        sub { $self->_poll_start($account_id) },
    );
    return 1;
}

sub play {
    my ($self, %args) = @_;
    my $daemon = $self->{daemons}{$args{account_id}} or die "Soloist account is not running\n";
    my $ws = $daemon->{ws} or die "Soloist control socket is not ready\n";
    return $ws->sendCommand(
        'play',
        uri => $args{uri},
        position_ms => int($args{position_ms} || 0),
    );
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
    return (undef, 'account id is missing') unless defined $account_id && length $account_id;
    return (undef, 'invalid account id')
        unless $account_id =~ /\A[A-Za-z0-9_.-]{1,128}\z/;

    my $binary = $prefs->get('soloistBinary') || '';
    my $shim_dir = $prefs->get('pcmShimDir') || '';
    my $api_key = $prefs->get('apiKey') || '';
    return (undef, 'Soloist binary is not configured') unless -f $binary && -x $binary;
    return (undef, 'PCM shim directory is not configured')
        unless -f catfile($shim_dir, 'libpulse.so.0');
    return (undef, 'Soloist API key is not configured') unless length $api_key;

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
    } or return (undef, $@ || 'cannot initialize account runtime directories');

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
        $daemon->{ws}->connect;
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
    if (($event->{type} // '') eq '_transport' && ($event->{state} // '') eq 'closed') {
        return $self->_start_failed($account_id, 'Soloist control socket closed during startup')
            if $daemon->{state} eq 'starting';
        $daemon->{state} = 'down';
    }
    if (($event->{type} // '') eq 'auth_state') {
        unless ($event->{logged_in}) {
            return $self->_start_failed(
                $account_id,
                'Soloist is not paired for this account; pair credentials before playback'
            );
        }
        return if $daemon->{state} eq 'ready';
        $daemon->{state} = 'ready';
        my @ready = splice @{ $daemon->{ready} || [] };
        @{ $daemon->{errors} } = ();
        $_->() for @ready;
        Slim::Utils::Timers::setTimer(
            $daemon, Time::HiRes::time() + 5,
            sub { $self->_watch_process($account_id) },
        );
    }
}

sub _watch_process {
    my ($self, $account_id) = @_;
    my $daemon = $self->{daemons}{$account_id} or return;
    if (!$daemon->{proc} || !$daemon->{proc}->alive) {
        $log->warn("Soloist process for account $account_id exited");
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
    $log->error("Soloist start failed for account $account_id: $message");
    $daemon->{state} = 'failed';
    my @errors = splice @{ $daemon->{errors} || [] };
    $_->($message || 'Soloist start failed') for @errors;
    $self->stop($account_id);
    return 0;
}

package Plugins::SoloistBrowse::Runtime::DaemonView;

use strict;
use warnings;

sub name { return $_[0]->{name} }
sub dataDir { return $_[0]->{data_dir} }
sub alive { return $_[0]->{proc} && $_[0]->{proc}->alive }

1;

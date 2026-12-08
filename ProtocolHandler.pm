package Plugins::SoloistBrowse::ProtocolHandler;

use strict;
use warnings;

use base qw(IO::Handle);

use Errno qw(EAGAIN EWOULDBLOCK);
use Fcntl qw(O_NONBLOCK O_RDWR);

use Slim::Utils::Log;

my $log = logger('plugin.soloistbrowse');

Slim::Player::ProtocolHandlers->registerHandler(
    'solobrowse',
    __PACKAGE__,
);

sub parseUrl {
    my ($class_or_url, $maybe_url) = @_;
    my $url = defined $maybe_url ? $maybe_url : $class_or_url;
    return unless defined $url;
    return (
        type => $1,
        id => $2,
        uri => "spotify:$1:$2",
        account_id => $3,
    ) if $url =~ m{\Asolobrowse://(track|episode):([A-Za-z0-9]+)\?account=([A-Za-z0-9_.-]+)\z};
    return;
}

sub isRemote { 1 }
sub isAudioURL { 1 }
sub canSeek { 1 }
sub canHandleTranscode { 0 }
sub canDirectStream { 0 }
sub trackGain { 0 }
sub isRepeatingStream { 1 }
sub contentType { 'wav' }
sub formatOverride { 'wav' }
sub bufferThreshold { 8 }

sub scanUrl {
    my ($class, $url, $args) = @_;
    my $song = $args->{song};
    my $track = $song->currentTrack;
    for my $target ($song, $track) {
        next unless $target;
        $target->bitrate(1_411_200) if $target->can('bitrate');
        $target->samplerate(44_100) if $target->can('samplerate');
        $target->samplesize(16) if $target->can('samplesize');
        $target->channels(2) if $target->can('channels');
    }
    $song->blockalign(4) if $song->can('blockalign');
    $args->{cb}->($track);
}

sub getMetadataFor {
    my ($class, $client) = @_;
    my $song = eval { $client->playingSong || $client->streamingSong };
    my $url = $song && $song->can('track') ? $song->track->url : '';
    require Plugins::SoloistBrowse::Plugin;
    return Plugins::SoloistBrowse::Plugin->metadataForUrl($url) || {
        title => 'Soloist Browse',
    };
}

sub getNextTrack {
    my ($class, $song, $success_cb, $error_cb) = @_;
    my $url = $song->track->url || '';
    my %item = $class->parseUrl($url);
    unless ($item{uri}) {
        $error_cb->('PROBLEM_OPENING', 'Invalid SoloistBrowse URL');
        return;
    }

    my $client = $song->master;
    my $position_ms = $song->can('seekdata')
        && $song->seekdata
        && defined $song->seekdata->{timeOffset}
        ? int($song->seekdata->{timeOffset} * 1000)
        : 0;

    require Plugins::SoloistBrowse::Plugin;
    Plugins::SoloistBrowse::Plugin->preparePlayback(
        account_id => $item{account_id},
        player_id => $client->id,
        uri => $item{uri},
        position_ms => $position_ms,
        callback => sub {
            my ($ready, $error) = @_;
            if (!$ready) {
                $error_cb->('PROBLEM_OPENING', $error || 'Soloist start failed');
                return;
            }
            $success_cb->();
        },
    );
}

sub new {
    my ($class, $args) = @_;
    my %item = $class->parseUrl($args->{url});
    unless ($item{uri}) {
        $log->error("invalid SoloistBrowse stream URL '$args->{url}'");
        return;
    }

    require Plugins::SoloistBrowse::Plugin;
    my $info = Plugins::SoloistBrowse::Plugin->streamInfo($item{account_id});
    unless ($info && -p $info->{fifoPath}) {
        $log->error("account '$item{account_id}' has no PCM FIFO");
        return;
    }

    my $self = $class->SUPER::new();
    unless (sysopen($self, $info->{fifoPath}, O_RDWR | O_NONBLOCK)) {
        $log->error("cannot open PCM FIFO '$info->{fifoPath}': $!");
        return;
    }
    binmode($self);

    my $song = $args->{song};
    my $duration = $song && $song->duration ? $song->duration : 0;
    my $position = $song && $song->can('seekdata') && $song->seekdata
        ? ($song->seekdata->{timeOffset} || 0)
        : 0;
    ${*$self}{prefix} = _wav_header();
    ${*$self}{audio_bytes_left} = $duration > $position
        ? int(($duration - $position) * 44100 * 2 * 2)
        : undef;
    ${*$self}{url} = $args->{url};
    ${*$self}{account_id} = $item{account_id};
    ${*$self}{client_id} = eval { $args->{client}->master->id } || '';
    ${*$self}{first_audio_logged} = 0;
    return $self;
}

sub sysread {
    my ($self, undef, $length, $offset) = @_;
    $offset ||= 0;
    my $prefix = ${*$self}{prefix};
    if (length $prefix) {
        my $chunk = substr($prefix, 0, $length, '');
        ${*$self}{prefix} = $prefix;
        $offset ? substr($_[1], $offset) = $chunk : ($_[1] = $chunk);
        return length $chunk;
    }

    my $left = ${*$self}{audio_bytes_left};
    return 0 if defined $left && $left == 0;
    $length = $left if defined $left && $left < $length;
    my $read = CORE::sysread($self, $_[1], $length, $offset);
    if (!defined $read && ($! == EAGAIN || $! == EWOULDBLOCK)) {
        $! = EWOULDBLOCK;
        return;
    }
    ${*$self}{audio_bytes_left} -= $read
        if $read && defined ${*$self}{audio_bytes_left};
    if ($read && !${*$self}{first_audio_logged}) {
        ${*$self}{first_audio_logged} = 1;
        eval {
            require Plugins::SoloistBrowse::Plugin;
            Plugins::SoloistBrowse::Plugin->noteFirstAudio(
                ${*$self}{account_id}, $read
            );
            1;
        } or $log->error("could not publish first PCM milestone: $@");
    }
    return $read;
}

sub getStreamBitrate {
    my ($self, $max_rate) = @_;
    return 1_411_200;
}

sub getSeekData {
    my ($class, $client, $song, $new_time) = @_;
    return { timeOffset => $new_time };
}

sub close {
    my ($self) = @_;
    return $self->SUPER::close();
}

sub _wav_header {
    my $data_size = 0xffffffff;
    my $byte_rate = 44100 * 2 * 16 / 8;
    my $block_align = 2 * 16 / 8;
    return 'RIFF'
        . pack('V', (36 + $data_size) & 0xffffffff)
        . 'WAVEfmt '
        . pack('VvvVVvv', 16, 1, 2, 44100, $byte_rate, $block_align, 16)
        . 'data'
        . pack('V', $data_size);
}

1;

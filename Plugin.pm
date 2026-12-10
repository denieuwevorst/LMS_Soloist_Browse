package Plugins::SoloistBrowse::Plugin;

use strict;
use warnings;

use base qw(Slim::Plugin::OPMLBased);

use Slim::Utils::Cache;
use Slim::Utils::Log;
use Slim::Utils::Prefs;
use Slim::Utils::Timers;
use Digest::MD5 qw(md5_hex);
use Time::HiRes;

use Plugins::SoloistBrowse::Menu;
use Plugins::SoloistBrowse::Lifecycle;
use Plugins::SoloistBrowse::Runtime;

use constant SOLOISTBROWSE_CACHE_VERSION => 1;

our $VERSION = '0.1.0';

my $prefs = preferences('plugin.soloistbrowse');
my $cache = Slim::Utils::Cache->new('soloistbrowse', SOLOISTBROWSE_CACHE_VERSION);
my $log = logger('plugin.soloistbrowse');
my ($runtime, $lifecycle);

sub initPlugin {
    my ($class) = @_;

    $prefs->init({
        accounts => {},
        activeAccount => '',
        recentSearches => [],
        soloistBinary => '',
        pcmShimDir => '',
        apiKey => '',
        idleTimeout => 20,
        diagnosticMode => 0,
    });

    require Plugins::SoloistBrowse::ProtocolHandler;

    $runtime = Plugins::SoloistBrowse::Runtime->new();
    $lifecycle = Plugins::SoloistBrowse::Lifecycle->new(
        driver => $runtime,
        idle_timeout => $prefs->get('idleTimeout') || 20,
        timer => sub {
            my ($delay, $code) = @_;
            my $context = bless({}, 'Plugins::SoloistBrowse::Plugin::Timer');
            Slim::Utils::Timers::setTimer(
                $context, Time::HiRes::time() + $delay, $code
            );
            return [$context, $code];
        },
        cancel_timer => sub {
            my ($timer) = @_;
            Slim::Utils::Timers::killTimers(@$timer) if ref $timer eq 'ARRAY';
        },
    );

    require Plugins::SoloistBrowse::API::SpClient;
    require Plugins::SoloistBrowse::API::Login5;
    require Plugins::SoloistBrowse::API::Pathfinder;
    Plugins::SoloistBrowse::API::SpClient->reset();
    Plugins::SoloistBrowse::API::Login5->reset();
    Plugins::SoloistBrowse::API::Pathfinder->reset();

    if (main::WEBUI) {
        require Plugins::SoloistBrowse::Settings;
        Plugins::SoloistBrowse::Settings->new();
    }

    Slim::Control::Request::subscribe(
        \&_onPlaylistStop,
        [['playlist'], ['stop', 'pause']],
    );

    $class->SUPER::initPlugin(
        feed => \&Plugins::SoloistBrowse::Menu::handleFeed,
        tag => 'soloistbrowse',
        menu => 'radios',
        is_app => 1,
        weight => 100,
    );
}

sub shutdownPlugin {
    my ($class) = @_;
    Slim::Control::Request::unsubscribe(\&_onPlaylistStop);
    $runtime->shutdown if $runtime;
}

sub preparePlayback {
    my ($class, %args) = @_;
    require Plugins::SoloistBrowse::Diagnostics;
    Plugins::SoloistBrowse::Diagnostics::stage(
        'plugin-prepare-playback',
        account => $args{account_id},
        player => $args{player_id},
        uri => $args{uri},
    );
    unless (ref($args{callback}) eq 'CODE') {
        Plugins::SoloistBrowse::Diagnostics::failure(
            'plugin-prepare-playback', 'callback is not a CODE reference',
            account => $args{account_id},
        );
        return;
    }
    unless ($lifecycle) {
        Plugins::SoloistBrowse::Diagnostics::failure(
            'plugin-prepare-playback', 'lifecycle is not initialized',
            account => $args{account_id},
        );
        $args{callback}->(undef, 'Soloist Browse has not initialized');
        return;
    }
    my $ok = eval { $lifecycle->acquire(%args); 1 };
    if (!$ok) {
        Plugins::SoloistBrowse::Diagnostics::failure(
            'plugin-prepare-playback', $@ || 'lifecycle acquisition failed',
            account => $args{account_id},
        );
        $args{callback}->(undef, $@ || 'Playback lifecycle rejected the request');
    }
}

sub streamInfo {
    my ($class, $account_id) = @_;
    return $runtime ? $runtime->streamInfo($account_id) : undef;
}

sub stopAccount {
    my ($class, $account_id) = @_;
    $lifecycle->shutdown($account_id) if $lifecycle;
}

sub noteFirstAudio {
    my ($class, $account_id, $bytes) = @_;
    $runtime->noteFirstAudio($account_id, $bytes) if $runtime;
}

sub metadataForUrl {
    my ($class, $url) = @_;
    return $cache->get('solobrowse_meta_' . md5_hex($url || ''));
}

sub _onPlaylistStop {
    my ($request) = @_;
    my $client = $request->client or return;
    my $account_id = $prefs->client($client)->get('activeAccount')
        || $prefs->get('activeAccount')
        || '';
    $lifecycle->release($account_id, $client->id) if $account_id && $lifecycle;
}

1;

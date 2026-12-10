use strict;
use warnings;

use Test::More;
use FindBin;
use lib "$FindBin::Bin/..";

BEGIN {
    package Slim::Utils::Log;
    sub logger { return bless {}, __PACKAGE__ }
    sub import {
        no strict 'refs';
        *{caller() . '::logger'} = \&logger;
    }
    sub error { }
    sub warn { }
    $INC{'Slim/Utils/Log.pm'} = __FILE__;

    package Slim::Player::ProtocolHandlers;
    sub import { }
    sub registerHandler {
        my ($class, $scheme, $handler) = @_;
        $main::registered_scheme = $scheme;
        $main::registered_handler = $handler;
    }
    $INC{'Slim/Player/ProtocolHandlers.pm'} = __FILE__;

    package Slim::Utils::Prefs;
    sub import {
        no strict 'refs';
        *{caller() . '::preferences'} = \&preferences;
    }
    sub preferences { return bless { values => {} }, __PACKAGE__ }
    sub get { return $_[0]{values}{$_[1]} }
    sub set { $_[0]{values}{$_[1]} = $_[2] }
    sub client { return bless { values => {} }, __PACKAGE__ }
    $INC{'Slim/Utils/Prefs.pm'} = __FILE__;

    package Slim::Utils::Cache;
    sub new { return bless {}, __PACKAGE__ }
    sub get { }
    sub set { }
    $INC{'Slim/Utils/Cache.pm'} = __FILE__;

    package Slim::Utils::Strings;
    sub import {
        no strict 'refs';
        *{caller() . '::cstring'} = \&cstring;
    }
    sub cstring { return $_[1] // '' }
    $INC{'Slim/Utils/Strings.pm'} = __FILE__;
}

require "$FindBin::Bin/../Diagnostics.pm";
$INC{'Plugins/SoloistBrowse/Diagnostics.pm'} = __FILE__;
require "$FindBin::Bin/../ProtocolHandler.pm";
require "$FindBin::Bin/../Menu.pm";

is($main::registered_scheme, 'solobrowse', 'playback protocol has its own LMS scheme');
is($main::registered_handler, 'Plugins::SoloistBrowse::ProtocolHandler', 'protocol handler is registered');

my %track = Plugins::SoloistBrowse::ProtocolHandler->parseUrl(
    'solobrowse://track:AbC123?account=acct-1'
);
is($track{uri}, 'spotify:track:AbC123', 'track URL maps to truthful Spotify URI');
is($track{account_id}, 'acct-1', 'account is carried with the selected item');
my %episode = Plugins::SoloistBrowse::ProtocolHandler->parseUrl(
    'solobrowse://episode:Ep123?account=acct-2'
);
is($episode{uri}, 'spotify:episode:Ep123', 'episode URL maps to Spotify episode URI');
ok(!Plugins::SoloistBrowse::ProtocolHandler->parseUrl(
    'solobrowse://album:bad?account=acct'
), 'album URL is not accepted as audio');

is(Plugins::SoloistBrowse::ProtocolHandler::trackGain(), 0, 'LMS replay gain is 0 dB');
is(Plugins::SoloistBrowse::ProtocolHandler::contentType(), 'wav', 'PCM is exposed through native WAV');
is(Plugins::SoloistBrowse::ProtocolHandler::canSeek(), 1, 'seek contract is enabled');
is(Plugins::SoloistBrowse::ProtocolHandler::canDirectStream(), 0, 'PCM stays on the guarded FIFO path');
is(Plugins::SoloistBrowse::ProtocolHandler::isRepeatingStream(), 1, 'unknown-duration PCM remains open');
is(length(Plugins::SoloistBrowse::ProtocolHandler::_wav_header()), 44, 'native WAV header is 44 bytes');
for my $feed (qw(handleFeed homeFeed searchFeed libraryFeed podcastsFeed)) {
    ok(Plugins::SoloistBrowse::Menu->can($feed), "menu contract supplies $feed");
}

{
    our @PLAYBACK_ARGS;
    my @callback;
    package Plugins::SoloistBrowse::Plugin;
    sub preparePlayback {
        my ($class, %args) = @_;
        push @main::PLAYBACK_ARGS, \%args;
    }
    $INC{'Plugins/SoloistBrowse/Plugin.pm'} = __FILE__;

    package TestTrack;
    sub url { 'solobrowse://track:abc?account=acct' }

    package TestSong;
    sub track { bless {}, 'TestTrack' }
    sub master { bless {}, 'TestClient' }
    sub can { $_[1] eq 'seekdata' ? 1 : 0 }
    sub seekdata { undef }

    package TestClient;
    sub id { 'player-1' }

    package main;
    my ($success, $error);
    Plugins::SoloistBrowse::ProtocolHandler->getNextTrack(
        bless({}, 'TestSong'),
        sub { $success++ },
        sub { $error = $_[1] },
    );
    is(scalar(@PLAYBACK_ARGS), 1, 'getNextTrack invokes async playback preparation');
    my $prepared = $PLAYBACK_ARGS[-1];
    is(ref($prepared->{callback}), 'CODE', 'getNextTrack supplies a CODE completion callback');
    $prepared->{callback}->('acct', undef);
    is($success, 1, 'async readiness callback reaches LMS success signature');
    $error = undef;
    $prepared->{callback}->(undef, 'test failure');
    is($error, 'test failure', 'async failure callback reaches LMS error signature');
}

open(my $menu, '<', "$FindBin::Bin/../Menu.pm") or die $!;
local $/;
my $menu_text = <$menu>;
for my $method (qw(getSavedTracks getSavedAlbums getFollowedArtists getUserPlaylists
                   getSavedShows getRecentlyPlayed getMadeForYou getTopTracks search)) {
    like($menu_text, qr/\b\Q$method\E\b/, "menu exposes $method API contract");
}

open(my $api, '<', "$FindBin::Bin/../API/SpClient.pm") or die $!;
my $api_text = <$api>;
unlike($api_text, qr/Plugins::SpotOn/, 'adapted API has no SpotOn namespace dependency');
like($api_text, qr/Pathfinder/, 'Pathfinder remains the browse/search fallback adapter');

done_testing();

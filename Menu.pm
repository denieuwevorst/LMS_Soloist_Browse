package Plugins::SoloistBrowse::Menu;

use strict;
use warnings;

use Slim::Utils::Cache;
use Slim::Utils::Prefs;
use Slim::Utils::Strings qw(cstring);
use Digest::MD5 qw(md5_hex);

my $prefs = preferences('plugin.soloistbrowse');
my $cache = Slim::Utils::Cache->new('soloistbrowse', 1);

sub handleFeed {
    my ($client, $callback, $args) = @_;
    my $account_id = _accountId($client);
    my @items;

    my $accounts = $prefs->get('accounts') || {};
    if (keys %$accounts > 1) {
        push @items, {
            name => 'Account: ' . (($accounts->{$account_id} || {})->{displayName} || 'Select'),
            type => 'link',
            url => \&accountFeed,
        };
    }
    if (!$account_id) {
        push @items, {
            name => 'Pair a Spotify account in Soloist Browse settings',
            type => 'textarea',
        };
        return $callback->({ items => \@items });
    }

    push @items,
        { name => 'Home', url => \&homeFeed, type => 'link' },
        { name => 'Search', url => \&searchFeed, type => 'link' },
        { name => 'Your Library', url => \&libraryFeed, type => 'link' },
        { name => 'Podcasts', url => \&podcastsFeed, type => 'link' };
    $callback->({ items => \@items });
}

sub homeFeed {
    my ($client, $callback) = @_;
    $callback->({ items => [
        { name => 'Recently Played', url => \&recentlyPlayedFeed, type => 'playlist' },
        { name => 'Made For You', url => \&madeForYouFeed, type => 'link' },
        { name => 'Top Tracks', url => \&topTracksFeed, type => 'playlist' },
    ]});
}

sub libraryFeed {
    my ($client, $callback) = @_;
    $callback->({ items => [
        { name => 'Liked Songs', url => \&likedFeed, type => 'playlist' },
        { name => 'Albums', url => \&albumsFeed, type => 'link' },
        { name => 'Artists', url => \&artistsFeed, type => 'link' },
        { name => 'Playlists', url => \&playlistsFeed, type => 'link' },
    ]});
}

sub podcastsFeed {
    my ($client, $callback) = @_;
    $callback->({ items => [
        { name => 'Saved Shows', url => \&showsFeed, type => 'link' },
        { name => 'Search Episodes', url => \&searchEpisodesFeed, type => 'link' },
    ]});
}

sub accountFeed {
    my ($client, $callback) = @_;
    my $accounts = $prefs->get('accounts') || {};
    my $active = _accountId($client);
    my @items = map {
        my $id = $_;
        {
            name => ($accounts->{$id}{displayName} || $id) . ($id eq $active ? ' *' : ''),
            url => \&switchAccount,
            passthrough => [{ account_id => $id }],
        }
    } sort keys %$accounts;
    $callback->({ items => \@items });
}

sub switchAccount {
    my ($client, $callback, $args, $passthrough) = @_;
    my $id = $passthrough->{account_id};
    my $accounts = $prefs->get('accounts') || {};
    return $callback->({ items => [{ name => 'Unknown account', type => 'textarea' }] })
        unless $accounts->{$id};
    $prefs->client($client)->set('activeAccount', $id);
    $callback->({ items => [{ name => 'Account switched', nextWindow => 'grandparent' }] });
}

sub searchFeed {
    my ($client, $callback, $args) = @_;
    unless (($args->{search} // '') ne '') {
        return $callback->({ items => [{
            name => 'Search Spotify',
            type => 'search',
            url => \&searchResultsFeed,
        }]});
    }
    return searchResultsFeed($client, $callback, $args);
}

sub searchResultsFeed {
    my ($client, $callback, $args) = @_;
    my $query = $args->{search} // '';
    return $callback->({ items => [] }) unless length $query;
    require Plugins::SoloistBrowse::API::SpClient;
    Plugins::SoloistBrowse::API::SpClient->search(
        _accountId($client),
        { q => $query, type => 'track,album,artist,playlist,show,episode', limit => 20, offset => 0 },
        sub {
            my ($data, $error) = @_;
            return _error($callback, $error) unless $data;
            my @items = (
                (map { _trackItem($client, $_) } @{ $data->{tracks}{items} || [] }),
                (map { _albumItem($client, $_) } @{ $data->{albums}{items} || [] }),
                (map { _artistItem($client, $_) } @{ $data->{artists}{items} || [] }),
                (map { _playlistItem($client, $_) } @{ $data->{playlists}{items} || [] }),
                (map { _showItem($client, $_) } @{ $data->{shows}{items} || [] }),
                (map { _episodeItem($client, $_) } @{ $data->{episodes}{items} || [] }),
            );
            push @items, { name => 'No results', type => 'textarea' } unless @items;
            $callback->({ items => \@items });
        },
    );
}

sub searchEpisodesFeed {
    my ($client, $callback) = @_;
    $callback->({ items => [{
        name => 'Search episodes and shows',
        type => 'search',
        url => sub {
            my ($c, $cb, $args) = @_;
            local $args->{search} = $args->{search} // '';
            searchResultsFeed($c, $cb, $args);
        },
    }]});
}

sub recentlyPlayedFeed { _trackListFeed(@_, 'getRecentlyPlayed', 'items') }
sub likedFeed { _trackListFeed(@_, 'getSavedTracks', 'items') }

sub topTracksFeed {
    my ($client, $callback) = @_;
    require Plugins::SoloistBrowse::API::SpClient;
    Plugins::SoloistBrowse::API::SpClient->getTopTracks(
        _accountId($client), { limit => 50, time_range => 'medium_term' }, sub {
            my ($data, $error) = @_;
            return _error($callback, $error) unless $data;
            $callback->({ items => [ map { _trackItem($client, $_) } @{ $data->{items} || [] } ] });
        },
    );
}

sub madeForYouFeed {
    my ($client, $callback) = @_;
    require Plugins::SoloistBrowse::API::SpClient;
    Plugins::SoloistBrowse::API::SpClient->getMadeForYou(_accountId($client), sub {
        my ($data, $error) = @_;
        return _error($callback, $error) unless $data;
        $callback->({ items => [ map { _playlistItem($client, $_) } @{ $data->{items} || [] } ] });
    });
}

sub albumsFeed { _albumListFeed(@_, 'getSavedAlbums') }
sub artistsFeed { _artistListFeed(@_, 'getFollowedArtists') }
sub playlistsFeed { _playlistListFeed(@_, 'getUserPlaylists') }
sub showsFeed { _showListFeed(@_, 'getSavedShows') }

sub albumFeed {
    my ($client, $callback, $args, $pass) = @_;
    require Plugins::SoloistBrowse::API::SpClient;
    Plugins::SoloistBrowse::API::SpClient->getAlbumTracks(
        _accountId($client), $pass->{id}, { limit => 100, offset => 0 }, sub {
            my ($data, $error) = @_;
            return _error($callback, $error) unless $data;
            $callback->({ items => [ map { _trackItem($client, $_) } @{ $data->{items} || [] } ] });
        },
    );
}

sub artistFeed {
    my ($client, $callback, $args, $pass) = @_;
    require Plugins::SoloistBrowse::API::SpClient;
    Plugins::SoloistBrowse::API::SpClient->getArtistAlbums(
        _accountId($client), $pass->{id}, { limit => 50, offset => 0 }, sub {
            my ($data, $error) = @_;
            return _error($callback, $error) unless $data;
            $callback->({ items => [ map { _albumItem($client, $_) } @{ $data->{items} || [] } ] });
        },
    );
}

sub playlistFeed {
    my ($client, $callback, $args, $pass) = @_;
    require Plugins::SoloistBrowse::API::SpClient;
    Plugins::SoloistBrowse::API::SpClient->getPlaylistItems(
        _accountId($client), $pass->{id}, { limit => 100, offset => 0 }, sub {
            my ($data, $error) = @_;
            return _error($callback, $error) unless $data;
            my @items = map { _trackItem($client, $_->{track}) }
                grep { $_->{track} } @{ $data->{items} || [] };
            $callback->({ items => \@items });
        },
    );
}

sub showFeed {
    my ($client, $callback, $args, $pass) = @_;
    require Plugins::SoloistBrowse::API::SpClient;
    Plugins::SoloistBrowse::API::SpClient->getShowEpisodes(
        _accountId($client), $pass->{id}, { limit => 100, offset => 0 }, sub {
            my ($data, $error) = @_;
            return _error($callback, $error) unless $data;
            $callback->({ items => [ map { _episodeItem($client, $_) } @{ $data->{items} || [] } ] });
        },
    );
}

sub _trackListFeed {
    my ($client, $callback, $args, $method, $shape) = @_;
    require Plugins::SoloistBrowse::API::SpClient;
    Plugins::SoloistBrowse::API::SpClient->$method(
        _accountId($client), { limit => 100, offset => 0 }, sub {
            my ($data, $error) = @_;
            return _error($callback, $error) unless $data;
            my @items = map {
                my $track = $_->{track} || $_;
                _trackItem($client, $track)
            } @{ $data->{$shape} || [] };
            $callback->({ items => \@items });
        },
    );
}

sub _albumListFeed {
    my ($client, $callback, $args, $method) = @_;
    require Plugins::SoloistBrowse::API::SpClient;
    Plugins::SoloistBrowse::API::SpClient->$method(
        _accountId($client), { limit => 100, offset => 0 }, sub {
            my ($data, $error) = @_;
            return _error($callback, $error) unless $data;
            $callback->({ items => [
                map { _albumItem($client, $_->{album} || $_) } @{ $data->{items} || [] }
            ]});
        },
    );
}

sub _artistListFeed {
    my ($client, $callback, $args, $method) = @_;
    require Plugins::SoloistBrowse::API::SpClient;
    Plugins::SoloistBrowse::API::SpClient->$method(
        _accountId($client), { limit => 100 }, sub {
            my ($data, $error) = @_;
            return _error($callback, $error) unless $data;
            my $items = $data->{artists}{items} || $data->{items} || [];
            $callback->({ items => [ map { _artistItem($client, $_) } @$items ] });
        },
    );
}

sub _playlistListFeed {
    my ($client, $callback, $args, $method) = @_;
    require Plugins::SoloistBrowse::API::SpClient;
    Plugins::SoloistBrowse::API::SpClient->$method(
        _accountId($client), { limit => 100, offset => 0 }, sub {
            my ($data, $error) = @_;
            return _error($callback, $error) unless $data;
            $callback->({ items => [
                map { _playlistItem($client, $_) } @{ $data->{items} || [] }
            ]});
        },
    );
}

sub _showListFeed {
    my ($client, $callback, $args, $method) = @_;
    require Plugins::SoloistBrowse::API::SpClient;
    Plugins::SoloistBrowse::API::SpClient->$method(
        _accountId($client), { limit => 100, offset => 0 }, sub {
            my ($data, $error) = @_;
            return _error($callback, $error) unless $data;
            $callback->({ items => [
                map { _showItem($client, $_->{show} || $_) } @{ $data->{items} || [] }
            ]});
        },
    );
}

sub _trackItem {
    my ($client, $track) = @_;
    return { ignore => 1 } unless ref $track eq 'HASH' && $track->{id};
    my $uri = $track->{uri} || "spotify:track:$track->{id}";
    my $artist = join(', ', map { $_->{name} // '' } @{ $track->{artists} || [] });
    my $album = ($track->{album} || {})->{name} // '';
    my $duration = ($track->{duration_ms} || 0) / 1000;
    my $url = _playUrl($client, $uri);
    my $image = _image(($track->{album} || {})->{images});
    my $meta = {
        title => $track->{name} || '',
        artist => $artist,
        album => $album,
        duration => $duration,
        cover => $image,
        icon => $image,
        bitrate => '1411.2',
        type => 'PCM',
        spotifyUri => $uri,
    };
    $cache->set('solobrowse_meta_' . md5_hex($url), $meta, 604800);
    return {
        name => join(' - ', grep { length } ($track->{name}, $artist)),
        title => $track->{name} || '',
        artist => $artist,
        album => $album,
        line1 => $track->{name} || '',
        line2 => join(' / ', grep { length } ($artist, $album)),
        url => $url,
        play => $url,
        favorites_url => $url,
        on_select => 'play',
        playall => 1,
        duration => $duration,
        image => $image || 'html/images/cover.png',
        type => 'audio',
    };
}

sub _episodeItem {
    my ($client, $input) = @_;
    return { ignore => 1 } unless ref $input eq 'HASH' && $input->{id};
    my $episode = { %$input, uri => $input->{uri} || "spotify:episode:$input->{id}" };
    my $track = {
        %$episode,
        artists => [{ name => ($episode->{show} || {})->{name} || 'Podcast' }],
        album => { name => '', images => ($episode->{images} || []) },
    };
    return _trackItem($client, $track);
}

sub _albumItem {
    my ($client, $album) = @_;
    return { ignore => 1 } unless ref $album eq 'HASH' && $album->{id};
    return {
        name => $album->{name} || '',
        line1 => $album->{name} || '',
        line2 => join(', ', map { $_->{name} // '' } @{ $album->{artists} || [] }),
        image => _image($album->{images}),
        type => 'playlist',
        url => \&albumFeed,
        passthrough => [{ id => $album->{id} }],
    };
}

sub _artistItem {
    my ($client, $artist) = @_;
    return { ignore => 1 } unless ref $artist eq 'HASH' && $artist->{id};
    return {
        name => $artist->{name} || '',
        image => _image($artist->{images}),
        type => 'link',
        url => \&artistFeed,
        passthrough => [{ id => $artist->{id} }],
    };
}

sub _playlistItem {
    my ($client, $playlist) = @_;
    return { ignore => 1 } unless ref $playlist eq 'HASH' && $playlist->{id};
    return {
        name => $playlist->{name} || '',
        line2 => (($playlist->{owner} || {})->{display_name} || ''),
        image => _image($playlist->{images}),
        type => 'playlist',
        url => \&playlistFeed,
        passthrough => [{ id => $playlist->{id} }],
    };
}

sub _showItem {
    my ($client, $show) = @_;
    return { ignore => 1 } unless ref $show eq 'HASH' && $show->{id};
    return {
        name => $show->{name} || '',
        line2 => $show->{publisher} || '',
        image => _image($show->{images}),
        type => 'link',
        url => \&showFeed,
        passthrough => [{ id => $show->{id} }],
    };
}

sub _playUrl {
    my ($client, $uri) = @_;
    return '' unless $uri =~ /\Aspotify:(track|episode):([A-Za-z0-9]+)\z/;
    return "solobrowse://$1:$2?account=" . _accountId($client);
}

sub _accountId {
    my ($client) = @_;
    return $prefs->get('activeAccount') || '' unless $client;
    return $prefs->client($client)->get('activeAccount')
        || $prefs->get('activeAccount')
        || '';
}

sub _image {
    my ($images) = @_;
    return '' unless ref $images eq 'ARRAY' && @$images;
    return $images->[0]{url} || '';
}

sub _error {
    my ($callback, $error) = @_;
    my $text = ref($error) eq 'HASH' && $error->{error}
        ? ($error->{error} eq 'no_credentials'
            ? 'Pair this account in Soloist Browse settings'
            : 'Spotify request failed')
        : 'Spotify request failed';
    $callback->({ items => [{ name => $text, type => 'textarea' }] });
}

1;

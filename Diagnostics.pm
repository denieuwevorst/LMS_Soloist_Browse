package Plugins::SoloistBrowse::Diagnostics;

use strict;
use warnings;

use Slim::Utils::Log;

my $log = logger('plugin.soloistbrowse');

sub mask_id {
    my ($value) = @_;
    return 'unknown' unless defined $value && !ref($value) && length $value;
    return $value if length($value) <= 4;
    return substr($value, 0, 4) . '****';
}

sub safe {
    my ($value) = @_;
    return 'unknown' unless defined $value && !ref($value);
    $value =~ s/[\r\n\t]+/ /g;
    $value =~ s/\s+/ /g;
    $value =~ s/^\s+|\s+$//g;
    return 'unknown' unless length $value;
    return substr($value, 0, 240);
}

sub spotify_uri {
    my ($uri) = @_;
    return 'invalid' unless defined $uri && !ref($uri)
        && $uri =~ /\Aspotify:(?:track|episode):([A-Za-z0-9]+)\z/;
    return 'spotify:' . substr($uri, 8, 5) . ':' . substr($1, 0, 4) . '****';
}

sub stage {
    my ($stage, %fields) = @_;
    $fields{account} = mask_id($fields{account}) if exists $fields{account};
    $fields{player} = mask_id($fields{player}) if exists $fields{player};
    $fields{uri} = spotify_uri($fields{uri}) if exists $fields{uri};
    my @parts = ('SoloistBrowse playback', 'stage=' . safe($stage));
    for my $key (sort keys %fields) {
        push @parts, safe($key) . '=' . safe($fields{$key});
    }
    $log->warn(join(' ', @parts));
}

sub failure {
    my ($stage, $error, %fields) = @_;
    $error = safe($error);
    $error =~ s/(?:-k|api.?key)[ =:]+\S+/api_key=****/ig;
    stage($stage, %fields, result => 'failed', error => $error);
}

1;

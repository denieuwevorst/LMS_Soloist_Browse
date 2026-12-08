package Plugins::SoloistBrowse::Helper;

# Pairing capability adapter. Soloist is an externally supplied playback
# binary; it is intentionally not advertised as SpotOn's discover helper.

use strict;
use warnings;

use Slim::Utils::Prefs;

my $prefs = preferences('plugin.soloistbrowse');

sub get {
    return $prefs->get('soloistBinary') || '';
}

sub getCapability {
    my ($class, $capability) = @_;
    return 0;
}

1;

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
    sub warn {
        my ($self, $message) = @_;
        push @main::DIAGNOSTIC_LINES, $message;
    }
    $INC{'Slim/Utils/Log.pm'} = __FILE__;
}

require "$FindBin::Bin/../Diagnostics.pm";

Plugins::SoloistBrowse::Diagnostics::stage(
    'fifo-open',
    account => 'account-secret',
    player => 'player-secret',
    uri => 'spotify:track:abcdef123456',
    path => "/tmp/audio\r\ninjected",
);

my $line = $main::DIAGNOSTIC_LINES[-1];
like($line, qr/^SoloistBrowse playback stage=fifo-open /, 'stage is always warning-level playback audit output');
like($line, qr/account=acco\*\*\*\*/, 'account id is masked');
like($line, qr/player=play\*\*\*\*/, 'player id is masked');
like($line, qr/uri=spotify:track:abcd\*\*\*\*/, 'Spotify URI id is masked');
unlike($line, qr/account-secret|player-secret|abcdef123456/, 'full identifiers never enter logs');
unlike($line, qr/[\r\n]/, 'field line breaks are removed');

Plugins::SoloistBrowse::Diagnostics::failure(
    'runtime-config',
    "-k secret-token invalid\r\nsecond line",
    account => 'account-secret',
);
$line = $main::DIAGNOSTIC_LINES[-1];
like($line, qr/result=failed/, 'failure includes explicit result');
like($line, qr/api_key=\*\*\*\*/, 'secret-bearing argv fragments are redacted');
unlike($line, qr/secret-token/, 'secret value is not logged');

done_testing();

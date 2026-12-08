use strict;
use warnings;

use Test::More;
use FindBin;

my $root = "$FindBin::Bin/..";
open(my $runtime, '<', "$root/Runtime.pm") or die $!;
local $/;
my $source = <$runtime>;

like($source, qr/127\.0\.0\.1:0/, 'WebSocket control is loopback-only');
like($source, qr/-z.*1024/s, 'Soloist cache is bounded');
like($source, qr/SOLOIST_SHIM_OUT/, 'shim output is directed to the account FIFO');
like($source, qr/SOLOIST_SHIM_FORMAT.*s16/s, 'shim emits final S16');
like($source, qr/SOLOIST_SHIM_RATE.*44100/s, 'shim emits 44.1 kHz');
like($source, qr/catfile\(\s*\$root,\s*'audio\.pcm'/s, 'there is one FIFO per account');
unlike($source, qr/for\s+.*Slim::Player::Client::clients/, 'runtime does not spawn per player');
unlike(
    $source,
    qr/sendCommand\(\s*'play'\s*,\s*uri\s*=>[^;]+position_ms/s,
    'play wire command does not carry position_ms',
);
like($source, qr/track_changed.*sendCommand\(\s*'seek'/s, 'seek follows confirmed track change');
like($source, qr/first-pcm/, 'runtime records first PCM arrival');
like($source, qr/no-pcm/, 'runtime logs explicit no-audio failure');
like($source, qr/auth-wait.*credentials\.json/s, 'credential/connect authorization mismatch is diagnosed');
like($source, qr/auth_timeout\s*=>.*60/s, 'initial Connect authorization has a bounded 60-second window');

open(my $ws, '<', "$root/SoloistWS.pm") or die $!;
my $ws_source = <$ws>;
like($ws_source, qr/spotify:\(\?:track\|episode\)/, 'control URI validation is track/episode-only');
like($ws_source, qr/position_ms.*int/s, 'seek positions are serialized as numeric milliseconds');

done_testing();

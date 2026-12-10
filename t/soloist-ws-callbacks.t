use strict;
use warnings;

use Test::More;
use FindBin;

BEGIN {
    sub main::INFOLOG () { 0 }
    sub main::DEBUGLOG () { 0 }

    package Slim::Utils::Accessor;
    sub new { return bless {}, $_[0] }
    sub mk_accessor {
        my $class = shift;
        shift while @_ && $_[0] eq 'rw';
        shift if @_ && $_[0] eq 'weak';
        while (@_) {
            my $name = shift;
            next unless defined $name;
            my $method = "${class}::$name";
            no strict 'refs';
            *{$method} = sub {
                my $self = shift;
                $self->{$name} = shift if @_;
                return $self->{$name};
            };
        }
    }
    $INC{'Slim/Utils/Accessor.pm'} = __FILE__;

    package Slim::Utils::Log;
    sub logger { return bless {}, __PACKAGE__ }
    sub import {
        no strict 'refs';
        *{caller() . '::logger'} = \&logger;
    }
    sub warn { }
    sub error { }
    sub info { }
    sub debug { }
    sub is_debug { 0 }
    sub is_info { 0 }
    $INC{'Slim/Utils/Log.pm'} = __FILE__;

    package Slim::Utils::Timers;
    sub import { }
    sub setTimer { }
    sub killTimers { }
    $INC{'Slim/Utils/Timers.pm'} = __FILE__;

    package Slim::Networking::Select;
    sub import { }
    sub addRead { }
    sub removeRead { }
    $INC{'Slim/Networking/Select.pm'} = __FILE__;

    package JSON::XS::VersionOneAndTwo;
    sub import {
        require JSON::XS;
        no strict 'refs';
        *{caller() . '::encode_json'} = \&JSON::XS::encode_json;
        *{caller() . '::decode_json'} = \&JSON::XS::decode_json;
        *{caller() . '::to_json'} = \&JSON::XS::encode_json;
        *{caller() . '::from_json'} = \&JSON::XS::decode_json;
    }
    $INC{'JSON/XS/VersionOneAndTwo.pm'} = __FILE__;
}

use lib "$FindBin::Bin/..";
require "$FindBin::Bin/../SoloistWS.pm";
require "$FindBin::Bin/../Vendor/Protocol/WebSocket/Client.pm";

{
    my $ws = Plugins::SoloistBrowse::SoloistWS->new(mac => 'acct', port => 1234);
    is(ref($ws->onEvent), 'CODE', 'default SoloistWS construction installs a CODE event callback');
    eval { $ws->onEvent(0); 1 };
    like($@, qr/must be a CODE reference/, 'scalar zero is rejected at SoloistWS callback boundary');

    my @events;
    $ws->onEvent(sub { push @events, $_[0] });

    $ws->_sockOpen(1);
    $ws->disconnect;
    is_deeply($events[-1], { type => '_transport', state => 'closed' },
        'deliberate disconnect emits a closed event');

    $ws->_sockOpen(1);
    $ws->_onWsError('broken frame');
    is_deeply($events[-1], { type => '_transport', state => 'closed' },
        'WebSocket error closes and emits exactly through the callback');

    my $before = scalar @events;
    $ws->_onMessage('{not-json');
    is(scalar(@events), $before, 'malformed JSON is rejected before callback dispatch');

    $ws->_onMessage('{"type":"track_changed","item":{"uri":"spotify:track:abc"}}');
    is_deeply($events[-1], {
        type => 'track_changed',
        item => { uri => 'spotify:track:abc' },
    }, 'track echo reaches the runtime callback');
}

{
    my $client = Protocol::WebSocket::Client->new(url => 'ws://127.0.0.1:1234');
    ok($client, 'Protocol WebSocket supports omitted optional callbacks at construction');

    eval { $client->on(error => 0); 1 };
    like($@, qr/on_error callback.*CODE reference/, 'Protocol callback registration rejects scalar zero');

    $client->on(error => undef);
    ok(!exists $client->{on_error}, 'undefined optional callback is omitted');

    $client->on(write => sub { });
    ok(ref($client->{on_write}) eq 'CODE', 'write callback remains a CODE reference');
}

{
    my $client = Protocol::WebSocket::Client->new(url => 'ws://127.0.0.1:1234');
    eval { $client->connect; 1 };
    like($@, qr/write callback is required/, 'missing mandatory connect callback fails explicitly');
}

done_testing();

use strict;
use warnings;

use Test::More;
use FindBin;

BEGIN {
    sub main::INFOLOG () { 0 }
    sub main::DEBUGLOG () { 0 }
    sub main::SCANNER () { 0 }
    sub main::WEBUI () { 0 }

    package JSON::XS::VersionOneAndTwo;
    sub import {
        require JSON::XS;
        no strict 'refs';
        my $caller = caller();
        for my $name (qw(encode_json decode_json to_json from_json)) {
            *{"${caller}::$name"} = \&{"JSON::XS::$name"};
        }
    }
    $INC{'JSON/XS/VersionOneAndTwo.pm'} = __FILE__;

    package Slim::Utils::Log;
    sub logger { return bless {}, __PACKAGE__ }
    sub import {
        no strict 'refs';
        *{caller() . '::logger'} = \&logger;
    }
    sub addLogCategory { return bless {}, __PACKAGE__ }
    sub warn { }
    sub error { }
    sub info { }
    sub debug { }
    sub is_info { 0 }
    sub is_debug { 0 }
    $INC{'Slim/Utils/Log.pm'} = __FILE__;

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
    sub new { return bless { values => {} }, __PACKAGE__ }
    sub get { return $_[0]{values}{$_[1]} }
    sub set { $_[0]{values}{$_[1]} = $_[2] }
    $INC{'Slim/Utils/Cache.pm'} = __FILE__;

    package Slim::Utils::Timers;
    sub import { }
    sub setTimer { }
    sub killTimers { }
    $INC{'Slim/Utils/Timers.pm'} = __FILE__;

    package Slim::Networking::SimpleAsyncHTTP;
    sub import { }
    $INC{'Slim/Networking/SimpleAsyncHTTP.pm'} = __FILE__;

    package Plugins::SoloistBrowse::Plugin;
    sub SOLOISTBROWSE_CACHE_VERSION () { 1 }
    $INC{'Plugins/SoloistBrowse/Plugin.pm'} = __FILE__;
}

my $root = "$FindBin::Bin/..";
require "$root/API/ProtobufLite.pm";
$INC{'Plugins/SoloistBrowse/API/ProtobufLite.pm'} = __FILE__;

for my $file (qw(
    AccountMigration.pm
    Credentials.pm
    Login5.pm
    Pathfinder.pm
    SpClient.pm
    TokenManager.pm
)) {
    my $ok = eval { require "$root/API/$file"; 1 };
    ok($ok, "$file compiles with isolated LMS contracts") or diag($@);
}

done_testing();

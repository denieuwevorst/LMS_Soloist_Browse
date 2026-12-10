use strict;
use warnings;

use Test::More;
use FindBin;
use File::Spec;

my $root = File::Spec->catdir($FindBin::Bin, '..');
for my $path (qw(
    Plugin.pm ProtocolHandler.pm Lifecycle.pm Runtime.pm Menu.pm Settings.pm
    Diagnostics.pm
    install.xml repo.xml strings.txt README.md LICENSE
    API/SpClient.pm API/Login5.pm API/Pathfinder.pm
    contrib/pcm-shim/pulse_shim.c contrib/pcm-shim/Makefile
    HTML/EN/plugins/SoloistBrowse/settings/basic.html
)) {
    ok(-e File::Spec->catfile($root, split m{/}, $path), "$path is present");
}

for my $binary (qw(Bin LMS_Soloist SpotOn)) {
    my $path = File::Spec->catdir($root, $binary);
    ok(!-e $path, "$binary is not redistributed as an upstream binary tree");
}

for my $file (qw(install.xml repo.xml)) {
    open(my $xml, '<', File::Spec->catfile($root, $file)) or die $!;
    local $/;
    my $text = <$xml>;
    like($text, qr/<\?xml\b/, "$file has an XML declaration");
    like($text, qr/<[A-Za-z]/, "$file has an XML root element");
    unlike($text, qr/&&|<\s+\w/, "$file has no obvious invalid XML token");
}

done_testing();

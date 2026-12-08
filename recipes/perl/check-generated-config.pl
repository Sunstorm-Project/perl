# Stored target byteorder is checked by perl-config.py; upstream Config.pm
# recomputes it for the interpreter executing host generators.
use strict;use warnings;use Config;
my %expected=(osname=>'solaris',osvers=>'2.7',version=>'5.42.3',archname=>'sun4-solaris',ptrsize=>4,longsize=>4,ivsize=>4,nvsize=>8,alignbytes=>8);
for my $key(keys %expected){$Config{$key} eq $expected{$key} or die "generated Config mismatch: $key\n";}
$Config{cc} eq $ARGV[0] or die "generated Config compiler mismatch\n";
for my $key(qw(cpp cpprun cppstdin)){
 $Config{$key}=~m{^\Q$ARGV[0]\E\s+-E(?:\s|$)} or die "generated target CPP mismatch: $key\n";
}
$Config{make} or die "missing make binding\n";
$Config{usecrosscompile} or die "target generators lost cross mode\n";
scalar(split /\s+/,$Config{dynamic_ext}) or die "empty XS set\n";
print "generated target Config ABI/compiler/XS gate PASS\n";

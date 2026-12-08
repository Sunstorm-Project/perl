use strict;use warnings;use Config;
$Config{cc} eq '/opt/sst/bin/gcc' or die "native cc: $Config{cc}";
$Config{ld} eq '/opt/sst/bin/gcc' or die 'native linker';
!$Config{usecrosscompile} or die 'cross configuration installed';
for my $key(qw(cpp cpprun cppstdin)){
 $Config{$key}=~m{^/opt/sst/bin/gcc\s+-E(?:\s|$)} or die "native CPP mismatch: $key\n";
}
my @private_roots=@ARGV;
for my $key(qw(ccflags cppflags cpprun cppstdin incpth locincpth usrinc libpth glibpth libspath libsdirs libc ldflags lddlflags hostperl hostgenerate targetdir targetenv run to from)) {
 my $value=$Config{$key}//q{};
 for my $root(@private_roots){index($value,$root)<0 or die "private root in native Config $key=$value";}
 $value!~m{/(?:opt/(?:cross|sysroot|socket-header-shadow)|repair|tmp/sst)} or die "private path in active Config $key=$Config{$key}";
}
print "PASS native Config tools/flags/paths, cross mode disabled\n";

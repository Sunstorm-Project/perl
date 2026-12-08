#!/bin/sh
# Target-only installed interpreter, CORE and complete XS/runtime checks.
set -e
SST_PREFIX=${SST_PREFIX:-/opt/sst}
PERL="$SST_PREFIX/bin/perl"
[ -x "$PERL" ] || { echo "FAIL: missing target Perl"; exit 1; }
"$PERL" - "$SST_PREFIX" <<'PERL_SMOKE'
use strict;
use warnings;
use Config;
use File::Find;
my $prefix=shift @ARGV or die "prefix required\n";
my $root="/var/tmp/sst-perl-smoke-$$";my $created=0;
mkdir($root,0700) or die "scratch mkdir: $!";$created=1;
END {if($created){unlink "$root/io-test";rmdir $root;}}
$^O eq 'solaris' or die "runtime OS $^O\n";
$^V eq v5.42.3 or die "runtime version $^V\n";
open my $binary,'<',$^X or die "$^X: $!";binmode $binary;read($binary,my $elf,52)==52 or die "short interpreter ELF";
substr($elf,0,6) eq "\x7fELF\x01\x02" && unpack('n',substr($elf,18,2))==2 && !(unpack('N',substr($elf,36,4))&0xF00) or die "foreign interpreter";
$Config{cc} eq '/opt/sst/bin/gcc' && !$Config{usecrosscompile} or die "non-native installed Config";
my %expected=(osname=>'solaris',osvers=>'2.7',version=>'5.42.3',archname=>'sun4-solaris',ptrsize=>4,longsize=>4,ivsize=>4,nvsize=>8,byteorder=>'4321',alignbytes=>8);
for my $key (sort keys %expected) { $Config{$key} eq $expected{$key} or die "Config $key=$Config{$key}, expected $expected{$key}\n"; }
length(pack('J',0)) == 4 or die "native integer width\n";
my $arch="$prefix/lib/perl5/5.42.3/sun4-solaris";
for my $name (qw(perl.h XSUB.h EXTERN.h config.h embed.h libperl.a)) { -s "$arch/CORE/$name" or die "missing CORE $name\n"; }
my %test_only=map {$_=>1} qw(XS/APItest XS/Typemap Devel/PPPort);
my ($expected_xs,$loaded)=(0,0);
for my $name (split /\s+/,$Config{dynamic_ext}) {
 next if $test_only{$name};
 my ($base)=$name=~m{([^/]+)$};
 -s "$arch/auto/$name/$base.so" or die "missing installed XS $name\n";
 ++$expected_xs;
 next if $name eq 'threads' || $name eq 'threads/shared';
 (my $module=$name)=~s{/}{::}g;
 eval "require $module; 1" or die "load $module: $@";
 ++$loaded;
}
my $elf_count=0;
find(sub {
 return unless /\.so\z/ && -f $_;
 open my $file,'<',$_ or die "$File::Find::name: $!";
 binmode $file; read($file,my $header,52)==52 or die "short ELF $File::Find::name\n";
 substr($header,0,6) eq "\x7fELF\x01\x02" && unpack('n',substr($header,18,2))==2 && !(unpack('N',substr($header,36,4))&0xF00) or die "foreign/baseline XS $File::Find::name\n";
 ++$elf_count;
},"$arch/auto");
require Cwd; length(Cwd::getcwd()) or die 'getcwd';
require List::Util; List::Util::sum(1,2,3)==6 or die 'sum';
require Digest::SHA; Digest::SHA::sha256_hex('sst') eq '7b8932a7d01817e6e54e4d39151138caaaf577726f29b8a627bfc55da0de2588' or die 'sha256';
require MIME::Base64; MIME::Base64::decode_base64(MIME::Base64::encode_base64('sparc')) eq 'sparc' or die 'base64';
require Encode; unpack('H*',Encode::encode('UTF-8',chr(0x20ac))) eq 'e282ac' or die 'utf8';
unpack('H*',Encode::encode('shiftjis',chr(0x3042))) eq '82a0' or die 'JP codec';
require Unicode::Normalize; Unicode::Normalize::NFC("A\x{30a}") eq "\x{c5}" or die 'NFC';
require POSIX; POSIX::strftime('%Y',gmtime(0)) eq '1970' or die 'strftime';
require Storable; Storable::thaw(Storable::freeze({n=>7}))->{n}==7 or die 'Storable';
require Math::BigInt; Math::BigInt->import(lib=>'FastCalc'); Math::BigInt->new('123456789')->bmul('987654321')->bstr() eq '121932631112635269' or die 'FastCalc';
require Socket; socketpair(my $left,my $right,Socket::AF_UNIX(),Socket::SOCK_STREAM(),0) or die "socketpair $!";
syswrite($left,'sst',3)==3 or die "socket write $!";my $buffer;sysread($right,$buffer,3)==3 && $buffer eq 'sst' or die "socket read $!";
close $left;close $right;
require Fcntl; require IO::File;
my $file=IO::File->new("$root/io-test",Fcntl::O_CREAT()|Fcntl::O_TRUNC()|Fcntl::O_RDWR(),0600) or die "IO::File $!";
print {$file} "target XS\n"; $file->seek(0,0); <$file> eq "target XS\n" or die 'IO roundtrip';$file->close;unlink "$root/io-test";
print "PASS: target Config/CORE, $expected_xs installed base XS, $loaded module loads, $elf_count native XS ELF files, codecs/IO/socket/math/digest\n";

PERL_SMOKE

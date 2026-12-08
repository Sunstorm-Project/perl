#!/bin/sh
# perl/test.sh — runs on the Solaris 7 VM after pkgadd of SSTperl.
# Exit 0 = pass; non-zero = fail (aborts the level).

set -e
SST_PREFIX="${SST_PREFIX:-/opt/sst}"
PERL=${SST_PREFIX}/bin/perl

[ -x "$PERL" ] || { echo "FAIL: $PERL not executable"; exit 1; }

# Architecture sanity — must be a SPARC ELF binary
file "$PERL" | grep -qi sparc \
    || { echo "FAIL: $PERL is not a SPARC ELF binary: $(file $PERL)"; exit 1; }

# Version
$PERL --version | head -2

# Tiny script that exercises core XS modules: IO, POSIX, Cwd, Socket, Fcntl
$PERL -e '
use strict;
use warnings;
use IO::File;
use POSIX qw(strftime);
use Cwd qw(getcwd);
use Socket qw(inet_aton);
use Fcntl qw(O_RDONLY);

my $now = strftime("%Y-%m-%d %H:%M:%S", localtime);
my $cwd = getcwd();
my $loopback = inet_aton("127.0.0.1") or die "inet_aton failed";
my $fh = IO::File->new("/etc/hosts", O_RDONLY) or die "open /etc/hosts: $!";
my @lines = <$fh>;
$fh->close;

print "perl OK: $now cwd=$cwd /etc/hosts lines=", scalar(@lines), "\n";
'
echo "PASS: perl smoke test"

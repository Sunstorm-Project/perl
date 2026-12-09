# Perl testing

Run `test.sh` on Solaris 7 SPARC after installing `SSTperl` and its
dependencies. It checks the installed interpreter, native compiler
configuration, CORE headers and archive, configured XS extensions, module
loading, codecs, file and socket I/O, numeric operations, and digests.

## Solaris 7 SPARC results

The Perl 5.42.3 SVR4 package installed in an emulated SPARCstation 4.
Package integrity and dynamic relocation checks passed. The installed
interpreter reported native Solaris configuration, loaded 40 modules,
and passed codec, I/O, socket, numeric, and digest checks. It contained
42 installable base XS modules and 50 target XS ELF files.

A separate XS extension compiled with the installed GCC 15.3,
headers, and MakeMaker configuration. Both signed integer tests
passed. The native extension build used Solaris base utilities before
the packaged tools in PATH.

The cross-build declined some optional Time::HiRes clock functions
after their test executables could not run on the build host. The
module loaded on Solaris, and these optional functions remain
unqualified.

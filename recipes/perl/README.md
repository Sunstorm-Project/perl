# Perl 5.42.3 for Solaris 7 SPARC

The first Sunstorm release provides the Perl interpreter, standard modules,
and CORE headers and archive for building native extensions. Install the
dependencies listed in `depend` before installing `SSTperl`.

The build uses Solaris 7 SPARC configuration facts from the `perl-hints`
artifact and the matching provenance sidecar. Use the shared package pins
to select the source, GCC toolchain, and build dependencies. Configure the
target with GCC and the SPARC v7, nonthreaded, 32-bit ABI described by
`expected-xs.txt` and the hint recipe. The Linux build uses matching
`miniperl` and `generate_uudmap` helpers to generate sources. The installed
interpreter and extension libraries are built for Solaris.

See [testing.md](testing.md) for verification.

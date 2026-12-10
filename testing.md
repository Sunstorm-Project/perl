# Perl testing

The Solaris 7 SPARC SVR4 package installed and passed pkgchk. It
loaded 40 modules and passed checks for native Config, CORE headers,
SPARC XS modules, codecs, file and socket I/O, numeric operations,
and digests. A separate XS extension built with native GCC 15.3 and
passed both tests with Solaris base utilities first on PATH.

Some optional Time::HiRes clock functions remain unqualified.

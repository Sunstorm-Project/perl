Perl uses an exact-version host miniperl and generate_uudmap only to generate build inputs. The host build is never installed into target staging. A matching host helper cache can be reused with SST_PERL_HOST_HELPERS; its exact source/version, Linux host/compiler identity and miniperl/generate_uudmap/config and consumed host library tree hashes must match. Unstamped or modified caches fail. Only a missing cache runs host Configure, which has no target feature probes. The target build runs Perl's complete upstream make/install, including every configured XS module and CORE/libperl.a.

The hint artifact supplies a native Solaris 7 config.sh plus perl-config-provenance.json. Both are required; there is no fallback to an old committed capture. The producer rejects a different Perl source/version, compiler version/target, scalar ABI or XS set. The qualified 5.42.3 nonthreaded SPARC32 policy is recorded in expected-xs.txt. Optional undeclared DB_File/GDBM_File are excluded during capture. Upstream's test-only XS/APItest, XS/Typemap and Devel/PPPort are built but intentionally excluded by installperl.

The producer preserves the captured config as data and rewrites only explicit host tool/path bindings. It preserves Configure-selected compiler/preprocessor defines and shared-library flags, adding only target sysroot/search paths. Shared COMMON CPU/CPP flags are not injected: changing feature macros after their probes would invalidate the facts. The qualified repair uses conservative v7 and gnu17; switching to micro2/v8 optimization is optional and is not required to fix Perl. Unchanged shell assignments retain their bytes and quotes. It runs extraction .SH generators and configpm, then checks generated Config before make. Upstream Config_heavy dynamically reports byte order for the interpreter executing it: host generators legitimately report the host byte order. Stored target config.sh and target config.h remain big endian; target runtime tests must independently report 4321.

After target installation, a separate configpm run generates native Config.pm/Config_heavy.pl with /opt/sst/bin/gcc and target-only include/library paths. This changes tool bindings, not target ABI/features or extension selection. The staging checks require CORE headers/archive, every installable configured XS library, and no bootstrap customization or build-only shebang. The shared payload gate checks all regular ELF/archive members.

A validated configuration may be reused without feature probes when Perl source/version, target ABI and feature facts remain compatible. The socket flag bridge adds no Configure facts, so the accepted5.42.3 saved facts were reused for a clean CORE/XS rebuild. Version/compiler/ABI/feature-policy changes require explicit cache review; failed or incomplete captures are never promoted. The DAG source/snapshot identity and provenance sidecar identify the inputs. Do not label a new configuration valid solely by renaming archname or copying another version's files.

Target qualification runs the self-contained test.sh on the installed target: interpreter ELF/ABI, native Config tools, CORE files, every installed configured XS, 40 actual module loads, codecs, file/socket I/O, math and hashes. An external XS module must also be compiled with the matching qualified native compiler. The current private 5.42.3 socket rebuild passed QEMU runtime tests; external XS and physical qualification remain separate gates. Existing obsolete package-owned paths require an audited upgrade inventory; this recipe does not delete unrelated legacy trees.

The hint cache fingerprints Perl VERSION, URL and SHA256 plus the configured XS
policy without depending on the finished Perl package. A version/source change
therefore selects fresh facts without a dependency cycle. Unrelated producer
changes do not invalidate the facts cache. Local staging cache fingerprints also
cover authored Python/Perl generators, extension policy and shared helpers.

The repair runtime passed the physical SPARC target checks (40 module loads,
50 installed XS binaries, sockets, codecs, I/O, math, digests and native Config).
Qualification of the complete stripped SVR4 package and external native XS
compilation remain separate gates.

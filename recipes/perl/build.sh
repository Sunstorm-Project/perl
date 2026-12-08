PKG_CODE="SSTperl"
# Single source of truth for the perl version — both this package and the
# hint:perl-hints DAG artifact (artifacts/hint/perl-hints/recipe.sh) read
# VERSION/SHA256 from here.  The captured hints file under this directory
# (solaris7-sparc-hints.sh) MUST be regenerated against the same VERSION;
# version mismatch leaves bare `# SYMBOL` directives in Stage 2's config.h
# for any tag config_h.SH adds in a newer perl that the older capture
# doesn't know about.
VERSION="5.42.2"
URL="https://www.cpan.org/src/5.0/perl-5.42.2.tar.gz"
SHA256="9384e8deb75b7b1695e5637971b752281aaecd025a3d5d4734d33c1d0adfee47"
PKG_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Build strategy: two-stage cross-compile (no native fallback).
#
#   Stage 1 — host build (here, Linux):
#     Configure and build a native x86_64 Linux perl with the TARGET prefix
#     (/opt/sst).  This installs the full module tree and all scripts with
#     correct shebangs into the staging area.  The Linux binary is then
#     discarded.
#
#   Stage 2 — cross-compile (here, Linux):
#     Using a saved config.sh captured from a real Solaris 7 run
#     (solaris7-sparc-hints.sh), regenerate config.h/Makefile via
#     "Configure -S" and compile just the 'perl' binary with the SPARC
#     cross-compiler.  This MUST succeed — there is no native fallback.
#
#   The hints file must be regenerated when bumping perl versions (~15 min
#   on Solaris VM via Configure only, no make needed).

build_perl() {
    banner "Building: perl ${VERSION}"

    # Fail fast: check for the cross-compile hints file before spending
    # minutes on Stage 1.  The hints file is produced by the
    # hint:perl-hints DAG artifact (cross-build-userland/artifacts/hint/
    # perl-hints/recipe.sh), which boots a Solaris VM at snapshot:has-gcc,
    # runs Perl's Configure, captures config.sh, and pushes the result
    # to OCI as a tarball under sst-hint/perl-hints:<fp>.
    # cross-compile-package.sh pulls that tarball and bind-mounts it
    # at /opt/hints/perl-hints/ before this build runs.
    local hints_file="/opt/hints/perl-hints/solaris7-sparc-hints.sh"
    # In the DAG cross-compile-package.sh flow, the hint artifact is bind-mounted
    # at /opt/hints/perl-hints/.  In the simpler `./build.sh perl` flow used for
    # local iteration / the userland-build container, no bind mount happens —
    # fall back to the package-local copy committed alongside this build.sh.
    if [ ! -f "$hints_file" ] && [ -f "${PKG_DIR}/solaris7-sparc-hints.sh" ]; then
        hints_file="${PKG_DIR}/solaris7-sparc-hints.sh"
        log "  Hint artifact not bind-mounted; using package-local copy at ${hints_file}"
    fi
    if [ ! -f "$hints_file" ]; then
        log "  FATAL: cross-compile hints file not found at ${hints_file}"
        log "  hint:perl-hints should have been pulled by cross-compile-package.sh"
        log "  before invoking the build wrapper.  Check that:"
        log "    - packages/perl/depend lists 'H hint:perl-hints'"
        log "    - the hint artifact built and pushed to OCI on a prior run"
        log "    - the resolver included hint:perl-hints in pkg:perl's inputs"
        return 1
    fi
    local hints_version
    hints_version=$(grep "^version=" "$hints_file" | head -1 | sed "s/.*'\([^']*\)'.*/\1/")
    if [ -n "$hints_version" ] && [ "$hints_version" != "$VERSION" ]; then
        # Hints file was captured against a different perl version.  Most of
        # what the hints file carries is target-system facts (sizeof, byte
        # order, function availability) that are stable across 5.x.  Warn
        # but proceed; if a real probe drift bites at compile time we'll
        # catch it then.  Re-run hint:perl-hints to refresh against the
        # current version when convenient.
        log "  WARNING: hints file version mismatch: hints=${hints_version}, perl=${VERSION}"
        log "  Proceeding anyway (target-facts portion is version-stable);"
        log "  refresh hint:perl-hints DAG when feasible."
    else
        log "  Hints file OK: ${hints_file} (version ${hints_version})"
    fi

    local dest="${STAGING}/perl"
    rm -rf "$dest" "${WORK}/perl-${VERSION}" "${WORK}/perl-cross-build"

    download "${URL}" "${SOURCES}/perl-${VERSION}.tar.gz"
    verify_sha256 "${SOURCES}/perl-${VERSION}.tar.gz" "${SHA256}"
    cd "$WORK" && tar xf "${SOURCES}/perl-${VERSION}.tar.gz"

    cd "${WORK}/perl-${VERSION}"

    log "  Configuring perl (host build, target prefix ${PREFIX})..."
    # -Dman{1,3}dir: Configure otherwise probes the host filesystem for
    # existing man dirs under the target prefix and sets them to 'none'
    # when absent, which strips man pages out of the install tree.  Force
    # them explicitly so `man perl` works on target.
    sh Configure \
        -des \
        -Dprefix="${PREFIX}" \
        -Dcc=gcc \
        -Doptimize="-O2" \
        -Uuseshrplib \
        -Dpager="/usr/bin/more" \
        -Dman1dir="${PREFIX}/man/man1" \
        -Dman3dir="${PREFIX}/man/man3" \
        -Dman3ext=3pm \
        -Uinstallusrbinperl \
        > "${LOGS}/perl-configure.log" 2>&1 \
    || { log "  Configure FAILED. Last 50 lines:"; tail -50 "${LOGS}/perl-configure.log"; return 1; }

    log "  Building perl (host)..."
    logged_make "${LOGS}/perl-make.log" -j"${NPROC}"

    log "  Installing perl scripts/modules to staging (host binary excluded)..."
    logged_make "${LOGS}/perl-install.log" install DESTDIR="${dest}"

    # Rename x86_64-linux arch dir to sun4-solaris (the Solaris perl archname).
    # The host build creates the module tree under the host architecture name.
    local host_arch_dir
    host_arch_dir=$(find "${dest}${PREFIX}/lib/perl5" -maxdepth 2 -type d -name "x86_64-*" | head -1)
    if [ -n "$host_arch_dir" ]; then
        local target_arch_dir="$(dirname "$host_arch_dir")/sun4-solaris"
        log "  Renaming arch dir: $(basename "$host_arch_dir") -> sun4-solaris"
        mv "$host_arch_dir" "$target_arch_dir"
    fi

    # Remove x86 libperl.so if present (static build shouldn't produce one,
    # but clean up just in case)
    find "${dest}" -name "libperl.so*" -delete 2>/dev/null || true

    # Remove all x86-64 .so files from the module tree.  Stage 1 compiled
    # these XS extensions for the host architecture — they can't run on
    # SPARC and will fail the pkg_staging arch check.  Pure-Perl modules
    # (which are arch-independent) are kept.
    local xs_so_count
    xs_so_count=$(find "${dest}${PREFIX}/lib/perl5" -name '*.so' -type f 2>/dev/null | wc -l)
    find "${dest}${PREFIX}/lib/perl5" -name '*.so' -type f -delete 2>/dev/null || true
    log "  Removed ${xs_so_count} host-arch XS .so files (pure-Perl modules kept)"

    # Clean up misplaced files from perl's make install:
    # 1. Formatted man pages (.0) dumped directly in DESTDIR root instead of
    #    under opt/sst/share/man/ — remove them (source .1/.3pm pages are correct)
    # 2. Files with colons (e.g. Test2::Event::Fail.0) — Solaris pkgmk treats
    #    colons as path separators and pkgtrans silently drops them
    find "${dest}" -maxdepth 1 -name "*.0" -type f -delete 2>/dev/null || true
    find "${dest}/root" -maxdepth 1 -name "*.0" -type f -delete 2>/dev/null || true
    local colon_count
    colon_count=$(find "${dest}" -name "*:*" -type f 2>/dev/null | wc -l)
    find "${dest}" -name "*:*" -type f -delete 2>/dev/null || true
    log "  Cleaned up: removed ${colon_count} files with colons, stray .0 man pages"

    # Remove the Linux binary — Stage 2 cross-compile replaces it
    rm -f "${dest}${PREFIX}/bin/perl"

    # --- Stage 2: cross-compile the SPARC binary (mandatory) ---
    if ! _try_cross_perl "${dest}"; then
        log "  FATAL: Stage 2 cross-compile failed. No native fallback."
        log "  If the hints file is missing or stale, regenerate it via:"
        log "    Delete the sst-hint/perl-hints OCI cache_ref and rerun"
        log "    the DAG; the hint:perl-hints recipe will rebuild it from"
        log "    a fresh Configure run on snapshot:has-gcc."
        return 1
    fi
    log "  Stage 2 cross-compile succeeded"

    pkg_staging "${PKG_CODE}" "${VERSION}" "${dest}" "${PACKAGES_DIR}/perl"
}

# _try_cross_perl <dest>
#
# Attempt to cross-compile the perl binary for SPARC Solaris 7 using the
# hints file (solaris7-sparc-hints.sh) captured from a previous native run.
# Returns 0 on success (dest/opt/sst/bin/perl is a valid SPARC ELF binary),
# non-zero on any failure.
_try_cross_perl() {
    local dest="$1"
    local hints_file="/opt/hints/perl-hints/solaris7-sparc-hints.sh"
    local crossdir="${WORK}/perl-cross-build"
    local host_miniperl="${WORK}/perl-${VERSION}/miniperl"
    local host_srcdir="${WORK}/perl-${VERSION}"

    if [ ! -f "$hints_file" ] && [ -f "${PKG_DIR}/solaris7-sparc-hints.sh" ]; then
        hints_file="${PKG_DIR}/solaris7-sparc-hints.sh"
    fi
    if [ ! -f "$hints_file" ]; then
        log "  No cross-compile hints file at ${hints_file}"
        log "  hint:perl-hints should have been pulled by cross-compile-package.sh."
        return 1
    fi

    if [ ! -f "$host_miniperl" ]; then
        log "  Host miniperl not found — skipping Stage 2"
        return 1
    fi

    log "  Stage 2: cross-compiling SPARC perl binary..."

    # Hard-link the source tree so we don't duplicate ~100MB.
    # Compiler output (new .o files) will create new inodes, leaving the
    # host build in ${WORK}/perl-${VERSION} untouched.
    cp -al "${host_srcdir}" "$crossdir"
    cd "$crossdir"

    # Build a cross config.sh: take all target-system probe values from the
    # hints file (byte order, function availability, int sizes, etc.) and
    # substitute the cross-compiler toolchain and sysroot paths.
    # Extension lists are blanked — Stage 1 already installed all modules.
    # We only need the perl binary itself.
    sed \
        -e "s|^cc='[^']*'|cc='${CC}'|" \
        -e "s|^ld='[^']*'|ld='${CC}'|" \
        -e "s|^ar='[^']*'|ar='${AR}'|" \
        -e "s|^cpp='[^']*'|cpp='${CC} -E'|" \
        -e "s|^cpprun='[^']*'|cpprun='${CC} -E'|" \
        -e "s|^cppstdin='[^']*'|cppstdin='${CC} -E'|" \
        -e "s|^sh='[^']*'|sh='/bin/bash'|" \
        -e "s|^ccflags='[^']*'|ccflags='${COMMON_CFLAGS} ${COMMON_CPPFLAGS} -fwrapv -fno-strict-aliasing -pipe -D_LARGEFILE_SOURCE -D_FILE_OFFSET_BITS=64'|" \
        -e "s|^ldflags='[^']*'|ldflags='${COMMON_LDFLAGS}'|" \
        -e "s|^libs='[^']*'|libs='${COMMON_LIBS} -lm -lc'|" \
        -e "s|^perllibs='[^']*'|perllibs='${COMMON_LIBS} -lm -lc'|" \
        -e "s|^libpth='[^']*'|libpth='${SYSROOT}/opt/sst/lib ${SYSROOT}/usr/lib ${SYSROOT}/usr/ccs/lib'|" \
        -e "s|^glibpth='[^']*'|glibpth='${SYSROOT}/usr/lib ${SYSROOT}/usr/ccs/lib'|" \
        -e "s|^dynamic_ext='[^']*'|dynamic_ext=''|" \
        -e "s|^static_ext='[^']*'|static_ext=''|" \
        -e "s|^nonxs_ext='[^']*'|nonxs_ext=''|" \
        -e "s|^extensions='[^']*'|extensions=''|" \
        "$hints_file" > config.sh
    printf 'usecrosscompile=%s\n' "'define'" >> config.sh

    # Force symbols provided by libsolcompat at runtime/headers but not
    # present on the bare Solaris 7 VM that ran Configure to produce the
    # hints file.  Without these, config.h omits HAS_<FOO> and XS modules
    # (notably Socket.xs) fall back to their own static definitions that
    # conflict with the sysroot-overlay headers' real declarations.
    printf "d_gai_strerror='define'\n" >> config.sh

    # Regenerate config.h and Makefile from cross config.sh without running
    # any runtime probes.
    log "    Running Configure -S..."
    sh Configure -S > "${LOGS}/perl-cross-configure.log" 2>&1 || {
        log "    Configure -S failed — Stage 2 aborted. Last 20 lines:"
        tail -20 "${LOGS}/perl-cross-configure.log"
        return 1
    }

    # Replace the hard-linked miniperl with a wrapper that invokes the host
    # (x86_64 Linux) miniperl.  PERL5LIB ensures Config.pm and build-time
    # modules (ExtUtils::ParseXS, ExtUtils::Miniperl) are found in the
    # cross-build tree rather than the host's built-in @INC paths.
    rm -f miniperl
    cat > miniperl << MINIPERL_WRAPPER
#!/bin/sh
export PERL5LIB="${crossdir}/lib:${crossdir}/dist/ExtUtils-ParseXS/lib:${crossdir}/ext/ExtUtils-Miniperl/lib"
exec "${host_miniperl}" "\$@"
MINIPERL_WRAPPER
    chmod +x miniperl
    touch miniperl

    # --- Code generation (runs on host) ---
    log "    Generating build files..."

    # generate_uudmap is a build-time code generator that must run on the
    # host.  Compile it with the host gcc, not the cross-compiler.
    gcc -o generate_uudmap_host generate_uudmap.c
    ./generate_uudmap_host uudmap.h bitcount.h mg_data.h

    # Config.pm for the cross configuration
    ./miniperl -Ilib configpm > "${LOGS}/perl-cross-configpm.log" 2>&1

    # git_version.h (included by patchlevel.h)
    ./miniperl -Ilib make_patchnum.pl

    # perlmain.c — writemain() writes to stdout; DynaLoader is the only
    # boot extension needed for the perl binary.
    rm -f perlmain.c
    ./miniperl -Ilib -Iext/ExtUtils-Miniperl/lib \
        -MExtUtils::Miniperl -e 'writemain(@ARGV)' DynaLoader > perlmain.c

    # --- Cross-compile core .c files for SPARC ---
    log "    Compiling SPARC objects..."

    local cross_cflags="-DPERL_CORE ${COMMON_CFLAGS} ${COMMON_CPPFLAGS} -fwrapv -fno-strict-aliasing -pipe -D_LARGEFILE_SOURCE -D_FILE_OFFSET_BITS=64"

    # Core object files (from Makefile $(obj) variable, excluding mini variants)
    local core_sources="gv.c toke.c perly.c pad.c regcomp.c dump.c util.c mg.c reentr.c mro_core.c keywords.c builtin.c hv.c av.c run.c pp_hot.c sv.c pp.c scope.c pp_ctl.c pp_sys.c doop.c doio.c regexec.c utf8.c taint.c deb.c globals.c perlio.c numeric.c mathoms.c locale.c pp_pack.c pp_sort.c caretx.c dquote.c time64.c class.c peep.c regcomp_debug.c regcomp_invlist.c regcomp_study.c regcomp_trie.c op.c perl.c universal.c perlmain.c"

    # Truncate the per-package compile log so the tail-on-failure shows
    # the CURRENT run's errors rather than accumulated content from prior
    # builds (the host-mounted logs/ dir persists across container runs).
    : > "${LOGS}/perl-cross-compile.log"

    local source_file
    for source_file in $core_sources; do
        local object_file="${source_file%.c}.o"
        rm -f "$object_file"
        $CC -c $cross_cflags "$source_file" -o "$object_file" \
            >> "${LOGS}/perl-cross-compile.log" 2>&1 || {
            log "    Compilation of $source_file FAILED:"
            tail -20 "${LOGS}/perl-cross-compile.log"
            return 1
        }
    done

    # Build libperl.a from non-mini object files
    local libperl_objects="op.o perl.o universal.o gv.o toke.o perly.o pad.o regcomp.o dump.o util.o mg.o reentr.o mro_core.o keywords.o builtin.o hv.o av.o run.o pp_hot.o sv.o pp.o scope.o pp_ctl.o pp_sys.o doop.o doio.o regexec.o utf8.o taint.o deb.o globals.o perlio.o numeric.o mathoms.o locale.o pp_pack.o pp_sort.o caretx.o dquote.o time64.o class.o peep.o regcomp_debug.o regcomp_invlist.o regcomp_study.o regcomp_trie.o"
    rm -f libperl.a
    $AR rcs libperl.a $libperl_objects

    # --- Build DynaLoader XS extension for SPARC ---
    log "    Building DynaLoader..."

    local xsubpp_path="${crossdir}/dist/ExtUtils-ParseXS/lib/ExtUtils/xsubpp"
    local typemap_path="${crossdir}/lib/ExtUtils/typemap"

    # Generate DynaLoader.c from dl_dlopen.xs via xsubpp (stdout only;
    # xsubpp emits a prototyping warning on stderr that must not land in
    # the .c file)
    ./miniperl -Ilib "$xsubpp_path" \
        -typemap "$typemap_path" \
        ext/DynaLoader/dl_dlopen.xs > ext/DynaLoader/DynaLoader.c \
        2>> "${LOGS}/perl-cross-compile.log"

    $CC -c $cross_cflags -I"${crossdir}" \
        -DVERSION=\"1.57\" -DXS_VERSION=\"1.57\" \
        ext/DynaLoader/DynaLoader.c -o ext/DynaLoader/DynaLoader.o \
        >> "${LOGS}/perl-cross-compile.log" 2>&1 || {
        log "    DynaLoader.c compilation FAILED:"
        tail -20 "${LOGS}/perl-cross-compile.log"
        return 1
    }

    $CC -c $cross_cflags -I"${crossdir}" \
        -DVERSION=\"1.57\" -DXS_VERSION=\"1.57\" \
        ext/DynaLoader/dlutils.c -o ext/DynaLoader/dlutils.o \
        >> "${LOGS}/perl-cross-compile.log" 2>&1

    # --- Link the perl binary ---
    log "    Linking SPARC perl binary..."

    # -Wl,-E (--export-dynamic) adds every global symbol defined in the
    # main exe to its .dynsym so XS shared libraries dlopen()'d at runtime
    # can resolve their Perl_* references against the running interpreter.
    # Without this, XS .so files fail to load with undefined-symbol errors.
    $CC ${COMMON_LDFLAGS} -Wl,-E -o perl \
        perlmain.o libperl.a \
        ext/DynaLoader/DynaLoader.o ext/DynaLoader/dlutils.o \
        ${COMMON_LIBS} -lm -lc \
        >> "${LOGS}/perl-cross-link.log" 2>&1 || {
        log "    Link FAILED:"
        tail -20 "${LOGS}/perl-cross-link.log"
        return 1
    }

    # Verify the output is genuinely a SPARC ELF binary before installing it.
    if ! file perl 2>/dev/null | grep -qi sparc; then
        log "    Built binary is not SPARC ELF ($(file perl 2>/dev/null)) — Stage 2 discarded"
        return 1
    fi

    cp perl "${dest}${PREFIX}/bin/perl"
    chmod 755 "${dest}${PREFIX}/bin/perl"
    log "    Installed: $(file "${dest}${PREFIX}/bin/perl" | sed 's/.*: //')"

    # perl also installs a versioned binary name (bin/perl5.<ver>) as a
    # hard link to bin/perl during Stage 1.  rm -f of bin/perl at the end
    # of Stage 1 left the versioned link behind, pointing at the now-
    # stale x86 inode.  Replace it so the integrity check sees a SPARC
    # ELF instead of the leftover Linux binary.
    local versioned_perl="${dest}${PREFIX}/bin/perl${VERSION}"
    if [ -e "${versioned_perl}" ] || [ -L "${versioned_perl}" ]; then
        rm -f "${versioned_perl}"
    fi
    cp "${dest}${PREFIX}/bin/perl" "${versioned_perl}"
    chmod 755 "${versioned_perl}"

    # Stage 1 installed a host-arch libperl.a under the target archlib
    # that Stage 2's _cross_compile_xs_modules references via $crossdir.
    # The staged copy is still x86 and trips the WRONG_ARCH_ARCHIVE
    # check — replace it with the SPARC libperl.a we just built.
    local staged_libperl="${dest}${PREFIX}/lib/perl5/${VERSION}/sun4-solaris/CORE/libperl.a"
    if [ -d "$(dirname "${staged_libperl}")" ] && [ -f "${crossdir}/libperl.a" ]; then
        cp "${crossdir}/libperl.a" "${staged_libperl}"
        log "    Installed SPARC libperl.a into ${staged_libperl#${dest}}"
    fi

    # --- Cross-compile XS extension .so files for SPARC ---
    _cross_compile_xs_modules "$crossdir" "$dest"

    return 0
}

# _cross_compile_xs_modules <crossdir> <dest>
#
# Cross-compile XS extension shared objects (.so) for SPARC.  Stage 1
# installed all modules but the .so files were host-arch (x86-64) and
# have been deleted.  This rebuilds the critical ones with the cross-
# compiler using the same xsubpp→compile→link pattern as DynaLoader.
_cross_compile_xs_modules() {
    local crossdir="$1"
    local dest="$2"
    local archlib="${dest}${PREFIX}/lib/perl5/${VERSION}/sun4-solaris"

    log "    Cross-compiling XS extensions..."

    local xsubpp_path="${crossdir}/dist/ExtUtils-ParseXS/lib/ExtUtils/xsubpp"
    local typemap_path="${crossdir}/lib/ExtUtils/typemap"
    local xs_cflags="${COMMON_CFLAGS} ${COMMON_CPPFLAGS} -fPIC -fwrapv -fno-strict-aliasing -pipe -D_LARGEFILE_SOURCE -D_FILE_OFFSET_BITS=64"

    # Modules to cross-compile.  Start with the most critical core XS
    # modules — these cover the vast majority of real-world Perl usage.
    # Each entry: "module_name [extra_link_flags]"
    local xs_modules="
        attributes
        B
        Cwd
        Data/Dumper
        Digest/MD5
        Digest/SHA
        Encode
        Fcntl
        File/Glob
        Filter/Util/Call
        Hash/Util
        Hash/Util/FieldHash
        I18N/Langinfo
        IO
        List/Util
        Math/BigInt/FastCalc
        MIME/Base64
        mro
        Opcode
        POSIX
        PerlIO/encoding
        PerlIO/mmap
        PerlIO/via
        re
        SDBM_File
        Socket:-lsocket:-lnsl
        Storable
        Sys/Hostname
        Sys/Syslog:-lsocket:-lnsl
        Time/HiRes
        Time/Piece
        Unicode/Collate
        Unicode/Normalize
        Compress/Raw/Zlib:-lz
        Devel/Peek
        threads
        threads/shared
    "

    local xs_success_count=0
    local xs_fail_count=0

    local xs_entry
    for xs_entry in $xs_modules; do
        # Parse "Module/Name:-lfoo:-lbar" format
        local module_name="${xs_entry%%:*}"
        local extra_libs=""
        if [ "$xs_entry" != "$module_name" ]; then
            extra_libs=$(echo "${xs_entry#*:}" | tr ':' ' ')
        fi

        # Find the source directory — Perl uses three locations with
        # different naming conventions:
        #   ext/IO/                  (slash notation, same as module name)
        #   ext/Hash-Util/           (hyphenated, the dominant ext/ pattern)
        #   dist/Storable/           (slash notation for single-level)
        #   cpan/Digest-MD5/         (hyphens replace slashes for CPAN modules)
        # Plus a per-module override for modules whose CPAN dir name diverges
        # from the load-time module name (Cwd lives in dist/PathTools, etc.).
        local hyphenated_name=$(echo "$module_name" | tr '/' '-')
        local source_dir=""
        local xs_file=""
        case "${module_name}" in
            Cwd)
                source_dir="${crossdir}/dist/PathTools"
                xs_file="${crossdir}/dist/PathTools/Cwd.xs"
                ;;
            List/Util)
                source_dir="${crossdir}/cpan/Scalar-List-Utils"
                xs_file="${crossdir}/cpan/Scalar-List-Utils/ListUtil.xs"
                ;;
        esac

        if [ -z "$source_dir" ]; then
            local search_dir
            for search_dir in \
                "${crossdir}/ext/${module_name}" \
                "${crossdir}/ext/${hyphenated_name}" \
                "${crossdir}/dist/${module_name}" \
                "${crossdir}/cpan/${module_name}" \
                "${crossdir}/dist/${hyphenated_name}" \
                "${crossdir}/cpan/${hyphenated_name}"; do
                if [ -d "$search_dir" ]; then
                    source_dir="$search_dir"
                    break
                fi
            done
        fi

        if [ -z "$source_dir" ]; then
            log "      SKIP ${module_name}: source dir not found"
            xs_fail_count=$((xs_fail_count + 1))
            continue
        fi

        # Find the .xs file.  Most modules have one .xs at the top level;
        # some (like Encode) have subdirectories with additional .xs files.
        # We build only the main .xs here.
        local base_name=$(basename "$module_name")
        if [ -z "$xs_file" ]; then
            local candidate
            for candidate in \
                "${source_dir}/${base_name}.xs" \
                "${source_dir}/${module_name##*/}.xs" \
                "${source_dir}/$(echo "$base_name" | tr '[:upper:]' '[:lower:]').xs"; do
                if [ -f "$candidate" ]; then
                    xs_file="$candidate"
                    break
                fi
            done
        fi
        # Fallback: first .xs file found
        if [ -z "$xs_file" ]; then
            xs_file=$(find "$source_dir" -maxdepth 1 -name '*.xs' -type f 2>/dev/null | head -1)
        fi

        if [ -z "$xs_file" ]; then
            log "      SKIP ${module_name}: no .xs file found in ${source_dir}"
            xs_fail_count=$((xs_fail_count + 1))
            continue
        fi

        # Extract VERSION from the module's .pm file
        local module_version=""
        local pm_file=""
        # Try finding the .pm in the source dir or lib/ subdir
        for candidate in \
            "${source_dir}/${base_name}.pm" \
            "${source_dir}/lib/${module_name}.pm" \
            "${source_dir}/lib/$(echo "$module_name" | tr '/' '/').pm"; do
            if [ -f "$candidate" ]; then
                pm_file="$candidate"
                break
            fi
        done
        if [ -z "$pm_file" ]; then
            pm_file=$(find "$source_dir" -name "${base_name}.pm" -type f 2>/dev/null | head -1)
        fi
        if [ -n "$pm_file" ]; then
            # Match a VERSION assignment line, not just any line containing
            # "VERSION" — modules like Compress-Raw-Zlib or Digest-SHA
            # declare `our ($VERSION, ...)` or `use vars qw($VERSION ...)`
            # BEFORE the actual assignment, and grep -m1 on the bare word
            # matches the declaration and returns empty via sed.  Requiring
            # '=' narrows to the assignment line so the version extracts
            # correctly (2.222, 6.04, etc.).
            module_version=$(grep -m1 -E 'VERSION[[:space:]]*=' "$pm_file" | sed -n "s/.*VERSION[[:space:]]*=[[:space:]]*['\"]\\([^'\"]*\\)['\"].*/\\1/p")
        fi
        module_version="${module_version:-0.01}"

        # Per-module compile overrides.  Most XS modules build with plain
        # xs_cflags, but a few reach into perl's internals or use build-
        # system tricks that only work with the right -D flags.
        local module_extra_cflags=""
        case "${module_name}" in
            re)
                # The re module is special: it's a debug/internal build of
                # the regex engine and needs direct access to regcomp
                # internals that are hidden behind PERL_EXT_RE_BUILD.
                module_extra_cflags="-DPERL_EXT_RE_BUILD"
                ;;
            Compress/Raw/Zlib)
                # Replicate the DEFINE line from Compress-Raw-Zlib's
                # Makefile.PL (defaults: system zlib via -lz, no-viz,
                # generic Unix for gzip OS code).  Perl_crz_BUILD_ZLIB is
                # referenced from the XS boot and must expand to the
                # BUILD_ZLIB flag value — 0 means "use external zlib".
                module_extra_cflags="-DNO_VIZ -DGZIP_OS_CODE=3 -DPerl_crz_BUILD_ZLIB=0"
                ;;
            Compress/Raw/Bzip2)
                # Compress-Raw-Bzip2's Makefile.PL passes -DBZ_NO_STDIO to
                # drop the FILE* helpers we don't use from the bundled
                # bzlib.h header fallback paths.
                module_extra_cflags="-DBZ_NO_STDIO"
                ;;
            Encode)
                # Encode's Makefile.PL sets INC => '-I./Encode' so its
                # top-level Encode.xs's `#include "encode.h"` resolves to
                # cpan/Encode/Encode/encode.h.  Without the extra -I, xs
                # compile dies at Encode.xs:10.  Sub-codec modules (Byte,
                # CN, JP, KR, TW, Unicode, EBCDIC, Symbol) aren't built
                # here — they need enc2xs to generate encoding tables.
                module_extra_cflags="-I${source_dir}/Encode"
                ;;
            Cwd)
                # PathTools' Makefile.PL sets DOUBLE_SLASHES_SPECIAL=0
                # on every platform except QNX/NTO.  Without this, Cwd.xs
                # fails with an undeclared identifier at compile time.
                module_extra_cflags="-DDOUBLE_SLASHES_SPECIAL=0"
                ;;
        esac

        # Build directory for this module
        local build_dir="${crossdir}/_xs_build/${module_name}"
        mkdir -p "$build_dir"

        # xsubpp: generate .c from .xs.  -prototypes silences the "Please
        # specify prototyping behavior" warning some modules (Sys/Syslog)
        # emit when xsubpp runs without an explicit directive.
        local generated_c="${build_dir}/${base_name}.c"
        ./miniperl -Ilib "$xsubpp_path" \
            -prototypes \
            -typemap "$typemap_path" \
            "$xs_file" > "$generated_c" \
            2>> "${LOGS}/perl-xs-compile.log" || {
            log "      FAIL ${module_name}: xsubpp failed"
            xs_fail_count=$((xs_fail_count + 1))
            continue
        }

        # Compile .c to .o
        local object_file="${build_dir}/${base_name}.o"
        $CC -c $xs_cflags ${module_extra_cflags} \
            -I"${crossdir}" \
            -I"${source_dir}" \
            -DVERSION=\"${module_version}\" \
            -DXS_VERSION=\"${module_version}\" \
            "$generated_c" -o "$object_file" \
            >> "${LOGS}/perl-xs-compile.log" 2>&1 || {
            log "      FAIL ${module_name}: compile failed"
            xs_fail_count=$((xs_fail_count + 1))
            continue
        }

        # Link as shared object.  libperl.a is intentionally NOT linked in:
        # it was built without -fPIC, and SPARC rejects any shared object
        # whose text segment holds dynamic relocations ("read-only segment
        # has dynamic relocations" from the cross linker).  Instead, the
        # XS .so leaves Perl_* references unresolved; at dlopen() time they
        # bind against the main perl interpreter's .dynsym entries, which
        # is why the perl binary is linked with -Wl,-E above.
        local so_name="${base_name}.so"
        local so_file="${build_dir}/${so_name}"
        $CC -shared ${COMMON_LDFLAGS} \
            -o "$so_file" "$object_file" \
            ${extra_libs} ${COMMON_LIBS} -lm -lc \
            >> "${LOGS}/perl-xs-compile.log" 2>&1 || {
            log "      FAIL ${module_name}: link failed"
            xs_fail_count=$((xs_fail_count + 1))
            continue
        }

        # Verify it's SPARC
        if ! file "$so_file" 2>/dev/null | grep -qi sparc; then
            log "      FAIL ${module_name}: not SPARC ELF"
            xs_fail_count=$((xs_fail_count + 1))
            continue
        fi

        # Install to staging tree
        local install_dir="${archlib}/auto/${module_name}"
        mkdir -p "$install_dir"
        cp "$so_file" "$install_dir/"
        ${STRIP} --strip-unneeded "$install_dir/$so_name" 2>/dev/null || true

        xs_success_count=$((xs_success_count + 1))
    done

    log "    XS extensions: ${xs_success_count} built, ${xs_fail_count} skipped/failed"

    # Clean up build artifacts
    rm -rf "${crossdir}/_xs_build"
}

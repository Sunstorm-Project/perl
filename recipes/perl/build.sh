PKG_CODE="SSTperl"
VERSION="5.42.3"
URL="https://www.cpan.org/src/5.0/perl-5.42.3.tar.xz"
SHA256="c9387e1473a1866935cb047ece7c2e0a80767a3acdecb79d4a375f8a95970ddc"
PKG_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Exact-version host executables generate sources only. Every staged byte comes
# from the target source/build, including XS, CORE/libperl.a and native Config.
build_perl() {
    banner "Building: perl ${VERSION}"
    local hints="/opt/hints/perl-hints/solaris7-sparc-hints.sh"
    local provenance="/opt/hints/perl-hints/perl-config-provenance.json"
    local host="${SST_PERL_HOST_HELPERS:-${WORK}/perl-${VERSION}-host}" target="${WORK}/perl-${VERSION}-target"
    local dest="${STAGING}/perl" archive="${SOURCES}/perl-${VERSION}.tar.xz"
    local helper="${PKG_DIR}/perl-config.py"
    [ -s "$hints" ] && [ -s "$provenance" ] || { log 'FATAL: exact-version target configuration and provenance required'; return 1; }
    python3 "$helper" validate --config "$hints" --provenance "$provenance" \
        --version "$VERSION" --source-sha256 "$SHA256" --compiler "$CC" || return 1
    ensure_deps perl || return 1
    download "$URL" "$archive"
    verify_sha256 "$archive" "$SHA256" || return 1
    [ ! -e "$target" ] && [ ! -e "$dest" ] || {
        log 'FATAL: refusing reused Perl build/staging directories'; return 1;
    }
    mkdir -p "$target" "$dest" || return 1
    tar xf "$archive" -C "$target" --strip-components=1 || return 1
    if [ -d "$host" ]; then
        python3 "$helper" check-host --host "$host" --version "$VERSION" --source-sha256 "$SHA256" || return 1
    else
        mkdir "$host" || return 1
        tar xf "$archive" -C "$host" --strip-components=1 || return 1
    (
        cd "$host" || exit
        unset PERL5LIB PERLLIB PERL5OPT CC CXX CPP CXXCPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS
        unset AR AS LD RANLIB NM STRIP OBJDUMP OBJCOPY CONFIG_SITE
        PATH=/usr/bin:/bin:/usr/sbin:/sbin; export PATH
        sh Configure -des -Dprefix="$host/helper-prefix" -Dcc=/usr/bin/gcc \
            -Doptimize=-O2 -Uuseshrplib -Uinstallusrbinperl || exit
        make -j"${NPROC}" miniperl generate_uudmap || exit
        [ "$(./miniperl -Ilib -e 'print $^V')" = "v${VERSION}" ] || exit
        python3 "$helper" record-host --host "$host" --version "$VERSION" --source-sha256 "$SHA256" || exit
    ) > "${LOGS}/perl-host-helpers.log" 2>&1 || return 1
    fi
    python3 "$helper" bind-cross --config "$hints" --output "$target/config.sh" \
        --host "$host" --sysroot "$SYSROOT" --cc "$CC" --ar "$AR" --ranlib "$RANLIB" --nm "$NM" || return 1
    (
        cd "$target" || exit
        unset PERL5LIB PERLLIB PERL5OPT
        for generator in config_h.SH Makefile.SH cflags.SH makedepend.SH makedepend_file.SH runtests.SH myconfig.SH Policy_sh.SH; do
            sh "$generator" || exit
        done
        "$host/miniperl" -Ilib -Idist/Exporter/lib configpm || exit
        "$host/miniperl" -Ilib "${PKG_DIR}/check-generated-config.pl" "$CC" || exit
        make -j"${NPROC}" || exit
        "$host/miniperl" -Ilib "${PKG_DIR}/check-configured-xs.pl" || exit
        make install DESTDIR="$dest" || exit
    ) > "${LOGS}/perl-target-build-install.log" 2>&1 || return 1
    python3 "$helper" install-native-config --config "$target/config.sh" \
        --source "$target" --host "$host" --destination "$dest" --prefix "$PREFIX" || return 1
    python3 "$helper" validate-stage --config "$target/config.sh" --stage "$dest" --prefix "$PREFIX" || return 1
    # The common final staging gate checks every ELF and archive member.
    pkg_staging "$PKG_CODE" "$VERSION" "$dest" "${PACKAGES_DIR}/perl"
}

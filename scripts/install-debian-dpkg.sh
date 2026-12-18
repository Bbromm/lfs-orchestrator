#!/bin/bash
###############################################################################
# install-debian-dpkg.sh — вариант Debian-from-Scratch: dpkg из исходников
#
# Запускается ВНУТРИ chroot от root после phase7. Собирает то, что нужно
# dpkg для работы с .deb: bzip2/xz/zstd/libmd (если их ещё нет) и сам
# dpkg 1.22.22 из исходников Debian, затем создаёт пустую базу /var/lib/dpkg.
###############################################################################
set -euo pipefail

SOURCES="${SOURCES:-/sources}"
DEBSRC="$SOURCES/debian"
DPKG_SRC_VERSION="${DPKG_SRC_VERSION:-1.22.22}"
LIBMD_SRC_VERSION="${LIBMD_SRC_VERSION:-1.1.0}"
NPROC="$(nproc)"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
log()  { echo -e "${BLUE}[$(date +%H:%M:%S)]${NC} $*"; }
ok()   { echo -e "${GREEN}[OK]${NC} $*"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
die()  { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }
section() { echo; echo "==================================================================="; echo "  $*"; echo "==================================================================="; echo; }

[[ "$(id -u)" == "0" ]] || die "запускать от root внутри chroot"
[[ -d /usr/bin && -d "$SOURCES" ]] || die "не в chroot или нет $SOURCES"
command -v gcc >/dev/null 2>&1 || die "нет gcc — не выполнен phase5/6?"

if command -v dpkg >/dev/null 2>&1 \
   && dpkg --version >/dev/null 2>&1 \
   && [[ -x /usr/bin/dpkg-deb ]]; then
    ok "dpkg уже есть: $(dpkg --version | head -1)"
else
    extract_tar() {   # extract_tar <path-to-tar> <dirname>
        local tar_path="$1" dirname="$2"
        [[ -f "$tar_path" ]] || die "нет архива $tar_path"
        rm -rf "$dirname"
        tar -xf "$tar_path" || die "не удалось извлечь $tar_path"
    }

    section "1. Библиотеки для dpkg (bzip2, xz, zstd, zlib)"
    cd "$SOURCES"

    if [[ ! -f /usr/include/bzlib.h || ! -e /usr/lib/libbz2.so ]]; then
        log "собираю bzip2..."
        extract_tar "$SOURCES/bzip2-1.0.8.tar.gz" "bzip2-1.0.8"
        cd bzip2-1.0.8
        sed -i 's@(PREFIX)/man@(PREFIX)/share/man@g' Makefile
        make -j"$NPROC" -f Makefile-libbz2_so >/tmp/bzip2.log 2>&1
        make clean >>/tmp/bzip2.log 2>&1
        make -j"$NPROC" >>/tmp/bzip2.log 2>&1
        make PREFIX=/usr install >>/tmp/bzip2.log 2>&1
        cp -a libbz2.so.* /usr/lib/
        ln -sf libbz2.so.1.0.8 /usr/lib/libbz2.so
        ln -sf libbz2.so.1.0.8 /usr/lib/libbz2.so.1
        cp -f bzip2-shared /usr/bin/bzip2
        ln -sf bzip2 /usr/bin/bzcat
        ln -sf bzip2 /usr/bin/bunzip2
        rm -f /usr/lib/libbz2.a
        cd "$SOURCES" && rm -rf bzip2-1.0.8
        ok "bzip2 установлен"
    else
        ok "bzip2 уже есть"
    fi

    if [[ ! -f /usr/include/lzma.h || ! -e /usr/lib/liblzma.so ]]; then
        log "собираю xz..."
        extract_tar "$SOURCES/xz-5.8.3.tar.xz" "xz-5.8.3"
        cd xz-5.8.3
        ./configure --prefix=/usr --disable-static --docdir=/usr/share/doc/xz-5.8.3 >/tmp/xz.log 2>&1
        make -j"$NPROC" >>/tmp/xz.log 2>&1
        make install >>/tmp/xz.log 2>&1
        cd "$SOURCES" && rm -rf xz-5.8.3
        ok "xz установлен"
    else
        ok "xz уже есть"
    fi

    if [[ ! -f /usr/include/zstd.h || ! -e /usr/lib/libzstd.so ]]; then
        log "собираю zstd..."
        extract_tar "$SOURCES/zstd-1.5.7.tar.gz" "zstd-1.5.7"
        cd zstd-1.5.7
        make -j"$NPROC" prefix=/usr >/tmp/zstd.log 2>&1
        make prefix=/usr install >>/tmp/zstd.log 2>&1
        rm -f /usr/lib/libzstd.a
        cd "$SOURCES" && rm -rf zstd-1.5.7
        ok "zstd установлен"
    else
        ok "zstd уже есть"
    fi

    if [[ ! -f /usr/include/zlib.h || ! -e /usr/lib/libz.so ]]; then
        log "собираю zlib..."
        extract_tar "$SOURCES/zlib-1.3.2.tar.gz" "zlib-1.3.2"
        cd zlib-1.3.2
        ./configure --prefix=/usr >/tmp/zlib.log 2>&1
        make -j"$NPROC" >>/tmp/zlib.log 2>&1
        make install >>/tmp/zlib.log 2>&1
        rm -f /usr/lib/libz.a
        cd "$SOURCES" && rm -rf zlib-1.3.2
        ok "zlib установлен"
    else
        ok "zlib уже есть"
    fi

    section "2. libmd (нужен dpkg для MD5)"
    if [[ ! -f /usr/include/md5.h || ! -e /usr/lib/libmd.so ]]; then
        libmd_tar="$DEBSRC/libmd_${LIBMD_SRC_VERSION}.orig.tar.xz"
        [[ -f "$libmd_tar" ]] || die "нет $libmd_tar (сначала debian-prepare)"
        rm -rf "$DEBSRC/libmd-${LIBMD_SRC_VERSION}"
        tar -xf "$libmd_tar" -C "$DEBSRC"
        cd "$DEBSRC/libmd-${LIBMD_SRC_VERSION}"
        ./configure --prefix=/usr >/tmp/libmd.log 2>&1
        make -j"$NPROC" >>/tmp/libmd.log 2>&1
        make install >>/tmp/libmd.log 2>&1
        cd "$SOURCES" && rm -rf "$DEBSRC/libmd-${LIBMD_SRC_VERSION}"
        ok "libmd установлен"
    else
        ok "libmd уже есть"
    fi

    section "3. Сборка dpkg ${DPKG_SRC_VERSION}"
    dpkg_tar="$DEBSRC/dpkg_${DPKG_SRC_VERSION}.tar.xz"
    [[ -f "$dpkg_tar" ]] || die "нет $dpkg_tar (сначала debian-prepare)"
    rm -rf "$DEBSRC/dpkg-${DPKG_SRC_VERSION}"
    tar -xf "$dpkg_tar" -C "$DEBSRC"
    cd "$DEBSRC/dpkg-${DPKG_SRC_VERSION}"
    ./configure --prefix=/usr --sysconfdir=/etc --localstatedir=/var \
        --disable-nls --disable-dselect --disable-devel-docs \
        >/tmp/dpkg-configure.log 2>&1 \
        || { tail -30 /tmp/dpkg-configure.log; die "configure dpkg не удался"; }
    make -j"$NPROC" >/tmp/dpkg-make.log 2>&1 \
        || { tail -40 /tmp/dpkg-make.log; die "make dpkg не удался"; }
    make install >/tmp/dpkg-install.log 2>&1 \
        || { tail -20 /tmp/dpkg-install.log; die "make install dpkg не удался"; }
    cd "$SOURCES" && rm -rf "$DEBSRC/dpkg-${DPKG_SRC_VERSION}"
    ok "dpkg установлен: $(dpkg --version | head -1)"
fi

section "4. База /var/lib/dpkg"
install -d /var/lib/dpkg/info /var/lib/dpkg/updates /var/lib/dpkg/triggers /var/lib/dpkg/alternatives
[[ -f /var/lib/dpkg/status ]] || touch /var/lib/dpkg/status
[[ -f /var/lib/dpkg/available ]] || touch /var/lib/dpkg/available
ok "база dpkg готова (/var/lib/dpkg/status)"

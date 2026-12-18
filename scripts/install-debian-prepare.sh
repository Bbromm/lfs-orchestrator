#!/bin/bash
###############################################################################
# install-debian-prepare.sh — вариант Debian-from-Scratch: подготовка на хосте
#
# Запускается на ХОСТЕ от root (executor: root). Делает только то, что нужно
# до входа в chroot:
#   1. скачивает исходники dpkg 1.22.22 и libmd 1.1.0 в $LFS/sources/debian;
#   2. резолвит и скачивает .deb-замыкание базовой системы Debian trixie
#      (apt, dpkg, essential-пакеты, systemd-зависимости) в debs-base;
#   3. кладёт /etc/resolv.conf внутрь $LFS (для apt внутри chroot).
#
# Параметры:
#   LFS=/mnt/lfs              корень будущей системы
#   DEBIAN_SUITE=trixie       релиз Debian
#   FORCE=1                   перекачать .deb даже если они уже есть
###############################################################################
set -euo pipefail

LFS="${LFS:-/mnt/lfs}"
SUITE="${DEBIAN_SUITE:-trixie}"
SEC_SUITE="${SUITE}-security"
DEBIAN_MIRROR="${DEBIAN_MIRROR:-http://deb.debian.org/debian}"
SECURITY_MIRROR="${SECURITY_MIRROR:-http://security.debian.org/debian-security}"
DPKG_SRC_VERSION="${DPKG_SRC_VERSION:-1.22.22}"
LIBMD_SRC_VERSION="${LIBMD_SRC_VERSION:-1.1.0}"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
log()  { echo -e "${BLUE}[$(date +%H:%M:%S)]${NC} $*"; }
ok()   { echo -e "${GREEN}[OK]${NC} $*"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
die()  { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }
section() { echo; echo "==================================================================="; echo "  $*"; echo "==================================================================="; echo; }

[[ "$(id -u)" == "0" ]] || die "нужен root (запускается на хосте от root)"
[[ -d "$LFS/usr/bin" ]] || die "$LFS не похож на корень собранной системы"
[[ -d "$LFS/sources" ]] || die "$LFS/sources не найден"
command -v apt-get >/dev/null 2>&1 || die "на хосте нужен apt-get (Debian/Ubuntu)"
command -v dpkg-deb >/dev/null 2>&1 || die "на хосте нужен dpkg-deb"

export HOME=/root
SRC="$LFS/sources/debian"
DEBS_OUT="$SRC/debs-base"
mkdir -p "$SRC"

fetch_file() {   # fetch_file <url> <dest> [validate-cmd...]
    local url="$1" dest="$2"; shift 2
    if [[ -s "$dest" ]]; then
        if (( $# == 0 )) || "$@" "$dest" >/dev/null 2>&1; then
            ok "$(basename "$dest") уже скачан"
            return 0
        fi
        warn "$(basename "$dest") повреждён — перекачиваю"
    fi
    log "скачиваю $(basename "$dest")..."
    rm -f "$dest.tmp"
    if command -v wget >/dev/null 2>&1; then
        wget -q -O "$dest.tmp" "$url" || { rm -f "$dest.tmp"; die "не удалось скачать $url"; }
    elif command -v curl >/dev/null 2>&1; then
        curl -fsSL -o "$dest.tmp" "$url" || { rm -f "$dest.tmp"; die "не удалось скачать $url"; }
    else
        die "нужен wget или curl"
    fi
    mv -f "$dest.tmp" "$dest"
    ok "скачан $(basename "$dest") ($(stat -c %s "$dest") байт)"
}

section "1. Исходники dpkg и libmd"
fetch_file "https://deb.debian.org/debian/pool/main/d/dpkg/dpkg_${DPKG_SRC_VERSION}.tar.xz" \
    "$SRC/dpkg_${DPKG_SRC_VERSION}.tar.xz" xz -t
fetch_file "https://deb.debian.org/debian/pool/main/libm/libmd/libmd_${LIBMD_SRC_VERSION}.orig.tar.xz" \
    "$SRC/libmd_${LIBMD_SRC_VERSION}.orig.tar.xz" xz -t

section "2. Замыкание .deb для bootstrap apt ($SUITE)"
# Пакеты базовой системы Debian (essential + required + apt). apt-get сам
# добавит все транзитивные зависимости, включая libc6 и libgcc-s1.
BASE_PKGS=(
    apt base-files base-passwd bash bsdutils coreutils dash debconf
    debian-archive-keyring debianutils diffutils dpkg e2fsprogs findutils gpgv
    grep gzip hostname init-system-helpers libc-bin login logsave mawk mount
    ncurses-base ncurses-bin passwd perl-base sed sysvinit-utils tar tzdata
    util-linux zlib1g
)

if [[ "${FORCE:-0}" != "1" && -f "$DEBS_OUT/.complete" ]] \
   && compgen -G "$DEBS_OUT/*.deb" >/dev/null 2>&1; then
    ok ".deb уже скачаны: $(ls "$DEBS_OUT"/*.deb | wc -l) шт. ($DEBS_OUT/.complete)"
else
    TMP="$(mktemp -d /tmp/lfs-deb-fetch.XXXXXX)"
    trap 'rm -rf "$TMP"' EXIT
    mkdir -p "$TMP/etc/apt/sources.list.d" "$TMP/etc/apt/trusted.gpg.d" \
             "$TMP/etc/apt/preferences.d" "$TMP/var/lib/apt/lists/partial" \
             "$TMP/var/cache/apt/archives/partial" "$TMP/var/lib/dpkg"

    KEYRING=/usr/share/keyrings/debian-archive-keyring.gpg
    [[ -f "$KEYRING" ]] || die "нет $KEYRING — установите debian-archive-keyring на хосте"
    cp "$KEYRING" "$TMP/etc/apt/trusted.gpg.d/"

    cat > "$TMP/etc/apt/sources.list" <<EOF
deb $DEBIAN_MIRROR $SUITE main
deb $SECURITY_MIRROR $SEC_SUITE main
EOF
    touch "$TMP/var/lib/dpkg/status"

    OPTS=(-o "Dir=$TMP" -o "Dir::State::status=$TMP/var/lib/dpkg/status"
          -o "Acquire::Languages=none" -o "Debug::NoLocking=1"
          -o "Acquire::Retries=3")

    # Если на хосте уже есть списки пакетов этого релиза — переиспользуем их,
    # чтобы не ждать медленный apt-get update. Иначе обновляем списки в TMP.
    HOST_LISTS=/var/lib/apt/lists
    copied=0
    for f in \
        "deb.debian.org_debian_dists_${SUITE}_InRelease" \
        "deb.debian.org_debian_dists_${SUITE}_main_binary-amd64_Packages" \
        "security.debian.org_debian-security_dists_${SEC_SUITE}_InRelease" \
        "security.debian.org_debian-security_dists_${SEC_SUITE}_main_binary-amd64_Packages"; do
        if [[ -f "$HOST_LISTS/$f" ]]; then
            cp "$HOST_LISTS/$f" "$TMP/var/lib/apt/lists/"
            copied=$((copied + 1))
        fi
    done
    if (( copied < 4 )); then
        log "обновляю списки apt во временном каталоге..."
        apt-get "${OPTS[@]}" \
            -o "Acquire::IndexTargets::deb::DEP-11::DefaultEnabled=false" \
            -o "Acquire::IndexTargets::deb::DEP-11-icons-small::DefaultEnabled=false" \
            -o "Acquire::IndexTargets::deb::DEP-11-icons::DefaultEnabled=false" \
            -o "Acquire::IndexTargets::deb::DEP-11-icons-hidpi::DefaultEnabled=false" \
            -o "Acquire::IndexTargets::deb::DEP-11-icons-large::DefaultEnabled=false" \
            update >/tmp/lfs-deb-fetch.log 2>&1 \
            || { tail -20 /tmp/lfs-deb-fetch.log; die "apt-get update на хосте не удался"; }
    else
        ok "использую списки пакетов хоста ($SUITE)"
    fi

    log "резолвлю зависимости через apt-get (--download-only)..."
    if ! apt-get "${OPTS[@]}" -y --download-only --no-install-recommends \
            install "${BASE_PKGS[@]}" >>/tmp/lfs-deb-fetch.log 2>&1; then
        tail -30 /tmp/lfs-deb-fetch.log
        die "apt-get не смог скачать .deb-замыкание"
    fi

    rm -rf "$DEBS_OUT"
    mkdir -p "$DEBS_OUT"
    cp "$TMP/var/cache/apt/archives/"*.deb "$DEBS_OUT/"
    : > "$DEBS_OUT/.complete"
    ok "скачано .deb: $(ls "$DEBS_OUT"/*.deb | wc -l) шт., $(du -sh "$DEBS_OUT" | cut -f1)"
fi

section "3. /etc/resolv.conf внутрь $LFS"
mkdir -p "$LFS/etc"
if grep -q '^nameserver' /run/systemd/resolve/resolv.conf 2>/dev/null; then
    cp -L /run/systemd/resolve/resolv.conf "$LFS/etc/resolv.conf"
elif grep -q '^nameserver' /etc/resolv.conf 2>/dev/null \
     && ! grep -q '^nameserver 127\.0\.0\.53' /etc/resolv.conf; then
    cp -L /etc/resolv.conf "$LFS/etc/resolv.conf"
else
    printf 'nameserver 8.8.8.8\nnameserver 1.1.1.1\n' > "$LFS/etc/resolv.conf"
fi
ok "resolv.conf: $(grep '^nameserver' "$LFS/etc/resolv.conf" | tr '\n' ' ')"

section "Готово"
echo "  исходники: $SRC/dpkg_${DPKG_SRC_VERSION}.tar.xz, libmd_${LIBMD_SRC_VERSION}.orig.tar.xz"
echo "  .deb:      $DEBS_OUT ($(ls "$DEBS_OUT"/*.deb 2>/dev/null | wc -l) шт.)"
echo "  далее:     debian-dpkg (chroot) -> debian-bootstrap -> ..."

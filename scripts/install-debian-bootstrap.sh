#!/bin/bash
###############################################################################
# install-debian-bootstrap.sh — вариант Debian-from-Scratch: bootstrap apt
#
# Запускается ВНУТРИ chroot от root. Устанавливает .deb-замыкание из
# /sources/debian/debs-base через собранный dpkg, переводит систему на
# Debian-загрузчик/glibc и настраивает apt (sources, ключи, apt.conf).
#
# Ключевые моменты:
#   * /lib64 в LFS — каталог, а в Debian это симлинк /lib64 -> usr/lib64.
#     Каталог конвертируется статическим помощником (иначе в момент переноса
#     ld-linux пропадает и ни одна динамическая команда не запускается).
#   * Пакеты распаковываются в порядке: debconf/debianutils -> библиотеки ->
#     остальное -> libc6 (в самом конце) -> libc-bin/dpkg, чтобы смена
#     загрузчика/glibc не ломала уже распакованные инструменты.
#   * LD_LIBRARY_PATH=/usr/lib/x86_64-linux-gnu позволяет LFS-загрузчику
#     находить Debian-библиотеки из multiarch-каталога.
###############################################################################
set -euo pipefail

DEBS="${DEBS:-/sources/debian/debs-base}"
SUITE="${DEBIAN_SUITE:-trixie}"
SEC_SUITE="${SUITE}-security"
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C
# Debian-библиотеки лежат в multiarch-каталоге; LFS ld.so его по умолчанию
# не ищет, а после unpack libc6 это путь к новой libc.
export LD_LIBRARY_PATH=/usr/lib/x86_64-linux-gnu

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
log()  { echo -e "${BLUE}[$(date +%H:%M:%S)]${NC} $*"; }
ok()   { echo -e "${GREEN}[OK]${NC} $*"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
die()  { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }
section() { echo; echo "==================================================================="; echo "  $*"; echo "==================================================================="; echo; }

[[ "$(id -u)" == "0" ]] || die "запускать от root внутри chroot"
[[ -d /usr/bin && -d "$DEBS" ]] || die "не в chroot или нет $DEBS"
compgen -G "$DEBS/*.deb" >/dev/null 2>&1 || die "в $DEBS нет .deb (сначала debian-prepare)"

section "1. Подготовка: /lib64 как в Debian (usrmerge)"
if [[ -d /lib64 && ! -L /lib64 ]]; then
    log "/lib64 — каталог LFS, конвертирую в симлинк usr/lib64 (статический помощник)..."
    cat > /tmp/lfs-fix-lib64.c <<'EOF'
#include <stdio.h>
#include <dirent.h>
#include <string.h>
#include <unistd.h>
#include <sys/stat.h>
int main(void) {
    struct stat st;
    if (lstat("/lib64", &st) != 0) return 0;
    if (S_ISLNK(st.st_mode)) return 0;
    if (!S_ISDIR(st.st_mode)) return 1;
    if (mkdir("/usr/lib64", 0755) != 0) { /* уже есть */ }
    DIR *d = opendir("/lib64");
    if (!d) { perror("opendir /lib64"); return 1; }
    struct dirent *e;
    while ((e = readdir(d)) != NULL) {
        if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
        char src[512], dst[512];
        snprintf(src, sizeof(src), "/lib64/%s", e->d_name);
        snprintf(dst, sizeof(dst), "/usr/lib64/%s", e->d_name);
        if (rename(src, dst) != 0) { perror("rename"); return 1; }
    }
    closedir(d);
    if (rmdir("/lib64") != 0) { perror("rmdir /lib64"); return 1; }
    if (symlink("usr/lib64", "/lib64") != 0) { perror("symlink /lib64"); return 1; }
    return 0;
}
EOF
    gcc -static -O2 -o /tmp/lfs-fix-lib64 /tmp/lfs-fix-lib64.c \
        || die "не удалось собрать статический помощник для /lib64"
    /tmp/lfs-fix-lib64 || die "конвертация /lib64 не удалась"
    rm -f /tmp/lfs-fix-lib64 /tmp/lfs-fix-lib64.c
    ok "/lib64 -> usr/lib64"
else
    ok "/lib64 уже симлинк"
fi
[[ -e /usr/lib64 ]] || { mkdir -p /usr/lib64; ok "создан /usr/lib64"; }

section "2. Установка базовых .deb через dpkg"
base_ready=0
if dpkg -l apt 2>/dev/null | grep -q '^ii  apt '; then
    base_ready=1
    ok "базовые пакеты уже установлены — пропускаю unpack/configure"
fi

if (( ! base_ready )); then
    # Убираем кэш ld.so от LFS: он указывает на /usr/lib/libc.so.6 (LFS),
    # а после распаковки libc6 загрузчик станет Debian и должен брать
    # библиотеки из /usr/lib/x86_64-linux-gnu.
    rm -f /etc/ld.so.cache

    install -d /var/lib/dpkg /var/lib/dpkg/info /var/lib/dpkg/updates \
               /var/lib/dpkg/triggers /var/lib/dpkg/alternatives
    [[ -f /var/lib/dpkg/status ]] || touch /var/lib/dpkg/status
    [[ -f /var/lib/dpkg/available ]] || touch /var/lib/dpkg/available

    stage0=(); libs=(); rest=()
    libc6_deb=""; libcbin_deb=""; dpkg_deb=""
    for d in "$DEBS"/*.deb; do
        b="${d##*/}"
        case "$b" in
            libc6_*)            libc6_deb="$d" ;;
            libc-bin_*)         libcbin_deb="$d" ;;
            dpkg_*)             dpkg_deb="$d" ;;
            debconf_*|debianutils_*) stage0+=("$d") ;;
            lib*|gcc-*-base_*)  libs+=("$d") ;;
            *)                  rest+=("$d") ;;
        esac
    done
    [[ -n "$libc6_deb" ]] || die "в $DEBS нет пакета libc6"
    [[ -n "$dpkg_deb" ]] || die "в $DEBS нет пакета dpkg"
    log "пакетов: stage0=${#stage0[@]} libs=${#libs[@]} rest=${#rest[@]} + libc6/libc-bin/dpkg"

    unpack_stage() {   # unpack_stage <имя> <deb...>
        local name="$1"; shift
        (( $# )) || return 0
        local logfile="/tmp/dpkg-unpack-${name}.log"
        if ! dpkg --force-depends --force-confnew --unpack "$@" >"$logfile" 2>&1; then
            tail -30 "$logfile"
            die "dpkg --unpack ($name) завершился с ошибкой"
        fi
        ok "распаковано: $name ($# шт.)"
    }

    unpack_stage stage0 "${stage0[@]}"
    unpack_stage libs   "${libs[@]}"
    unpack_stage rest   "${rest[@]}"

    # libc6 — последней из обычных пакетов: после неё загрузчик становится
    # Debian-овским, а все нужные Debian-библиотеки и bash/dash уже на месте.
    unpack_stage libc6 "$libc6_deb"
    unpack_stage libcbin-dpkg "$libcbin_deb" "$dpkg_deb"

    log "настраиваю пакеты (dpkg --configure -a)..."
    for pass in 1 2 3; do
        dpkg --force-depends --configure -a >"/tmp/dpkg-conf-${pass}.log" 2>&1 || true
        dpkg --configure -a >>"/tmp/dpkg-conf-${pass}.log" 2>&1 || true
        if [[ -z "$(dpkg --audit 2>/dev/null || true)" ]]; then
            break
        fi
        warn "dpkg --audit не пуст (проход $pass) — повторяю configure"
    done
    if [[ -n "$(dpkg --audit 2>/dev/null || true)" ]]; then
        dpkg --audit || true
        tail -30 /tmp/dpkg-conf-3.log 2>/dev/null || true
        die "dpkg --audit не пуст после установки базовых пакетов"
    fi
    ok "установлено пакетов: $(dpkg -l | grep -c '^ii' || true)"
fi

section "3. Настройка apt"
mkdir -p /etc/apt/sources.list.d /etc/apt/apt.conf.d
cat > /etc/apt/sources.list.d/debian.sources <<EOF
Types: deb
URIs: http://deb.debian.org/debian
Suites: ${SUITE} ${SUITE}-updates
Components: main non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: http://security.debian.org/debian-security
Suites: ${SEC_SUITE}
Components: main non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF
rm -f /etc/apt/sources.list

cat > /etc/apt/apt.conf.d/99lfs-bootstrap <<'EOF'
Acquire::Languages "none";
Acquire::Retries "3";
Acquire::http::Timeout "30";
Acquire::IndexTargets::deb::DEP-11::DefaultEnabled "false";
Acquire::IndexTargets::deb::DEP-11-icons-small::DefaultEnabled "false";
Acquire::IndexTargets::deb::DEP-11-icons::DefaultEnabled "false";
Acquire::IndexTargets::deb::DEP-11-icons-hidpi::DefaultEnabled "false";
Acquire::IndexTargets::deb::DEP-11-icons-large::DefaultEnabled "false";
EOF

# В chroot службы не должны стартовать при установке пакетов
printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d
chmod 755 /usr/sbin/policy-rc.d

if [[ ! -s /etc/resolv.conf ]] || ! grep -q '^nameserver' /etc/resolv.conf 2>/dev/null; then
    rm -f /etc/resolv.conf
    printf 'nameserver 8.8.8.8\nnameserver 1.1.1.1\n' > /etc/resolv.conf
    warn "/etc/resolv.conf заменён на публичные DNS (для apt)"
fi

log "apt-get update..."
if ! apt-get update >/tmp/apt-update.log 2>&1; then
    tail -30 /tmp/apt-update.log
    die "apt-get update не удался"
fi
ok "apt-get update выполнен"
ok "apt готов: $(apt-get --version | head -1)"

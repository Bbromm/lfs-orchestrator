#!/bin/bash
###############################################################################
# install-debian-base.sh — вариант Debian-from-Scratch: базовое системное ПО
#
# Запускается ВНУТРИ chroot от root после debian-bootstrap (apt уже работает).
# Ставит из репозитория trixie то, что превращает минимальный набор
# essential-пакетов в рабочую systemd-систему: systemd/udev/dbus,
# systemd-resolved, CA-сертификаты, локали, kbd, iproute2, python3.
###############################################################################
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
APT_OPTS=(-o "Dpkg::Options::=--force-confdef" -o "Dpkg::Options::=--force-confnew")

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
log()  { echo -e "${BLUE}[$(date +%H:%M:%S)]${NC} $*"; }
ok()   { echo -e "${GREEN}[OK]${NC} $*"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
die()  { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }
section() { echo; echo "==================================================================="; echo "  $*"; echo "==================================================================="; echo; }

[[ "$(id -u)" == "0" ]] || die "запускать от root внутри chroot"
command -v apt-get >/dev/null 2>&1 || die "apt-get не найден — не выполнен debian-bootstrap"
[[ -f /etc/apt/sources.list.d/debian.sources ]] || die "нет /etc/apt/sources.list.d/debian.sources"

# В chroot службы не стартуем при установке пакетов
printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d
chmod 755 /usr/sbin/policy-rc.d

section "Базовые пакеты Debian"
PKGS=(
    systemd systemd-sysv udev dbus systemd-resolved systemd-timesyncd
    ca-certificates locales kbd kmod iproute2 python3 nano less
)

if ! compgen -G "/var/lib/apt/lists/*_Packages" >/dev/null 2>&1; then
    log "списки apt отсутствуют — apt-get update..."
    apt-get update >/tmp/apt-base-update.log 2>&1 \
        || { tail -20 /tmp/apt-base-update.log; die "apt-get update не удался"; }
fi

# добить пакеты, оставшиеся не настроенными после прерванного запуска
dpkg --force-confdef --force-confnew --configure -a >/tmp/dpkg-recover.log 2>&1 || true

log "apt-get install: ${PKGS[*]}"
if ! apt-get "${APT_OPTS[@]}" install -y --no-install-recommends "${PKGS[@]}" >/tmp/apt-base.log 2>&1; then
    tail -60 /tmp/apt-base.log
    die "apt-get install базовых пакетов не удался"
fi
tail -8 /tmp/apt-base.log

if [[ -n "$(dpkg --audit 2>/dev/null || true)" ]]; then
    dpkg --audit || true
    die "dpkg --audit не пуст после установки базовых пакетов"
fi

section "Проверка"
ok "systemd: $(systemctl --version | head -1)"
for p in systemd systemd-sysv udev dbus systemd-resolved ca-certificates locales; do
    if dpkg -s "$p" 2>/dev/null | grep -q '^Status: install ok installed'; then
        ok "$p установлен"
    else
        warn "$p не установлен"
    fi
done
[[ -x /usr/lib/systemd/systemd ]] && ok "systemd binary есть" || warn "нет /usr/lib/systemd/systemd"
ok "базовое системное ПО готово"

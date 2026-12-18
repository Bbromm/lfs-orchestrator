#!/bin/bash
###############################################################################
# install-debian-config.sh — вариант Debian-from-Scratch: конфигурация системы
#
# Запускается ВНУТРИ chroot от root. Сначала генерирует локаль Debian
# (locale-gen), затем вызывает общий скрипт главы 9 (phase5-chapter9.sh):
# systemd-networkd, resolv.conf, hostname, hosts, часы/часовой пояс,
# консоль, локаль, inputrc, shells, systemd. Штатный /etc/profile Debian
# не перезаписывается (KEEP_PROFILE=1).
###############################################################################
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCALE="${LOCALE:-en_US.UTF-8}"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
log()  { echo -e "${BLUE}[$(date +%H:%M:%S)]${NC} $*"; }
ok()   { echo -e "${GREEN}[OK]${NC} $*"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
die()  { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }
section() { echo; echo "==================================================================="; echo "  $*"; echo "==================================================================="; echo; }

[[ "$(id -u)" == "0" ]] || die "запускать от root внутри chroot"
[[ -d /usr/lib/systemd ]] || die "systemd не установлен — сначала debian-base"

section "Локаль Debian: $LOCALE"
if command -v locale-gen >/dev/null 2>&1 && [[ -f /etc/locale.gen ]]; then
    # ru_RU.UTF-8 -> запись "ru_RU.UTF-8 UTF-8" в /etc/locale.gen
    if grep -qE "^#? *${LOCALE}[[:space:]]" /etc/locale.gen; then
        sed -i "s|^#\( *${LOCALE}[[:space:]]\)|\1|" /etc/locale.gen
    else
        echo "${LOCALE} UTF-8" >> /etc/locale.gen
    fi
    if locale-gen >/tmp/locale-gen.log 2>&1; then
        ok "локаль сгенерирована"
    else
        warn "locale-gen завершился с ошибкой — см. /tmp/locale-gen.log"
        tail -5 /tmp/locale-gen.log 2>/dev/null | sed 's/^/    /' || true
    fi
else
    warn "locale-gen недоступен — локаль не сгенерирована"
fi

section "Общая конфигурация системы (глава 9)"
if [[ ! -f "$SCRIPT_DIR/phase5-chapter9.sh" ]]; then
    die "нет $SCRIPT_DIR/phase5-chapter9.sh"
fi
export KEEP_PROFILE=1
bash "$SCRIPT_DIR/phase5-chapter9.sh" "$@"

# machine-id нужен systemd/journald
if command -v systemd-machine-id-setup >/dev/null 2>&1; then
    systemd-machine-id-setup >/dev/null 2>&1 || true
    ok "systemd-machine-id-setup выполнен"
fi

ok "конфигурация Debian завершена"

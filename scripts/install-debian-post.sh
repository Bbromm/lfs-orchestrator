#!/bin/bash
###############################################################################
# install-debian-post.sh — вариант Debian-from-Scratch: допы после базы
#
# Запускается ВНУТРИ chroot от root. Читает /.lfs-state/settings.json
# (его публикует веб-интерфейс оркестратора) и выполняет:
#   * пользователь (имя, пароль, группы) — если задан;
#   * sudo    — apt install sudo + группа sudo;
#   * ssh     — apt install openssh-server + автозапуск;
#   * kde     — ПОЛНЫЙ рабочий стол KDE Plasma (task-kde-desktop + sddm);
#   * xfce    — рабочий стол XFCE (task-xfce-desktop + lightdm);
# В конце удаляет policy-rc.d, чтобы apt мог управлять службами.
###############################################################################
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
APT_OPTS=(-o "Dpkg::Options::=--force-confdef" -o "Dpkg::Options::=--force-confnew")
SETTINGS="${LFS_SETTINGS:-/.lfs-state/settings.json}"
WANT_SUDO="${WANT_SUDO:-no}"
WANT_SSH="${WANT_SSH:-no}"
WANT_XFCE="${WANT_XFCE:-no}"
WANT_KDE="${WANT_KDE:-no}"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
log()  { echo -e "${BLUE}[$(date +%H:%M:%S)]${NC} $*"; }
ok()   { echo -e "${GREEN}[OK]${NC} $*"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
die()  { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }
section() { echo; echo "==================================================================="; echo "  $*"; echo "==================================================================="; echo; }

[[ "$(id -u)" == "0" ]] || die "запускать от root внутри chroot"
command -v apt-get >/dev/null 2>&1 || die "apt-get не найден"

# В chroot службы не стартуем при установке пакетов
printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d
chmod 755 /usr/sbin/policy-rc.d

SET_USER=""; SET_PASS=""; SET_GROUPS=""
if [[ -f "$SETTINGS" ]] && command -v python3 >/dev/null 2>&1; then
    eval "$(python3 - "$SETTINGS" <<'PY'
import json, shlex, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
    u = d.get("user") or {}
    print("SET_USER=" + shlex.quote(str(u.get("name") or "")))
    print("SET_PASS=" + shlex.quote(str(u.get("password") or "")))
    print("SET_GROUPS=" + shlex.quote(str(u.get("groups") or "")))
except Exception:
    print("SET_USER=''")
    print("SET_PASS=''")
    print("SET_GROUPS=''")
PY
)"
else
    warn "настройки $SETTINGS не прочитаны (нет файла или python3) — пользователь не создаётся"
fi

apt_install() {   # apt_install <с no-install-recommends?> <пакеты...>
    local no_rec="$1"; shift
    local -a args=(-y)
    [[ "$no_rec" == "1" ]] && args+=(--no-install-recommends)
    args+=("$@")
    log "apt-get install ${args[*]}"
    if ! apt-get "${APT_OPTS[@]}" install "${args[@]}" >/tmp/apt-post.log 2>&1; then
        tail -60 /tmp/apt-post.log
        die "apt-get install $* не удался"
    fi
    tail -4 /tmp/apt-post.log
}

section "1. Пользователь"
if [[ -n "$SET_USER" ]]; then
    if id "$SET_USER" >/dev/null 2>&1; then
        ok "пользователь $SET_USER уже существует"
    else
        useradd -m -s /bin/bash "$SET_USER" || die "не удалось создать $SET_USER"
        ok "пользователь $SET_USER создан"
    fi
    if [[ -n "$SET_PASS" ]]; then
        printf '%s:%s\n' "$SET_USER" "$SET_PASS" | chpasswd \
            || warn "не удалось задать пароль для $SET_USER"
        printf 'root:%s\n' "$SET_PASS" | chpasswd 2>/dev/null || true
        ok "пароль задан (пользователь и root)"
    fi
    IFS=',' read -ra glist <<< "$SET_GROUPS"
    for g in "${glist[@]}"; do
        g="$(echo "$g" | tr -d ' ')"
        [[ -z "$g" ]] && continue
        if [[ "$g" == "wheel" ]] && ! getent group wheel >/dev/null 2>&1; then
            g="sudo"
        fi
        if ! getent group "$g" >/dev/null 2>&1; then
            groupadd -r "$g" 2>/dev/null || { warn "группы $g нет — пропуск"; continue; }
        fi
        usermod -aG "$g" "$SET_USER" && ok "$SET_USER добавлен в $g"
    done
    for g in audio video input cdrom plugdev; do
        getent group "$g" >/dev/null 2>&1 || continue
        id -nG "$SET_USER" | tr ' ' '\n' | grep -qx "$g" \
            || usermod -aG "$g" "$SET_USER" 2>/dev/null || true
    done
else
    warn "имя пользователя не задано — пропуск"
fi

section "2. Допы"
if [[ "$WANT_SUDO" == "yes" ]]; then
    apt_install 1 sudo
    if [[ -n "$SET_USER" ]]; then
        getent group sudo >/dev/null 2>&1 && usermod -aG sudo "$SET_USER" && ok "$SET_USER в группе sudo"
    fi
fi

if [[ "$WANT_SSH" == "yes" ]]; then
    apt_install 1 openssh-server
    systemctl enable ssh.service >/dev/null 2>&1 || warn "не удалось включить ssh.service"
    ok "OpenSSH установлен и включён"
fi

DESKTOP_INSTALLED=0
if [[ "$WANT_KDE" == "yes" ]]; then
    section "KDE Plasma (полный рабочий стол)"
    # task-kde-desktop ставится с Recommends — это полный набор KDE
    # (kde-standard, sddm, LibreOffice, GIMP и т.д.).
    apt_install 0 task-kde-desktop
    systemctl enable sddm.service >/dev/null 2>&1 || warn "не удалось включить sddm.service"
    DESKTOP_INSTALLED=1
    ok "KDE Plasma установлен (task-kde-desktop + sddm)"
fi

if [[ "$WANT_XFCE" == "yes" ]]; then
    section "XFCE"
    apt_install 0 task-xfce-desktop lightdm
    systemctl enable lightdm.service >/dev/null 2>&1 || warn "не удалось включить lightdm.service"
    DESKTOP_INSTALLED=1
    ok "XFCE установлен (task-xfce-desktop + lightdm)"
fi

if (( DESKTOP_INSTALLED )); then
    systemctl set-default graphical.target >/dev/null 2>&1 \
        || ln -sf /usr/lib/systemd/system/graphical.target /etc/systemd/system/default.target
    ok "цель загрузки по умолчанию: graphical.target"
else
    systemctl set-default multi-user.target >/dev/null 2>&1 \
        || ln -sf /usr/lib/systemd/system/multi-user.target /etc/systemd/system/default.target
fi

section "3. Финализация"
systemd-machine-id-setup >/dev/null 2>&1 || true
rm -f /usr/sbin/policy-rc.d
ok "policy-rc.d удалён"

if [[ -n "$(dpkg --audit 2>/dev/null || true)" ]]; then
    dpkg --audit || true
    die "dpkg --audit не пуст после установки допов"
fi

ok "Debian-from-Scratch: допы выполнены (установлено пакетов: $(dpkg -l | grep -c '^ii' || true))"

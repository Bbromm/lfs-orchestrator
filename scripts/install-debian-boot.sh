#!/bin/bash
###############################################################################
# install-debian-boot.sh — вариант Debian-from-Scratch: ядро, fstab, GRUB
#
# Запускается ВНУТРИ chroot от root. Ставит ядро Debian (linux-image-amd64),
# создаёт /etc/fstab по UUID разделов и устанавливает GRUB (UEFI или BIOS).
#
# Параметры (передаёт оркестратор из настроек загрузки):
#   BOOT_MODE=uefi|bios, DISK, ROOT_PART, BOOT_PART, ESP_PART, SWAP_PART
#   ROOT_UUID/BOOT_UUID/ESP_UUID/SWAP_UUID и *_FSTYPE
#   GRUB_TIMEOUT
###############################################################################
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
APT_OPTS=(-o "Dpkg::Options::=--force-confdef" -o "Dpkg::Options::=--force-confnew")

BOOT_MODE="${BOOT_MODE:-uefi}"
DISK="${DISK:-}"
GRUB_TIMEOUT="${GRUB_TIMEOUT:-5}"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
log()  { echo -e "${BLUE}[$(date +%H:%M:%S)]${NC} $*"; }
ok()   { echo -e "${GREEN}[OK]${NC} $*"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
die()  { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }
section() { echo; echo "==================================================================="; echo "  $*"; echo "==================================================================="; echo; }

[[ "$(id -u)" == "0" ]] || die "запускать от root внутри chroot"
command -v apt-get >/dev/null 2>&1 || die "apt-get не найден"
case "$BOOT_MODE" in
    uefi|bios) ok "BOOT_MODE=$BOOT_MODE" ;;
    *) die "BOOT_MODE должен быть uefi или bios (получено: $BOOT_MODE)" ;;
esac
if [[ "$BOOT_MODE" == "bios" && -z "$DISK" ]]; then
    die "BOOT_MODE=bios требует DISK=/dev/sdX (куда ставить GRUB)"
fi

# В chroot службы не стартуем при установке пакетов
printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d
chmod 755 /usr/sbin/policy-rc.d

uuid_of() {
    local part="${1:-}" field="${2:-UUID}"
    [[ -n "$part" && -b "$part" ]] || return 0
    blkid -s "$field" -o value "$part" 2>/dev/null || true
}

section "1. /etc/fstab"
root_uuid="${ROOT_UUID:-$(uuid_of "${ROOT_PART:-}")}"
boot_uuid="${BOOT_UUID:-$(uuid_of "${BOOT_PART:-}")}"
esp_uuid="${ESP_UUID:-$(uuid_of "${ESP_PART:-}")}"
swap_uuid="${SWAP_UUID:-$(uuid_of "${SWAP_PART:-}")}"
root_fs="${ROOT_FSTYPE:-$(uuid_of "${ROOT_PART:-}" TYPE)}"
boot_fs="${BOOT_FSTYPE:-$(uuid_of "${BOOT_PART:-}" TYPE)}"
esp_fs="${ESP_FSTYPE:-$(uuid_of "${ESP_PART:-}" TYPE)}"
root_fs="${root_fs:-ext4}"
boot_fs="${boot_fs:-ext2}"
esp_fs="${esp_fs:-vfat}"

[[ -n "$root_uuid" ]] || die "не удалось определить UUID корневого раздела (передайте ROOT_PART/ROOT_UUID)"

{
    echo "# /etc/fstab — Debian-from-Scratch (создано LFS-оркестратором)"
    echo "# <file system>                            <mount point> <type>  <options>         <dump> <pass>"
    printf 'UUID=%-38s /             %-6s  defaults          0      1\n' "$root_uuid" "$root_fs"
    if [[ -n "$boot_uuid" ]]; then
        printf 'UUID=%-38s /boot         %-6s  defaults          0      2\n' "$boot_uuid" "$boot_fs"
    fi
    if [[ "$BOOT_MODE" == "uefi" && -n "$esp_uuid" ]]; then
        printf 'UUID=%-38s /boot/efi     %-6s  umask=0077        0      2\n' "$esp_uuid" "$esp_fs"
    fi
    if [[ -n "$swap_uuid" ]]; then
        printf 'UUID=%-38s none          swap    sw                0      0\n' "$swap_uuid"
    fi
} > /etc/fstab
ok "/etc/fstab записан"
sed 's/^/    /' /etc/fstab

section "2. Ядро Debian (linux-image-amd64)"
if ! apt-get "${APT_OPTS[@]}" install -y --no-install-recommends linux-image-amd64 initramfs-tools \
        >/tmp/apt-kernel.log 2>&1; then
    tail -60 /tmp/apt-kernel.log
    die "установка linux-image-amd64 не удалась"
fi
tail -6 /tmp/apt-kernel.log
compgen -G "/boot/vmlinuz-*" >/dev/null 2>&1 || die "ядро не появилось в /boot"
ok "ядро установлено: $(ls /boot/vmlinuz-* | tr '\n' ' ')"

section "3. GRUB ($BOOT_MODE)"
if [[ "$BOOT_MODE" == "uefi" ]]; then
    mkdir -p /boot/efi
    if ! apt-get "${APT_OPTS[@]}" install -y --no-install-recommends grub2-common grub-efi-amd64-bin \
            >/tmp/apt-grub.log 2>&1; then
        tail -40 /tmp/apt-grub.log
        die "установка grub-efi-amd64-bin не удалась"
    fi
    log "grub-install --target=x86_64-efi --removable --no-nvram..."
    if ! grub-install --target=x86_64-efi --efi-directory=/boot/efi \
            --bootloader-id=debian --removable --no-nvram \
            >/tmp/grub-install.log 2>&1; then
        tail -30 /tmp/grub-install.log
        die "grub-install (UEFI) не удался"
    fi
    ok "GRUB установлен в /boot/efi/EFI/BOOT (съёмный путь)"
else
    if ! apt-get "${APT_OPTS[@]}" install -y --no-install-recommends grub2-common grub-pc-bin \
            >/tmp/apt-grub.log 2>&1; then
        tail -40 /tmp/apt-grub.log
        die "установка grub-pc-bin не удалась"
    fi
    log "grub-install --target=i386-pc --boot-directory=/boot $DISK..."
    if ! grub-install --target=i386-pc --boot-directory=/boot "$DISK" \
            >/tmp/grub-install.log 2>&1; then
        tail -30 /tmp/grub-install.log
        die "grub-install (BIOS) не удался"
    fi
    ok "GRUB установлен в $DISK"
fi

section "4. Конфигурация GRUB"
if [[ -f /etc/default/grub ]]; then
    if grep -q '^GRUB_TIMEOUT=' /etc/default/grub; then
        sed -i "s|^GRUB_TIMEOUT=.*|GRUB_TIMEOUT=${GRUB_TIMEOUT}|" /etc/default/grub
    else
        echo "GRUB_TIMEOUT=${GRUB_TIMEOUT}" >> /etc/default/grub
    fi
    if ! grep -q '^GRUB_DISABLE_OS_PROBER=' /etc/default/grub; then
        echo 'GRUB_DISABLE_OS_PROBER=true' >> /etc/default/grub
    fi
    ok "GRUB_TIMEOUT=${GRUB_TIMEOUT}"
fi
if ! update-grub >/tmp/update-grub.log 2>&1; then
    tail -30 /tmp/update-grub.log
    die "update-grub завершился с ошибкой"
fi
[[ -f /boot/grub/grub.cfg ]] || die "нет /boot/grub/grub.cfg"
ok "grub.cfg создан: $(grep -c '^menuentry ' /boot/grub/grub.cfg || true) запись(ей)"
ok "загрузка Debian готова"

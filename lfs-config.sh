#!/bin/bash
###############################################################################
# lfs-config.sh — общие настройки для phase0-host-prep.sh и phase1-chapter4.sh
#
# Все значения можно переопределить переменными окружения:
#     LFS=/mnt/lfs DISK=/dev/sda bash scripts/phase1-chapter4.sh
###############################################################################

# Куда собираем и для какой архитектуры
export LFS="${LFS:-/mnt/lfs}"
export LFS_TGT="${LFS_TGT:-$(uname -m)-lfs-linux-gnu}"

#------------------------------------------------------------------------------
# Разметка. Используется ТОЛЬКО когда AUTO_PARTITION=yes —
# и это уничтожает все данные на $DISK.
#
# Схема разделов из phase0-host-prep.sh:
#   1  ESP        fat32        1 MiB    – 513 MiB
#   2  BIOS_BOOT  (без ФС)     513 MiB  – 514 MiB
#   3  BOOT       ext2         514 MiB  – 1014 MiB
#   4  SWAP       linux-swap   1014 MiB – 3 GiB
#   5  LFS        ext4         3 GiB    – 100%
#------------------------------------------------------------------------------
export AUTO_PARTITION="${AUTO_PARTITION:-no}"
export DISK="${DISK:-/dev/sda}"
export DISK="$(readlink -f "$DISK" 2>/dev/null || echo "$DISK")"

# /dev/nvme0n1 -> /dev/nvme0n1p1, /dev/mmcblk0 -> /dev/mmcblk0p1, /dev/sda -> /dev/sda1
_part_sep=""
[[ "${DISK##*/}" =~ [0-9]$ ]] && _part_sep="p"
export PART_EFI="${PART_EFI:-${DISK}${_part_sep}1}"
export PART_BOOT="${PART_BOOT:-${DISK}${_part_sep}3}"
export PART_SWAP="${PART_SWAP:-${DISK}${_part_sep}4}"
export PART_LFS="${PART_LFS:-${DISK}${_part_sep}5}"
unset _part_sep

export FS_EFI="${FS_EFI:-vfat}"
export FS_BOOT="${FS_BOOT:-ext2}"
export FS_LFS="${FS_LFS:-ext4}"

# Готовые исходники (если уже скачаны в другое место — phase0 их не тронет)
export LFS_SOURCES="${LFS_SOURCES:-$LFS/sources}"
export LFS_LOGS="${LFS_LOGS:-$LFS/sources/logs}"

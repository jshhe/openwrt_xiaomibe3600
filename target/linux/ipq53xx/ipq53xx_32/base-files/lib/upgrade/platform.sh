#
# Copyright (C) 2024-2026 OpenWrt.org
# Platform upgrade script for Xiaomi Router BE3600 (RD15/RD16)
#

RAMFS_COPY_BIN="nvram ubinfo"

_b2_mknod_ubi() {
	local devpath="$1"
	local sysdev="$2"
	[ -c "$devpath" ] && return 0
	[ -r "$sysdev" ] || return 1
	local devid="$(cat "$sysdev" 2>/dev/null)"
	local maj="${devid%%:*}"
	local min="${devid##*:}"
	[ -n "$maj" ] && [ -n "$min" ] && mknod "$devpath" c "$maj" "$min" 2>/dev/null
}

_b2_find_ubi_for_mtd() {
	local target_mtd="$1"
	local d
	for d in /sys/class/ubi/ubi*; do
		[ -r "$d/mtd_num" ] || continue
		if [ "$(cat "$d/mtd_num" 2>/dev/null)" = "$target_mtd" ]; then
			basename "$d"
			return 0
		fi
	done
	return 1
}

platform_check_image() {
	local magic="$(get_magic_long "$1")"

	# Accept both raw factory.ubi and sysupgrade.bin (UBI# header 0x55424923)
	[ "$magic" = "55424923" ] && return 0

	echo "Invalid image: missing UBI signature"
	return 1
}

platform_pre_upgrade() {
	# Legacy non-B2 mode: stage config backup on independent /data partition
	if ! grep -q '"ubi_data"' /proc/mtd 2>/dev/null; then
		if [ -f /tmp/sysupgrade.tgz ] && [ -d /data ]; then
			cp -f /tmp/sysupgrade.tgz /data/sysupgrade.tgz
			sync
		else
			rm -f /data/sysupgrade.tgz
		fi
	fi
}

platform_do_upgrade() {
	local has_ubi_data=0
	local data_mtd="$(find_mtd_index "ubi_data")"
	[ -n "$data_mtd" ] && has_ubi_data=1

	local target_part=""
	if [ "$has_ubi_data" = "1" ]; then
		# B2 unified overlay uses rootfs_1 + overlay as ubi_data, so boot slot is locked to Slot 0 (rootfs).
		target_part="rootfs"
		local dirty=0
		[ "$(nvram get flag_boot_rootfs 2>/dev/null)" != "0" ] && { nvram set flag_boot_rootfs=0; dirty=1; }
		[ "$(nvram get flag_last_success 2>/dev/null)" != "0" ] && { nvram set flag_last_success=0; dirty=1; }
		[ "$(nvram get flag_ota_reboot 2>/dev/null)" != "0" ] && { nvram set flag_ota_reboot=0; dirty=1; }
		[ "$dirty" = "1" ] && nvram commit
	else
		local boot_flag="$(nvram get flag_boot_rootfs 2>/dev/null)"
		case "$boot_flag" in
			0) target_part="rootfs" ;;
			1) target_part="rootfs_1" ;;
			*)
				echo "Error: unable to determine active slot via nvram (flag_boot_rootfs='$boot_flag')"
				return 1
				;;
		esac
	fi

	local target_mtd="$(find_mtd_index "$target_part")"
	[ -z "$target_mtd" ] && {
		echo "Error: target partition $target_part not found!"
		return 1
	}

	echo "Flashing firmware into $target_part (/dev/mtd${target_mtd})..."

	# Detach UBI from target MTD (with force detach for active slot)
	ubidetach -f -m "$target_mtd" 2>/dev/null || ubidetach -m "$target_mtd"

	# Calculate pure UBI size aligned to eraseblock size (trims fwtool metadata if present)
	local file_size="$(wc -c < "$1")"
	local eb_size="$(cat "/sys/class/mtd/mtd${target_mtd}/erasesize" 2>/dev/null || echo 131072)"
	local ubi_size="$(( file_size - (file_size % eb_size) ))"

	ubiformat "/dev/mtd${target_mtd}" -f - -S "$ubi_size" -s 2048 -O 2048 -y < "$1"
	local ret=$?
	[ "$ret" -ne 0 ] && return $ret

	# In B2 mode, recreate a clean rootfs_data volume on ubi_data so stale overlay files do not shadow new ROM
	if [ "$has_ubi_data" = "1" ]; then
		echo "Resetting unified rootfs_data volume on ubi_data (/dev/mtd${data_mtd})..."
		_b2_mknod_ubi /dev/ubi_ctrl /sys/class/misc/ubi_ctrl/dev
		ubidetach -f -m "$data_mtd" 2>/dev/null || ubidetach -m "$data_mtd" 2>/dev/null || true
		if ! ubiattach /dev/ubi_ctrl -d 1 -m "$data_mtd" -O 2048 2>/dev/null; then
			ubiformat "/dev/mtd${data_mtd}" -s 2048 -O 2048 -y || return 1
			ubiattach /dev/ubi_ctrl -d 1 -m "$data_mtd" -O 2048 || return 1
		fi
		local ubidev="$(_b2_find_ubi_for_mtd "$data_mtd")"
		if [ -n "$ubidev" ]; then
			_b2_mknod_ubi "/dev/${ubidev}" "/sys/class/ubi/${ubidev}/dev"
			ubirmvol "/dev/${ubidev}" -N rootfs_data 2>/dev/null || true
			ubimkvol "/dev/${ubidev}" -N rootfs_data -m || {
				ubidetach -f -m "$data_mtd" 2>/dev/null || true
				ubiformat "/dev/mtd${data_mtd}" -s 2048 -O 2048 -y || return 1
				ubiattach /dev/ubi_ctrl -d 1 -m "$data_mtd" -O 2048 || return 1
				ubidev="$(_b2_find_ubi_for_mtd "$data_mtd")"
				_b2_mknod_ubi "/dev/${ubidev}" "/sys/class/ubi/${ubidev}/dev"
				ubimkvol "/dev/${ubidev}" -N rootfs_data -m || return 1
			}
		fi
	fi

	sync
	return 0
}

platform_copy_config() {
	local data_mtd="$(find_mtd_index "ubi_data")"
	[ -n "$data_mtd" ] || return 0
	[ -f "$UPGRADE_BACKUP" ] || return 0

	local ubidev="$(_b2_find_ubi_for_mtd "$data_mtd")"
	[ -n "$ubidev" ] || {
		_b2_mknod_ubi /dev/ubi_ctrl /sys/class/misc/ubi_ctrl/dev
		ubiattach /dev/ubi_ctrl -d 1 -m "$data_mtd" -O 2048 2>/dev/null || return 1
		ubidev="$(_b2_find_ubi_for_mtd "$data_mtd")"
	}
	[ -n "$ubidev" ] || return 1

	mkdir -p /tmp/new_overlay
	if mount -t ubifs "${ubidev}:rootfs_data" /tmp/new_overlay; then
		cp -f "$UPGRADE_BACKUP" "/tmp/new_overlay/${BACKUP_FILE:-sysupgrade.tgz}"
		sync
		umount /tmp/new_overlay
		rmdir /tmp/new_overlay 2>/dev/null || true
		echo "Saved configuration backup onto unified ubi_data (${ubidev}:rootfs_data)."
		return 0
	fi
	rmdir /tmp/new_overlay 2>/dev/null || true
	echo "Warning: failed to mount ${ubidev}:rootfs_data to copy sysupgrade config!"
	return 1
}

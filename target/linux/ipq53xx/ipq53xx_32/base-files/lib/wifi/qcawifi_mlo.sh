#!/bin/sh
#
# Shared Wi-Fi 7 MLO (Multi-Link Operation) detection helper for Qualcomm QSDK 12.5
# Determines whether radio0 (2.4G) and radio1 (5G) primary AP interfaces form an active MLD pair.
#

qcawifi_mlo_enc_compatible() {
	case "$1" in
		sae|sae-mixed|wpa3|owe|*sae*|*wpa3*) return 0 ;;
		*) return 1 ;;
	esac
}

qcawifi_mlo_radio_is_11be() {
	local dev="$1"
	local hwmode htmode
	hwmode="$(uci -q get wireless."${dev}".hwmode)"
	htmode="$(uci -q get wireless."${dev}".htmode)"
	case "$hwmode" in
		*11be*|*be*) return 0 ;;
	esac
	case "$htmode" in
		EHT*|eht*) return 0 ;;
	esac
	return 1
}

qcawifi_mlo_find_primary_vif() {
	local target_dev="$1"
	local found=""
	local sec dev mode dis mlo_en

	for sec in $(uci -q show wireless 2>/dev/null | sed -n 's/^wireless\.\([^.=]*\)=wifi-iface$/\1/p'); do
		dev="$(uci -q get wireless."${sec}".device)"
		[ "$dev" = "$target_dev" ] || continue
		mode="$(uci -q get wireless."${sec}".mode)"
		[ -z "$mode" ] && mode="ap"
		[ "$mode" = "ap" ] || [ "$mode" = "ap-wds" ] || continue
		dis="$(uci -q get wireless."${sec}".disabled)"
		[ "${dis:-0}" = "1" ] && continue
		mlo_en="$(uci -q get wireless."${sec}".mlo)"
		[ "${mlo_en:-0}" = "1" ] || continue
		found="$sec"
		break
	done
	echo "$found"
}

qcawifi_mlo_detect() {
	MLO_ACTIVE=0
	MLO_IFNAME="hostap_mld0"
	MLO_MAC=""
	MLO_SEC0=""
	MLO_SEC1=""
	MLO_LINK0_IFNAME="ath0"
	MLO_LINK1_IFNAME="ath1"
	MLO_LINK0_MAC=""
	MLO_LINK1_MAC=""
	MLO_BRIDGE="br-lan"
	MLO_NETWORK="lan"

	# Require mld-phy0 support in kernel driver
	[ -d /sys/class/ieee80211/mld-phy0 ] || return 0

	# Both radios must be enabled and configured for 802.11be (Wi-Fi 7)
	[ "$(uci -q get wireless.radio0.disabled)" = "1" ] && return 0
	[ "$(uci -q get wireless.radio1.disabled)" = "1" ] && return 0
	qcawifi_mlo_radio_is_11be radio0 || return 0
	qcawifi_mlo_radio_is_11be radio1 || return 0

	local sec0 sec1
	sec0="$(qcawifi_mlo_find_primary_vif radio0)"
	sec1="$(qcawifi_mlo_find_primary_vif radio1)"
	[ -n "$sec0" ] && [ -n "$sec1" ] || return 0

	local ssid0 ssid1 net0 net1 enc0 enc1 if0 if1
	ssid0="$(uci -q get wireless."${sec0}".ssid)"
	ssid1="$(uci -q get wireless."${sec1}".ssid)"
	[ -n "$ssid0" ] && [ "$ssid0" = "$ssid1" ] || return 0

	net0="$(uci -q get wireless."${sec0}".network)"
	net1="$(uci -q get wireless."${sec1}".network)"
	[ -z "$net0" ] && net0="lan"
	[ -z "$net1" ] && net1="lan"
	[ "$net0" = "$net1" ] || return 0

	enc0="$(uci -q get wireless."${sec0}".encryption)"
	enc1="$(uci -q get wireless."${sec1}".encryption)"
	qcawifi_mlo_enc_compatible "$enc0" || return 0
	qcawifi_mlo_enc_compatible "$enc1" || return 0

	if0="$(uci -q get wireless."${sec0}".ifname)"
	if1="$(uci -q get wireless."${sec1}".ifname)"
	[ -z "$if0" ] && if0="ath0"
	[ -z "$if1" ] && if1="ath1"

	local custom_mld_mac
	custom_mld_mac="$(uci -q get wireless."${sec0}".mld_macaddr)"
	[ -z "$custom_mld_mac" ] && custom_mld_mac="$(uci -q get wireless."${sec1}".mld_macaddr)"
	if [ -n "$custom_mld_mac" ]; then
		MLO_MAC="$custom_mld_mac"
	elif [ -x /usr/sbin/mld_macaddr ]; then
		MLO_MAC="$(/usr/sbin/mld_macaddr hostap 2>/dev/null)"
	fi
	[ -n "$MLO_MAC" ] || return 0

	local mac0 mac1
	mac0="$(uci -q get wireless."${sec0}".macaddr)"
	[ -z "$mac0" ] && [ -r "/sys/class/net/${if0}/address" ] && mac0="$(cat "/sys/class/net/${if0}/address" 2>/dev/null)"
	[ -z "$mac0" ] && [ -r /sys/class/net/wifi0/address ] && mac0="$(cat /sys/class/net/wifi0/address 2>/dev/null)"

	mac1="$(uci -q get wireless."${sec1}".macaddr)"
	[ -z "$mac1" ] && [ -r "/sys/class/net/${if1}/address" ] && mac1="$(cat "/sys/class/net/${if1}/address" 2>/dev/null)"
	[ -z "$mac1" ] && [ -r /sys/class/net/wifi1/address ] && mac1="$(cat /sys/class/net/wifi1/address 2>/dev/null)"

	[ -n "$mac0" ] && [ -n "$mac1" ] || return 0

	local br="br-lan"
	if [ "$net0" != "lan" ]; then
		if [ -d "/sys/class/net/br-${net0}" ]; then
			br="br-${net0}"
		elif [ -d "/sys/class/net/${net0}" ]; then
			br="${net0}"
		else
			br="br-${net0}"
		fi
	fi

	MLO_ACTIVE=1
	MLO_SEC0="$sec0"
	MLO_SEC1="$sec1"
	MLO_LINK0_IFNAME="$if0"
	MLO_LINK1_IFNAME="$if1"
	MLO_LINK0_MAC="$mac0"
	MLO_LINK1_MAC="$mac1"
	MLO_NETWORK="$net0"
	MLO_BRIDGE="$br"
	return 0
}

qcawifi_mlo_is_member() {
	local ifname="$1"
	[ "${MLO_ACTIVE:-0}" = "1" ] || return 1
	[ "$ifname" = "$MLO_LINK0_IFNAME" ] || [ "$ifname" = "$MLO_LINK1_IFNAME" ]
}

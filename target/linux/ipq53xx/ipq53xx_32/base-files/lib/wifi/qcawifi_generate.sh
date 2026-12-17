#!/bin/sh
# Xiaomi Router BE3600 (RD15/RD16) Wi-Fi 7 MLO Configuration Generator

generate_wireless_config() {
	local target_file="${1:-/etc/config/wireless}"
	local forced_model="$2"

	local model="$forced_model"
	if [ -z "$model" ]; then
		[ -f /proc/xiaoqiang/model ] && model=$(cat /proc/xiaoqiang/model 2>/dev/null)
		[ -z "$model" ] && command -v bdata >/dev/null 2>&1 && model=$(bdata get model 2>/dev/null)
		[ -z "$model" ] && command -v nvram >/dev/null 2>&1 && model=$(nvram get model 2>/dev/null)
	fi

	case "$model" in
	RD16|rd16)
		model="RD16"
		;;
	*)
		local board=$(cat /tmp/sysinfo/board_name 2>/dev/null)
		case "$board" in
		*rd16*)
			model="RD16"
			;;
		*)
			model="RD15"
			;;
		esac
		;;
	esac

	local ssid_mlo="OpenWrt_${model}_MLO"

	_output() {
		cat << EOF

config wifi-device 'radio0'
	option type 'mac80211'
	option phy 'phy1'
	option channel '1'
	option band '2g'
	option htmode 'EHT40'
	option hwmode '11be'
	option country 'CN'
	option disabled '0'

config wifi-iface 'default_radio0'
	option device 'radio0'
	option network 'lan'
	option mode 'ap'
	option ssid '$ssid_mlo'
	option encryption 'sae-mixed'
	option key '12345678'
	option ifname 'ath0'
	option mlo '1'

config wifi-device 'radio1'
	option type 'mac80211'
	option phy 'phy2'
	option channel '36'
	option band '5g'
	option htmode 'EHT160'
	option hwmode '11be'
	option country 'CN'
	option disabled '0'

config wifi-iface 'default_radio1'
	option device 'radio1'
	option network 'lan'
	option mode 'ap'
	option ssid '$ssid_mlo'
	option encryption 'sae-mixed'
	option key '12345678'
	option ifname 'ath1'
	option mlo '1'
EOF
	}

	if [ "$target_file" = "-" ]; then
		_output
	else
		_output > "$target_file"
	fi
}

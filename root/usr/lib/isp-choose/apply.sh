#!/bin/sh
# SPDX-License-Identifier: LicenseRef-MITNC-1.0
# isp-choose nft compiler / applier.
#
# Design constraints:
#   - one independent table: inet isp-choose, one chain: pin_lan, priority -148
#   - no map/vmap, one counted rule per pinned MAC
#   - marks are discovered at runtime; never hard-code a WAN bit
#   - the whole table is rebuilt and loaded in one nft transaction
#   - this script never writes mwan3 or dhcp UCI

UCI=${UCI:-uci}
IP=${IP:-ip}
NFT=${NFT:-nft}
NFT_FILE=${ISPCHOOSE_NFT_FILE:-/tmp/isp-choose.nft}
LOCK_FILE=${ISPCHOOSE_LOCK:-/var/lock/isp-choose.lock}
MASK_DEFAULT=0x3f00

log() { printf 'isp-choose: %s\n' "$*" >&2; }

lower() { printf '%s' "$1" | tr 'A-F' 'a-f'; }

# Print "mask|source".  A malformed/absent mwan3 mask falls back to 0x3f00.
mask_value() {
	local raw src m
	raw=$($UCI -q get mwan3.globals.mmx_mask 2>/dev/null)
	src=uci
	case "$raw" in
		"") raw=$MASK_DEFAULT; src=default ;;
		0X*) raw=0x${raw#0X} ;;
		*) case "$raw" in 0x*) ;; *) raw=0x$raw ;; esac ;;
	esac
	raw=$(lower "$raw")
	case "$raw" in
		0x) raw=$MASK_DEFAULT; src=default ;;
		0x*[!0-9a-f]*) raw=$MASK_DEFAULT; src=default ;;
	esac
	m=$(printf '0x%08x' "$((raw))")
	printf '%s|%s\n' "$m" "$src"
}

# Print exactly: interface|mark|table|pppoe-device
# Every link in the reverse lookup (rule -> table route -> network section)
# must be present, otherwise that line is omitted.
detect_lines() {
	local mask rules line mm mark rmask table route uci_show sec markhex seen
	mask=$1
	rules=$($IP -4 rule show 2>/dev/null) || return 1
	seen=
	while IFS= read -r line; do
		case "$line" in *"from all fwmark "*) ;; *) continue ;; esac
		mm=${line#*from all fwmark }
		mm=${mm%% *}
		case "$mm" in */*) ;; *) continue ;; esac
		mark=${mm%%/*}
		rmask=${mm#*/}
		case "$line" in *" lookup "*) ;; *) continue ;; esac
		table=${line#* lookup }
		table=${table%% *}
		case "$table" in ""|*[!0-9]*) continue ;; esac
		mark=$((mark))
		rmask=$((rmask))
		[ "$rmask" -eq "$((mask))" ] || continue
		[ "$mark" -ne 0 ] || continue
		[ "$mark" -ne "$((mask))" ] || continue

		route=$($IP -4 route show table "$table" 2>/dev/null | awk '
			$1 == "default" {
				for (i = 1; i <= NF; i++)
					if ($i == "dev") { print $(i + 1); exit }
			}')
		[ -n "$route" ] || continue

		uci_show=$($UCI show network 2>/dev/null)
		sec=$(printf '%s\n' "$uci_show" | awk -v dev="$route" '
			function unq(s, q) {
				q = sprintf("%c", 39)
				if (substr(s, 1, 1) == q && substr(s, length(s), 1) == q)
					return substr(s, 2, length(s) - 2)
				if (substr(s, 1, 1) == "\"" && substr(s, length(s), 1) == "\"")
					return substr(s, 2, length(s) - 2)
				return s
			}
			$0 ~ /^network\.[^.]+\.(device|ifname)=/ {
				eq = index($0, "=")
				key = substr($0, 1, eq - 1)
				val = unq(substr($0, eq + 1))
				if (val != dev) next
				sub(/^network\./, "", key)
				sub(/\..*/, "", key)
				print key
				exit
			}')
		[ -n "$sec" ] || continue

		markhex=$(printf '0x%x' "$mark")
		case "$seen" in *"|$sec|"*) continue ;; esac
		seen="$seen|$sec|"
		printf '%s|%s|%s|%s\n' "$sec" "$markhex" "$table" "$route"
	done <<EOF
$rules
EOF
	return 0
}

is_mac() {
	case "$1" in
		[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]) return 0 ;;
	esac
	return 1
}

# Build the complete table into $1.  A failed detect leaves no generated
# file; later binding validation errors leave a partial temp which callers
# remove before returning failure.
build_file() {
	local out maskline mask lines comp lan sections sec mac line tuple mark
	local seen_macs config
	out=$1
	maskline=$(mask_value)
	mask=${maskline%%|*}

	lines=$(detect_lines "$mask")
	if [ -z "$lines" ]; then
		log "detect_lines failed: no usable WAN line (ip rule/route/network device)"
		return 1
	fi

	comp=$(printf '0x%08x' "$(( (0xffffffff ^ $((mask))) & 0xffffffff ))")
	lan=$($UCI -q get isp-choose.globals.lan_dev 2>/dev/null)
	[ -n "$lan" ] || lan=$($UCI -q get network.lan.device 2>/dev/null)
	[ -n "$lan" ] || lan=br-lan

	config=$($UCI show isp-choose 2>/dev/null) || {
		log "uci show isp-choose failed"
		return 1
	}
	sections=$(printf '%s\n' "$config" | sed -n 's/^isp-choose\.\([^.=]*\)=device$/\1/p')
	seen_macs=

	d=${out%/*}
	[ "$d" = "$out" ] && d=.
	mkdir -p "$d" 2>/dev/null

	{
		printf 'table inet isp-choose\n'
		printf 'flush table inet isp-choose\n'
		printf 'table inet isp-choose {\n'
		printf '    chain pin_lan {\n'
		printf '        type filter hook prerouting priority -148; policy accept;\n'
		printf '\n'
		printf '        iifname != "%s" return\n' "$lan"
		printf '        meta nfproto != ipv4 return\n'
		printf '        fib daddr type { local, broadcast, multicast } return\n'
		printf '        meta mark & %s == %s return\n' "$mask" "$mask"
		for sec in $sections; do
			mac=$($UCI -q get "isp-choose.$sec.mac" 2>/dev/null)
			line=$($UCI -q get "isp-choose.$sec.line" 2>/dev/null)
			[ "$line" = "none" ] && line=
			[ -n "$line" ] || continue
			mac=$(lower "$mac")
			if ! is_mac "$mac"; then
				log "invalid MAC in $sec: $mac"
				return 1
			fi
			case "$seen_macs" in *"|$mac|"*) continue ;; esac
			seen_macs="$seen_macs|$mac|"

			tuple=$(printf '%s\n' "$lines" | awk -F'|' -v l="$line" '$1 == l { print; exit }')
			if [ -z "$tuple" ]; then
				log "configured line '$line' for $mac was not detected"
				return 1
			fi
			mark=${tuple#*|}
			mark=${mark%%|*}
			printf '        ether saddr %s counter meta mark set meta mark & %s | %s ct mark set ct mark & %s | %s\n' \
				"$mac" "$comp" "$mark" "$comp" "$mark"
		done
		printf '    }\n'
		printf '}\n'
	} > "$out" || return 1
	return 0
}

acquire_lock() {
	[ "${ISPCHOOSE_LOCKED:-0}" = "1" ] && return 0
	d=${LOCK_FILE%/*}
	[ "$d" = "$LOCK_FILE" ] && d=.
	mkdir -p "$d" 2>/dev/null
	exec 9>"$LOCK_FILE" || { log "cannot open lock $LOCK_FILE"; return 1; }
	if command -v flock >/dev/null 2>&1; then
		flock -w 5 9 || { log "lock timeout"; return 1; }
	fi
	return 0
}

do_clear() {
	local error tables
	error=$($NFT delete table inet isp-choose 2>&1) || {
		# Only a successful inventory can confirm that the table is absent.
		if ! tables=$($NFT list tables) ||
		   printf '%s\n' "$tables" | grep -Eq '^table[[:space:]]+inet[[:space:]]+isp-choose([[:space:]]|$)'; then
			log "cannot delete table inet isp-choose: $error"
			return 1
		fi
	}
	rm -f "$NFT_FILE"
}

do_apply() {
	local enabled tmp
	enabled=$($UCI -q get isp-choose.globals.enabled 2>/dev/null)
	if [ "$enabled" = "0" ]; then
		do_clear || return 1
		printf '%s\n' disabled
		return 0
	fi
	tmp="${NFT_FILE}.tmp.$$"
	if ! build_file "$tmp"; then
		rm -f "$tmp"
		return 1
	fi
	if ! $NFT -c -f "$tmp"; then
		log "nft -c rejected generated ruleset"
		rm -f "$tmp"
		return 1
	fi
	if ! $NFT -f "$tmp"; then
		log "nft -f failed; old table (if any) left untouched"
		rm -f "$tmp"
		return 1
	fi
	mv "$tmp" "$NFT_FILE" || {
		log "warn: rules loaded but cannot update cache $NFT_FILE"
		rm -f "$tmp"
	}
	return 0
}

cmd=${1:-apply}
case "$cmd" in
	mask)
		mask_value
		;;
	detect)
		maskline=$(mask_value)
		lines=$(detect_lines "${maskline%%|*}")
		if [ -z "$lines" ]; then
			log "detect_lines: no usable WAN line"
			exit 1
		fi
		printf '%s\n' "$lines"
		;;
	generate)
		tmp="${NFT_FILE}.tmp.$$"
		if ! build_file "$tmp"; then
			rm -f "$tmp"
			exit 1
		fi
		mv "$tmp" "$NFT_FILE" || { rm -f "$tmp"; exit 1; }
		;;
	clear)
		acquire_lock || exit 1
		do_clear
		;;
	apply|"")
		acquire_lock || exit 1
		do_apply || exit 1
		;;
	*)
		printf 'Usage: %s {apply|clear|detect|mask|generate}\n' "$0" >&2
		exit 2
		;;
esac

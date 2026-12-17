#!/bin/sh

# ULA NAT66 - fw4 nftables include script
# Invoked by the firewall include (type=script, reload=1); all parameters come from UCI: nat66

enabled=$(uci -q get nat66.global.enabled)
[ "$enabled" = "1" ] || exit 0

. /lib/functions/network.sh

# Hairpin mark, defaults to 0xf0
MARK=$(uci -q get nat66.global.hairpin_mark)
[ -n "$MARK" ] || MARK="0xf0"

# Global ULA prefix (used when not overridden per subnet)
GLOBAL_ULA=$(uci -q get network.globals.ula_prefix)

# WAN interface: from config first; auto-detected via network_find_wan6 when empty
WAN_IF=$(uci -q get nat66.global.wan)
network_flush_cache
if [ -z "$WAN_IF" ]; then
    network_find_wan6 WAN_IF
fi
[ -n "$WAN_IF" ] || exit 0

network_get_device WAN_DEV "$WAN_IF"
network_get_prefix6 WAN_PFX "$WAN_IF"

if [ -z "$WAN_DEV" ] || [ -z "$WAN_PFX" ]; then
    echo "nat66: missing device or IPv6 prefix for ${WAN_IF}, skipped" >&2
    exit 0
fi

# Number of freely derivable low bits in the 4th group of the WAN prefix (/56 -> 8 bits, /64 -> 0 bits)
PFX_LEN=${WAN_PFX#*/}
case "$PFX_LEN" in
    '' | *[!0-9]*) PFX_LEN=64 ;;
esac
FREE_BITS=$((64 - PFX_LEN))
[ "$FREE_BITS" -lt 0 ] && FREE_BITS=0

SNAT_MAP_ITEMS=""
DNAT_MAP_ITEMS=""
SET_ELEMENTS=""

i=0
while true; do
    OFFSET=$(uci -q get nat66.@subnet[$i].offset)
    [ -n "$OFFSET" ] || break

    ULA=$(uci -q get nat66.@subnet[$i].ula_prefix)
    [ -n "$ULA" ] || ULA="$GLOBAL_ULA"
    i=$((i + 1))

    [ -n "$ULA" ] || continue
    case "$OFFSET" in
        '' | *[!0-9a-fA-F]*) continue ;;
    esac

    # Offset must fit the 4th group (4 hex digits) and stay within the WAN prefix's delegated range
    if [ "${#OFFSET}" -gt 4 ]; then
        echo "nat66: offset ${OFFSET} exceeds the 4th group range, skipped" >&2
        continue
    fi
    # busybox ash does not support the bash-style $((16#xx)) radix; convert to decimal manually with awk
    off_dec=$(awk -v h="$OFFSET" 'BEGIN {
        n = 0
        for (i = 1; i <= length(h); i++) {
            d = index("0123456789ABCDEF", toupper(substr(h, i, 1))) - 1
            if (d < 0) { print -1; exit }
            n = n * 16 + d
        }
        print n
    }')
    if [ "$FREE_BITS" -lt 16 ] && [ "$off_dec" -ge $((1 << FREE_BITS)) ]; then
        echo "nat66: offset ${OFFSET} exceeds the derivable range of ${WAN_PFX}, skipped" >&2
        continue
    fi

    # Derive /64 from the ULA/WAN prefixes together with the offset ID
    DYNAMIC_LAN_PFX=$(owipcalc "$ULA" add "0:0:0:${OFFSET}::" prev 64 add "0:0:0:1::")
    DYNAMIC_WAN_PFX=$(owipcalc "$WAN_PFX" add "0:0:0:${OFFSET}::" prev 64 add "0:0:0:1::")

    [ -n "$DYNAMIC_LAN_PFX" ] && [ -n "$DYNAMIC_WAN_PFX" ] || continue

    # Append SNAT / DNAT map elements and hairpin set elements
    if [ -z "$SNAT_MAP_ITEMS" ]; then
        SNAT_MAP_ITEMS="\"${DYNAMIC_LAN_PFX}\" : \"${DYNAMIC_WAN_PFX}\""
        DNAT_MAP_ITEMS="\"${DYNAMIC_WAN_PFX}\" : \"${DYNAMIC_LAN_PFX}\""
        SET_ELEMENTS="${DYNAMIC_WAN_PFX}"
    else
        SNAT_MAP_ITEMS="${SNAT_MAP_ITEMS}, \"${DYNAMIC_LAN_PFX}\" : \"${DYNAMIC_WAN_PFX}\""
        DNAT_MAP_ITEMS="${DNAT_MAP_ITEMS}, \"${DYNAMIC_WAN_PFX}\" : \"${DYNAMIC_LAN_PFX}\""
        SET_ELEMENTS="${SET_ELEMENTS}, ${DYNAMIC_WAN_PFX}"
    fi
done

[ -n "$SNAT_MAP_ITEMS" ] || exit 0

# Clean up stale objects when re-run standalone (these fail silently during a full fw4 rebuild)
nft delete chain inet fw4 dstnat66 2>/dev/null
nft delete set inet fw4 NAT66_WAN_PFX 2>/dev/null

# Hairpin recognition set: type ipv6_addr + flags interval, able to match /64
nft add set inet fw4 NAT66_WAN_PFX { type ipv6_addr\; flags interval\; }
eval "nft add element inet fw4 NAT66_WAN_PFX { ${SET_ELEMENTS} }"

# 1. dstnat66 chain: WAN -> LAN DNAT mapping
nft add chain inet fw4 dstnat66
eval "nft add rule inet fw4 dstnat66 dnat ip6 prefix to ip6 daddr map { ${DNAT_MAP_ITEMS} }"

# 2. Outbound SNAT (LAN -> WAN) - single mapping rule + ULA catch-all masquerade
# insert places it at the chain head so the NAT66 mapping runs before fw4's own zone masquerade rules (incl. masq6)
eval "nft insert rule inet fw4 srcnat_wan snat ip6 prefix to ip6 saddr map { ${SNAT_MAP_ITEMS} }"
nft add rule inet fw4 srcnat_wan ip6 saddr fc00::/7 masquerade

# 3. Inbound DNAT (WAN -> LAN)
nft add rule inet fw4 dstnat iifname "${WAN_DEV}" jump dstnat66

# 4. LAN accessing the public prefix -> set hairpin mark, then go through DNAT
eval "nft add rule inet fw4 dstnat ip6 daddr @NAT66_WAN_PFX meta mark set ${MARK} jump dstnat66"

# 5. Hairpin-marked traffic is uniformly masqueraded via srcnat_wan
nft insert rule inet fw4 srcnat meta mark "${MARK}" jump srcnat_wan

exit 0

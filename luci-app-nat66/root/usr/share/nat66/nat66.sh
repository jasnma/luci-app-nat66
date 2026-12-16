#!/bin/sh

# ULA NAT66 - fw4 nftables include script
# 由 firewall include (type=script, reload=1) 调用，所有参数来自 UCI: nat66

enabled=$(uci -q get nat66.global.enabled)
[ "$enabled" = "1" ] || exit 0

. /lib/functions/network.sh

# 回流标记，默认 0xf0
MARK=$(uci -q get nat66.global.hairpin_mark)
[ -n "$MARK" ] || MARK="0xf0"

# 全局 ULA 前缀（子网未覆盖时使用）
GLOBAL_ULA=$(uci -q get network.globals.ula_prefix)

# WAN 接口：优先取配置，留空则 network_find_wan6 自动探测
WAN_IF=$(uci -q get nat66.global.wan)
network_flush_cache
if [ -z "$WAN_IF" ]; then
    network_find_wan6 WAN_IF
fi
[ -n "$WAN_IF" ] || exit 0

network_get_device WAN_DEV "$WAN_IF"
network_get_prefix6 WAN_PFX "$WAN_IF"

if [ -z "$WAN_DEV" ] || [ -z "$WAN_PFX" ]; then
    echo "nat66: 缺少 ${WAN_IF} 的设备或 IPv6 前缀，跳过" >&2
    exit 0
fi

# WAN 前缀在第 4 组低位可自由派生的比特数（/56 -> 8 位, /64 -> 0 位）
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

    # 偏移不得超过第 4 组（4 位十六进制），且必须落在 WAN 前缀授权范围内
    if [ "${#OFFSET}" -gt 4 ]; then
        echo "nat66: 偏移 ${OFFSET} 超出第 4 组范围，跳过" >&2
        continue
    fi
    # busybox ash 不支持 $((16#xx)) 的 bash 进制写法，用 awk 手工转十进制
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
        echo "nat66: 偏移 ${OFFSET} 超出 ${WAN_PFX} 可派生范围，跳过" >&2
        continue
    fi

    # 与偏移 ID 一起对 ULA/WAN 前缀做 /64 派生
    DYNAMIC_LAN_PFX=$(owipcalc "$ULA" add "0:0:0:${OFFSET}::" prev 64 add "0:0:0:1::")
    DYNAMIC_WAN_PFX=$(owipcalc "$WAN_PFX" add "0:0:0:${OFFSET}::" prev 64 add "0:0:0:1::")

    [ -n "$DYNAMIC_LAN_PFX" ] && [ -n "$DYNAMIC_WAN_PFX" ] || continue

    # 拼接 SNAT / DNAT 映射表元素与回流集合元素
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

# 独立重复执行时先清理旧对象（fw4 整体重建时这些会静默失败）
nft delete chain inet fw4 dstnat66 2>/dev/null
nft delete set inet fw4 NAT66_WAN_PFX 2>/dev/null

# 回流识别集合：type ipv6_addr + flags interval，可匹配 /64
nft add set inet fw4 NAT66_WAN_PFX { type ipv6_addr\; flags interval\; }
eval "nft add element inet fw4 NAT66_WAN_PFX { ${SET_ELEMENTS} }"

# 1. dstnat66 链：WAN -> LAN 的 DNAT 映射
nft add chain inet fw4 dstnat66
eval "nft add rule inet fw4 dstnat66 dnat ip6 prefix to ip6 daddr map { ${DNAT_MAP_ITEMS} }"

# 2. Outbound SNAT (LAN -> WAN) - 单条映射规则 + ULA 兜底伪装
# 用 insert 置于链首，确保 NAT66 映射先于 fw4 自身的区域伪装规则（含 masq6）执行
eval "nft insert rule inet fw4 srcnat_wan snat ip6 prefix to ip6 saddr map { ${SNAT_MAP_ITEMS} }"
nft add rule inet fw4 srcnat_wan ip6 saddr fc00::/7 masquerade

# 3. Inbound DNAT (WAN -> LAN)
nft add rule inet fw4 dstnat iifname "${WAN_DEV}" jump dstnat66

# 4. 内网访问公网前缀 -> 打回流标记后走 DNAT
eval "nft add rule inet fw4 dstnat ip6 daddr @NAT66_WAN_PFX meta mark set ${MARK} jump dstnat66"

# 5. 带回流标记的流量统一走 srcnat_wan 伪装
nft insert rule inet fw4 srcnat meta mark "${MARK}" jump srcnat_wan

exit 0

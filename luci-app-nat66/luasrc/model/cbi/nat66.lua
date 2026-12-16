local uci = luci.model.uci.cursor()

-- 探测 WAN 接口及其已授权的 IPv6 前缀，用于界面提示与偏移范围校验
local wan_conf = uci:get("nat66", "global", "wan") or ""
if not wan_conf:match("^[%w_-]+$") then
	wan_conf = ""
end

local out = luci.util.exec(
	"sh -c '. /lib/functions/network.sh >/dev/null 2>&1; network_flush_cache; " ..
	(wan_conf ~= ""
		and "network_get_prefix6 p " .. wan_conf .. " && echo " .. wan_conf .. " $p"
		or "network_find_wan6 w && network_get_prefix6 p $w && echo $w $p") .. "'")

local wan6, wan_pfx
if out then
	wan6, wan_pfx = out:match("^(%S+)%s+(%S+)")
end

-- 前缀第 4 组低位可自由派生的比特数（/56 -> 8 位, /64 -> 0 位），与前缀长度一起决定偏移上限
local max_offset
if wan_pfx then
	local pfx_len = tonumber(wan_pfx:match("/(%d+)$"))
	if pfx_len and pfx_len < 64 then
		max_offset = 2 ^ math.min(64 - pfx_len, 16) - 1
	elseif pfx_len then
		max_offset = 0
	end
end

local m = Map("nat66", translate("ULA NAT66"),
	translate("通过 fw4 nftables snat/dnat 前缀映射实现 ULA 网络地址转换（NAT66）。" ..
		"保存后自动重载防火墙使规则生效。"))

-- 保存后触发 firewall reload，使 include 脚本重建 NAT66 规则。
-- 注意：25.12 起 luci-compat 的 Map:parse() 不再调用 Map:commit()，
-- 而是直接 uci:commit 并走 on_after_commit 钩子；apply_on_parse=false
-- 确保钩子执行时配置已落盘，reload 读到的是新值
m.apply_on_parse = false
function m.on_after_commit(self)
	luci.util.exec("/etc/init.d/firewall reload >/dev/null 2>&1")
end

--------------------------------------------------------------------
local s = m:section(TypedSection, "global", translate("全局设置"))
s.anonymous = true

local o = s:option(Flag, "enabled", translate("启用"))
o.default = "1"
o.rmempty = false

o = s:option(ListValue, "wan", translate("WAN 接口"),
	translate("留空则通过 network_find_wan6 自动探测；如有需要可手动指定其它接口。"))
o:value("", translate("自动探测") .. (wan6 and string.format("（当前: %s）", wan6) or ""))
local listed = {}
local function iface_label(name)
	return name .. (name == wan6 and "  ★ " .. translate("当前 WAN6") or "")
end
uci:foreach("network", "interface", function(sec)
	if sec[".name"] ~= "loopback" and sec.proto ~= "loopback" then
		listed[sec[".name"]] = true
		o:value(sec[".name"], iface_label(sec[".name"]))
	end
end)
-- netifd 运行时动态创建虚拟接口（如 dhcpv6 派生的 wan_6），不在 /etc/config/network 中，需补充枚举
local ubus_out = luci.util.exec("ubus -S list 'network.interface.*' 2>/dev/null")
if ubus_out then
	for name in ubus_out:gmatch("network%.interface%.([%w_%-%.]+)") do
		if not listed[name] and name ~= "loopback" then
			o:value(name, iface_label(name) .. " (" .. translate("动态") .. ")")
		end
	end
end
o.rmempty = true

o = s:option(Value, "hairpin_mark", translate("回流标记"),
	translate("高级选项：用于识别内网回流流量的防火墙标记，与其它标记冲突时可修改，默认 0xf0。"))
o.default = "0xf0"
o.optional = true
o.rmempty = true
o.placeholder = "0xf0"
function o.validate(self, value)
	if value == nil or value == "" then
		return ""
	end
	if value:match("^0[xX][0-9a-fA-F]+$") then
		return value
	end
	return nil, translate("请输入 0x 开头的十六进制标记，例如 0xf0")
end

--------------------------------------------------------------------
-- 解析 WAN 前缀，用于按偏移 ID 派生公网 /64 预览
local function expand6(addr)
	local function split(s)
		local t = {}
		if s and s ~= "" then
			for g in s:gmatch("[^:]+") do t[#t + 1] = g end
		end
		return t
	end
	local head, tail = addr:match("^(.-)::(.*)$")
	if not head then
		local t = split(addr)
		return #t == 8 and t or nil
	end
	local h, tl = split(head), split(tail)
	local fill = 8 - #h - #tl
	if fill < 0 then return nil end
	for i = 1, fill do h[#h + 1] = "0" end
	for _, g in ipairs(tl) do h[#h + 1] = g end
	return h
end

local global_ula = uci:get("network", "globals", "ula_prefix")

local wan_pre, wan_g4
if wan_pfx then
	local g = expand6(wan_pfx:match("^([%x:]+)"))
	if g then
		wan_pre = { tonumber(g[1], 16), tonumber(g[2], 16), tonumber(g[3], 16) }
		wan_g4 = tonumber(g[4], 16) or 0
	end
end

local function derive_wan(off)
	if not wan_pre or not off
		or not off:match("^[0-9a-fA-F]+$") or #off > 4 then
		return nil
	end
	return string.format("%x:%x:%x:%x::/64",
		wan_pre[1], wan_pre[2], wan_pre[3],
		(wan_g4 + tonumber(off, 16)) % 0x10000)
end

-- 与 nat66.sh 一致：ULA 前缀第 4 组加偏移派生 /64，子网未填时回退全局 ULA
local function derive_ula(off, ula)
	if not (off and off:match("^[0-9a-fA-F]+$") and #off <= 4) then
		return nil
	end
	ula = (ula and ula ~= "") and ula or global_ula
	if not ula then return nil end
	local g = expand6(ula:match("^([%x:]+)"))
	if not g then return nil end
	return string.format("%x:%x:%x:%x::/64",
		tonumber(g[1], 16), tonumber(g[2], 16), tonumber(g[3], 16),
		((tonumber(g[4], 16) or 0) + tonumber(off, 16)) % 0x10000)
end

local range_hint
if max_offset then
	range_hint = string.format(
		translate("当前 WAN 前缀 %s，偏移 ID 可用范围为 0-%s。"),
		wan_pfx, string.format("%X", max_offset))
else
	range_hint = translate("尚未探测到 WAN 的 IPv6 前缀（拨号可能未完成），本次无法校验偏移 ID 范围。")
end

-- 浏览器端实时预览脚本：随偏移/ULA 输入刷新派生公网与 ULA /64，超范围标红
local preview_js = ""
if wan_pre or global_ula then
	local js_wan = "null"
	if wan_pre then
		js_wan = string.format("{P:'%x:%x:%x',G:%d,M:%s}",
			wan_pre[1], wan_pre[2], wan_pre[3], wan_g4,
			max_offset and string.format("%d", math.floor(max_offset)) or "null")
	end
	preview_js = string.format(
		"<script>(function(){var WAN=%s,GULA='%s';" ..
		"function st(e,t){if(e.textContent!==t)e.textContent=t;}" ..
		"function ex6(s){var a=s.split('/')[0],h,t,ab=a.indexOf('::')>=0;" ..
		"if(ab){var x=a.split('::');h=x[0]?x[0].split(':'):[];t=x[1]?x[1].split(':'):[];}" ..
		"else{h=a.split(':');t=[];}" ..
		"if(!ab&&h.length!==8)return null;" ..
		"if(h.length+t.length>8)return null;" ..
		"while(h.length+t.length<8)h.push('0');" ..
		"for(var j=0;j<t.length;j++)h.push(t[j]);return h.slice(0,8);}" ..
		"function uWan(i){var tr=i.closest&&i.closest('tr');if(!tr)return;" ..
		"var s=tr.querySelector('.nat66-derived');if(!s)return;" ..
		"var v=(i.value||'').trim();" ..
		"if(!WAN||!/^[0-9a-fA-F]{1,4}$/.test(v)){st(s,'—');s.style.color='';return;}" ..
		"var n=parseInt(v,16);" ..
		"st(s,WAN.P+':'+((WAN.G+n)%%65536).toString(16)+'::/64');" ..
		"s.style.color=(WAN.M!==null&&n>WAN.M)?'#c44040':'';}" ..
		"function uUla(tr){if(!tr)return;var s=tr.querySelector('.nat66-derived-ula');if(!s)return;" ..
		"var i=tr.querySelector('input[name$=\".offset\"]');" ..
		"var u=tr.querySelector('input[name$=\".ula_prefix\"]');" ..
		"var v=i?(i.value||'').trim():'';" ..
		"var b=(u?(u.value||'').trim():'')||GULA;" ..
		"if(!/^[0-9a-fA-F]{1,4}$/.test(v)||!b){st(s,'—');return;}" ..
		"var g=ex6(b);if(!g){st(s,'—');return;}" ..
		"st(s,g[0]+':'+g[1]+':'+g[2]+':'+((parseInt(g[3],16)+parseInt(v,16))%%65536).toString(16)+'::/64');}" ..
		"function all(){var l=document.querySelectorAll('input[name$=\".offset\"]');" ..
		"for(var k=0;k<l.length;k++){uWan(l[k]);uUla(l[k].closest('tr'));}}" ..
		"document.addEventListener('input',function(e){var t=e.target;" ..
		"if(!t||!t.name)return;" ..
		"if(/\\.offset$/.test(t.name)){uWan(t);uUla(t.closest('tr'));}" ..
		"else if(/\\.ula_prefix$/.test(t.name))uUla(t.closest('tr'));});" ..
		"try{new MutationObserver(function(m){for(var k=0;k<m.length;k++)if(m[k].addedNodes.length){all();break;}})" ..
		".observe(document.querySelector('.cbi-section-table')||document.body,{childList:true,subtree:true});}catch(e){}" ..
		"if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',all);else all();})()</script>",
		js_wan, global_ula or "")
end

-- 表格固定布局：数据列等宽、输入框撑满单元格；末列（删除按钮）按文案宽度收缩
local col_css = "<style>" ..
	"table.cbi-section-table{table-layout:fixed}" ..
	"input[name$=\".offset\"],input[name$=\".ula_prefix\"]{width:100%;box-sizing:border-box}" ..
	"table.cbi-section-table:has(.cbi-button-remove) th:last-child," ..
	"table.cbi-section-table:has(.cbi-button-remove) td:last-child{width:7em}" ..
	"table.cbi-section-table .cbi-button-remove{width:auto;white-space:nowrap}" ..
	"</style>"

s = m:section(TypedSection, "subnet", translate("子网映射列表"),
	translate("每个条目按“子网偏移 ID”从 ULA 前缀与 WAN 公网前缀派生出对应的 /64 并建立双向映射。")
		.. "<br /><em>" .. range_hint .. "</em>" .. col_css .. preview_js)
s.anonymous = true
s.addremove = true
s.template = "cbi/tblsection"

o = s:option(Value, "offset", translate("子网偏移 ID"),
	translate("前缀第 4 组的十六进制偏移，支持多位（如 A、0A、FF）。")
		.. (max_offset and string.format("当前可用范围：0-%s。", string.format("%X", max_offset))
			or "上限取决于 WAN 前缀授权长度。"))
function o.validate(self, value)
	if not (value and value:match("^[0-9a-fA-F]+$")) then
		return nil, translate("请输入十六进制偏移 ID（0-9、A-F）")
	end
	if #value > 4 then
		return nil, translate("偏移 ID 最多 4 位十六进制（不超过 FFFF）")
	end
	if max_offset and tonumber(value, 16) > max_offset then
		return nil, string.format(
			translate("超出当前 WAN 前缀 %s 的可派生范围，偏移 ID 应在 0-%s 之间"),
			wan_pfx, string.format("%X", max_offset))
	end
	return value
end

o = s:option(DummyValue, "_derived_ula", translate("派生 ULA /64"))
o.rawhtml = true
function o.cfgvalue(self, section)
	local p = derive_ula(uci:get("nat66", section, "offset"),
		uci:get("nat66", section, "ula_prefix"))
	return '<span class="nat66-derived-ula">' .. (p or "—") .. "</span>"
end

o = s:option(DummyValue, "_derived", translate("派生公网 /64"))
o.rawhtml = true
function o.cfgvalue(self, section)
	local p = derive_wan(uci:get("nat66", section, "offset"))
	return '<span class="nat66-derived">' .. (p or "—") .. "</span>"
end

o = s:option(Value, "ula_prefix", translate("ULA 前缀"),
	translate("留空则自动使用 network.globals 中的 ULA 前缀。"))
o.optional = true
o.rmempty = true
o.placeholder = global_ula or "fd00::/64"
function o.validate(self, value)
	if value == nil or value == "" then
		return ""
	end
	if value:match("^[%x:]+/%d+$") then
		return value
	end
	return nil, translate("请输入合法的 IPv6 前缀，例如 fd12:3456::/64")
end

return m

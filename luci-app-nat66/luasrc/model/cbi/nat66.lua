local uci = luci.model.uci.cursor()

-- Detect the WAN interface and its delegated IPv6 prefix, used for UI hints and offset range validation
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

-- Freely derivable low bits in the 4th group of the prefix (/56 -> 8 bits, /64 -> 0 bits); together with the prefix length this determines the offset upper bound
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
	translate("Implements ULA network address translation (NAT66) via fw4 nftables " ..
		"snat/dnat prefix mapping. The firewall reloads automatically after saving " ..
		"so the rules take effect."))

-- Trigger firewall reload after saving so the include script rebuilds the NAT66 rules.
-- Note: since 25.12, luci-compat's Map:parse() no longer calls Map:commit();
-- it commits via uci:commit directly and runs the on_after_commit hook;
-- apply_on_parse=false ensures the config is persisted when the hook runs,
-- so reload reads the new values
m.apply_on_parse = false

-- Purge flag: set in the button's write() during parse; the actual cleanup
-- must run after Map:commit(), otherwise the commit would recreate
-- /etc/config/nat66 right after it was deleted
local purge_requested = false

function m.on_after_commit(self)
	-- luci-compat (ucode CBI) does not reliably call Button:write(), so
	-- besides the flag also detect the clicked button directly from the
	-- POST form values (any field whose cbid ends in _purge)
	local purge = purge_requested
	if not purge then
		local form = luci.http.formvalue()
		if type(form) == "table" then
			for k in pairs(form) do
				if type(k) == "string" and k:match("_purge$") then
					purge = true
					break
				end
			end
		end
	end
	if purge then
		luci.util.exec("/etc/init.d/nat66 purge >/dev/null 2>&1")
		-- The config file is gone; leave the page instead of re-rendering the map
		luci.http.redirect(luci.dispatcher.build_url("admin", "network"))
	else
		luci.util.exec("/etc/init.d/firewall reload >/dev/null 2>&1")
	end
end

--------------------------------------------------------------------
local s = m:section(TypedSection, "global", translate("Global Settings"))
s.anonymous = true

local o = s:option(Flag, "enabled", translate("Enable"))
o.default = "1"
o.rmempty = false

o = s:option(ListValue, "wan", translate("WAN Interface"),
	translate("Leave empty to auto-detect via network_find_wan6; " ..
		"manually select another interface if needed."))
o:value("", wan6 and string.format(translate("Auto-detect (current: %s)"), wan6)
	or translate("Auto-detect"))
local listed = {}
local function iface_label(name)
	return name .. (name == wan6 and "  ★ " .. translate("current WAN6") or "")
end
uci:foreach("network", "interface", function(sec)
	if sec[".name"] ~= "loopback" and sec.proto ~= "loopback" then
		listed[sec[".name"]] = true
		o:value(sec[".name"], iface_label(sec[".name"]))
	end
end)
-- netifd creates virtual interfaces at runtime (e.g. wan_6 derived by dhcpv6) that are absent from /etc/config/network; enumerate them as well
local ubus_out = luci.util.exec("ubus -S list 'network.interface.*' 2>/dev/null")
if ubus_out then
	for name in ubus_out:gmatch("network%.interface%.([%w_%-%.]+)") do
		if not listed[name] and name ~= "loopback" then
			o:value(name, iface_label(name) .. " (" .. translate("dynamic") .. ")")
		end
	end
end
o.rmempty = true

o = s:option(Value, "hairpin_mark", translate("Hairpin Mark"),
	translate("Advanced option: firewall mark used to identify hairpin (internal " ..
		"loopback) traffic; change it when it conflicts with other marks. " ..
		"Default 0xf0."))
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
	return nil, translate("Enter a hexadecimal mark starting with 0x, e.g. 0xf0")
end

-- Purge button: clicking submits the form (current edits are saved first),
-- then on_after_commit runs /etc/init.d/nat66 purge after the uci commit
o = s:option(Button, "_purge", translate("Cleanup"))
o.inputtitle = translate("Purge all settings")
o.inputstyle = "remove"
function o.write(self, section)
	purge_requested = true
end

-- Confirm dialog before submitting a purge (capture phase, so preventDefault
-- still stops the submit); section descriptions are rendered as raw HTML
s.description = string.format(
	"<script>(function(){var msg=\"%s\";" ..
	"document.addEventListener(\"click\",function(e){var t=e.target;" ..
	"if(t&&t.type===\"submit\"&&/_purge$/.test(t.name||\"\")" ..
	"&&!window.confirm(msg))e.preventDefault();},true);})()</script>",
	translate("This stops NAT66, deletes all its files and configuration, " ..
		"and uninstalls the luci-app-nat66 package in one step. Re-install " ..
		"the package to use NAT66 again. Continue?"))

--------------------------------------------------------------------
-- Parse the WAN prefix to derive public /64 previews from offset IDs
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

-- Same as nat66.sh: derive /64 by adding the offset to the 4th group of the ULA prefix; fall back to the global ULA when the subnet field is empty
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
		translate("Current WAN prefix %s; offset IDs may range from 0-%s."),
		wan_pfx, string.format("%X", max_offset))
else
	range_hint = translate("No WAN IPv6 prefix detected yet (the connection may " ..
		"not be up), so offset ID ranges cannot be validated this time.")
end

-- Client-side live preview script: refresh derived public and ULA /64 as offset/ULA inputs change; highlight out-of-range values in red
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

-- Fixed table layout: equal-width data columns, inputs fill cells; last column (remove button) shrinks to its label width
local col_css = "<style>" ..
	"table.cbi-section-table{table-layout:fixed}" ..
	"input[name$=\".offset\"],input[name$=\".ula_prefix\"]{width:100%;box-sizing:border-box}" ..
	"table.cbi-section-table:has(.cbi-button-remove) th:last-child," ..
	"table.cbi-section-table:has(.cbi-button-remove) td:last-child{width:7em}" ..
	"table.cbi-section-table .cbi-button-remove{width:auto;white-space:nowrap}" ..
	"</style>"

s = m:section(TypedSection, "subnet", translate("Subnet Mapping List"),
	translate("Each entry derives a /64 from both the ULA prefix and the WAN " ..
		"public prefix by its subnet offset ID and creates a bidirectional mapping.")
		.. "<br /><em>" .. range_hint .. "</em>" .. col_css .. preview_js)
s.anonymous = true
s.addremove = true
s.template = "cbi/tblsection"

o = s:option(Value, "offset", translate("Subnet Offset ID"),
	translate("Hexadecimal offset added to the 4th group of the prefix; " ..
		"multi-digit values are supported (e.g. A, 0A, FF).")
		.. (max_offset and string.format(translate("Current usable range: 0-%s."),
				string.format("%X", max_offset))
			or translate("The upper bound depends on the delegated WAN prefix length.")))
function o.validate(self, value)
	if not (value and value:match("^[0-9a-fA-F]+$")) then
		return nil, translate("Enter a hexadecimal offset ID (0-9, A-F)")
	end
	if #value > 4 then
		return nil, translate("Offset ID allows at most 4 hexadecimal digits (up to FFFF)")
	end
	if max_offset and tonumber(value, 16) > max_offset then
		return nil, string.format(
			translate("Exceeds the derivable range of the current WAN prefix %s; " ..
				"the offset ID should be between 0-%s"),
			wan_pfx, string.format("%X", max_offset))
	end
	return value
end

o = s:option(DummyValue, "_derived_ula", translate("Derived ULA /64"))
o.rawhtml = true
function o.cfgvalue(self, section)
	local p = derive_ula(uci:get("nat66", section, "offset"),
		uci:get("nat66", section, "ula_prefix"))
	return '<span class="nat66-derived-ula">' .. (p or "—") .. "</span>"
end

o = s:option(DummyValue, "_derived", translate("Derived Public /64"))
o.rawhtml = true
function o.cfgvalue(self, section)
	local p = derive_wan(uci:get("nat66", section, "offset"))
	return '<span class="nat66-derived">' .. (p or "—") .. "</span>"
end

o = s:option(Value, "ula_prefix", translate("ULA Prefix"),
	translate("Leave empty to use the ULA prefix from network.globals automatically."))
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
	return nil, translate("Enter a valid IPv6 prefix, e.g. fd12:3456::/64")
end

return m

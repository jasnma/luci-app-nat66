module("luci.controller.nat66", package.seeall)

function index()
	if not nixio.fs.access("/etc/config/nat66") then
		return
	end

	entry({"admin", "network", "nat66"},
		cbi("nat66"), _("ULA NAT66"), 75).dependent = false
end

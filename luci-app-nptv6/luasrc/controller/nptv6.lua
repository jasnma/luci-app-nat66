module("luci.controller.nptv6", package.seeall)

function index()
	if not nixio.fs.access("/etc/config/nptv6") then
		return
	end

	entry({"admin", "network", "nptv6"},
		cbi("nptv6"), _("ULA NPTv6"), 75).dependent = false
end

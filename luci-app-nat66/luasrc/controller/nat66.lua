module("luci.controller.nat66", package.seeall)

function index()
	-- Gate on the config file: it is absent before the first install and
	-- after the UI "Cleanup" button purged everything (re-install the
	-- package to get NAT66 back). Uninstalling alone keeps the config, so
	-- the menu only disappears once the LuCI files themselves are gone.
	if not nixio.fs.access("/etc/config/nat66") then
		return
	end

	entry({"admin", "network", "nat66"},
		cbi("nat66"), _("NAT66"), 75).dependent = false
end

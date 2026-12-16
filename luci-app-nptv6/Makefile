include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-nptv6
PKG_VERSION:=0.0.3
PKG_RELEASE:=1

PKG_LICENSE:=GPL-3.0-or-later
PKG_MAINTAINER:=jasn

include $(INCLUDE_DIR)/package.mk

define Package/luci-app-nptv6
  SUBMENU:=3. Applications
  SECTION:=admin
  CATEGORY:=Administration
  TITLE:=LuCI interface for ULA NPTv6
  DEPENDS:=+luci-base +luci-lua-runtime +luci-compat +owipcalc
  PKGARCH:=all
endef

define Package/luci-app-nptv6/description
  Configure ULA NPTv6 (network prefix translation) via fw4 nftables
  include script, with a LuCI page for WAN interface, subnet offset
  list and hairpin mark.
endef

define Package/luci-app-nptv6/conffiles
/etc/config/nptv6
endef

define Build/Compile
endef

define Package/luci-app-nptv6/install
	$(INSTALL_DIR) $(1)/usr/lib/lua/luci/controller
	$(INSTALL_DIR) $(1)/usr/lib/lua/luci/model/cbi
	$(INSTALL_DIR) $(1)/usr/share/nptv6
	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_DIR) $(1)/etc/uci-defaults
	$(INSTALL_DIR) $(1)/etc/hotplug.d/iface
	$(INSTALL_DIR) $(1)/lib/upgrade/keep.d
	$(INSTALL_DATA) ./luasrc/controller/nptv6.lua \
		$(1)/usr/lib/lua/luci/controller/
	$(INSTALL_DATA) ./luasrc/model/cbi/nptv6.lua \
		$(1)/usr/lib/lua/luci/model/cbi/
	$(INSTALL_BIN) ./root/usr/share/nptv6/nptv6.sh $(1)/usr/share/nptv6/
	$(INSTALL_BIN) ./root/etc/init.d/nptv6 $(1)/etc/init.d/
	$(INSTALL_DATA) ./root/lib/upgrade/keep.d/luci-app-nptv6 \
		$(1)/lib/upgrade/keep.d/
	$(INSTALL_CONF) ./root/etc/config/nptv6 $(1)/etc/config/
	$(INSTALL_BIN) ./root/etc/uci-defaults/90-nptv6 $(1)/etc/uci-defaults/
	$(INSTALL_BIN) ./root/etc/hotplug.d/iface/90-nptv6 $(1)/etc/hotplug.d/iface/
endef

define Package/luci-app-nptv6/postinst
#!/bin/sh
if [ -z "$${IPKG_INSTROOT}" ] && [ -f /etc/uci-defaults/90-nptv6 ]; then
	. /etc/uci-defaults/90-nptv6
	rm -f /etc/uci-defaults/90-nptv6
fi
if [ -z "$${IPKG_INSTROOT}" ] && [ -x /etc/init.d/nptv6 ]; then
	/etc/init.d/nptv6 enable
fi
exit 0
endef

define Package/luci-app-nptv6/prerm
#!/bin/sh
if [ -z "$${IPKG_INSTROOT}" ]; then
	[ -x /etc/init.d/nptv6 ] && /etc/init.d/nptv6 disable
	uci -q delete firewall.nptv6_include
	uci -q commit firewall
	rm -f /tmp/nptv6.wan_prefix
	/etc/init.d/firewall reload >/dev/null 2>&1
fi
exit 0
endef

$(eval $(call BuildPackage,luci-app-nptv6))

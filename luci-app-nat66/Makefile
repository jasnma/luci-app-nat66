include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-nat66
PKG_VERSION:=0.0.7
PKG_RELEASE:=1

PKG_LICENSE:=GPL-3.0-or-later
PKG_MAINTAINER:=jasn

include $(INCLUDE_DIR)/package.mk

define Package/luci-app-nat66
  SUBMENU:=3. Applications
  SECTION:=admin
  CATEGORY:=Administration
  TITLE:=LuCI interface for ULA NAT66
  DEPENDS:=+luci-base +luci-lua-runtime +luci-compat +owipcalc
  PKGARCH:=all
endef

define Package/luci-app-nat66/description
  Configure ULA NAT66 via fw4 nftables snat/dnat prefix maps
  (stateless address mapping, not checksum-neutral RFC 8215 NPT),
  with a LuCI page for WAN interface, subnet offset list and
  hairpin mark.
endef

# /usr/share/nat66/nat66.sh is declared a conffile so apk remove keeps it:
# uninstalling only takes the LuCI UI away while NAT66 keeps running via the
# firewall include pointing at that script
define Package/luci-app-nat66/conffiles
/etc/config/nat66
/usr/share/nat66/nat66.sh
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
	$(CP) ./po $(PKG_BUILD_DIR)/
	$(CP) ./tools $(PKG_BUILD_DIR)/
endef

define Build/Compile
	$(HOSTCC) -O2 -I $(PKG_BUILD_DIR)/tools \
		-o $(PKG_BUILD_DIR)/po2lmo \
		$(PKG_BUILD_DIR)/tools/po2lmo.c \
		$(PKG_BUILD_DIR)/tools/lib/sfh.c
endef

define Package/luci-app-nat66/install
	$(INSTALL_DIR) $(1)/usr/lib/lua/luci/controller
	$(INSTALL_DIR) $(1)/usr/lib/lua/luci/model/cbi
	$(INSTALL_DIR) $(1)/usr/share/nat66
	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_DIR) $(1)/etc/uci-defaults
	$(INSTALL_DIR) $(1)/etc/hotplug.d/iface
	$(INSTALL_DIR) $(1)/usr/lib/lua/luci/i18n
	$(PKG_BUILD_DIR)/po2lmo ./po/zh_Hans/nat66.po $(1)/usr/lib/lua/luci/i18n/nat66.zh-cn.lmo
	$(INSTALL_DATA) ./luasrc/controller/nat66.lua \
		$(1)/usr/lib/lua/luci/controller/
	$(INSTALL_DATA) ./luasrc/model/cbi/nat66.lua \
		$(1)/usr/lib/lua/luci/model/cbi/
	$(INSTALL_BIN) ./root/usr/share/nat66/nat66.sh $(1)/usr/share/nat66/
	$(INSTALL_BIN) ./root/etc/init.d/nat66 $(1)/etc/init.d/
	$(INSTALL_CONF) ./root/etc/config/nat66 $(1)/etc/config/
	$(INSTALL_BIN) ./root/etc/uci-defaults/90-nat66 $(1)/etc/uci-defaults/
	$(INSTALL_BIN) ./root/etc/hotplug.d/iface/90-nat66 $(1)/etc/hotplug.d/iface/
endef

define Package/luci-app-nat66/postinst
#!/bin/sh
if [ -z "$${IPKG_INSTROOT}" ] && [ -f /etc/uci-defaults/90-nat66 ]; then
	. /etc/uci-defaults/90-nat66
	rm -f /etc/uci-defaults/90-nat66
fi
if [ -z "$${IPKG_INSTROOT}" ] && [ -x /etc/init.d/nat66 ]; then
	/etc/init.d/nat66 enable
fi
exit 0
endef

# No prerm on purpose: uninstalling must leave NAT66 fully operational
# (config, firewall include, nat66.sh conffile and live nft rules stay);
# only the LuCI UI is removed. The "Cleanup" button is the one-shot complete
# removal: it purges all state and then runs "apk del" on this package.

$(eval $(call BuildPackage,luci-app-nat66))

include $(TOPDIR)/rules.mk

PKG_NAME:=ips-choose
PKG_VERSION:=0.1.0
PKG_RELEASE:=1
PKG_LICENSE:=LicenseRef-MITNC-1.0
PKG_LICENSE_FILES:=LICENSE
PKG_MAINTAINER:=jihebube

include $(INCLUDE_DIR)/package.mk

define Package/$(PKG_NAME)
  SECTION:=luci
  CATEGORY:=LuCI
  SUBMENU:=3. Applications
  TITLE:=LuCI device WAN line pinning
  DEPENDS:=+luci-base +rpcd +mwan3
  PKGARCH:=all
endef

define Package/$(PKG_NAME)/description
  Pin LAN devices to a detected mwan3 WAN line by MAC.
endef

define Build/Compile
endef

define Package/$(PKG_NAME)/install
	$(INSTALL_DIR) $(1)/usr/lib/ips-choose
	$(INSTALL_DATA) ./root/usr/lib/ips-choose/apply.sh $(1)/usr/lib/ips-choose/apply.sh
	chmod 0755 $(1)/usr/lib/ips-choose/apply.sh
	$(INSTALL_DIR) $(1)/etc/config $(1)/etc/init.d $(1)/usr/libexec/rpcd
	$(INSTALL_CONF) ./root/etc/config/ips-choose $(1)/etc/config/ips-choose
	$(INSTALL_BIN) ./root/etc/init.d/ips-choose $(1)/etc/init.d/ips-choose
	$(INSTALL_BIN) ./root/usr/libexec/rpcd/luci.ips-choose $(1)/usr/libexec/rpcd/luci.ips-choose
	$(INSTALL_DIR) $(1)/usr/share/luci/menu.d $(1)/usr/share/rpcd/acl.d
	$(INSTALL_DATA) ./root/usr/share/luci/menu.d/ips-choose.json $(1)/usr/share/luci/menu.d/
	$(INSTALL_DATA) ./root/usr/share/rpcd/acl.d/ips-choose.json $(1)/usr/share/rpcd/acl.d/
	$(INSTALL_DIR) $(1)/www/luci-static/resources/view/ips-choose
	$(INSTALL_DATA) ./htdocs/luci-static/resources/view/ips-choose/devices.js $(1)/www/luci-static/resources/view/ips-choose/
	$(INSTALL_DIR) $(1)/etc/rc.d
	$(LN) ../init.d/ips-choose $(1)/etc/rc.d/S99ips-choose
	$(LN) ../init.d/ips-choose $(1)/etc/rc.d/K10ips-choose
endef

define Package/$(PKG_NAME)/conffiles
/etc/config/ips-choose
endef

define Package/$(PKG_NAME)/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	[ -x /etc/init.d/ips-choose ] && /etc/init.d/ips-choose enable
	[ -x /etc/init.d/ips-choose ] && /etc/init.d/ips-choose start >/dev/null 2>&1 || true
	rm -f /tmp/luci-indexcache.*
	rm -rf /tmp/luci-modulecache/
	/etc/init.d/rpcd reload 2>/dev/null
}
exit 0
endef

define Package/$(PKG_NAME)/prerm
#!/bin/sh
[ -z "$${IPKG_INSTROOT}" ] || exit 0
if [ -x /usr/lib/ips-choose/apply.sh ]; then
	/usr/lib/ips-choose/apply.sh clear || exit 1
elif [ -x /etc/init.d/ips-choose ]; then
	/etc/init.d/ips-choose stop || exit 1
else
	/usr/sbin/nft delete table inet ips-choose || {
		tables=$$(/usr/sbin/nft list tables) || exit 1
		if echo "$$tables" | grep -qx 'table inet ips-choose'; then exit 1; fi
	}
fi
exit 0
endef

$(eval $(call BuildPackage,$(PKG_NAME)))

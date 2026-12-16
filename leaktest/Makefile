include $(TOPDIR)/rules.mk

PKG_NAME:=leaktest
# The release workflow sets the version from the release tag at build time.
PKG_VERSION:=0.0.0
PKG_RELEASE:=1

PKG_MAINTAINER:=Mateus <mateusrdp@users.noreply.github.com>
PKG_LICENSE:=Apache-2.0

include $(INCLUDE_DIR)/package.mk

# Runtime dependencies only: in DEPENDS the SDK would build them from source
# just to package three text files. apk mode wants a version on each.
define Package/leaktest
  SECTION:=net
  CATEGORY:=Network
  TITLE:=IP and DNS leak test (ipleak.net)
  URL:=https://github.com/mateusrdp/openwrt-leaktest
  EXTRA_DEPENDS:=ucode (>=0), ucode-mod-fs (>=0), ucode-mod-uci (>=0), curl (>=0)
  PKGARCH:=all
endef

define Package/leaktest/description
  Shows the router's public IPv4 and IPv6 addresses and the DNS resolvers
  its lookups reach, with their networks, and flags those of your ISP:
  /usr/bin/leaktest, and the backend of luci-app-leaktest. Uses
  ipleak.net, which sees the addresses tested.
endef

define Package/leaktest/conffiles
/etc/config/leaktest
endef

define Build/Compile
endef

define Package/leaktest/install
	$(INSTALL_DIR) $(1)/usr/bin $(1)/usr/share/ucode $(1)/etc/config
	$(INSTALL_BIN) ./files/leaktest.cli $(1)/usr/bin/leaktest
	$(INSTALL_DATA) ./files/leaktest.uc $(1)/usr/share/ucode/leaktest.uc
	$(INSTALL_CONF) ./files/leaktest.config $(1)/etc/config/leaktest
endef

$(eval $(call BuildPackage,leaktest))

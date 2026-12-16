include $(TOPDIR)/rules.mk

LUCI_TITLE:=LuCI page for IP, DNS and WebRTC leak tests (Network > Leak test)
LUCI_DEPENDS:=+luci-base +rpcd-mod-ucode +leaktest
LUCI_PKGARCH:=all

# The release workflow sets the version from the release tag at build time.
PKG_VERSION:=0.0.0
PKG_RELEASE:=1
PKG_MAINTAINER:=Mateus <mateusrdp@users.noreply.github.com>
PKG_LICENSE:=Apache-2.0

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature

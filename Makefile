# SPDX-License-Identifier: Apache-2.0
include $(TOPDIR)/rules.mk

LUCI_TITLE:=Transmission Web UI embedded in LuCI with session authentication
LUCI_DEPENDS:=+luci-base +transmission-daemon +transmission-web +ucode-mod-socket
LUCI_PKGARCH:=all

PKG_LICENSE:=Apache-2.0
PKG_MAINTAINER:=Jeff Cai <jeffcai@qq.com>
PKG_VERSION:=0.5.2
PKG_RELEASE:=1

include ../../luci.mk

# call BuildPackage - OpenWrt buildroot signature

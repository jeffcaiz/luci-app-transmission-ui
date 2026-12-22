# SPDX-License-Identifier: Apache-2.0
include $(TOPDIR)/rules.mk

LUCI_TITLE:=Transmission downloads tab with LuCI session authentication
LUCI_DEPENDS:=+luci-base +transmission-daemon +transmission-web +ucode-mod-socket
LUCI_EXTRA_DEPENDS:=!luci-app-transmission
LUCI_PKGARCH:=all
PKG_LICENSE:=Apache-2.0
PKG_VERSION:=0.5.1
PKG_RELEASE:=3

include ../../luci.mk

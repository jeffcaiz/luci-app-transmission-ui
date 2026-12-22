#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# Requires docker, Chrome and playwright-core. Only exposes LuCI on localhost.
# Supports OPENWRT_VERSION=25.12.6 (default, apk) or OPENWRT_VERSION=24.10.5 (opkg).
set -eu
cd "$(dirname "$0")/.."
OPENWRT_VERSION="${OPENWRT_VERSION:-25.12.6}"
case "$OPENWRT_VERSION" in
 25.12.6)
  pkg_mgr=apk
  pkg_ext=apk
  rootfs_sha=55e52bb34de582a1ebe56bd50f94ff54ac7c77f5bca9cae807656d1930456da4
  ;;
 24.10.5)
  pkg_mgr=opkg
  pkg_ext=ipk
  rootfs_sha=fb3245bce37575f1fc9cc467909c37c5b12e49bf7993a34cd19893511bccf40e
  ;;
 *)
  echo "Unsupported OPENWRT_VERSION: $OPENWRT_VERSION (expected 25.12.6 or 24.10.5)" >&2
  exit 1
  ;;
esac

tmp=$(mktemp -d)
name=transmission-ui-test-$$
trap 'docker rm -f "$name" >/dev/null 2>&1 || true; rm -rf "$tmp"' EXIT
base="https://downloads.openwrt.org/releases/${OPENWRT_VERSION}/targets/x86/64"
if [ -n "${TEST_IMAGE:-}" ]; then
 image="$TEST_IMAGE"
else
 curl -fsSL "$base/openwrt-${OPENWRT_VERSION}-x86-64-rootfs.tar.gz" -o "$tmp/base.tgz"
 echo "${rootfs_sha}  $tmp/base.tgz" | sha256sum -c -
 image=$(docker import "$tmp/base.tgz")
fi
docker run -d --name "$name" -p 127.0.0.1:18981:80 "$image" /bin/sh -c 'mkdir -p /var/run/ubus /var/lock /tmp/etc /tmp/luci-sessions /tmp/tr; sleep 900'
run() { docker exec "$name" "$@"; }

pkg_add() {
 if [ "$pkg_mgr" = apk ]; then run apk add "$@"
 else run opkg install "$@"; fi
}
pkg_add_local() {
 if [ "$pkg_mgr" = apk ]; then run apk add --allow-untrusted "$@"
 else run opkg install "$@"; fi
}
pkg_del() {
 if [ "$pkg_mgr" = apk ]; then run apk del "$@"
 else run opkg remove "$@"; fi
}
pkg_installed() {
 if [ "$pkg_mgr" = apk ]; then run apk info -e "$1"
 else run sh -c "opkg status '$1' | grep -q '^Status:.*installed'"; fi
}

if [ -z "${TEST_IMAGE:-}" ]; then
 if [ "$pkg_mgr" = apk ]; then
  run sed -i -e '/\/video\//d' -e '/\/telephony\//d' -e '/\/routing\//d' /etc/apk/repositories.d/distfeeds.list
  run apk update || run apk update || echo 'Using available signed indexes'
 else
  run sed -i -e '/\/video\//d' -e '/\/telephony\//d' -e '/\/routing\//d' /etc/opkg/distfeeds.conf
  run opkg update || run opkg update
 fi
 install_deps() { pkg_add luci-app-transmission transmission-web luci-theme-bootstrap uhttpd uhttpd-mod-ubus uhttpd-mod-ucode rpcd-mod-luci ucode-mod-socket luci-mod-admin-full; }
 install_deps || install_deps || install_deps
fi

run sh -c '[ ! -f /etc/uci-defaults/30_luci-theme-bootstrap ] || sh /etc/uci-defaults/30_luci-theme-bootstrap'
TEST_PASSWORD=$(openssl rand -hex 16)
export TEST_PASSWORD
printf '%s\n%s\n' "$TEST_PASSWORD" "$TEST_PASSWORD" | docker exec -i "$name" passwd root
printf '%s\n' '{"rpc-port":19091,"rpc-url":"/custom/","rpc-bind-address":"127.0.0.1","rpc-authentication-required":false,"dht-enabled":false,"pex-enabled":false,"port-forwarding-enabled":false,"start-added-torrents":false}' | docker exec -i "$name" sh -c 'cat >/tmp/tr/settings.json'
docker cp tests/board.uc "$name":/tmp/board.uc

app_pkg="${APP_PKG:-${APP_APK:-$(ls dist/luci-app-transmission-ui*."$pkg_ext" 2>/dev/null | head -n1)}}"
zh_pkg="${ZH_PKG:-${ZH_APK:-$(ls dist/luci-i18n-transmission-ui-zh-cn*."$pkg_ext" 2>/dev/null | head -n1 || true)}}"
test -f "$app_pkg"
docker cp "$app_pkg" "$name":"/tmp/plugin.$pkg_ext"
if [ -n "$zh_pkg" ] && [ -f "$zh_pkg" ]; then
 docker cp "$zh_pkg" "$name":"/tmp/plugin-zh.$pkg_ext"
fi

pkg_add transmission-daemon
pkg_installed transmission-daemon
pkg_installed transmission-web
pkg_installed luci-app-transmission
run uci set transmission.@transmission[0].enabled=1
run uci set transmission.@transmission[0].config_dir=/tmp/tr
run uci set transmission.@transmission[0].config_overwrite=0
run uci set transmission.@transmission[0].rpc_port=19091
run uci set transmission.@transmission[0].rpc_url=/custom/
run uci set transmission.@transmission[0].rpc_bind_address=127.0.0.1
run uci set transmission.@transmission[0].rpc_authentication_required=false
run uci commit transmission
docker exec -i "$name" sh -s <<'EOF'
for role in writer unrelated; do
  section=$(uci add rpcd login)
  uci set "rpcd.$section.username=$role"
  uci set "rpcd.$section.password=\$p\$root"
  uci add_list "rpcd.$section.read=luci-base"
  uci add_list "rpcd.$section.read=unauthenticated"
  case "$role" in
    writer) uci add_list "rpcd.$section.write=luci-app-transmission-ui" ;;
  esac
done
uci commit rpcd
EOF

if [ -n "$zh_pkg" ] && [ -f "$zh_pkg" ]; then
 pkg_add_local "/tmp/plugin.$pkg_ext" "/tmp/plugin-zh.$pkg_ext"
else
 pkg_add_local "/tmp/plugin.$pkg_ext"
fi

docker exec -d "$name" ubusd
sleep 1
docker exec -d "$name" rpcd
docker exec -d "$name" ucode /tmp/board.uc
if run test -f /usr/lib/uhttpd_ucode.so && run test -f /usr/share/ucode/luci/uhttpd.uc; then
 docker exec -d "$name" uhttpd -f -p 0.0.0.0:80 -h /www -x /cgi-bin -u /ubus -o /cgi-bin/luci -O /usr/share/ucode/luci/uhttpd.uc
else
 docker exec -d "$name" uhttpd -f -p 0.0.0.0:80 -h /www -x /cgi-bin -u /ubus
fi
docker exec -d "$name" transmission-daemon -f -g /tmp/tr
sleep 2

NODE="${NODE_BIN:-node}"
"$NODE" tests/e2e.cjs root --coexist
"$NODE" tests/e2e.cjs unrelated
pkg_del luci-app-transmission
run sh -c 'rm -f /tmp/luci-indexcache.*; killall -HUP rpcd'
sleep 1
"$NODE" tests/e2e.cjs writer --native
run sh -c 'test "$(uci get transmission.@transmission[0].speed_limit_up)" = 20'
run uci set transmission.@transmission[0].config_overwrite=1
run uci commit transmission
run uci set transmission.@transmission[0].speed_limit_down=222
"$NODE" tests/e2e.cjs writer --pending
run sh -c 'test -n "$(uci changes transmission)" && test "$(uci get transmission.@transmission[0].speed_limit_up)" = 20'
run uci revert transmission
"$NODE" tests/e2e.cjs writer
run sh -c 'test "$(uci get transmission.@transmission[0].peer_port)" = 45124 && test "$(uci get transmission.@transmission[0].download_dir)" = /tmp/transmission/done'

# Verify 401 auth error when daemon requires RPC authentication
run sh -c 'mkdir /tmp/tr-auth; echo "{\"rpc-port\":19092,\"rpc-bind-address\":\"127.0.0.1\",\"rpc-username\":\"transmission\",\"rpc-password\":\"fixture\",\"rpc-authentication-required\":true,\"dht-enabled\":false,\"pex-enabled\":false,\"port-forwarding-enabled\":false}" >/tmp/tr-auth/settings.json'
docker exec -d "$name" transmission-daemon -f -g /tmp/tr-auth
sleep 2
run uci set transmission.@transmission[0].rpc_port=19092
run uci set transmission.@transmission[0].rpc_url=/transmission/
run uci commit transmission
"$NODE" tests/e2e.cjs root --auth-error

# Verify Chinese i18n (.lmo), Service settings save, UCI write-back, and init.d restart
run sh -c 'mkdir /tmp/tr-main; echo "{\"rpc-bind-address\":\"127.0.0.1\",\"rpc-authentication-required\":false,\"peer-port\":45125,\"dht-enabled\":false,\"pex-enabled\":false,\"port-forwarding-enabled\":false}" >/tmp/tr-main/settings.json'
docker exec -d "$name" transmission-daemon -f -g /tmp/tr-main
sleep 2
run uci set transmission.@transmission[0].config_dir=/tmp/tr-main
run uci set transmission.@transmission[0].rpc_bind_address=127.0.0.1
run uci set transmission.@transmission[0].rpc_authentication_required=false
run uci set transmission.@transmission[0].dht_enabled=false
run uci set transmission.@transmission[0].rpc_port=9091
run uci set transmission.@transmission[0].rpc_url=/transmission/
run uci commit transmission
run uci set luci.languages.zh_cn='简体中文'
run uci set luci.main.lang=zh_cn
run uci commit luci
run rm -f /tmp/luci-indexcache.*
"$NODE" tests/e2e.cjs root --zh
run sh -c 'test "$(uci get transmission.@transmission[0].umask)" = 2 && test "$(uci get transmission.@transmission[0].cache_size_mb)" = 8 && test "$(uci get transmission.@transmission[0].preallocation)" = 1'
run sh -c 'test "$(uci get transmission.@transmission[0].ratio_limit)" = 3.5 && test "$(uci get transmission.@transmission[0].speed_limit_down)" = 761'
run killall transmission-daemon
sleep 2
docker exec -i "$name" sh -s <<'EOF'
. /lib/functions.sh
. /etc/init.d/transmission
# Run the original UCI generator up to the point where procd takes over.
procd_open_instance() { exit 0; }
start_service
EOF
docker exec -d "$name" transmission-daemon -f -g /tmp/tr-main
sleep 2
docker exec -i "$name" sh -s <tests/restart.sh
run uci set luci.main.lang=en
run uci commit luci
if [ -n "$zh_pkg" ] && [ -f "$zh_pkg" ]; then
 pkg_del luci-i18n-transmission-ui-zh-cn luci-app-transmission-ui
else
 pkg_del luci-app-transmission-ui
fi
pkg_add luci-app-transmission
run sh -c 'rm -f /tmp/luci-indexcache.*; killall -HUP rpcd'
sleep 1
"$NODE" tests/e2e.cjs --stock

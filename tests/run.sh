#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# Requires docker, Chrome and playwright-core. Only exposes LuCI on localhost.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
name=transmission-luci-lab-$$
trap 'docker rm -f "$name" >/dev/null 2>&1 || true; rm -rf "$tmp"' EXIT
base=https://downloads.openwrt.org/releases/25.12.6/targets/x86/64
if [ -n "${LAB_IMAGE:-}" ]; then
 image="$LAB_IMAGE"
else
 curl -fsSL "$base/openwrt-25.12.6-x86-64-rootfs.tar.gz" -o "$tmp/base.tgz"
 echo "55e52bb34de582a1ebe56bd50f94ff54ac7c77f5bca9cae807656d1930456da4  $tmp/base.tgz" | sha256sum -c -
 image=$(docker import "$tmp/base.tgz")
fi
docker run -d --name "$name" -p 127.0.0.1:18981:80 "$image" /bin/sh -c 'mkdir -p /var/run/ubus /var/lock /tmp/etc /tmp/luci-sessions /tmp/tr; sleep 900'
run() { docker exec "$name" "$@"; }
if [ -z "${LAB_IMAGE:-}" ]; then
 run sed -i -e '/\/video\//d' -e '/\/telephony\//d' -e '/\/routing\//d' /etc/apk/repositories.d/distfeeds.list
 run apk update || run apk update || echo 'Using available signed indexes'
 install_lab() { run apk add luci-app-transmission transmission-web luci-theme-bootstrap uhttpd uhttpd-mod-ubus rpcd-mod-luci ucode-mod-socket luci-mod-admin-full; }
 install_lab || install_lab || install_lab
fi
run sh /etc/uci-defaults/30_luci-theme-bootstrap
LAB_PASSWORD=$(openssl rand -hex 16)
export LAB_PASSWORD
printf '%s\n%s\n' "$LAB_PASSWORD" "$LAB_PASSWORD" | docker exec -i "$name" passwd root
printf '%s\n' '{"rpc-port":19091,"rpc-url":"/custom/","rpc-bind-address":"127.0.0.1","rpc-authentication-required":false,"dht-enabled":false,"pex-enabled":false,"port-forwarding-enabled":false,"start-added-torrents":false}' | docker exec -i "$name" sh -c 'cat >/tmp/tr/settings.json'
docker cp tests/board.uc "$name":/tmp/board.uc
ver=$(sed -n 's/^VERSION=//p' build.sh)
docker cp "dist/luci-app-transmission-ui-${ver}.apk" "$name":/tmp/plugin.apk
run apk add transmission-daemon
run apk info -e transmission-daemon
run apk info -e transmission-web
run apk info -e luci-app-transmission
run uci set transmission.@transmission[0].enabled=1
run uci set transmission.@transmission[0].config_dir=/tmp/tr
run uci set transmission.@transmission[0].config_overwrite=0
run uci set transmission.@transmission[0].rpc_port=19091
run uci set transmission.@transmission[0].rpc_url=/custom/
run uci set transmission.@transmission[0].rpc_bind_address=127.0.0.1
run uci set transmission.@transmission[0].rpc_authentication_required=false
run uci commit transmission
docker exec -i "$name" sh -s <<'EOF'
for role in viewer writer unrelated; do
  section=$(uci add rpcd login)
  uci set "rpcd.$section.username=$role"
  uci set "rpcd.$section.password=\$p\$root"
  uci add_list "rpcd.$section.read=luci-base"
  uci add_list "rpcd.$section.read=unauthenticated"
  case "$role" in
    viewer) uci add_list "rpcd.$section.read=luci-app-transmission-ui" ;;
    writer) uci add_list "rpcd.$section.write=luci-app-transmission-ui" ;;
  esac
done
uci commit rpcd
EOF
run apk add --allow-untrusted /tmp/plugin.apk
docker exec -d "$name" ubusd
sleep 1
docker exec -d "$name" rpcd
docker exec -d "$name" ucode /tmp/board.uc
docker exec -d "$name" uhttpd -f -p 0.0.0.0:80 -h /www -x /cgi-bin -u /ubus
docker exec -d "$name" transmission-daemon -f -g /tmp/tr
sleep 2
NODE="${NODE_BIN:-node}"
"$NODE" tests/lab.cjs root --coexist
"$NODE" tests/lab.cjs unrelated
"$NODE" tests/lab.cjs viewer
run apk del luci-app-transmission
run sh -c 'rm -f /tmp/luci-indexcache.*; killall -HUP rpcd'
sleep 1
"$NODE" tests/lab.cjs writer --native
run sh -c 'test "$(uci get transmission.@transmission[0].speed_limit_up)" = 20'
run uci set transmission.@transmission[0].config_overwrite=1
run uci commit transmission
run uci set transmission.@transmission[0].speed_limit_down=222
"$NODE" tests/lab.cjs writer --pending
run sh -c 'test -n "$(uci changes transmission)" && test "$(uci get transmission.@transmission[0].speed_limit_up)" = 20'
run uci revert transmission
"$NODE" tests/lab.cjs writer
run sh -c 'test "$(uci get transmission.@transmission[0].peer_port)" = 45124 && test "$(uci get transmission.@transmission[0].download_dir)" = /tmp/transmission/done'

# Verify 401 auth error when daemon requires RPC authentication
run sh -c 'mkdir /tmp/tr-auth; echo "{\"rpc-port\":19092,\"rpc-bind-address\":\"127.0.0.1\",\"rpc-username\":\"transmission\",\"rpc-password\":\"fixture\",\"rpc-authentication-required\":true,\"dht-enabled\":false,\"pex-enabled\":false,\"port-forwarding-enabled\":false}" >/tmp/tr-auth/settings.json'
docker exec -d "$name" transmission-daemon -f -g /tmp/tr-auth
sleep 2
run uci set transmission.@transmission[0].rpc_port=19092
run uci set transmission.@transmission[0].rpc_url=/transmission/
run uci commit transmission
"$NODE" tests/lab.cjs root --auth-error

# Verify Chinese i18n (.lmo), Daemon settings save, UCI write-back, and init.d restart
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
"$NODE" tests/lab.cjs root --zh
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
run apk del luci-app-transmission-ui
run apk add luci-app-transmission
run sh -c 'rm -f /tmp/luci-indexcache.*; killall -HUP rpcd'
sleep 1
"$NODE" tests/lab.cjs --stock

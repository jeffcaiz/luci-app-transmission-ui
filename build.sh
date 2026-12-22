#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# Run under Alpine 3.23 with apk-tools 3.
set -eu
cd "$(dirname "$0")"
VERSION=0.5.2-r1
stage=$(mktemp -d)
hook="$stage.hook"
trap 'rm -rf "$stage" "$hook"' EXIT
mkdir -p "$stage/www" "$stage/usr/share/ucode/luci" dist
cp -R root/usr "$stage/"
cp -R ucode/. "$stage/usr/share/ucode/luci/"
cp -R htdocs/. "$stage/www/"
if [ -f dist/transmission-ui.zh-cn.lmo ]; then
 mkdir -p "$stage/usr/lib/lua/luci/i18n"
 cp dist/transmission-ui.zh-cn.lmo "$stage/usr/lib/lua/luci/i18n/"
fi
find "$stage" -type d -exec chmod 755 {} +
find "$stage" -type f -exec chmod 644 {} +

cat >"$hook" <<'EOF'
#!/bin/sh
rm -f /tmp/luci-indexcache.*
rm -rf /tmp/luci-modulecache/
[ -x /etc/init.d/rpcd ] && /etc/init.d/rpcd reload >/dev/null 2>&1 || true
exit 0
EOF
chmod 755 "$hook"

apk mkpkg --info name:luci-app-transmission-ui --info version:"$VERSION" \
 --info arch:noarch --info license:Apache-2.0 \
 --info "description:Transmission Web UI embedded in LuCI with session authentication" \
 --info 'depends:luci-base transmission-daemon transmission-web ucode-mod-socket' \
 --script post-install:"$hook" \
 --script post-upgrade:"$hook" \
 --script post-deinstall:"$hook" \
 --files "$stage" --output "dist/luci-app-transmission-ui-$VERSION.apk"
sha256sum dist/*.apk > dist/SHA256SUMS

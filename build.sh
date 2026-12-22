#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# Run under Alpine 3.23 with apk-tools 3.
set -eu
cd "$(dirname "$0")"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/www" dist
cp -R root/usr "$stage/"
cp -R htdocs/. "$stage/www/"
find "$stage" -type d -exec chmod 755 {} +
find "$stage" -type f -exec chmod 644 {} +
apk mkpkg --info name:luci-app-transmission-web --info version:0.5.1-r3 \
 --info arch:noarch --info license:Apache-2.0 \
 --info "description:Transmission downloads tab with LuCI session authentication" \
 --info 'depends:luci-base transmission-daemon transmission-web ucode-mod-socket !luci-app-transmission' \
 --files "$stage" --output dist/luci-app-transmission-web-0.5.1-r3.apk
sha256sum dist/*.apk > dist/SHA256SUMS

# Details

Technical reference for `luci-app-transmission-ui` (OpenWrt 24.10 / 25.12+, Transmission 4.0 / 4.1+, stock `transmission-web`).

## Design

- **Single login via LuCI**: Connects to Transmission RPC on `127.0.0.1` without RPC authentication (`rpc_bind_address=127.0.0.1`, `rpc_authentication_required=false`), using LuCI session, CSRF token, and RPCD ACLs for access control.
- **Sandboxed Web UI**: Loads stock `/usr/share/transmission/public_html/` assets into an opaque-origin `iframe` bridged over `MessageChannel`. Stock package files remain untouched.
- **UCI persistence**: With stock `config_overwrite=1`, `session_set` / `session-set` changes are read back after acknowledgement and committed to the matching Transmission UCI section. Ordinary RPC methods are allow-listed; `rpc_*`, `script_*`, and local server paths in `torrent_add` are blocked.
- **Native LuCI i18n**: Translations live in `po/templates/transmission-ui.pot` and `po/zh_Hans/transmission-ui.po`. OpenWrt's `luci.mk` compiles them with `po2lmo` into the optional `luci-i18n-transmission-ui-zh-cn` package.

## Service Page

Start, stop, or restart Transmission via OpenWrt's `rc` API (starting automatically sets UCI `enabled=1` if disabled). Boot autostart is managed in **System → Startup**.

Users with UCI write access to `transmission` (such as `root`) can edit OpenWrt daemon options not exposed in Transmission Web UI:

- **Data directory** (`config_dir`) — stores torrent files and progress (use persistent storage so tasks survive reboot).
- **Advanced settings** (collapsed by default):
  - **Memory cache (MB)** (`cache_size_mb`)
  - **Disk preallocation** (`preallocation`: Default / Off / Fast / Full)
  - **Run as user / group** (`user`, `group`)
  - **File permissions** (`umask`: Default `022`, Group read/write `002`, All read/write `000`)

## Access & Permissions

| LuCI grant | Downloads | Service |
| --- | --- | --- |
| None | Hidden (`403`) | Hidden (`403`) |
| `luci-app-transmission-ui` | Full queue and ordinary preferences (directory changes require admin) | Read-only status and data directory |
| `luci-app-transmission-ui` + `uci` `transmission` write (or `root`) | Also change and persist download directories | Start / stop / restart and edit service settings |

## Coexistence with `luci-app-transmission`

Uses its own menu route (`admin/services/transmission-ui`) and ACL group (`luci-app-transmission-ui`), independent of the official `luci-app-transmission` (`admin/services/transmission`). Both can be installed or removed in any order.

## Build with OpenWrt SDK

This repository follows the standard `openwrt/luci` application layout (`Makefile`, `htdocs/`, `root/`, `ucode/`, `po/`). Both `.ipk` (OpenWrt 24.10) and `.apk` (OpenWrt 25.12+) packages are compiled via OpenWrt's official `luci.mk`:

```sh
# Inside an extracted OpenWrt 24.10 or 25.12 x86/64 SDK directory:
./scripts/feeds update base luci
mkdir -p feeds/luci/applications/luci-app-transmission-ui
cp -a /path/to/repo/{Makefile,htdocs,root,ucode,po} feeds/luci/applications/luci-app-transmission-ui/
./scripts/feeds update -i
./scripts/feeds install luci-app-transmission-ui
printf 'CONFIG_PACKAGE_luci-app-transmission-ui=m\nCONFIG_PACKAGE_luci-i18n-transmission-ui-zh-cn=m\n' >> .config
make defconfig
make package/luci-app-transmission-ui/compile V=s
```

GitHub Actions (`.github/workflows/unsigned-packages.yml`) automates this across both OpenWrt 24.10 and 25.12 SDKs to publish unsigned standalone packages on GitHub Releases.

## Tests

Build the OpenWrt packages into `dist/` first (main package + optional `zh-cn` package), then run on Linux with Docker, `curl`, OpenSSL, Node.js, `playwright-core`, and Chrome:

```sh
sh tests/run.sh                         # OpenWrt 25.12.6 (apk)
OPENWRT_VERSION=24.10.5 sh tests/run.sh # OpenWrt 24.10.5 (opkg)
```

Boots an ephemeral OpenWrt 25.12.6 or 24.10.5 container on `127.0.0.1:18981` and tests coexistence with `luci-app-transmission`, ACL isolation, `zh-cn` i18n, Transmission 4.0/4.1 RPC and UCI write-back + daemon restart, torrent upload/removal, and logout invalidation.

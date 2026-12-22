# Details

Technical reference for `luci-app-transmission-ui` (OpenWrt 24.10 / 25.12+, Transmission 4.0 / 4.1+, stock `transmission-web`).

## Design

- **Single login via LuCI**: Connects to Transmission RPC on `127.0.0.1` without RPC authentication (`rpc_bind_address=127.0.0.1`, `rpc_authentication_required=false`), using LuCI session, CSRF token, and RPCD ACLs for access control.
- **Sandboxed Web UI**: Loads stock `/usr/share/transmission/public_html/` assets into an opaque-origin `iframe` bridged over `MessageChannel`. Stock package files remain untouched.
- **UCI persistence**: With stock `config_overwrite=1`, `session_set` changes are read back after acknowledgement and committed to the matching Transmission UCI section. Ordinary RPC methods are allow-listed; `rpc_*`, `script_*`, and local server paths in `torrent_add` are blocked.
- **Native LuCI i18n**: Translations live in `po/templates/transmission-ui.pot` and `po/zh_Hans/transmission-ui.po`. OpenWrt's `luci.mk` builds `luci-i18n-transmission-ui-zh-cn` automatically; standalone APK builds compile `.lmo` into `dist/` via `tools/po2lmo.cjs`.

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

| LuCI ACL grant | Service | Downloads |
| --- | --- | --- |
| None | Hidden | No access |
| `luci-app-transmission-ui` read | Status and read-only data directory | Notice only |
| `luci-app-transmission-ui` write | Start / stop / restart | Full queue and ordinary preferences |
| Write + `uci` `transmission` write (or `root`) | Also edit daemon settings | Also persist directory changes to UCI |

## Coexistence with `luci-app-transmission`

Uses its own menu route (`admin/services/transmission-ui`) and ACL group (`luci-app-transmission-ui`), independent of the official `luci-app-transmission` (`admin/services/transmission`). Both can be installed or removed in any order.

## Build from Source

Requires Docker (and Node.js to bundle the Chinese `.lmo` catalog into the standalone APK):

```sh
node tools/po2lmo.cjs po/zh_Hans/transmission-ui.po dist/transmission-ui.zh-cn.lmo
docker run --rm --network none -v "$PWD:/src" alpine:3.23 sh /src/build.sh
```

> Note: If you want OpenWrt to verify official dependency signatures before installing the unsigned local `.apk`, install `luci-base transmission-daemon transmission-web ucode-mod-socket` with `apk add` first.

## Tests

Build the APK first, then run on Linux with Docker, `curl`, OpenSSL, Node.js, `playwright-core`, and Chrome:

```sh
sh tests/run.sh
```

Boots an ephemeral OpenWrt 25.12.6 container on `127.0.0.1:18981` and tests coexistence with `luci-app-transmission`, ACL isolation, `zh-cn` i18n, UCI write-back + daemon restart, torrent upload/removal, and logout invalidation.

# luci-app-transmission-web

Manage a local Transmission daemon from LuCI. **Services → Transmission → Downloads** embeds the installed stock Transmission Web UI. **Service** controls the daemon and edits OpenWrt-level daemon options that Transmission Web UI does not expose.

Version 0.5.1 targets OpenWrt 25.12, Transmission 4.1 and the stock `transmission-web` assets. This project is independent of the OpenWrt and Transmission teams.

## Design

- **Single login via LuCI**: Bind Transmission RPC to `127.0.0.1` without RPC authentication (`rpc_bind_address=127.0.0.1`, `rpc_authentication_required=false`). LuCI login, CSRF tokens and ACLs guard all access. No second password or local RPC connection form is needed.
- **Stock Web UI**: Loaded in an opaque-origin sandboxed iframe with a MessageChannel RPC bridge. Stock package files remain untouched.
- **UCI preference persistence**: With stock `config_overwrite=1`, preferences changed in Transmission Web UI are read back after success and written to the matching Transmission UCI section.
- **Native LuCI i18n**: Includes Simplified Chinese (`zh-cn`) translations compiled to `.lmo` so both menu tabs and views follow LuCI's language setting.

## Installation

Configure Transmission to listen on `127.0.0.1` without RPC authentication. Keep LuCI on HTTPS and trusted networks.

The official `luci-app-transmission` package owns the same menu route and conflicts with this package. If switching, back up your configuration, install the dependencies below, and remove `luci-app-transmission` while keeping `transmission-web` installed.

Build a noarch APK in a local container with apk-tools 3:

```sh
node tools/po2lmo.cjs po/zh_Hans/transmission-web.po root/usr/lib/lua/luci/i18n/transmission-web.zh-cn.lmo
docker run --rm --network none -v "$PWD:/src" alpine:3.23 sh /src/build.sh
sha256sum -c dist/SHA256SUMS
```

Install on OpenWrt:

```sh
apk add luci-base transmission-daemon transmission-web ucode-mod-socket
apk add --allow-untrusted /tmp/luci-app-transmission-web-0.5.1-r3.apk
/etc/init.d/rpcd reload
```

Sign back into LuCI after permissions change.

## Service

Start, stop or restart Transmission using OpenWrt's `rc` API. Starting the service automatically enables the UCI `enabled` flag when needed. Boot autostart continues to be managed in OpenWrt's **System → Startup**.

Users with UCI write permission for `transmission` (such as `root`) can also edit OpenWrt-level daemon options that are not available in Transmission Web UI:

- **Data directory** (`config_dir`) — stores torrent files and download progress (point to persistent storage so tasks survive reboot)
- **Advanced settings** (collapsed by default):
  - **Memory cache (MB)** (`cache_size_mb`)
  - **Disk preallocation** (`preallocation`)
  - **Run as user / group** (`user`, `group`)
  - **File permissions** (`umask`: Default `022`, Group read/write `002`, All read/write `000`)

## Access

| LuCI grant | Service | Downloads |
| --- | --- | --- |
| None | Hidden | No access |
| `luci-app-transmission-web` read | Status and read-only data directory | Notice only |
| `luci-app-transmission-web` write | Start / stop / restart | Shared queue and ordinary preferences |
| Write + `uci` `transmission` write (or `root`) | Also edit OpenWrt daemon settings | Also persist directory changes to UCI |

## Tests

Build the APK first. On Linux with Docker, curl, OpenSSL, Node.js, `playwright-core` and Chrome, run `sh tests/run.sh`.

## License

Apache-2.0 for the integration code. Upstream components retain their own licenses.

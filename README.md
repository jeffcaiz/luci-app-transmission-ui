# luci-app-transmission-ui

Embeds the stock Transmission Web UI inside OpenWrt LuCI (**Services → Transmission UI**) with LuCI session login.

![Demo](docs/demo.gif)

## What it does

- **Stock Transmission Web UI in LuCI** — manage torrents, upload `.torrent` files, add magnets, and change settings without exposing port `9091` or logging in twice.
- **Settings survive reboots** — preference changes made in the Web UI are written back to OpenWrt UCI (`config_overwrite=1`).
- **Clean Service page** — start/stop/restart Transmission and edit OpenWrt daemon options (data directory, cache, preallocation, user/group, file permissions).
- **Zero conflict** — lives at its own **Services → Transmission UI** route alongside the official `luci-app-transmission` package.
- **Optional Chinese UI** — ships an optional `luci-i18n-transmission-ui-zh-cn` package using native LuCI translations.

## Install

Targets **OpenWrt 24.10 / 25.12+** with **Transmission 4.0 / 4.1+**.

Download the unsigned standalone package from [Releases](https://github.com/jeffcaiz/luci-app-transmission-ui/releases) (architecture-independent `all` / `noarch`):

**OpenWrt 25.12+ (`apk`):**

```sh
apk update
apk add --allow-untrusted /tmp/luci-app-transmission-ui-*.apk
```

**OpenWrt 24.10 (`opkg`):**

```sh
opkg update
opkg install /tmp/luci-app-transmission-ui_*_all.ipk
```

For Simplified Chinese UI, optionally install `luci-i18n-transmission-ui-zh-cn` from the same release alongside the main package. Log out and back into LuCI after installing.

> Tip: bind `rpc_bind_address` to `127.0.0.1` with `rpc_authentication_required=false` so port `9091` is only reachable through LuCI.

## More

Architecture, ACL permissions, Service options, building with the OpenWrt SDK, and tests: [docs/DETAILS.md](docs/DETAILS.md).

## License

Apache-2.0

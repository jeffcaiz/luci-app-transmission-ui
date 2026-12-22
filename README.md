# luci-app-transmission-ui

Embeds the stock Transmission Web UI inside OpenWrt LuCI (**Services → Transmission UI**) with LuCI session login.

![Demo](docs/demo.gif)

## What it does

- **Stock Transmission Web UI in LuCI** — manage torrents, upload `.torrent` files, add magnets, and change settings without exposing port `9091` or logging in twice.
- **Settings survive reboots** — preference changes made in the Web UI are written back to OpenWrt UCI (`config_overwrite=1`).
- **Clean Service page** — start/stop/restart Transmission and edit OpenWrt daemon options (data directory, cache, preallocation, user/group, file permissions).
- **Zero conflict** — lives at its own **Services → Transmission UI** route alongside the official `luci-app-transmission` package.
- **Chinese & English UI** — includes native LuCI Simplified Chinese (`zh-cn`) translations.

## Install

Targets **OpenWrt 24.10 / 25.12+** with **Transmission 4.0 / 4.1+**. For OpenWrt 25.12 (`apk`), download the `.apk` from [Releases](https://github.com/jeffcaiz/luci-app-transmission-ui/releases) and run on OpenWrt:

```sh
apk update
apk add --allow-untrusted /tmp/luci-app-transmission-ui-0.5.2-r1.apk
```

Log out and back into LuCI to pick up the new menu and permissions.

> Tip: bind `rpc_bind_address` to `127.0.0.1` with `rpc_authentication_required=false` so port `9091` is only reachable through LuCI.

## More

Architecture, ACL permissions, Service options, building from source, and tests: [docs/DETAILS.md](docs/DETAILS.md).

## License

Apache-2.0

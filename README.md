# luci-app-transmission-web

Manage a local Transmission daemon from LuCI. **Services → Transmission → Downloads** embeds the installed Transmission Web UI. **Service** controls the daemon and configures the panel's local RPC connection.

Preview 0.5.0 targets OpenWrt 25.12, Transmission 4.1 and the stock transmission-web assets. This project is independent of the OpenWrt and Transmission teams.

## Installation

Start with a working local Transmission service. Installation leaves the daemon and its configuration unchanged. Changes made in Downloads can update UCI. Review the writer grants before upgrading. It does not provision a new daemon configuration. Use HTTPS for LuCI and keep management access on trusted networks.

The official luci-app-transmission package owns the same menu route and conflicts with this package. If switching, back up the existing configuration, explicitly install the dependencies below, then simulate removing the old panel and any dependent translations with `apk del --simulate luci-app-transmission`. Check the plan before removing the old panel. Keep transmission-web installed.

Build a noarch APK in a local container with apk-tools 3.

```sh
docker run --rm --network none -v "$PWD:/src" alpine:3.23 sh /src/build.sh
sha256sum -c dist/SHA256SUMS
```

Transfer your own verified build via SSH. The standalone APK is unsigned. Use signed packages for dependencies.

```sh
apk add luci-base transmission-daemon transmission-web ucode-mod-socket
apk add --allow-untrusted /tmp/luci-app-transmission-web-0.5.0-r1.apk
/etc/init.d/rpcd reload
```

Sign back into LuCI after permissions change. Review the writer privileges before upgrading.

## Service

Start, stop, restart or toggle autostart using OpenWrt's rc API. The panel displays the configuration directory and source for the first Transmission UCI section. Service status comes from procd. There are no RPC probes. Enabling autostart does not change the daemon's own UCI enabled flag.

### Preference persistence

With stock config_overwrite=1, a successful session_set through this panel also updates the matching transmission UCI section. The bridge asks for acknowledgement even for Web UI notifications, reads back the daemon's normalized values and commits only changed options from that request. Each changed request gets one commit. No background worker, file watcher, reload or automatic restart is involved. An unsuccessful UCI write leaves the live daemon settings intact and displays a warning.

The mapping covers speed limits, queue and seeding limits, encryption, peers, scheduling, discovery, blocklist URL and supported directory fields. The stock init script cannot generate every RPC setting. For example, default_trackers is runtime only. A warning identifies skipped fields. Persisting a directory change requires the LuCI root account or existing UCI write access to transmission because OpenWrt will create directories and mount them in the jail. A service restart may be required before a new directory becomes accessible. Use trusted paths and ensure storage is mounted.

Write-back requires one matching UCI section, RPC endpoint and configuration directory. The bridge skips write-back when it sees pending Transmission changes in the default UCI staging area. Avoid concurrent edits from other configuration tools. Changes made by external RPC clients are not mirrored. External UCI edits take effect on the next normal service start.

With config_overwrite=0 the bridge does not write preferences to UCI. Persistence depends on the daemon's ability to write its own settings. The panel does not change this policy, migrate existing preferences or modify init scripts.

### Local RPC

The panel sends requests to 127.0.0.1 only. Configure the daemon to accept local requests. Other clients may use the daemon independently. The panel does not secure or expose the daemon's listener.

- **Port and path**: **Use OpenWrt settings** reads UCI `rpc_port` and `rpc_url`, defaulting to `9091` and `/transmission/rpc`. **Enter manually** specifies a custom local port and full RPC path, useful when `settings.json` values differ from UCI.
- **Authentication**: **None** sends no credentials; use it only when the listener is appropriately protected. **Username and password** sends HTTP Basic credentials on loopback. Enter both fields each time you save this mode. The panel does not read passwords from UCI or `settings.json`, and stored credentials are never returned by the UI.

Saving only affects the panel and does not contact the daemon. Custom connection settings and credentials are stored in `/etc/transmission-luci.json` as plaintext, owned by root with mode `0600`. Protect backups. When using OpenWrt settings with saved credentials, changing the UCI port or path invalidates the stored credentials until re-entered so they are never sent to a different local service. Saving OpenWrt settings with no authentication removes `/etc/transmission-luci.json`. Package removal leaves `/etc/transmission-luci.json` in place; remove it separately when decommissioning the panel.

## Access

| LuCI grant | Service | Downloads |
| --- | --- | --- |
| None | Hidden | No access |
| luci-app-transmission-web read | Status | Notice only |
| luci-app-transmission-web write | Service controls | Shared queue and daemon preferences |
| Both the above write grant and luci-app-transmission-web-config write | Also edit the panel connection | Same as writer |

Grant write access only to trusted operators. Writers can change download locations, networking, trackers, blocklists and other ordinary daemon settings. They can request HTTP(S) downloads from the daemon's network, move files and remove data within daemon permissions. Protect sensitive paths and network resources at the daemon or OS level. No per-user queue isolation is provided.

The controller enforces LuCI ACLs, session and CSRF checks. The RPC method list covers the supported Web UI. Ordinary session preferences pass through except rpc and script options. Torrent imports support uploads, magnets and HTTP(S) links. Direct server filenames are excluded. The connection configuration grant does not give general UCI write access.

## Compatibility

The stock transmission-web HTML, JavaScript and CSS are loaded into an opaque-origin sandbox. A MessageChannel carries RPC calls through LuCI. The panel handles Transmission's 409 session handshake. The stock package files stay unchanged. Display mode, contrast, filter and sorting preferences use browser storage shared on the same LuCI origin. Other frame storage is temporary.

The implementation expects Transmission 4.1 JSON-RPC, the stock asset names and relative ../rpc requests. Alternative UIs and remote backends are outside this version's scope. Limits are 4 MiB per request including base64 and 8 MiB per backend response. Polling can keep a LuCI session active. Log out when finished.

## Tests

Build the APK first. On Linux with Docker, curl, OpenSSL, Node.js, playwright-core and Chrome, run `sh tests/run.sh`. The fixture uses a disposable OpenWrt 25.12.6 x86-64 root filesystem, LuCI on 127.0.0.1:18981 and real Transmission processes. Hardware and procd status are simulated. The tests exercise ACLs, nonstandard paths and ports, credential handling, preference changes, a private paused torrent, logout and restoration of the official panel. They regenerate settings with the installed init script and verify a fresh daemon via RPC. They do not validate physical boot behavior or persistence under a production jail.

## License

Apache-2.0 for the integration code. Upstream components retain their own licenses.

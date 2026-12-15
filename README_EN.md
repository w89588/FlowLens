<p align="center">
  <img src="docs/images/logo.png" width="84" height="84" alt="FlowLens">
</p>

<h1 align="center">FlowLens</h1>

<p align="center">Open source proxy routing and network debugging for Windows, Linux, Android and HarmonyOS</p>

<p align="center">
  <a href="README.md">简体中文</a> · <strong>English</strong>
</p>

<p align="center">
  <a href="https://github.com/w89588/FlowLens/releases/latest"><img src="https://img.shields.io/github/v/release/w89588/FlowLens?style=flat-square" alt="Latest release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/w89588/FlowLens?style=flat-square" alt="GNU GPL v3"></a>
  <a href="#star-history"><img src="https://img.shields.io/github/stars/w89588/FlowLens?style=flat-square" alt="GitHub stars"></a>
</p>

<p align="center">
  <a href="https://w89588.github.io/FlowLens/?lang=en"><strong>Website</strong></a> ·
  <a href="https://github.com/w89588/FlowLens/releases/latest"><strong>Download</strong></a> ·
  <a href="#screenshots">Screenshots</a> ·
  <a href="#getting-started">Getting started</a> ·
  <a href="#developer-guide">Developer guide</a> ·
  <a href="#collaborators">Collaborators</a> ·
  <a href="#star-history">Star history</a>
</p>

**Which rule matched a request, and where did it go?** FlowLens connects Mihomo routing decisions to sessions in the capture workbench. Check the connection path on the dashboard, then inspect HTTP requests, responses and timing for your own application.

- **Route traffic** by domain, process or Android package. Compare a draft with the active profile, then try it with automatic rollback if you don't confirm the changes.
- **Diagnose network issues** by following traffic through nested proxy groups. Compare DNS results, latency and availability, or break down usage by app, domain and outbound node.
- **Debug APIs** with scoped capture, session comparison, breakpoints and mock responses. Inspect WebSocket, SSE and gRPC messages or exchange HAR files.
- **Work across devices** by running Android on its own or pairing it with a PC over LAN or USB to inspect phone sessions on the desktop.

## Screenshots

| Dashboard · proxy controls, transfer rates and recent connections | Capture workbench · process, matching rule and outbound node |
| :---: | :---: |
| [![Dashboard in light mode](docs/images/dashboard.png)](docs/images/dashboard.png) | [![Capture workbench in dark mode](docs/images/capture.png)](docs/images/capture.png) |

<details>
<summary>Show narrow layouts for routing, traffic and node health</summary>

| Policy topology | Traffic statistics | Node health |
| :---: | :---: | :---: |
| [![Active path through nested proxy groups](docs/images/topology.png)](docs/images/topology.png) | [![Daily usage by app](docs/images/traffic.png)](docs/images/traffic.png) | [![Latency and availability over time](docs/images/health.png)](docs/images/health.png) |

</details>

These screenshots show the Flutter client with sample data. Select an image for the full resolution. The interface is in Chinese, so this guide includes the labels you'll see in the app.

## Download and install

Open **Assets** on the [latest GitHub release](https://github.com/w89588/FlowLens/releases/latest) and match the file suffix below. Each application package includes the network engine.

| Platform | File suffix | Installation |
| --- | --- | --- |
| Windows x64 installer | `-windows-x64-setup.exe` | Run the installer. The optional system service lets you start TUN as a standard user. |
| Windows x64 portable | `-windows-x64.zip` | Extract the archive and start `FlowLens.exe` normally. Approve the Windows prompt when enabling TUN. No service is required. |
| Android 10+ · arm64 | `-android-arm64-test.apk` | Install the APK. Approve the system VPN prompt the first time you enable TUN. |
| Linux x64 desktop | `-linux-x64.tar.gz` | Extract the full archive and run `./flowlens` on a GTK 3 desktop. |
| fnOS x86-64 | [Build an unsigned FPK locally](CONTRIBUTING.md#fnos) | For manual testing on fnOS with Unified Gateway support. Admin-only Flutter workbench with the shared Go engine. See platform requirements below. |
| HarmonyOS 5.0+ · arm64 | `-harmonyos-arm64-unsigned.hap` | Sign with a debug certificate and profile for the bundle and target device before installation. |
| HarmonyOS · x64 emulator | `-harmonyos-x64-emulator.hap` | Install the unsigned debug HAP on an x86_64 DevEco Studio emulator. |
| Source | `-source.zip` | Includes the project source, upstream revision pins, patches and build scripts. |

Windows binaries are unsigned. The Android test build uses a development key. Verify downloads against `SHA256SUMS.txt` from the same release. Export an encrypted backup before upgrading. On Windows, turn off TUN and exit the previous version first. For older portable builds, download and extract the complete ZIP into a new directory.

**Windows TUN**　If you use the background service, keep it selected in the installer when upgrading. With the top-level profile setting `ipv6: false`, TUN handles only IPv4 on its next start. IPv6 traffic may still use a physical network's own IPv6 route. The separate `dns.ipv6` setting controls IPv6 resolution. Changing the profile leaves the adapter running until you restart TUN at a convenient time.

**Portable and Scoop**　Keep `FlowLens.exe`, `flowlens-core.exe`, `flowlens-tun.exe` and the runtime libraries from the same release together. Select TUN in the network menu and approve the temporary adapter process. Cancelling preserves the current proxy. Turning TUN off or exiting releases the adapter. Minimizing to the tray keeps it running. If state restoration is enabled and TUN was running at exit, startup requests approval once when the network is ready. Approve to resume TUN or cancel and retry later. For unattended restoration, use the installer with the TUN service. Strict routing still requires running the entire app as administrator.

### Windows data directory

Open Settings → Backup and maintenance → Data directory. Export an encrypted backup first. Copy to an empty directory or choose an existing FlowLens data directory. Exit from the tray and reopen to apply. The original remains intact. You can cancel a pending switch before restarting.

- Windows setup and ZIP default to `%APPDATA%\FlowLens`. A fresh per-user Scoop install uses `<Scoop root>\persist\flowlens\userdata`. If Windows settings already exist, FlowLens keeps using them until you choose to migrate. Global installs retain separate per-user settings. Use `scoop update flowlens` for Scoop updates.
- Enable launch at login in Settings → Network entry to start FlowLens from `apps\flowlens\current\FlowLens.exe`. On first launch after an upgrade, FlowLens updates login entries that point to a previous version in the same Scoop installation. Startup stays off if you disabled it.
- Manual switches store just the location choice in `%APPDATA%\FlowLens-location.json` or, for personal Scoop installs, `persist\flowlens\location.json`. An absolute `FLOWLENS_DATA_DIR` overrides this choice at startup. It uses the directory as supplied without copying data or appending a subdirectory.
- The folder includes settings, private keys, plugins, statistics, downloaded updates and optional encrypted captures under `http-history`. The last 200 diagnostic events live in memory. Use a private local directory outside versioned application folders. Encrypted settings are bound to the Windows account. Use encrypted backup and restore to transfer settings across machines.

**Android updates**　If an older build reports a signature mismatch before the system installer opens, download the ARM64 APK from [GitHub Releases](https://github.com/w89588/FlowLens/releases/latest) in your browser. Verify the download and install it over the existing app. If Android itself reports a signing conflict, stop and check the source. Keep the existing app and its data.

Starting with 0.18.2, Check for Updates shows the number and total size of APKs stored inside the app. You can save a verified update to Downloads or delete the copies held by FlowLens. Cleanup preserves your settings and files in Downloads.

**Upgrading to 0.19.0**  On first launch, FlowLens migrates the previous settings directory. If both directories exist, it uses FlowLens and leaves the other directory untouched. Older backups are still supported. Older portable clients do not recognize the new core filename, so download the full ZIP manually. Android and HarmonyOS retain their application IDs for in-place upgrades.

### USB device pairing

1. Enable USB debugging on your phone and authorize only your own computer. In FlowLens, open Device Pairing and enable USB pairing.
2. On the desktop, choose Android or HarmonyOS pairing and enter the entire code shown on the phone. For multiple devices, specify a serial number or HDC target.
3. FlowLens looks for local tools automatically. If needed, use the folder button to select adb.exe from [Android SDK Platform-Tools](https://developer.android.com/tools/releases/platform-tools) or hdc.exe from the DevEco Studio SDK. On Linux select adb or hdc. You can also place the complete platform-tools folder beside the FlowLens executable. Third-party debugging tools are not bundled.
4. Codes work once. Disconnecting removes the port forward. You can end sharing on the phone at any time. Without these tools, pair over the same LAN using the QR code.

### First run on Linux and HarmonyOS

Start the local proxy and set your test application's HTTP or SOCKS5 proxy to `127.0.0.1:17891`. Use the port shown on the dashboard. Remove the proxy setting from the test app before stopping FlowLens.

- **Linux** requires GTK 3, OpenGL and Chinese fonts. Use an Ubuntu 22.04 or newer x64 desktop. The profile library, policy groups, connections, separate capture window and HAR import/export are available. Export the public CA and configure trust manually in the test client for HTTPS debugging. TUN requires `/dev/net/tun` and `CAP_NET_ADMIN` for the engine. There is no automatic elevation, system proxy control, login startup, network scene switching or MCP. Extract updates to a new directory.
- **HarmonyOS** shares the Android dashboard, profiles, subscriptions, routing, topology and capture workspace. Start the proxy, then choose your capture scope. HTTPS debugging requires separate approval and a test client that trusts the CA. Export the public certificate if the installation dialog is unavailable.
- **VPN** needs system approval. Some emulator images lack that dialog. Manual proxy mode remains available. API 23+ can query the connection UID. Resolving it to a bundle name requires a restricted permission absent from public builds. Unknown owners and UIDs cannot identify a trusted package. Gateway matches require confirmation. VPN routing and sustained background use still need physical-device tests.
- **Updates** support checking, downloading, verifying and exporting HAPs. For physical devices, [sign the HAP](https://developer.huawei.com/consumer/cn/doc/app/agc-help-debug-overview-0000001955332054/) with the existing app identity. Back up settings before upgrading. The first read migrates legacy keys to HUKS protection. Avoid downgrading or uninstalling after migration.
- **Storage** uses `$XDG_CONFIG_HOME/FlowLens` on Linux (default `~/.config/FlowLens`) and the application sandbox on HarmonyOS. On Linux the local key relies on account isolation. HarmonyOS uses HUKS. Transfer settings through password-protected backups and keep the application directory private.

## Getting started

### Verify your first connection

1. **Choose a profile.** The default profile routes traffic directly. To use your own YAML or JSON file, open **Mihomo 配置 → 概览 → 导入文件**, select **校验并保存** to validate and save, then **切换并应用** to activate it. For a trusted HTTPS subscription, select **导入订阅**.
2. **Start the proxy.** Click the power button on the dashboard (**仪表盘**). HTTP and SOCKS5 share a local port, initially `127.0.0.1:17891`. To test a single app, point it to the address displayed on the dashboard.
3. **Make a new request.** Run the following in Windows PowerShell, adjusting the port if necessary. Open `example.com` under **最近连接** to see the rule and outbound route. With the default profile, expect `DIRECT`. Capture and certificate installation are optional for this check.

```powershell
curl.exe --proxy http://127.0.0.1:17891 --head https://example.com/
```

On Windows you can switch the system proxy (**系统代理**) and virtual adapter (**虚拟网卡**, TUN) independently. On Android, use TUN for package attribution. Enable LAN access (**允许局域网连接**) only on trusted networks. This setting persists across network changes and restarts.

### Debug your own application

1. Open **抓包工作台 → 未抓包 → 指定抓包**. Specify a process, package or domain. If you specify both an app and a domain, requests must match both. Select **开始抓包** and send a new request.
2. Check the process and route under **连接**. Open **HTTP** to inspect decoded requests and responses. Filters (**过滤**) only change what you see. Adjust the capture scope to limit collection.
3. HTTPS stays encrypted by default. To inspect plaintext, verify the local CA fingerprint in **HTTPS 调试**, trust the certificate on your test device and select the allowlist mode (**仅白名单**). The test app must trust the CA and the request must match both the capture scope and decryption scope.
4. When finished, select **关闭抓包**, disable decryption and remove any CA trust you no longer need. Closing the workbench window on Windows leaves an active capture running.

> Inspect only traffic you own or have permission to debug. Replaying a request can change server data. Check bodies, cookies, tokens and subscription URLs before sharing HAR files, screenshots or logs.

## Developer guide

### Connect a local MCP client (Windows only)

The Windows app includes a local MCP server that makes network diagnostics available to your development tools. The Android app has no MCP server or MCP settings. Device pairing works independently of MCP.

1. Go to **设置 → 调试与隐私 → MCP 客户端配置** and enable read-only MCP (**本机 MCP**). The service uses Streamable HTTP on a dynamically assigned loopback port.
2. Choose your client, for example Codex, Claude Code, Cursor or VS Code. Select **复制完整配置** and merge the `flowlens` entry into your local configuration, keeping existing servers.
3. Reconnect, inspect `tools/list` and call `get_status` to verify the connection. Try asking your client to “Check the FlowLens capture scope and summarize existing sessions by domain without making new requests.”

Under **管理权限**, choose read-only (default), ask, or full access. Ask mode allows queries and prompts for each write with the tool name and a redacted argument summary. Unanswered requests are denied after 60 seconds. Full access lets all connected clients invoke all 40 tools, including deletion, plugin edits and network requests. Use it only with trusted clients.

Search the last 300 calls under **调用历史** by tool, status, time or argument summary. History stays in memory until the engine exits. Disabling MCP revokes the token and pending requests. Re-enabling starts in read-only mode. Keep tokens out of version control.

### Build from source

On Windows x64, install PowerShell 7, Git, Go 1.27.3 and Flutter 3.50.1. Windows desktop builds require the Visual Studio 2022 Desktop development with C++ workload and CMake. Install Inno Setup 6.5+ to build the installer. Android builds require JDK 17, the Android SDK and the NDK. See the [contributing guide](CONTRIBUTING.md#english) for exact versions.

```powershell
git clone https://github.com/w89588/FlowLens.git
Set-Location FlowLens
# Run the command for your target platform
pwsh -NoProfile -File scripts/build.ps1 -Target windows
pwsh -NoProfile -File scripts/build.ps1 -Target android
```

On Linux x64 run `bash scripts/build-linux.sh`. On Windows x64 install DevEco Studio 26.0.0 and run `pwsh -NoProfile -File scripts/build-harmony.ps1 -DevEco "D:\DevEco Studio"` with your installation path. The Flutter host in `harmony/` connects to the Go engine through `cmd/flowlens-ohos/`. See the [build and testing guide](CONTRIBUTING.md).

The first build fetches pinned dependencies and applies patches. Outputs go to `dist/`. The Flutter UI lives in `client/` and the Go engine in `engine/`. Windows and Linux run the engine as a separate process built from `cmd/flowlens/`. Android embeds it through `mobile/`.

## Collaborators

| Collaborator | Role |
| --- | --- |
| <a href="https://github.com/w89588"><img src="https://avatars.githubusercontent.com/u/46213984?v=4&amp;s=80" width="36" height="36" alt="w89588"></a> [@w89588](https://github.com/w89588) | Maintainer |

[All contributors](https://github.com/w89588/FlowLens/graphs/contributors) · [Report an issue](https://github.com/w89588/FlowLens/issues) · [How to contribute](CONTRIBUTING.md#english)

## License and acknowledgments

FlowLens code is licensed under the [GNU General Public License, version 3](LICENSE). Retain the copyright and license notices when redistributing FlowLens. Identify and date your changes in modified versions, and provide the corresponding source for binaries as required by the GPL.

Thanks to the [FlClash](https://github.com/concord-net/FlClash), [Mihomo](https://github.com/MetaCubeX/mihomo), [Sniffy](https://github.com/mintfog/sniffy) and [Flutter](https://github.com/flutter/flutter) communities. FlowLens is independently maintained. See the [third-party notices](NOTICE.md) for component versions, data sources and license terms.

## Star history

<a href="https://www.star-history.com/#w89588/FlowLens&amp;type=date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=w89588/FlowLens&amp;type=date&amp;legend=top-left&amp;theme=dark">
    <img alt="Cumulative GitHub stars for FlowLens over time" src="https://api.star-history.com/svg?repos=w89588/FlowLens&amp;type=date&amp;legend=top-left">
  </picture>
</a>

[Interactive chart](https://www.star-history.com/#w89588/FlowLens&type=date) · [Current star count on GitHub](https://github.com/w89588/FlowLens)

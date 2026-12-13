<p align="center">
  <img src="docs/images/logo.png" width="84" height="84" alt="FlowLens">
</p>

<h1 align="center">FlowLens</h1>

<p align="center">Open source proxy routing and network debugging for Windows and Android</p>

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
| Windows x64 portable | `-windows-x64.zip` | Extract the entire archive and run `FlowLens.exe` alongside the bundled engine and libraries. TUN requires administrator privileges. |
| Android 10+ · arm64 | `-android-arm64-test.apk` | Install the APK. Approve the system VPN prompt the first time you enable TUN. |
| Source | `-source.zip` | Includes the project source, upstream revision pins, patches and build scripts. |

Windows binaries are unsigned. The Android test build uses a development key. Verify downloads against `SHA256SUMS.txt` from the same release. Export an encrypted backup before upgrading. On Windows, turn off TUN and exit the previous version first. If you're upgrading from Procs, download FlowLens manually once.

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

1. Go to **设置 → 调试与隐私 → MCP 客户端配置** and enable read-only MCP (**本机 MCP · 只读**). The service uses Streamable HTTP on a dynamically assigned loopback port.
2. Choose your client, for example Codex, Claude Code, Cursor or VS Code. Select **复制完整配置** and merge the `flowlens` entry into your local configuration, keeping existing servers.
3. Reconnect, inspect `tools/list` and call `get_status` to verify the connection. Try asking your client to “Check the FlowLens capture scope and summarize existing sessions by domain without making new requests.”

The service exposes 16 read-only tools by default. Enable additional capabilities under **管理权限**. All nine optional permission groups bring the total to 40 tools. **Clients with the same token share the same permissions.** Turning off MCP or stopping the engine revokes the token and grants. Copy a fresh configuration after restarting. Keep tokens out of version control.

### Build from source

On Windows x64, install PowerShell 7, Git, Go 1.27.3 and Flutter 3.50.1. Desktop builds require the Visual Studio 2022 Desktop development with C++ workload and CMake. Install Inno Setup 6.5+ to build the installer. Android builds require JDK 17, the Android SDK and the NDK. See the [contributing guide](CONTRIBUTING.md#english) for exact versions.

```powershell
git clone https://github.com/w89588/FlowLens.git
Set-Location FlowLens
# Run the command for your target platform
pwsh -NoProfile -File scripts/build.ps1 -Target windows
pwsh -NoProfile -File scripts/build.ps1 -Target android
```

The first build fetches pinned dependencies, applies patches and runs tests. Outputs go to `dist/`. The Flutter UI lives in `client/` and the Go engine in `engine/`. Windows runs the engine as a separate process built from `cmd/procs/`. Android embeds it through `mobile/`.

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

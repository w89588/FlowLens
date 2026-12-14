# FlowLens 第三方声明 · Third-party notices

Copyright (C) 2026 FlowLens

FlowLens 是独立维护的开源项目，项目代码采用 [GNU GPL 第 3 版](LICENSE)。下表列出主要上游组件和资源。第三方作品保留各自的版权及许可条款，列名仅用于标明来源。

FlowLens is an independent project released under the [GNU General Public License, version 3](LICENSE). The components and resources below retain their own copyrights and terms. Attribution does not imply upstream endorsement.

## 主要组件 · Key components

| 项目 / Project | 版本 / Revision | 用途 / Use | 许可 / Terms |
| --- | --- | --- | --- |
| [FlClash](https://github.com/concord-net/FlClash/tree/deba70d80d2af509171f9c6465de9d14719f0399) | v0.9.5 · `deba70d` | 内核与移动绑定工具版本、离线数据来源 / Core and mobile toolchain pins, bundled data source | [GPLv3](LICENSE) |
| [Clash.Meta / Mihomo](https://github.com/chen08209/Clash.Meta/tree/fea29264f541cba170bb8b7dda84697aa1dbcc3b) | `fea2926` | FlClash 子模块，负责代理、分流与 DNS / FlClash submodule for proxying, routing and DNS | [GPLv3](LICENSE) |
| [Sniffy](https://github.com/mintfog/sniffy/tree/8c7b66dcf15513f56bcf58977291f3b399dbf3de) | v1.0.0 · `8c7b66d` | 抓包、会话、断点和重放 / Capture, sessions, breakpoints and replay | Copyright 2026 The mintfog Authors · [Apache-2.0](LICENSES/Apache-2.0.txt) |
| [sing-tun](https://github.com/MetaCubeX/sing-tun/tree/v0.4.29) | v0.4.29 | 虚拟网卡 / TUN interface | [GPL-3.0-or-later](LICENSES/sing-tun.txt) |
| Wintun | Windows | 随 sing-tun 提供的预编译组件 / Prebuilt binaries bundled with sing-tun | [Wintun Prebuilt Binaries License](LICENSES/Wintun.txt) |
| [MCP Go SDK](https://github.com/modelcontextprotocol/go-sdk/tree/v1.8.0) | v1.8.0 | Windows 本机 MCP 服务 / Local MCP server on Windows only | [Apache-2.0 与 MIT 过渡声明 / Licensing transition](https://github.com/modelcontextprotocol/go-sdk/blob/v1.8.0/LICENSE) |
| [gozxing](https://github.com/makiuchi-d/gozxing/tree/v0.1.1) | v0.1.1 | 二维码识别 / QR decoding | [MIT and original ZXing notices](LICENSES/gozxing.txt) |
| [Go](https://go.dev/src/) | 1.27.3 | 内核、运行时及鸿蒙编译器补丁 / Engine, runtime and HarmonyOS compiler patch | [BSD-3-Clause](LICENSES/Go.txt) |
| [Flutter](https://github.com/flutter/flutter/tree/3.50.1) | 3.50.1 | 客户端界面和运行时 / Client UI and runtime | [BSD-3-Clause](LICENSES/Flutter.txt) |
| [CPF Flutter for OpenHarmony](https://gitcode.com/CPF-Flutter/flutter_flutter/tree/3.41.9+ohos-1.0.4) | 3.41.9+ohos-1.0.4 · `4496580` | 鸿蒙 Flutter 引擎与嵌入层 / HarmonyOS Flutter runtime and embedding | [BSD-3-Clause](LICENSES/Flutter.txt) · `resources/rawfile/flutter_assets/NOTICES.Z` |
| [Inno Setup](https://github.com/jrsoftware/issrc/blob/4b282c674e40ac27464dac3e2e3988dbf3135806/Files/Languages/ChineseSimplified.isl) | 6.5.0+ · `4b282c6` | 简体中文语言文件 / Simplified Chinese translation by Zhenghan Yang (Kira) | [Inno Setup License](LICENSES/InnoSetup.txt) |

## 源码与修改记录 · Source and changes

- **2026-12-13**　调整 Mihomo 补丁，让 Android 与鸿蒙共用系统 DNS 列表更新和移动端连接归属查询。鸿蒙界面通过本项目的 Material 兼容层复用客户端源码。
- **December 13, 2026**　The Mihomo patch shares mobile DNS updates and connection attribution across Android and HarmonyOS. A local Material adapter lets both targets build the same client sources.

- **2026-12-13**　仅鸿蒙构建使用 `patches/ohos-go.patch` 修改 Go 1.27.3 副本，适配动态装载时的线程本地存储和进程参数。改动涉及 x86 指令生成、ARM64 运行时和 cgo 初始化。
- **December 13, 2026**　HarmonyOS builds apply `patches/ohos-go.patch` to a private copy of Go 1.27.3 for dynamic TLS and constructor arguments in a dynamically loaded library. Changes cover x86 code generation, the ARM64 runtime and cgo initialization.

- **2026-12-12 至 2026-12-13**　FlowLens 修改了 Mihomo 与 Sniffy 的流量交接、进程与应用归属、出口选择、会话与分流关联、数据目录、本机 CA 隔离、提供器缓存与恢复、本地接口和关闭流程。应用界面、生命周期管理和配对服务由 FlowLens 实现。
- **December 12–13, 2026**　FlowLens modified Mihomo and Sniffy for traffic handoff, process and app attribution, outbound selection, session-to-route correlation, storage paths, local CA isolation, provider caching and recovery, local APIs and shutdown. FlowLens implements the UI, lifecycle and device pairing.
- **2026-12-13**　FlowLens 的 Android 构建排除了 Sniffy 的 MCP 服务和 MCP Go SDK。Windows 和源码包内保留 `LICENSES/mcp-go-sdk.txt`。
- **December 13, 2026**　FlowLens excludes Sniffy's MCP server and the MCP Go SDK from Android builds. The Windows and source packages include `LICENSES/mcp-go-sdk.txt`.

[发布页 / Releases](https://github.com/w89588/FlowLens/releases) 的每个 FlowLens 版本提供 `-source.zip`。解压后可在 `scripts/dependencies.ps1` 核对完整提交号。`scripts/prepare.ps1` 联网取得指定源码，校验版本并应用 `patches/mihomo.patch` 和 `patches/sniffy.patch`。为访问 Sniffy 的 Go `internal` 包，主模块沿用 `github.com/mintfog/sniffy/flowlens` 路径。

Each FlowLens release provides a `-source.zip` archive. See `scripts/dependencies.ps1` for the full upstream revisions. The preparation script `scripts/prepare.ps1` fetches and verifies the pinned sources and applies `patches/mihomo.patch` and `patches/sniffy.patch`. The Go module path `github.com/mintfog/sniffy/flowlens` allows access to Sniffy's `internal` packages.

## 数据与随包文件 · Data and packaged notices

- 内置 `GEOIP.dat`、`GEOIP.metadb`、`GEOSITE.dat` 和 `ASN.mmdb` 取自上述 FlClash 提交的 `assets/data/`。表中的 FlClash 许可证指项目代码，数据文件按各自来源的条款使用。
- The bundled `GEOIP.dat`, `GEOIP.metadb`, `GEOSITE.dat` and `ASN.mmdb` snapshots come from `assets/data/` at the FlClash revision above. The FlClash license in the table covers project code. Individual datasets retain their own terms.

| 内容 / Contents | 位置 / Location |
| --- | --- |
| Go 和 Flutter 依赖版本 / Dependency versions | `go.mod`, `go.sum`, `client/pubspec.lock` |
| Windows、Linux 及源码包 / Windows, Linux and source archives | `LICENSE`, `NOTICE.md`, `LICENSES/` |
| HarmonyOS HAP | `resources/rawfile/licenses/` |
| Android APK | `assets/licenses/` |
| Flutter 依赖声明 / Flutter dependency notices | `flutter_assets/NOTICES.Z` |

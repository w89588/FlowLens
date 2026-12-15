# 参与 FlowLens 开发

[中文首页](README.md) · [English](#english) · [Issues](https://github.com/w89588/FlowLens/issues) · [Pull requests](https://github.com/w89588/FlowLens/pulls)

## 反馈问题

先搜索已有 Issue。新报告请说明 FlowLens 版本、操作系统、安装方式、使用的网络入口，以及能复现问题的最短步骤。写明期望结果和实际结果。涉及界面时可附脱敏截图。

请用示例域名和虚构数据复现。不要上传订阅地址、配置库、证书、密钥、MCP 令牌、配对码或原始抓包记录。涉及尚未修复的安全问题时，请先向维护者询问私下沟通方式，公开内容只保留不敏感的概要。

## 准备环境

建议从自己的 Fork 创建分支。从仓库根目录运行[构建命令](README.md#从源码构建)。发布前同步 `client/pubspec.yaml`、`engine/version.go` 和 `harmony/AppScope/app.json5` 的应用版本和构建号。Windows 打包集成测试会启动独立内核，请先退出正在运行的 FlowLens，避免单实例冲突。

| 目标 | 工具 |
| --- | --- |
| 共用 | Git、Go 1.27.3、PowerShell 7。Windows、Linux 和 Android 还需要 Flutter 3.50.1 |
| Linux x64 | Ubuntu 22.04、clang、CMake、Ninja、pkg-config、libgtk-3-dev、libstdc++-12-dev、OpenGL 和中文字体 |
| HarmonyOS arm64 / x86_64 | Windows x64 上的 DevEco Studio 26.0.0，内含 API 26 SDK、JBR、Node、ohpm、hvigor 和原生编译器 |
| Windows x64 | Visual Studio 2022「使用 C++ 的桌面开发」、CMake。制作安装程序需 Inno Setup 6.5+ |
| Android arm64 | JDK 17、Android SDK Platform 36 和 37、Build Tools 36.0.0 和 37.0.0、NDK 28.2.13676358。设置 `JAVA_HOME` 和 `ANDROID_HOME` |

修改上游代码时，请更新 `patches/` 中的补丁并核对 `scripts/dependencies.ps1` 固定的版本。`.upstream/` 和 `.sources/` 是构建时生成的本地检出目录。更改依赖或引入资源时请同步更新[第三方声明](NOTICE.md)。

## 提交改动

- 每个 Pull Request 聚焦一个问题，目标分支为 `master`。说明变更原因、影响的平台、验证结果和未覆盖的场景。
- 修复缺陷时附回归测试。界面改动请检查桌面和窄屏布局，文档改动请同步中英文 README。
- 检查 `git diff --cached`，排除本机配置、调试数据和构建文件。仅提交有权按[项目许可证](LICENSE)分享的内容。

[本地测试命令](#local-checks)

## English

### Reporting issues

Search existing issues first. Include the FlowLens version, operating system, package type, proxy or TUN mode, minimal reproduction steps, and expected and actual results. Redact screenshots before sharing.

Use example domains and synthetic data. Keep subscription URLs, profile stores, certificates, keys, MCP tokens, pairing codes and raw captures out of public reports. For an unresolved security issue, share only a non-sensitive summary and ask the maintainer for a private contact channel.

### Development environment

Create a branch in your fork. Run the [build commands](README_EN.md#build-from-source) from the repository root. Keep the app version and build number in sync across Flutter, Go and the HarmonyOS app manifest. Exit any running copy of FlowLens before a Windows build so the integration test can start its own instance of the engine.

| Target | Tools |
| --- | --- |
| Common | Git, Go 1.27.3 and PowerShell 7. Flutter 3.50.1 is also required for Windows, Linux and Android. |
| Linux x64 | Ubuntu 22.04, clang, CMake, Ninja, pkg-config, libgtk-3-dev, libstdc++-12-dev, OpenGL and Chinese fonts |
| HarmonyOS arm64 / x86_64 | DevEco Studio 26.0.0 on Windows x64 with the API 26 SDK, JBR, Node, ohpm, hvigor and native compiler |
| Windows x64 | Visual Studio 2022 with Desktop development with C++, CMake and, for the installer, Inno Setup 6.5+ |
| Android arm64 | JDK 17, Android SDK Platforms 36 and 37, Build Tools 36.0.0 and 37.0.0, and NDK 28.2.13676358. Set `JAVA_HOME` and `ANDROID_HOME`. |

Maintain upstream changes as patches in `patches/` against the revisions in `scripts/dependencies.ps1`. The build creates local checkouts in `.upstream/` and `.sources/`. Update the [third-party notices](NOTICE.md) when changing dependencies or adding assets.

### Pull requests

- Target `master` and keep each pull request focused on one problem. Describe the reason for the change, affected platforms, checks performed and remaining gaps.
- Add a regression test for bug fixes. Check desktop and narrow layouts for UI changes. Keep the Chinese and English READMEs in sync.
- Review `git diff --cached` for local settings, debug data and build artifacts. Submit only material you can share under the [project license](LICENSE).

## Local checks

在仓库根目录运行。首次准备需要联网。下面的快速检查不包含打包后的集成测试。

Run these checks from the repository root. The initial setup requires network access. Use the full build to test the packaged Windows engine.

```powershell
./scripts/prepare.ps1
. ./scripts/env.ps1
go vet -mod=readonly -tags=with_gvisor ./...
go test -mod=readonly -tags=with_gvisor -count=1 -timeout=120s ./...
Push-Location client
flutter pub get
flutter analyze --no-pub
flutter test --no-pub
Pop-Location
```

### Linux x64

运行 `bash scripts/build-linux.sh`，脚本准备上游代码、检查 Go、执行 Flutter 测试、构建 GTK 桌面程序并验证打包内核。若单独构建内核，先在 Linux 执行配套的 Go 测试，再传入 `--core /absolute/path/to/flowlens-core`。解压 tar.gz，在普通用户会话启动主窗口和独立抓包窗口，关闭主窗口后检查内核是否退出。

Run `bash scripts/build-linux.sh` to prepare the pinned dependencies, check Go, run the Flutter tests, build GTK and exercise the packaged engine. For a split build, run the corresponding Go tests on Linux first, then pass `--core /absolute/path/to/flowlens-core`. Extract the tarball, open the dashboard and separate capture window as a regular user, then exit and check that the worker terminates.

### HarmonyOS

```powershell
pwsh -NoProfile -File scripts/build-harmony.ps1 -DevEco "D:\DevEco Studio"
```

首次构建会下载 [CPF Flutter](https://gitcode.com/CPF-Flutter/flutter_flutter/tree/3.41.9+ohos-1.0.4) 的 `3.41.9+ohos-1.0.4`，校验提交 `4496580ac8668b23e2dfbd0b732c889f818e6e05`。可用 `-FlutterOhos` 指向相同版本。脚本在 `build/oh-ui-*` 中使用原始 `client/lib`、鸿蒙依赖锁和 Material 接口适配层生成 Flutter AOT，按架构配套 flutter.har。首次联网准备后可加 `-Offline`。在该临时 UI 工程中用同一套鸿蒙 Flutter 运行 `flutter test --no-pub`。

脚本在 `.tools/` 内单独准备 Go 1.27.3 副本，应用 `patches/ohos-go.patch` 后编译动态库。构建使用独立缓存和 `build/hap-*` 工程，不修改系统 Go 或使用本地签名。可用 `-Abi x86_64` 或 `-Abi arm64-v8a` 单独构建。升级 Go 时需重新审查线程本地存储和运行时初始化补丁。

在 API 24 的专用 x86_64 模拟器安装 `dist/` 中的模拟器 HAP。按 `harmony/AppScope/app.json5` 的 bundleName 启动 `EntryAbility`，新增并应用直连示例，重启后核对配置。启动本机代理，用自己的测试应用发送 HTTP 请求，核对最近连接。指定测试主机并确认抓包，再次发送请求，检查会话、关闭抓包并停止代理。ARM64 真机测试需单独签名，不将证书、Profile 或私钥提交到仓库。

使用 HDC 配对后验证同一个码只能用一次，电脑无法管理订阅、备份和更新。公开包不申请受限包名权限。仅在签名 Profile 已获得相应授权的情况下，使用 `-PrivilegedBundleInfo` 构建单独的受限权限测试包。该包不进入公开发布清单。

在支持系统 VPN 授权的真机上验证拒绝、允许、关闭、系统撤销、切网和后台恢复。检查 IPv4、IPv6、排除网段、DNS 选项和应用归属。系统不返回身份时不得用历史包名代替。缺少授权弹窗的模拟器只能验证超时清理和手动代理，不能据此认定真机 VPN 可用。使用自有测试应用验证用户 CA 安装、指纹、HTTPS 白名单和移除后的恢复。

The first build downloads CPF Flutter `3.41.9+ohos-1.0.4`. Use `-FlutterOhos` for a pinned local checkout and `-Offline` after populating caches. The script stages the Android client's Dart sources with the HarmonyOS dependency lock and Material adapter. Run the same Flutter toolchain in the generated UI directory for widget tests.

The script patches a separate Go 1.27.3 tree under `.tools/`, uses an isolated cache and creates unsigned HAPs in independent `build/hap-*` projects. Pass `-Abi x86_64` or `-Abi arm64-v8a` to build one ABI. Review the dynamic TLS and runtime initialization changes in `patches/ohos-go.patch` when upgrading Go.

Install the emulator HAP on a dedicated API 24 x86_64 emulator. Launch `EntryAbility` with the bundleName from `harmony/AppScope/app.json5`, apply the direct example and restart to verify persistence. Start the proxy, send a test request through it, verify recent connections and explicitly select your test host for capture. Repeat the request, inspect the session and stop capture and proxying. Sign separately for physical devices. Keep private keys, profiles and signing files out of Git.

Test HDC pairing, one-use codes and remote access restrictions. Only use `-PrivilegedBundleInfo` with an approved profile for that restricted permission. The resulting package stays outside public releases. On a physical device test VPN approval and revocation, route exclusions, DNS, network changes, background use, package attribution and CA trust. An emulator without the system approval dialog only exercises the timeout path.

### Android arm64

准备好上述依赖后，可在单独的 PowerShell 窗口中交叉编译内核测试。此步骤仅验证编译，运行测试仍需 Android 设备或模拟器。

After setup, run the following in a separate PowerShell session to cross-compile the engine tests. Executing the resulting binary requires an Android device or emulator.

```powershell
. ./scripts/env.ps1
$env:GOOS = 'android'
$env:GOARCH = 'arm64'
$env:CGO_ENABLED = '1'
$env:CC = "$env:ANDROID_HOME\ndk\28.2.13676358\toolchains\llvm\prebuilt\windows-x86_64\bin\aarch64-linux-android29-clang.cmd"
go test -c -mod=readonly -tags=with_gvisor -o engine-android-arm64.test ./engine
```

## fnOS

飞牛 x86-64 版运行独立 Go 服务，使用[统一网关](https://developer.fnnas.com/docs/core-concepts/gateway-registration/)和应用专属账号，无需 Docker 或 GTK。管理员从飞牛桌面打开与 Windows 共用的 Flutter 工作台。支持仪表盘、节点、配置库、订阅、规则与 DNS、拓扑、流量统计、健康检查、抓包、HTTPS 调试、断点、重放、插件、设备联动和 MCP。工作台、CanvasKit 和中文字体随包安装。

在 Linux x86-64 上准备本项目的 Go、Flutter（含 Web SDK）、PowerShell 和上游依赖构建环境，另需 Python 3、curl 和[官方 fnpack](https://developer.fnnas.com/docs/cli/fnpack/)（实测 1.3.4）。将 fnpack 加入 PATH 或用 FNPACK 指定路径。首次构建会从 Google Fonts 下载 Noto Sans SC 与 OFL 许可证并核对 SHA-256。请在干净的源码目录以普通用户执行以下命令。

```bash
python3 -m pip install fonttools==4.59.1
bash scripts/build-fnos.sh
bash scripts/fnos/test.sh dist/FlowLens-*-fnos-x64-unsigned.fpk
```

构建时用 FontTools 保留界面用字和 GB2312 字符，部分生僻字可能无法显示。工作台脚本、渲染引擎和字体支持 gzip 并按版本缓存。入口和管理接口不缓存。修改静态资源后请更新版本号，或在本地测试时禁用浏览器缓存。

本地包及独立 SHA-256 文件输出到 dist，未签名包仅供本地测试，不随 GitHub Release 分发。已按[飞牛签名流程](https://developer.fnnas.com/docs/quick-started/app-signing/)导入开发者证书时，可使用 `FNOS_SIGN=1 bash scripts/build-fnos.sh` 生成签名包。

测试时在支持统一网关的飞牛系统中打开「应用中心 → 手动安装」，选择 FPK 并启动应用。从桌面打开 FlowLens，可先导入可信配置，再启动代理。默认仅监听本机，其他设备需要勾选「允许局域网连接」，使用 NAS 地址及页面所示端口。代理本身无需密码，请限制在可信网络。可在设置中开启「记住代理运行状态」。升级旧版时先备份配置，使用应用中心覆盖升级，避免卸载时删除数据。升级后重新打开应用窗口。

| Windows 功能 | 飞牛使用方法及限制 |
| --- | --- |
| 系统代理 | 在设置中复制 NAS 本机代理环境变量，配置给目标程序。无法更改访问浏览器所在电脑的系统代理。 |
| TUN 服务、临时授权 | 使用 root 生命周期脚本，启动时给 root 管理的内核授予 CAP_NET_ADMIN，再用 setpriv 切换到 flowlens 用户。要求宿主机支持文件能力、setcap 和 /dev/net/tun。 |
| 开机启动、托盘、快捷键 | 使用应用中心管理服务，关闭页面后服务继续运行。Ctrl+K 等快捷键在页面内生效。抓包工作台在应用内打开。 |
| 数据目录和更新 | 数据由飞牛应用中心管理，支持加密备份与恢复。通过应用中心手动升级 FPK。 |
| 证书与文件 | 使用浏览器选择文件和下载，公开 CA 需在授权测试设备上手动安装。建议通过 HTTPS 访问飞牛，以便浏览器允许剪贴板等能力。 |
| 手机配对 | 扫码时手机与 NAS 在同一私网。USB 设备接入 NAS，需要 NAS 安装 adb 或 hdc，应用账号能访问设备且手机已授权。 |
| MCP | 仅监听 NAS 本机，管理页生成的 127.0.0.1 地址供 NAS 上的 MCP 客户端使用。 |

测试脚本会在临时目录中展开本地构建包，用回环请求验证网关鉴权、配置持久化、代理转发、抓包记录、实时事件、MCP 开关及重启恢复。它不会安装到飞牛或开启 TUN。

飞牛 TUN 每次启动合并用户排除项、私网和直连网段，绕过 NodeBabyLink 入站、root 和 FlowLens 账户的流量及源端口 22、5666、5667 的管理响应。此策略也让其他 root 服务直连。节点小宝使用其他账户或接口时请先核对路由。远程启用前请准备备用管理通道。升级沿用原有代理恢复设置。

For local testing on x86-64 fnOS with Unified Gateway, install fnpack 1.3.4, Python 3 and curl alongside Flutter Web and the Go build prerequisites. Run the commands above and manually install the unsigned FPK in App Center. Open FlowLens as an administrator, import trusted Clash YAML and start the proxy. LAN access is unauthenticated and opt-in. Enable state restoration in Settings if needed. Root lifecycle scripts grant CAP_NET_ADMIN to the root-owned core before launching it as flowlens. TUN bypasses LAN routes, NodeBabyLink ingress, root and app traffic, and management replies. App Center manages startup and storage. System proxy settings, Windows drivers and tray integration remain host-specific. USB tools and MCP clients run on the NAS.

## 发布正式版并同步 Scoop

在 master 和注释标签已推送、七个包及 SHA256SUMS.txt 已上传到 GitHub 草稿后，统一用以下命令公开正式版。需要 Python 3.11+、curl 和已登录的 gh，账号应能写入 FlowLens 和私有 scoop-bucket。

```powershell
. ./scripts/version.ps1
python -B scripts/publish.py "v$((Get-FlowLensVersion).Version)"
```

脚本核对 dist 与草稿附件，发布后从公开地址验证 Windows 便携包，更新 w89588/scoop-bucket 的 main 分支并回读 bucket/flowlens.json。出现 Verified Scoop 才算同步成功。失败时保留 dist，排除报错原因后重跑同一命令。已公开的最新正式版会跳过发布步骤，清单一致时不会重复提交。手动在网页发布会绕过本地脚本，需要执行同一命令补同步。

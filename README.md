<p align="center">
  <img src="docs/images/logo.png" width="84" height="84" alt="FlowLens">
</p>

<h1 align="center">流镜 FlowLens</h1>

<p align="center">面向 Windows、Linux、Android 和 HarmonyOS 的开源代理分流与网络调试工具</p>

<p align="center">
  <strong>简体中文</strong> · <a href="README_EN.md">English</a>
</p>

<p align="center">
  <a href="https://github.com/w89588/FlowLens/releases/latest"><img src="https://img.shields.io/github/v/release/w89588/FlowLens?style=flat-square" alt="最新版本"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/w89588/FlowLens?style=flat-square" alt="GNU GPL v3"></a>
  <a href="#星标轨迹"><img src="https://img.shields.io/github/stars/w89588/FlowLens?style=flat-square" alt="GitHub 星标数"></a>
</p>

<p align="center">
  <a href="https://w89588.github.io/FlowLens/"><strong>项目主页</strong></a> ·
  <a href="https://github.com/w89588/FlowLens/releases/latest"><strong>下载最新版</strong></a> ·
  <a href="#软件截图">软件截图</a> ·
  <a href="#使用说明">使用说明</a> ·
  <a href="#开发接入">开发接入</a> ·
  <a href="#协作者清单">协作者清单</a> ·
  <a href="#星标轨迹">星标轨迹</a>
</p>

**一条请求走了哪条规则，最后从哪个节点发出？** FlowLens 把 Mihomo 的分流结果和抓包工作台的会话关联起来。你可以先在仪表盘核对连接路径，再按需查看自己应用的 HTTP 请求、响应和各阶段耗时。

- **配置分流**　按域名、进程或 Android 包名选择出口。应用规则前可以对比草稿与当前配置，试运行超时后自动回退。
- **排查网络**　展开策略组查看实际路径，按应用、域名或节点统计流量，对照 DNS、延迟和可用率定位问题。
- **调试接口**　按范围抓包，比较会话，设置断点或 Mock 响应。支持 WebSocket、SSE、gRPC 消息查看和 HAR 导入导出。
- **跨设备协作**　Android 手机可独立运行，也可以通过局域网或 USB 与电脑配对，在电脑上查看手机会话。

## 软件截图

| 仪表盘 · 入口开关、实时速率与最近连接 | 抓包工作台 · 应用、命中规则与实际出口 |
| :---: | :---: |
| [![浅色仪表盘](docs/images/dashboard.png)](docs/images/dashboard.png) | [![深色抓包工作台](docs/images/capture.png)](docs/images/capture.png) |

<details>
<summary>展开查看窄屏界面 · 策略拓扑、流量统计与节点健康</summary>

| 策略拓扑 | 流量统计 | 节点健康 |
| :---: | :---: | :---: |
| [![嵌套策略组的选中路径](docs/images/topology.png)](docs/images/topology.png) | [![按应用查看每日流量](docs/images/traffic.png)](docs/images/traffic.png) | [![节点延迟和可用率趋势](docs/images/health.png)](docs/images/health.png) |

</details>

截图由客户端使用模拟数据渲染。点击图片可查看原图。

## 下载与安装

在 [GitHub Releases](https://github.com/w89588/FlowLens/releases/latest) 的 **Assets** 中按文件名末尾选择安装包。各版本均内置网络内核。

| 平台 | 文件名末尾 | 安装方式 |
| --- | --- | --- |
| Windows x64 安装版 | `-windows-x64-setup.exe` | 运行安装向导。需要以普通用户身份启用 TUN 时，可选装系统服务。 |
| Windows x64 便携版 | `-windows-x64.zip` | 完整解压后运行 `FlowLens.exe`。普通权限启动，开启或恢复 TUN 时确认 Windows 管理员授权，无需安装服务。 |
| Android 10+ · arm64 | `-android-arm64-test.apk` | 在设备上安装 APK，首次开启 TUN 时确认系统 VPN 授权。 |
| Linux x64 桌面 | `-linux-x64.tar.gz` | 在带 GTK 3 的桌面环境完整解压，在解压目录运行 `./flowlens`。 |
| 飞牛 fnOS x86-64 | 本地构建 [未签名 FPK](CONTRIBUTING.md#fnos) | 需要支持统一网关的 fnOS，管理员在应用中心手动安装测试。使用与桌面版共用的 Flutter 工作台，平台权限和差异见构建说明。 |
| HarmonyOS 5.0+ · arm64 | `-harmonyos-arm64-unsigned.hap` | 真机开发包，使用匹配包名和设备的调试证书与 Profile 签名后安装。 |
| HarmonyOS · x64 模拟器 | `-harmonyos-x64-emulator.hap` | 在 DevEco Studio 的 x86_64 模拟器安装未签名调试包。 |
| 源码 | `-source.zip` | 包含项目源码、上游版本信息、补丁和构建脚本。 |

Windows 包尚未做正式代码签名，Android 测试包使用开发签名。请用同一版本的 `SHA256SUMS.txt` 核对下载文件。升级前建议导出加密配置库。Windows 用户先关闭 TUN 并退出旧版，旧版便携包请手动下载并完整解压到新目录。

**Windows TUN**　使用后台服务的用户请用安装版升级，保留勾选 TUN 服务。关闭分流配置「网络」中的 IPv6（顶层 `ipv6: false`）后，TUN 下次启动时仅接管 IPv4。若物理网络支持 IPv6，IPv6 流量可能经系统原有路由直连。`dns.ipv6` 仅控制 DNS 的 IPv6 解析。修改配置时 FlowLens 会保留现有连接，需等到方便中断网络时再重新开启 TUN。

**便携版和 Scoop**　完整保留同一版本的 `FlowLens.exe`、`flowlens-core.exe`、`flowlens-tun.exe` 和运行库。在主窗口的「网络入口」选择「虚拟网卡 TUN」。Windows 将为临时网卡程序申请授权。取消会保留当前代理。关闭 TUN 或退出程序会释放网卡，最小化到托盘会继续运行。启用「记住代理运行状态」且退出前 TUN 仍在运行时，下次启动会主动申请一次管理员授权，确认后自动恢复 TUN。若启动时断网，首次恢复网络入口时再申请。取消后不会循环弹窗，可点「重试」。如需免弹窗恢复，请使用安装版并启用 TUN 服务。严格路由仍需要以管理员身份启动整个应用。

### Windows 数据目录

在「设置 → 备份与维护 → 数据目录」查看当前路径。先导出加密备份，再选择「复制到空目录并切换」或「使用已有数据」。从托盘退出并重新启动后生效。旧目录会保留，已有数据不会合并。切换前可在同一页面取消。

- 安装版和普通 ZIP 默认使用 `%APPDATA%\FlowLens`。个人 Scoop 新装默认使用 `<Scoop 根目录>\persist\flowlens\userdata`。已有 Windows 数据会继续使用，点「填入 Scoop 持久化目录」即可选择迁移。通过 `scoop update flowlens` 更新。全局安装沿用每个 Windows 用户自己的目录。
- Scoop 用户在「设置 → 网络入口」开启「开机自启」后，Windows 登录时会从 `apps\flowlens\current\FlowLens.exe` 启动。升级后首次打开新版会自动修正仍指向同一次 Scoop 安装中旧版本目录的启动项。已关闭的自启不会被打开。
- 手动更改时，程序只将路径选择记录在 `%APPDATA%\FlowLens-location.json`，个人 Scoop 版则记录在 `persist\flowlens\location.json`。启动时可用 `FLOWLENS_DATA_DIR` 指定绝对路径，优先于以上设置，直接使用该目录，不自动复制数据或追加子目录。
- 目录包含配置、证书私钥、插件、流量统计和更新包。开启会话存档后，加密记录保存在 `http-history`。最近 200 条操作日志只在内存中。导出文件由用户自行保存。请选择自己独享的本地目录，不要使用 Scoop 的版本目录。配置受 Windows 账户保护，换电脑请用加密备份导入。

**Android 升级**　若旧版在系统安装器打开前误报「签名不一致」，请用浏览器从 [GitHub 发布页](https://github.com/w89588/FlowLens/releases/latest) 下载 ARM64 APK，核对后直接覆盖安装。若系统也提示签名冲突，请停止安装并核对来源，保留原应用和数据。

从 0.18.2 起，「检查更新」会显示应用内保存的安装包数量和大小。「另存到下载目录」会将校验通过的更新包复制到手机的「下载」文件夹。「删除安装包」仅清理应用内的更新包，保留另存的副本和配置。

**0.19.0 升级**　首次启动会把旧版配置目录迁移到 FlowLens，新旧目录都存在时优先使用 FlowLens，原目录保留，不自动合并。新版仍能导入旧备份。旧版便携客户端不识别新的内核文件名，请直接下载完整 ZIP。Android 与 HarmonyOS 保留应用标识以便覆盖升级。

### USB 设备联动

1. 在手机系统中打开 USB 调试，只授权自己的电脑。打开手机上的「设备联动」，点击「开启 USB 联动」。
2. 电脑打开「设备联动」，选择「Android 配对」或「HarmonyOS 配对」，输入手机显示的完整配对码。连接多台设备时填写目标序列号或 HDC 连接标识。
3. FlowLens 会查找本机调试工具。若未找到，可用路径旁的文件夹按钮选择 [Android SDK Platform-Tools](https://developer.android.com/tools/releases/platform-tools) 中的 adb.exe，或 DevEco Studio SDK 中的 hdc.exe。Linux 对应文件为 adb、hdc。也可将完整的 platform-tools 文件夹放在 FlowLens 主程序旁。安装包不含第三方调试工具。
4. 配对码限用一次。电脑断开时会移除本次端口转发，手机可随时关闭联动。没有调试工具时可用同一局域网扫码配对。

### Linux 和 HarmonyOS 首次使用

两个平台均可在首页启动本机代理。在需要调试的应用里设置 HTTP 或 SOCKS5 代理 `127.0.0.1:17891`，端口以首页为准。测试完成后清除测试应用的代理设置，再停止代理。

- **Linux**　建议使用 Ubuntu 22.04 或更新的 x64 桌面，需 GTK 3、OpenGL 与中文字体。可使用配置库、策略组、实时连接、独立抓包窗口和 HAR 导入导出。HTTPS 调试请手动导出公开证书并在目标应用配置信任。系统代理、开机启动、网络场景和 MCP 暂不可用。TUN 需 `/dev/net/tun` 和内核进程的 `CAP_NET_ADMIN` 权限，程序不会自动提权。更新请完整解压到新目录。
- **HarmonyOS**　与 Android 共用配置库、订阅、节点、分流、拓扑和抓包工作台。启动代理后选择抓包范围。HTTPS 调试需要额外确认，测试应用需信任对应 CA。无法打开安装窗口时可导出公开证书。
- **鸿蒙 VPN**　TUN 需系统授权。部分模拟器缺少授权窗口，可使用手动代理。API 23 起尝试查询连接 UID，解析包名另需受限权限。公开包未申请此权限，UID 或未知身份不能用于按包名分流和信任判断。网络场景按网关识别，切换配置需手动确认。真机接管和后台持续运行仍需实机验证。
- **鸿蒙升级**　检查更新后可下载、校验并导出 HAP。真机需[调试签名](https://developer.huawei.com/consumer/cn/doc/app/agc-help-debug-overview-0000001955332054/)。请先备份配置，保留原包名和签名身份。首次读取旧密钥时会迁移到 HUKS 保护，迁移后请勿直接降级或卸载。
- **数据**　Linux 使用 `$XDG_CONFIG_HOME/FlowLens`，默认 `~/.config/FlowLens`。Linux 配置密钥依靠系统用户权限隔离，鸿蒙使用应用沙箱和 HUKS。请使用带密码的备份迁移配置，勿共享应用目录。

## 使用说明

### 验证第一条连接

1. **选择配置。** 首次使用可保留默认直连。已有配置时，在「Mihomo 配置 → 概览 → 导入文件」中打开 YAML 或 JSON，点击「校验并保存」和「切换并应用」。也可从「导入订阅」添加可信的 HTTPS 地址。
2. **启动代理。** 点击仪表盘的电源按钮。HTTP 和 SOCKS5 共用本机端口，默认地址为 `127.0.0.1:17891`。若只测试一个程序，把它的代理指向仪表盘显示的实际地址即可。
3. **发起新请求。** 在 Windows PowerShell 中运行下方命令，端口号以仪表盘为准。回到「最近连接」打开 `example.com`，核对命中规则和出口。使用默认直连配置时，出口应为 `DIRECT`。这一步无需抓包或安装证书。

```powershell
curl.exe --proxy http://127.0.0.1:17891 --head https://example.com/
```

Windows 的「系统代理」和「虚拟网卡」可以分别开启。Android 建议用 TUN 识别应用包名。只在可信网络中开启「允许局域网连接」，该设置会在换网和重启后保留。

### 调试自己的应用

1. 在「抓包工作台 → 未抓包 → 指定抓包」填写测试应用或域名。两项都填写时，只有同时匹配的请求才会被记录。点击「开始抓包」后重新发起请求。
2. 在「连接」中核对应用与出口，在「HTTP」中查看可解析的请求和响应。「过滤」只改变列表显示，需要减少采集范围时请调整抓包设置。
3. HTTPS 默认保持加密。如需查看明文，在「HTTPS 调试」中核对本机 CA 指纹，在测试设备上信任该证书并选择「仅白名单」。目标应用也需要信任该 CA，且请求必须同时匹配抓包范围和解密范围。
4. 结束后选择「关闭抓包」，关闭解密并移除不再需要的证书信任。Windows 关闭工作台窗口后，已开启的抓包仍会继续。

> 仅调试自己拥有或已获授权的流量。重放请求可能改变服务端数据。分享 HAR、截图或日志前，请检查正文、Cookie、令牌和订阅地址。

## 开发接入

### 接入本机 MCP（仅 Windows）

Windows 版内置 MCP 服务，可将本机的网络诊断工具接入开发环境。Android 版不包含 MCP 服务或配置入口，手机与电脑配对也无需开启 MCP。

1. 进入「设置 → 调试与隐私 → MCP 客户端配置」，开启「本机 MCP」。服务通过 Streamable HTTP 监听本机回环地址，端口由应用分配。
2. 选择 Codex、Claude Code、Cursor、VS Code 等客户端，点击「复制完整配置」。按页面提示把 `flowlens` 合并到本机配置，保留其他服务。
3. 重连后通过 `tools/list` 查看可用工具，调用 `get_status` 验证连接。可以先让客户端执行「用 FlowLens 查看当前抓包范围，按域名汇总已有会话，不发送新请求」。

在「管理权限」中选择 **只读**、**询问** 或 **完全访问**。默认只读。询问模式可直接查询，写入前会显示工具名、操作和脱敏参数。每次确认仅对当前调用有效，60 秒内未确认会拒绝。完全访问允许所有已连接客户端直接调用全部 40 个工具，包括删除数据、修改插件和发送请求。仅对可信客户端开放。

在「调用历史」中按工具名、状态、时间和参数摘要搜索。最近 300 次调用仅保存在本次内核的内存里。关闭 MCP 会撤销令牌和待确认请求，重新开启时恢复只读。请勿将含令牌的配置提交到仓库。

### 从源码构建

在 Windows x64 上准备 PowerShell 7、Git、Go 1.27.3 和 Flutter 3.50.1。Windows 桌面端需要 Visual Studio 2022 的 C++ 桌面开发工具和 CMake，生成安装包另需 Inno Setup 6.5+。Android 需要 JDK 17、Android SDK 和 NDK，具体版本见[贡献指南](CONTRIBUTING.md)。

```powershell
git clone https://github.com/w89588/FlowLens.git
Set-Location FlowLens
# 按目标平台选择一条命令
pwsh -NoProfile -File scripts/build.ps1 -Target windows
pwsh -NoProfile -File scripts/build.ps1 -Target android
```

在 Linux x64 上运行 `bash scripts/build-linux.sh`。在 Windows x64 上安装 DevEco Studio 26.0.0 并运行 `pwsh -NoProfile -File scripts/build-harmony.ps1 -DevEco "D:\DevEco Studio"`，路径替换为实际安装目录。鸿蒙与 Android 共用客户端源码，系统适配位于 `harmony/`，通过 `cmd/flowlens-ohos/` 连接内核。详见[构建环境和验证方法](CONTRIBUTING.md)。

首次构建会联网获取固定版本的依赖、应用补丁，产物写入 `dist/`。Flutter 界面位于 `client/`，Go 内核位于 `engine/`。Windows 和 Linux 通过 `cmd/flowlens/` 启动内核进程，Android 通过 `mobile/` 将内核编入应用。

## 协作者清单

| 协作者 | 角色 |
| --- | --- |
| <a href="https://github.com/w89588"><img src="https://avatars.githubusercontent.com/u/46213984?v=4&amp;s=80" width="36" height="36" alt="w89588"></a> [@w89588](https://github.com/w89588) | 项目维护者 |

[查看全部贡献者](https://github.com/w89588/FlowLens/graphs/contributors) · [反馈问题](https://github.com/w89588/FlowLens/issues) · [参与开发](CONTRIBUTING.md)

## 开源协议与致谢

FlowLens 项目代码采用 [GNU 通用公共许可证第 3 版（GPLv3）](LICENSE)。再分发时请保留版权和许可声明，发布修改版时标明改动和日期。分发二进制文件时，请依照 GPLv3 提供对应源码。

感谢 [FlClash](https://github.com/concord-net/FlClash)、[Mihomo](https://github.com/MetaCubeX/mihomo)、[Sniffy](https://github.com/mintfog/sniffy) 和 [Flutter](https://github.com/flutter/flutter) 社区。FlowLens 独立维护。各组件及数据文件的来源、使用版本和许可说明见[第三方声明](NOTICE.md)。

## 星标轨迹

<a href="https://www.star-history.com/#w89588/FlowLens&amp;type=date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=w89588/FlowLens&amp;type=date&amp;legend=top-left&amp;theme=dark">
    <img alt="FlowLens 在 GitHub 上的累计星标数随时间变化" src="https://api.star-history.com/svg?repos=w89588/FlowLens&amp;type=date&amp;legend=top-left">
  </picture>
</a>

[打开交互图表](https://www.star-history.com/#w89588/FlowLens&type=date) · [在 GitHub 查看当前星标数](https://github.com/w89588/FlowLens)

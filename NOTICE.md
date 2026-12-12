# FlowLens 第三方组件说明

FlowLens 为独立项目，项目代码按 GPL-3.0 发布。它使用以下上游实现与资源。

| 项目 | 版本或提交 | 许可证和用途 |
| --- | --- | --- |
| [FlClash](https://github.com/concord-net/FlClash/tree/deba70d80d2af509171f9c6465de9d14719f0399) | v0.9.5 | GPL-3.0，沿用其固定的内核版本、移动端绑定工具版本以及 assets/data 下的 GEOIP.dat、GEOIP.metadb、GEOSITE.dat 和 ASN.mmdb 数据快照 |
| [Clash.Meta](https://github.com/chen08209/Clash.Meta/tree/fea29264f541cba170bb8b7dda84697aa1dbcc3b) | fea29264f541cba170bb8b7dda84697aa1dbcc3b | GPL-3.0，采用 FlClash 子模块中的分支。实际仓库以该版本的 .gitmodules 为准 |
| [Sniffy](https://github.com/mintfog/sniffy/tree/8c7b66dcf15513f56bcf58977291f3b399dbf3de) | v1.0.0 | Copyright 2026 The mintfog Authors，Apache-2.0。用于捕获、会话、调试管道、重发与 MCP |
| [gozxing](https://github.com/makiuchi-d/gozxing) | v0.1.1 | MIT，本地识别二维码，许可文本见 LICENSES/gozxing.txt |
| [Inno Setup 简体中文语言文件](https://github.com/jrsoftware/issrc/blob/4b282c674e40ac27464dac3e2e3988dbf3135806/Files/Languages/ChineseSimplified.isl) | 6.5.0+ | 官方译本，维护者 Zhenghan Yang（Kira）。Inno Setup License，见 LICENSES/InnoSetup.txt |
| [Flutter](https://github.com/flutter/flutter) | 3.50.1 | BSD-3-Clause，客户端运行时 |
| [sing-tun](https://github.com/MetaCubeX/sing-tun) | v0.4.29 | TUN 协议栈，Windows 版本包含 Wintun 组件 |

FlowLens 在 2026-12-13 修改了 Mihomo 和 Sniffy。修改内容包括流量交接、原始进程信息传递、出口选择、调试会话与分流结果关联、数据目录、本机 CA 隔离、提供器缓存与失败恢复、本地接口和关闭流程。差异文件在 `patches` 内，保留原作者版权信息。应用界面、生命周期管理与配对服务由 FlowLens 实现。

项目根目录的 LICENSE 以及 LICENSES 目录保存主要许可文本。Flutter 打包的第三方声明在 flutter_assets/NOTICES.Z 中。Go 模块与 Flutter 依赖版本见 go.mod、go.sum 和 client/pubspec.lock。Wintun 预编译组件的条款单独见 LICENSES/Wintun.txt。

源码包提供项目代码、上游提交和可应用补丁。构建会从上游获取固定版本，需联网。应用未获得上述上游的官方背书。

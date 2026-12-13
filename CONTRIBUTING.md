# 参与 FlowLens 开发

[中文首页](README.md) · [English](#english) · [Issues](https://github.com/w89588/FlowLens/issues) · [Pull requests](https://github.com/w89588/FlowLens/pulls)

## 反馈问题

先搜索已有 Issue。新报告请说明 FlowLens 版本、操作系统、安装方式、使用的网络入口，以及能复现问题的最短步骤。写明期望结果和实际结果。涉及界面时可附脱敏截图。

请用示例域名和虚构数据复现。不要上传订阅地址、配置库、证书、密钥、MCP 令牌、配对码或原始抓包记录。涉及尚未修复的安全问题时，请先向维护者询问私下沟通方式，公开内容只保留不敏感的概要。

## 准备环境

建议从自己的 Fork 创建分支。在 Windows x64 上使用 PowerShell 7，从仓库根目录运行[构建命令](README.md#从源码构建)。构建脚本自动检查版本、准备上游代码并执行测试。Windows 打包集成测试会启动独立内核，请先退出正在运行的 FlowLens，避免单实例冲突。

| 目标 | 工具 |
| --- | --- |
| 共用 | Git、Go 1.27.3、Flutter 3.50.1 |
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

Create a branch in your fork. Run the [build commands](README_EN.md#build-from-source) from the repository root in PowerShell 7 on Windows x64. The build checks versions, prepares upstream code and runs tests. Exit any running copy of FlowLens before a Windows build so the integration test can start its own instance of the engine.

| Target | Tools |
| --- | --- |
| Both | Git, Go 1.27.3 and Flutter 3.50.1 |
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

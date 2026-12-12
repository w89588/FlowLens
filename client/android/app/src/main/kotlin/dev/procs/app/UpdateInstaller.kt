package dev.procs.app

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodChannel
import java.io.File

// The core has verified the release digest. Independently check that this is
// an upgrade for this app and the same signing identity. Never auto-install.
@Suppress("DEPRECATION")
internal fun Activity.installUpdate(path: String, result: MethodChannel.Result) {
    Thread {
        runCatching {
            val folder = File(filesDir, "Procs/updates")
            val file = File(path)
            require(file.isAbsolute && file.canonicalFile == file && file.parentFile == folder &&
                file.name.matches(Regex("""FlowLens-\d+\.\d+\.\d+-android-arm64(-test)?\.apk""")) &&
                file.isFile) { "仅允许打开应用自己的更新包" }
            val flags = PackageManager.GET_SIGNING_CERTIFICATES
            val candidate = packageManager.getPackageArchiveInfo(path, flags) ?: error("无法读取安装包信息")
            val installed = packageManager.getPackageInfo(packageName, flags)
            require(candidate.packageName == packageName && candidate.longVersionCode > installed.longVersionCode) {
                "包名不符或版本号未升高，已停止更新"
            }
            val expected = installed.signingInfo?.apkContentsSigners?.toSet()
            require(!expected.isNullOrEmpty() && candidate.signingInfo?.apkContentsSigners?.toSet() == expected) {
                "签名不一致，无法覆盖安装"
            }
            FileProvider.getUriForFile(this, "$packageName.updates", file)
        }.onFailure { err ->
            runOnUiThread { result.error("install", err.message ?: "安装包校验失败", null) }
        }.onSuccess { uri ->
            runOnUiThread {
                try {
                    if (!packageManager.canRequestPackageInstalls()) {
                        startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
                        result.success("如需更新，请在系统设置中允许此应用安装，再返回手动点击安装。")
                    } else {
                        startActivity(Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        })
                        result.success("请在系统安装器中确认。")
                    }
                } catch (e: Exception) {
                    result.error("install", "系统无法处理安装请求，请通过发布页手动更新。", null)
                }
            }
        }
    }.start()
}

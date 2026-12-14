package dev.flowlens.app

import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodChannel
import java.io.IOException

// The core has verified the release digest. Independently check that this is
// an upgrade for this app and the same signing identity. Never auto-install.
internal fun MainActivity.installUpdate(
    apkName: String,
    result: MethodChannel.Result,
    requestPermission: Boolean = true,
) {
    Thread {
        runCatching {
            val file = updatePackage(filesDir, apkName)
            packageManager.verifyUpdateApk(packageName, file)
            FileProvider.getUriForFile(this, "$packageName.updates", file)
        }.onFailure { err ->
            val message = when (err) {
                is IOException -> "无法读取应用更新目录，请重新下载"
                is IllegalArgumentException, is IllegalStateException -> err.message ?: "安装包校验失败"
                else -> "安装包校验失败，请通过发布页手动更新"
            }
            runOnUiThread { result.error("install", message, null) }
        }.onSuccess { uri ->
            runOnUiThread {
                try {
                    if (!packageManager.canRequestPackageInstalls()) {
                        if (!requestPermission) {
                            result.error("install", "未允许安装应用，授权后可再次打开系统安装器。", null)
                            return@runOnUiThread
                        }
                        val settings = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName"))
                        requestInstallPermission(settings) {
                            // Recheck the APK and the actual grant, even if Settings returned RESULT_OK.
                            installUpdate(apkName, result, requestPermission = false)
                        }
                        return@runOnUiThread
                    }
                    startActivity(Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(uri, "application/vnd.android.package-archive")
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    })
                    result.success("请在系统安装器中确认。")
                } catch (e: Exception) {
                    result.error("install", "系统无法处理安装请求，请通过发布页手动更新。", null)
                }
            }
        }
    }.start()
}

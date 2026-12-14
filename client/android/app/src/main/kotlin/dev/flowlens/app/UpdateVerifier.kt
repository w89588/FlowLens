package dev.flowlens.app

import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import java.io.File

// Android 10 only collects archive certificates when GET_SIGNATURES is set.
// Request both flags, but compare only current signers, never the legacy
// signatures array (which may contain a past signing certificate).
@Suppress("DEPRECATION")
internal fun PackageManager.verifyUpdateApk(packageName: String, file: File) {
    val flags = PackageManager.GET_SIGNING_CERTIFICATES
    val candidate = requireNotNull(getPackageArchiveInfo(file.path, flags or PackageManager.GET_SIGNATURES)) {
        "无法验证安装包，请重新下载"
    }
    val installed = getPackageInfo(packageName, flags)
    require(candidate.packageName == packageName && candidate.longVersionCode > installed.longVersionCode) {
        "包名不符或版本号未升高，已停止更新"
    }
    requireSameSigners(installed, candidate)
}

internal fun requireSameSigners(installed: PackageInfo, candidate: PackageInfo) {
    val expected = installed.signingInfo?.apkContentsSigners
    val actual = candidate.signingInfo?.apkContentsSigners
    require(!expected.isNullOrEmpty() && !actual.isNullOrEmpty()) {
        "无法读取签名证书，已停止更新。请通过 GitHub 发布页手动下载并由系统验证。"
    }
    require(expected.toSet() == actual.toSet()) {
        "签名不一致，无法覆盖安装。请核对安装包来源。"
    }
}

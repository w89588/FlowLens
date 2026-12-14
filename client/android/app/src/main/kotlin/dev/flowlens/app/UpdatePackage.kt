package dev.flowlens.app

import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS

private val releaseApk = Regex("""FlowLens-[0-9]+\.[0-9]+\.[0-9]+-android-arm64(-test)?\.apk""")

internal fun updatePackage(filesDir: File, apkName: String): File {
    require(releaseApk.matches(apkName)) { "更新包文件名无效，请重新检查更新" }

    // Android may expose an alias for the app's filesDir. Trust that root only,
    // and never follow links inside it, including either directory component.
    val home = File(filesDir.canonicalFile, "FlowLens")
    val updates = File(home, "updates")
    val file = File(updates, apkName)
    require(Files.isDirectory(home.toPath(), NOFOLLOW_LINKS) &&
        Files.isDirectory(updates.toPath(), NOFOLLOW_LINKS) &&
        Files.isRegularFile(file.toPath(), NOFOLLOW_LINKS)) {
        "应用内更新包不存在或路径异常，请重新下载"
    }
    return file
}

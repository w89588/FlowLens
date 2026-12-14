package dev.flowlens.app

import android.content.ContentResolver
import android.content.ContentValues
import android.content.Context
import android.os.Environment
import android.provider.MediaStore
import android.provider.MediaStore.MediaColumns
import java.io.OutputStream
import java.security.DigestInputStream
import java.security.MessageDigest

internal fun Context.saveUpdate(name: String, digest: String): String {
    val file = updatePackage(filesDir, name)
    packageManager.verifyUpdateApk(packageName, file)
    return contentResolver.writeDownload(name, "application/vnd.android.package-archive") { output ->
        // Stream the APK without passing its contents over the Flutter channel.
        val hash = MessageDigest.getInstance("SHA-256")
        DigestInputStream(file.inputStream(), hash).use { it.copyTo(output, 65536) }
        require(hash.digest().toHexString() == digest) { "安装包校验失败，请重新下载" }
    }
}

internal fun ContentResolver.writeDownload(
    name: String,
    mime: String,
    write: (OutputStream) -> Unit,
): String {
    val metadata = ContentValues().apply {
        put(MediaColumns.DISPLAY_NAME, name)
        put(MediaColumns.MIME_TYPE, mime)
        put(MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
        put(MediaColumns.IS_PENDING, 1)
    }
    val uri = insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, metadata) ?: error("无法创建文件")
    try {
        (openOutputStream(uri) ?: error("无法写入文件")).use(write)
        val done = ContentValues().apply { put(MediaColumns.IS_PENDING, 0) }
        check(update(uri, done, null, null) == 1)
    } catch (e: Exception) {
        runCatching { delete(uri, null, null) }
        throw e
    }
    // MediaStore chooses a new display name when a file already exists.
    val savedName = runCatching {
        query(uri, arrayOf(MediaColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
    }.getOrNull()
    return "下载/${savedName ?: name}"
}

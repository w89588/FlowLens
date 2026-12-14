package dev.flowlens.app

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.InetAddresses
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.Build
import android.os.Process
import android.content.pm.PackageManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import mobile.Mobile
import mobile.Owner
import java.net.InetSocketAddress

class MainActivity : FlutterActivity() {
    private var archive: MethodChannel.Result? = null
    private var inputSizeMiB = 20
    private var profileInput = false
    private var waiting: MethodChannel.Result? = null
    private var localPermission: MethodChannel.Result? = null
    private var installPermission: (() -> Unit)? = null
    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, "dev.flowlens/core").setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    val app = applicationContext
                    Thread {
                        runCatching { Mobile.start(app.filesDir.absolutePath, Owners(app)).also { UnderlayWatch.install(app) } }
                            .onSuccess { runOnUiThread { result.success(it) } }
                            .onFailure { runOnUiThread { result.error("core",it.message,null) } }
                    }.start()
                }
                "lan" -> {
                    val permission = "android.permission.ACCESS_LOCAL_NETWORK"
                    if (Build.VERSION.SDK_INT < 37 || checkSelfPermission(permission)==PackageManager.PERMISSION_GRANTED)
                        result.success(true)
                    else if (localPermission!=null) result.error("lan","正在申请局域网权限",null)
                    else {localPermission=result;requestPermissions(arrayOf(permission),38)}
                }
                "vpn" -> {
                    if (call.arguments==false) {
                        waiting?.success(false)
                        waiting=null
                        requestTunnel(false,result)
                    } else if(waiting!=null) result.error("vpn","正在等待授权",null)
                    else {
                        val consent = VpnService.prepare(this)
                        if (consent==null) requestTunnel(true,result)
                        else { waiting=result;startActivityForResult(consent,37) }
                    }
                }
                "caStatus", "installCA" -> {
                    val der = call.argument<ByteArray>("der")
                    if (der == null) result.error("ca", "缺少当前根证书", null)
                    else DebugRoot.handle(this, der, call.method == "installCA", result)
                }
                "openArchive", "openPem", "openBackup", "openProfile" -> {
                    if (archive != null) result.error("open","正在选择文件",null)
                    else {
                        archive = result
                        profileInput = call.method == "openProfile"
                        inputSizeMiB = when(call.method) { "openPem" -> 2; "openBackup" -> 64; "openProfile" -> 8; else -> 20 }
                        val pick = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                        }
                        try { startActivityForResult(pick,39) }
                        catch(e: Exception) { archive=null; result.error("open",if(profileInput) "无法打开系统文件选择器" else e.message,null) }
                    }
                }
                "openReleasePage" -> runCatching {
                    startActivity(Intent(Intent.ACTION_VIEW, android.net.Uri.parse("https://github.com/w89588/FlowLens/releases/latest")))
                    result.success(null)
                }.onFailure { result.error("page", "无法打开浏览器", null) }
                "installUpdate" -> installUpdate(call.argument<String>("apkName").orEmpty(), result)
                "saveUpdate" -> {
                    val name = call.argument<String>("apkName").orEmpty()
                    val digest = call.argument<String>("sha256").orEmpty()
                    exports.execute {
                        runCatching { saveUpdate(name, digest) }
                            .onSuccess { path -> runOnUiThread { result.success("已另存到 $path") } }
                            .onFailure { error ->
                                val message = if (error is IllegalArgumentException) error.message
                                    else "另存失败，请检查安装包和下载目录的剩余空间"
                                runOnUiThread { result.error("save", message, null) }
                            }
                    }
                }
                "save" -> {
                    val bytes = call.argument<ByteArray>("data")!!
                    val name = call.argument<String>("name")!!
                    val mime = when {
                        name.endsWith(".crt") -> "application/x-x509-ca-cert"
                        name.endsWith(".flowlens") || name.endsWith(".procs") -> "application/octet-stream"
                        else -> "application/json"
                    }
                    exports.execute {
                        runCatching {
                            try {
                                contentResolver.writeDownload(name, mime) { it.write(bytes) }
                            } finally { bytes.fill(0) }
                        }.onSuccess { path -> runOnUiThread { result.success(path) } }
                         .onFailure { runOnUiThread { result.error("save","导出失败，请检查剩余空间和下载目录",null) } }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
    override fun onResume() {
        super.onResume()
        UnderlayWatch.resume()
    }
    companion object {
        private val exports=java.util.concurrent.Executors.newSingleThreadExecutor()
    }
    private fun requestTunnel(on:Boolean,r:MethodChannel.Result) {
        val main=android.os.Handler(android.os.Looper.getMainLooper())
        var completed=false
        val timeout=Runnable {
            if(!completed){
                completed=true
                r.error("vpn","VPN 操作尚未确认，请以网络入口实际状态为准",null)
            }
        }
        val reply=object:android.os.ResultReceiver(main) {
            override fun onReceiveResult(code:Int, data:android.os.Bundle?) {
                if(completed)return
                completed=true
                main.removeCallbacks(timeout)
                if(code==Activity.RESULT_OK)r.success(on)
                else r.error("vpn","VPN 未能切换，请检查系统授权和网络入口",null)
            }
        }
        try {
            val request=Intent(this,TunnelService::class.java)
                .setAction(if(on) TunnelService.START else TunnelService.STOP)
                .putExtra(TunnelService.REPLY,reply)
            main.postDelayed(timeout,30000)
            check((if(on)startForegroundService(request) else startService(request))!=null)
        } catch(e:Exception) {
            completed=true
            main.removeCallbacks(timeout)
            r.error("vpn","系统未能启动 VPN 服务，请检查权限",null)
        }
    }
    internal fun requestInstallPermission(intent: Intent, onReturn: () -> Unit) {
        check(installPermission == null)
        startActivityForResult(intent, 40)
        installPermission = onReturn
    }

    override fun onActivityResult(code:Int,status:Int,data:Intent?) {
        super.onActivityResult(code,status,data)
        if (code == 40) {
            val resume = installPermission
            installPermission = null
            resume?.invoke()
            return
        }
        if (code==39) {
            val reply = archive ?: return
            val limitMiB = inputSizeMiB
            val profile = profileInput
            archive = null
            profileInput = false
            val uri = data?.data
            if (status != Activity.RESULT_OK || uri == null) { reply.success(null); return }
            Thread {
                runCatching {
                    // Only consume the document chosen by the user. Do not
                    // resolve a filesystem path or retain the URI permission.
                    val name = if (profile) {
                        require(uri.scheme == "content")
                        val display = contentResolver.query(
                            uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null
                        )?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
                        val leaf = display.orEmpty().substringAfterLast('/').substringAfterLast('\\')
                        if (leaf.substringAfterLast('.', "").lowercase() !in setOf("yaml","yml","json")) {
                            error("profile-type")
                        }
                        leaf
                    } else null
                    val bytes = contentResolver.openInputStream(uri)?.use { input ->
                        val out = java.io.ByteArrayOutputStream()
                        val buf = ByteArray(65536)
                        while(true) {
                            val n = input.read(buf)
                            if(n < 0) break
                            if(out.size() + n > limitMiB * 1024 * 1024) error(if(profile) "profile-size" else "所选文件超过 $limitMiB MiB")
                            out.write(buf,0,n)
                        }
                        out.toByteArray()
                    } ?: error("无法读取文件")
                    if (profile) mapOf("name" to name, "bytes" to bytes) else bytes
                }.onSuccess { runOnUiThread { reply.success(it) } }
                 .onFailure { problem -> runOnUiThread {
                     if (!profile) reply.error("open",problem.message,null)
                     else when (problem.message) {
                         "profile-type" -> reply.error("profile-type","请选择 YAML 或 JSON 配置文件",null)
                         "profile-size" -> reply.error("profile-size","配置文件超过 8 MiB",null)
                         else -> reply.error("open","无法读取所选配置文件",null)
                     }
                 } }
            }.start()
        }
        if(code==37) {
            val reply=waiting?:return
            waiting=null
            if(status==Activity.RESULT_OK) requestTunnel(true,reply) else reply.error("vpn","VPN 未授权",null)
        }
    }
    override fun onRequestPermissionsResult(requestCode:Int,permissions:Array<out String>,results:IntArray) {
        super.onRequestPermissionsResult(requestCode,permissions,results)
        if(requestCode==38){localPermission?.success(results.firstOrNull()==PackageManager.PERMISSION_GRANTED);localPermission=null}
    }
}

class Owners(private val context:Context):Owner{
    // Take a fresh snapshot on selection and again on bind. The active network
    // may be cellular or a VPN even when a local Wi-Fi connection is available.
    @Suppress("DEPRECATION")
    override fun localIPs(lanOnly: Boolean): String = try {
        val cm = context.getSystemService(ConnectivityManager::class.java)
        val networks = listOfNotNull(cm.activeNetwork) + cm.allNetworks
        networks.distinct().flatMap { network ->
            if (lanOnly) {
                val caps = cm.getNetworkCapabilities(network) ?: return@flatMap emptyList()
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) ||
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) ||
                    !(caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                      caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))) {
                    return@flatMap emptyList()
                }
            }
            cm.getLinkProperties(network)?.linkAddresses.orEmpty().mapNotNull { link ->
                val ip = link.address
                if (lanOnly && (ip !is java.net.Inet4Address || !ip.isSiteLocalAddress)) null
                else ip.hostAddress?.substringBefore('%')
            }
        }.distinct().joinToString(" ")
    } catch (_: SecurityException) {
        "denied"
    } catch (_: RuntimeException) {
        "unavailable"
    }

    @Synchronized
    override fun protect(data:ByteArray,seal:Boolean):ByteArray {
        val store=java.security.KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        // Existing non-exportable keys must stay in the original Keystore slot.
        val oldAlias = "dev.procs.app.settings.v1"
        val alias = if (store.containsAlias(oldAlias)) oldAlias else "dev.flowlens.app.settings.v1"
        val key=store.getKey(alias,null) ?: run {
            require(seal) { "加密密钥不可用" }
            val spec=android.security.keystore.KeyGenParameterSpec.Builder(alias,
                android.security.keystore.KeyProperties.PURPOSE_ENCRYPT or android.security.keystore.KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes("GCM").setEncryptionPaddings("NoPadding").setKeySize(256).build()
            javax.crypto.KeyGenerator.getInstance("AES","AndroidKeyStore").apply { init(spec) }.generateKey()
        }
        val cipher=javax.crypto.Cipher.getInstance("AES/GCM/NoPadding")
        if (seal) {
            cipher.init(javax.crypto.Cipher.ENCRYPT_MODE,key)
            check(cipher.iv.size == 12)
            return cipher.iv + cipher.doFinal(data)
        }
        require(data.size >= 28)
        cipher.init(javax.crypto.Cipher.DECRYPT_MODE,key,javax.crypto.spec.GCMParameterSpec(128,data,0,12))
        return cipher.doFinal(data,12,data.size-12)
    }
    private fun addr(address: String) = InetSocketAddress(
        InetAddresses.parseNumericAddress(address.substringBeforeLast(':').trim('[', ']')),
        address.substringAfterLast(':').toInt()
    )

    @Suppress("DEPRECATION") // getPackageInfo(String, int) also works on API 29–32.
    override fun resolve(src: String, dst: String, proto: Int): String {
        val uid = try {
            context.getSystemService(ConnectivityManager::class.java)
                .getConnectionOwnerUid(proto, addr(src), addr(dst))
        } catch (_: RuntimeException) {
            return "" // Not the active VPN, or the socket cannot be queried.
        }
        return connectionOwnerName(uid, Process.isApplicationUid(uid),
            packages = { context.packageManager.getPackagesForUid(uid) },
            verify = { name ->
                // Some packages sharing this UID may be hidden by package visibility.
                val info = context.packageManager.getPackageInfo(name, 0)
                info.applicationInfo?.uid == uid && info.packageName == name && info.sharedUserId == null
            }
        )
    }
}

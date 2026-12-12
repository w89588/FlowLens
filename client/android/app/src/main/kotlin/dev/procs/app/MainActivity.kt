package dev.procs.app

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.VpnService
import android.os.Build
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
    private var waiting: MethodChannel.Result? = null
    private var localPermission: MethodChannel.Result? = null
    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, "dev.procs/core").setMethodCallHandler { call, result ->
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
                        startService(Intent(this,TunnelService::class.java).setAction(TunnelService.STOP))
                        result.success(false)
                    } else if(waiting!=null) result.error("vpn","正在等待授权",null)
                    else {
                        val consent = VpnService.prepare(this)
                        if (consent==null) begin(result)
                        else { waiting=result;startActivityForResult(consent,37) }
                    }
                }
                "caStatus", "installCA" -> {
                    val der = call.argument<ByteArray>("der")
                    if (der == null) result.error("ca", "缺少当前根证书", null)
                    else DebugRoot.handle(this, der, call.method == "installCA", result)
                }
                "openArchive", "openPem", "openBackup" -> {
                    if (archive != null) result.error("open","正在选择文件",null)
                    else {
                        archive = result
                        inputSizeMiB = when(call.method) { "openPem" -> 2; "openBackup" -> 64; else -> 20 }
                        val pick = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                        }
                        try { startActivityForResult(pick,39) }
                        catch(e: Exception) { archive=null; result.error("open",e.message,null) }
                    }
                }
                "openReleasePage" -> runCatching {
                    startActivity(Intent(Intent.ACTION_VIEW, android.net.Uri.parse("https://github.com/w89588/procs/releases/latest")))
                    result.success(null)
                }.onFailure { result.error("page", "无法打开浏览器", null) }
                "installUpdate" -> installUpdate(call.argument<String>("path").orEmpty(), result)
                "save" -> {
                    val bytes = call.argument<ByteArray>("data")!!
                    val name = call.argument<String>("name")!!
                    val meta = android.content.ContentValues().apply {
                        put(android.provider.MediaStore.MediaColumns.DISPLAY_NAME,name)
                        put(android.provider.MediaStore.MediaColumns.MIME_TYPE, when {name.endsWith(".crt") -> "application/x-x509-ca-cert"; name.endsWith(".procs") -> "application/octet-stream"; else -> "application/json"})
                    }
                    try {
                        val uri=contentResolver.insert(android.provider.MediaStore.Downloads.EXTERNAL_CONTENT_URI,meta) ?: error("无法创建文件")
                        contentResolver.openOutputStream(uri)!!.use{it.write(bytes)}
                        result.success("下载/$name")
                    } catch(e:Exception){result.error("save",e.message,null)}
                }
                else -> result.notImplemented()
            }
        }
    }
    override fun onResume() {
        super.onResume()
        UnderlayWatch.resume()
    }
    private fun begin(r:MethodChannel.Result) {
        try {
            startForegroundService(Intent(this,TunnelService::class.java).setAction(TunnelService.START))
            r.success(true)
        } catch(e:Exception) {r.error("vpn",e.message,null)}
    }
    override fun onActivityResult(code:Int,status:Int,data:Intent?) {
        super.onActivityResult(code,status,data)
        if (code==39) {
            val reply = archive ?: return
            val limitMiB = inputSizeMiB
            archive = null
            val uri = data?.data
            if (status != Activity.RESULT_OK || uri == null) { reply.success(null); return }
            Thread {
                runCatching {
                    contentResolver.openInputStream(uri)?.use { input ->
                        val out = java.io.ByteArrayOutputStream()
                        val buf = ByteArray(65536)
                        while(true) {
                            val n = input.read(buf)
                            if(n < 0) break
                            if(out.size() + n > limitMiB * 1024 * 1024) error("所选文件超过 $limitMiB MiB")
                            out.write(buf,0,n)
                        }
                        out.toByteArray()
                    } ?: error("无法读取文件")
                }.onSuccess { runOnUiThread { reply.success(it) } }
                 .onFailure { runOnUiThread { reply.error("open",it.message,null) } }
            }.start()
        }
        if(code==37) {
            val reply=waiting?:return
            waiting=null
            if(status==Activity.RESULT_OK) begin(reply) else reply.error("vpn","VPN 未授权",null)
        }
    }
    override fun onRequestPermissionsResult(requestCode:Int,permissions:Array<out String>,results:IntArray) {
        super.onRequestPermissionsResult(requestCode,permissions,results)
        if(requestCode==38){localPermission?.success(results.firstOrNull()==PackageManager.PERMISSION_GRANTED);localPermission=null}
    }
}

class Owners(private val context:Context):Owner{
    @Synchronized
    override fun protect(data:ByteArray,seal:Boolean):ByteArray {
        val alias="dev.procs.app.settings.v1"
        val store=java.security.KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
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
    private fun addr(a:String)=InetSocketAddress(a.substringBeforeLast(':').trim('[',']'),a.substringAfterLast(':').toInt())
    override fun resolve(src:String,dst:String,proto:Int):String=runCatching {
        val uid=context.getSystemService(ConnectivityManager::class.java).getConnectionOwnerUid(proto,addr(src),addr(dst))
        if(uid<0) "" else context.packageManager.getPackagesForUid(uid)?.firstOrNull() ?: "UID $uid"
    }.getOrDefault("")
}

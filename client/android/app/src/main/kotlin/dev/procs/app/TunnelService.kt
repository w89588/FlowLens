package dev.procs.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.net.VpnService
import android.widget.Toast
import mobile.Mobile

class TunnelService: VpnService() {
    companion object {
        const val START = "dev.procs.app.START"
        const val STOP = "dev.procs.app.STOP"
    }
    @Volatile private var attached=false

    // Changing the network feeding the VPN does not re-establish the tunnel.
    // Procs itself is excluded from its VPN and uses the new app default.
    @Synchronized
    fun updateUnderlay(network: android.net.Network?) {
        if (attached) setUnderlyingNetworks(network?.let { arrayOf(it) })
    }

    @Synchronized
    private fun disconnect() {
        // The system stays bound while our descriptor is open. Waiting for
        // onDestroy before detaching would keep the VPN active indefinitely.
        if (attached) {
            attached=false
            UnderlayWatch.detach(this)
            Mobile.detach()
        }
        stopForeground(STOP_FOREGROUND_REMOVE)
    }
    @Synchronized
    override fun onStartCommand(intent:Intent?,flags:Int,startId:Int):Int {
        if (intent?.action == STOP) {
            disconnect()
            stopSelf(startId)
            return START_NOT_STICKY
        }
        if (intent?.action != START) {
            if (!attached) stopSelf(startId)
            return START_NOT_STICKY
        }
        val channel="procs_vpn"
        getSystemService(NotificationManager::class.java).createNotificationChannel(NotificationChannel(channel,"本地 VPN",NotificationManager.IMPORTANCE_LOW))
        val open=PendingIntent.getActivity(this,0,Intent(this,MainActivity::class.java),PendingIntent.FLAG_IMMUTABLE)
        startForeground(1701, Notification.Builder(this,channel)
            .setSmallIcon(android.R.drawable.ic_lock_lock).setContentTitle("Procs · 本地 VPN")
            .setContentText("点击管理分流和调试").setContentIntent(open).setOngoing(true).build())
        if (!attached) {
            try {
                val config=org.json.JSONObject(Mobile.tunSettings())
                val builder=Builder().setSession("Procs").setMtu(config.getInt("mtu"))
                    .addAddress("172.22.44.1",30).addAddress("fd42:7072::1",126)
                    .setBlocking(false).setMetered(false)
                    .addDisallowedApplication(packageName)
                val prefixes=config.getJSONArray("routes")
                for(i in 0 until prefixes.length()) {
                    val prefix=prefixes.getString(i).split("/")
                    builder.addRoute(prefix[0],prefix[1].toInt())
                }
                if(config.getBoolean("dnsHijack")) builder.addDnsServer("172.22.44.2")
                val tun=builder.establish() ?: error("无法建立 VPN")
                Mobile.attach(tun.detachFd())
                attached=true
                UnderlayWatch.attach(this)
            }catch(e:Exception){
                disconnect()
                Toast.makeText(this,"VPN 启动失败，请检查授权和网络入口",Toast.LENGTH_LONG).show()
                stopSelf()
            }
        }
        return START_NOT_STICKY
    }
    override fun onRevoke(){disconnect();stopSelf()}
    override fun onDestroy(){disconnect();super.onDestroy()}
}

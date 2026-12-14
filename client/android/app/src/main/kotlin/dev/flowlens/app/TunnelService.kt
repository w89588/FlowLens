package dev.flowlens.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.net.VpnService
import android.app.Activity
import android.os.ResultReceiver
import mobile.Mobile

class TunnelService: VpnService() {
    companion object {
        const val START = "dev.flowlens.app.START"
        const val REPLY = "dev.flowlens.app.REPLY"
        private val worker=java.util.concurrent.Executors.newSingleThreadExecutor()
        const val STOP = "dev.flowlens.app.STOP"
    }
    @Volatile private var attached=false
    @Volatile private var revoked=false

    // Changing the network feeding the VPN does not re-establish the tunnel.
    // FlowLens itself is excluded from its VPN and uses the new app default.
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
    }
    @Suppress("DEPRECATION")
    override fun onStartCommand(intent:Intent?,flags:Int,startId:Int):Int {
        val reply=intent?.getParcelableExtra<ResultReceiver>(REPLY)
        if (intent?.action == STOP) {
            worker.execute {
                disconnect()
                if(stopSelfResult(startId)) stopForeground(STOP_FOREGROUND_REMOVE)
                reply?.send(Activity.RESULT_OK,null)
            }
            return START_NOT_STICKY
        }
        if (intent?.action != START) {
            if (!attached) stopSelf(startId)
            return START_NOT_STICKY
        }
        try {
            val channel="flowlens_vpn"
            getSystemService(NotificationManager::class.java).createNotificationChannel(NotificationChannel(channel,"本地 VPN",NotificationManager.IMPORTANCE_LOW))
            val open=PendingIntent.getActivity(this,0,Intent(this,MainActivity::class.java),PendingIntent.FLAG_IMMUTABLE)
            startForeground(1701, Notification.Builder(this,channel)
                .setSmallIcon(android.R.drawable.ic_lock_lock).setContentTitle("FlowLens · 本地 VPN")
                .setContentText("点击管理分流和调试").setContentIntent(open).setOngoing(true).build())
        }catch(e:Exception){
            reply?.send(Activity.RESULT_CANCELED,null)
            if(!attached)stopSelf(startId)
            return START_NOT_STICKY
        }
        worker.execute {
            try {
                check(!revoked)
                if(!attached) attachTunnel()
                check(!revoked)
                reply?.send(Activity.RESULT_OK,null)
            }catch(e:Exception){
                disconnect()
                if(stopSelfResult(startId)) stopForeground(STOP_FOREGROUND_REMOVE)
                reply?.send(Activity.RESULT_CANCELED,null)
            }
        }
        return START_NOT_STICKY
    }

    private fun attachTunnel(){
        val config=org.json.JSONObject(Mobile.tunSettings())
        val builder=Builder().setSession("FlowLens").setMtu(config.getInt("mtu"))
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
    }
    override fun onRevoke(){
        revoked=true
        worker.execute {disconnect()}
        stopSelf()
    }
    override fun onDestroy(){
        revoked=true
        worker.execute {disconnect()}
        super.onDestroy()
    }
}

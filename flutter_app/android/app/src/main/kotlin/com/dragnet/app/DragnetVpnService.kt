package com.dragnet.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.util.Log
import com.march.dragnet_app.R
import org.json.JSONObject
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * 罗网 Android 内核宿主——运行在独立 :vpn 进程（2026-11-11 M6-A，对齐鸿蒙壳
 * UI 进程/VPN 扩展进程分离架构）。本进程不含 Dart VM；Go runtime 仅在此加载。
 * UI 进程经 Messenger IPC 访问引擎：stats / ruleInfo / match / logs /
 * reloadRules / lastStartRc / lastError（返回值与旧同进程 MainActivity 直调
 * JNI 的通道契约逐方法一致，Dart 侧零改动）。
 *
 * VPN 链路（与 PoC 壳逻辑一致）：establish 拿 fd → 外部规则（filesDir/rules）→
 * 注册 protect → 前台通知保活 → 起停 Go 内核。
 * 地址/DNS 与 cmd/dragnetvpn/main.go 的 tunAddr/tunDNSAddr 常量保持一致：
 * DNS 指向 10.111.222.3，包进入 TUN 后被内核劫持判定。
 */
class DragnetVpnService : VpnService() {

    private var ipcThread: HandlerThread? = null
    private var ipcHandler: Handler? = null
    private lateinit var ipcMessenger: Messenger
    private val mainHandler = Handler(Looper.getMainLooper())
    private var resumeNotifTask: Runnable? = null
    private var statsNotifTask: Runnable? = null
    private var lastNotifKey: String? = null
    @Volatile
    private var vpnRunning = false
    @Volatile
    private var pausedUntilSec = 0L

    private data class NotifStats(
        val dnsBlocked: Long = 0L,
        val dnsForwarded: Long = 0L,
        val tcpBlocked: Long = 0L,
        val udpBlocked: Long = 0L,
    ) {
        val totalBlocked: Long get() = dnsBlocked + tcpBlocked + udpBlocked
        val connBlocked: Long get() = tcpBlocked + udpBlocked
    }

    @Volatile
    private var latestStats = NotifStats()

    /** IPC 请求在专用线程处理（JNI 调用不阻塞 :vpn 主线程）。 */
    private inner class IpcHandler(looper: Looper) : Handler(looper) {
        override fun handleMessage(msg: Message) {
            val data = msg.data ?: Bundle.EMPTY
            val method = data.getString(KEY_METHOD) ?: return
            val b = Bundle()
            try {
                when (method) {
                    "stats" -> b.putString(KEY_S, DragnetNative.nativeStats())
                    "ruleInfo" -> b.putString(KEY_S, DragnetNative.nativeRuleInfo())
                    "match" -> b.putString(
                        KEY_S, DragnetNative.nativeMatch(data.getString(KEY_DOMAIN) ?: "")
                    )
                    // 以下三项 try/catch UnsatisfiedLinkError：旧 libdragnet.so 可能
                    // 未含新符号，缺失时降级（对齐旧 MainActivity 通道行为）。
                    "logs" -> b.putString(
                        KEY_S,
                        try {
                            DragnetNative.nativeLogs(
                                if (data.containsKey(KEY_CURSOR)) data.getLong(KEY_CURSOR) else 0L
                            )
                        } catch (e: UnsatisfiedLinkError) {
                            null
                        }
                    )
                    "lastError" -> b.putString(
                        KEY_S,
                        try {
                            DragnetNative.nativeLastError()
                        } catch (e: UnsatisfiedLinkError) {
                            null
                        }
                    )
                    "reloadRules" -> b.putInt(
                        KEY_I,
                        try {
                            DragnetNative.nativeLoadRules(data.getString(KEY_DIR) ?: "")
                        } catch (e: UnsatisfiedLinkError) {
                            -99
                        }
                    )
                    "lastStartRc" -> b.putInt(KEY_I, lastStartRc)
                    "setPause" -> {
                        val dur = data.getLong(KEY_DURATION, 0L)
                        val until = try {
                            DragnetNative.nativeSetPause(dur)
                        } catch (e: UnsatisfiedLinkError) {
                            -99L
                        }
                        if (until >= 0L && vpnRunning) {
                            applyPauseUiState(until)
                        }
                        b.putLong(KEY_L, until)
                    }
                    "probeDns" -> {
                        val dns = data.getString(KEY_DNS) ?: ""
                        val ms = try {
                            DragnetNative.nativeProbeDns(dns)
                        } catch (_: UnsatisfiedLinkError) {
                            -99L
                        }
                        b.putLong(KEY_L, ms)
                    }
                    else -> b.putString(KEY_ERR, "unknown method $method")
                }
            } catch (e: UnsatisfiedLinkError) {
                // stats/ruleInfo/match 未守护：转通道错误（旧实现同样抛出）
                b.putString(KEY_ERR, "native link error: ${e.message}")
            } catch (e: Throwable) {
                b.putString(KEY_ERR, "${e.javaClass.simpleName}: ${e.message}")
            }
            val reply = Message.obtain()
            reply.arg1 = msg.arg1 // 请求序号回传，供客户端配对
            reply.data = b
            val back = msg.replyTo
            if (back != null) {
                try {
                    back.send(reply)
                } catch (e: Exception) {
                    Log.w(TAG, "IPC reply failed: ${e.message}")
                    reply.recycle()
                }
            } else {
                reply.recycle()
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        createChannel()
        val t = HandlerThread("dragnet-ipc")
        t.start()
        ipcThread = t
        val h = IpcHandler(t.looper)
        ipcHandler = h
        ipcMessenger = Messenger(h)
    }

    override fun onDestroy() {
        stopStatsNotifLoop()
        if (vpnRunning) {
            stopVpn(stopSelfAfter = false)
        }
        ipcHandler = null
        ipcThread?.quitSafely()
        ipcThread = null
        super.onDestroy()
    }

    override fun onRevoke() {
        Log.i(TAG, "VPN 权限被系统收回，清理内核")
        stopVpn(stopSelfAfter = true)
        super.onRevoke()
    }

    override fun onBind(intent: Intent?): IBinder {
        // 系统（establish 之后）以 SERVICE_INTERFACE 绑定 = VPN 控制面 binder；
        // 本应用 UI 进程绑定（ACTION_BIND）= Messenger IPC。
        return if (intent?.action == SERVICE_INTERFACE) {
            super.onBind(intent)!!
        } else {
            ipcMessenger.binder
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                stopVpn()
                return START_NOT_STICKY
            }
            ACTION_PAUSE -> {
                val dur = intent.getLongExtra(EXTRA_DURATION_SEC, 300L)
                if (vpnRunning) {
                    val until = try {
                        DragnetNative.nativeSetPause(dur)
                    } catch (_: UnsatisfiedLinkError) {
                        -99L
                    }
                    if (until >= 0L) applyPauseUiState(until)
                }
                return START_STICKY
            }
            ACTION_RESUME -> {
                if (vpnRunning) {
                    val until = try {
                        DragnetNative.nativeSetPause(0L)
                    } catch (_: UnsatisfiedLinkError) {
                        -99L
                    }
                    if (until >= 0L) applyPauseUiState(0L)
                }
                return START_STICKY
            }
            else -> startVpn()
        }
        return START_STICKY
    }

    private fun startVpn() {
        // startForegroundService 启动后先挂前台通知，避免加载大规则表期间触发 FGS 超时
        latestStats = NotifStats()
        lastNotifKey = null
        val initNotif = buildNotification(0L, latestStats)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(NOTIFY_ID, initNotif, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIFY_ID, initNotif)
        }

        val builder = Builder()
            .setSession("Dragnet")
            .setMtu(MTU)
            .addAddress("10.111.222.1", 32)
            .addDnsServer("10.111.222.3")
            .addRoute("0.0.0.0", 0)
        // 分应用绕过：始终豁免自身，再叠加用户配置的 config/bypass-apps.txt
        try {
            builder.addDisallowedApplication(packageName)
        } catch (_: PackageManager.NameNotFoundException) {
            // 忽略
        }
        val bypassApps = readBypassApps()
        var appliedBypass = 0
        for (pkg in bypassApps) {
            if (pkg == packageName) continue
            try {
                builder.addDisallowedApplication(pkg)
                appliedBypass++
            } catch (_: PackageManager.NameNotFoundException) {
                Log.w(TAG, "分流绕过应用未安装，跳过: $pkg")
            }
        }
        if (appliedBypass > 0) {
            Log.i(TAG, "已应用 $appliedBypass 个分应用绕过规则")
        }
        val pfd = builder.establish()
        if (pfd == null) {
            Log.e(TAG, "establish 失败（用户未授权或参数被拒）")
            lastStartRc = -98
            removeForegroundAndStop()
            return
        }
        // fd 所有权移交 Go 内核（nativeStopVpn 关闭）
        val fd = pfd.detachFd()
        DragnetNative.nativeSetService(this)
        // 外部订阅（filesDir/rules/*.txt）；失败或无目录则空载 fail-open
        val rulesDir = File(filesDir, "rules")
        if (rulesDir.isDirectory) {
            val rc = DragnetNative.nativeLoadRules(rulesDir.absolutePath)
            Log.i(TAG, "nativeLoadRules(${rulesDir.absolutePath}) = $rc")
        } else {
            Log.i(TAG, "无外部规则目录，空载运行（fail-open）")
        }
        val dnsUp = readDnsUp()
        val rc = DragnetNative.nativeStartVpn(fd, dnsUp, MTU)
        Log.i(TAG, "nativeStartVpn(fd=$fd, dns=$dnsUp, mtu=$MTU) = $rc")
        lastStartRc = rc
        if (rc != 0) {
            Log.e(TAG, "内核启动失败 rc=$rc")
            removeForegroundAndStop()
            return
        }
        vpnRunning = true
        pausedUntilSec = 0L
        DragnetTileService.writeVpnStatus(this, running = true, pausedUntil = 0L)
        DragnetTileService.requestSync(this)
        updateNotificationIfChanged(force = true)
        startStatsNotifLoop()
    }

    private fun removeForegroundAndStop() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) stopForeground(STOP_FOREGROUND_REMOVE)
        else @Suppress("DEPRECATION") stopForeground(true)
        stopSelf()
    }

    private val dnsUpRegex = Regex("""^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3}):(\d{1,5})$""")

    private fun isValidIpPort(s: String): Boolean {
        val m = dnsUpRegex.matchEntire(s) ?: return false
        if ((1..4).any { m.groupValues[it].toInt() > 255 }) return false
        return m.groupValues[5].toInt() in 1..65535
    }

    /** 校验出站 DNS 上游：支持明文 UDP ip:port、https://（DoH）、tls://（DoT）。 */
    private fun isValidDnsUpstream(s: String): Boolean {
        val t = s.trim()
        if (t.isEmpty()) return false
        val lower = t.lowercase(Locale.ROOT)
        if (lower.startsWith("https://")) {
            return try {
                val uri = android.net.Uri.parse(t)
                !uri.host.isNullOrBlank()
            } catch (_: Exception) {
                false
            }
        }
        if (lower.startsWith("tls://")) {
            val rest = t.substring(6).substringBefore('/')
            return rest.isNotBlank()
        }
        val raw = if (lower.startsWith("udp://")) t.substring(6) else t
        return isValidIpPort(raw)
    }

    /**
     * 出站 DNS 上游：filesDir/config/dns-up.txt（设置页保存，VPN 启动时读取）；
     * 支持 UDP / DoH / DoT；缺失/为空/非法 → 回退默认，防坏文件阻塞启动。
     */
    private fun readDnsUp(): String {
        return try {
            val f = File(filesDir, "config/dns-up.txt")
            val text = if (f.exists()) f.readText().trim() else ""
            if (text.isNotEmpty() && isValidDnsUpstream(text)) text else DNS_UP
        } catch (e: Exception) {
            Log.w(TAG, "dns-up 读取失败，回退默认: ${e.message}")
            DNS_UP
        }
    }

    /** 读取分应用绕过包名列表（filesDir/config/bypass-apps.txt，每行一个包名）。 */
    private fun readBypassApps(): List<String> {
        return try {
            val f = File(filesDir, "config/bypass-apps.txt")
            if (!f.exists()) return emptyList()
            f.readLines()
                .map { it.trim() }
                .filter { it.isNotEmpty() && !it.startsWith("#") && !it.startsWith("!") }
                .distinct()
        } catch (e: Exception) {
            Log.w(TAG, "bypass-apps 读取失败: ${e.message}")
            emptyList()
        }
    }

    private fun stopVpn(stopSelfAfter: Boolean = true) {
        stopStatsNotifLoop()
        cancelResumeNotifTask()
        pausedUntilSec = 0L
        latestStats = NotifStats()
        lastNotifKey = null
        if (vpnRunning) {
            vpnRunning = false
            val rc = DragnetNative.nativeStopVpn()
            Log.i(TAG, "nativeStopVpn = $rc")
        }
        DragnetTileService.writeVpnStatus(this, running = false, pausedUntil = 0L)
        DragnetTileService.requestSync(this)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) stopForeground(STOP_FOREGROUND_REMOVE)
        else @Suppress("DEPRECATION") stopForeground(true)
        if (stopSelfAfter) stopSelf()
    }

    /** 定时读取内核拦截计数并按需刷新常驻通知（无变化时不重复 notify，零额外耗电）。 */
    private fun startStatsNotifLoop() {
        stopStatsNotifLoop()
        val h = ipcHandler ?: return
        val task = object : Runnable {
            override fun run() {
                if (!vpnRunning) return
                val raw = try {
                    DragnetNative.nativeStats()
                } catch (_: Throwable) {
                    null
                }
                if (!raw.isNullOrBlank()) {
                    try {
                        val obj = JSONObject(raw)
                        latestStats = NotifStats(
                            dnsBlocked = obj.optLong("dns_blocked", 0L),
                            dnsForwarded = obj.optLong("dns_forwarded", 0L),
                            tcpBlocked = obj.optLong("tcp_blocked", 0L),
                            udpBlocked = obj.optLong("udp_blocked", 0L),
                        )
                        val kernelPaused = obj.optLong("paused_until", 0L)
                        if (kernelPaused != pausedUntilSec) {
                            pausedUntilSec = kernelPaused
                        }
                    } catch (_: Exception) {
                        // 忽略单次 JSON 解析异常
                    }
                    mainHandler.post {
                        if (vpnRunning) updateNotificationIfChanged(force = false)
                    }
                }
                if (vpnRunning) {
                    h.postDelayed(this, STATS_NOTIF_INTERVAL_MS)
                }
            }
        }
        statsNotifTask = task
        h.postDelayed(task, STATS_NOTIF_INTERVAL_MS)
    }

    private fun stopStatsNotifLoop() {
        val task = statsNotifTask ?: return
        ipcHandler?.removeCallbacks(task)
        statsNotifTask = null
    }

    private fun cancelResumeNotifTask() {
        resumeNotifTask?.let { mainHandler.removeCallbacks(it) }
        resumeNotifTask = null
    }

    /** 同步暂停/恢复态到通知栏、跨进程状态快照与下拉快捷磁贴，并在到期时自动回刷通知。 */
    private fun applyPauseUiState(untilSec: Long) {
        mainHandler.post {
            cancelResumeNotifTask()
            if (!vpnRunning) return@post
            pausedUntilSec = untilSec
            DragnetTileService.writeVpnStatus(this, running = true, pausedUntil = untilSec)
            DragnetTileService.requestSync(this)
            updateNotificationIfChanged(force = true)
            val remainMs = (untilSec * 1000L) - System.currentTimeMillis()
            if (untilSec > 0L && remainMs > 0L) {
                val task = Runnable {
                    if (vpnRunning && pausedUntilSec == untilSec) {
                        pausedUntilSec = 0L
                        DragnetTileService.writeVpnStatus(this, running = true, pausedUntil = 0L)
                        DragnetTileService.requestSync(this)
                        updateNotificationIfChanged(force = true)
                    }
                }
                resumeNotifTask = task
                mainHandler.postDelayed(task, remainMs + 500L)
            }
        }
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        val ch = NotificationChannel(CHANNEL_ID, "罗网常驻防护", NotificationManager.IMPORTANCE_LOW).apply {
            description = "保持本地广告拦截服务在后台稳定运行，并实时展示广告流量拦截次数"
            setShowBadge(false)
        }
        nm.createNotificationChannel(ch)
    }

    private fun updateNotificationIfChanged(force: Boolean) {
        val stats = latestStats
        val paused = pausedUntilSec
        val nowSec = System.currentTimeMillis() / 1000L
        val isPaused = paused > nowSec
        val key = "$isPaused|${if (isPaused) paused else 0L}|${stats.dnsBlocked}|${stats.dnsForwarded}|${stats.connBlocked}"
        if (!force && key == lastNotifKey) return
        lastNotifKey = key
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(NOTIFY_ID, buildNotification(paused, stats))
    }

    private fun buildNotification(
        pausedUntil: Long = 0L,
        stats: NotifStats = latestStats,
    ): Notification {
        // 点通知回到 Flutter 主界面
        val pi = PendingIntent.getActivity(
            this, 0, Intent(this, com.march.dragnet_app.MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE
        )
        val nowSec = System.currentTimeMillis() / 1000L
        val isPaused = pausedUntil > nowSec
        val totalBlocked = stats.totalBlocked
        val title = if (isPaused) {
            if (totalBlocked > 0) "罗网 · 已暂停（累计拦截 $totalBlocked 次）" else "罗网 · 已临时暂停"
        } else {
            if (totalBlocked > 0) "罗网 · 已拦截 $totalBlocked 次广告流量" else "罗网 · 防护运行中"
        }
        val content = if (isPaused) {
            val hhmm = SimpleDateFormat("HH:mm", Locale.getDefault())
                .format(Date(pausedUntil * 1000L))
            "将于 $hhmm 自动恢复拦截（不断开现有连接）"
        } else if (totalBlocked > 0) {
            val dnsTotal = stats.dnsBlocked + stats.dnsForwarded
            val rate = if (dnsTotal > 0) {
                String.format(Locale.US, "%.1f%%", stats.dnsBlocked * 100.0 / dnsTotal)
            } else {
                "0.0%"
            }
            "DNS 拦截 ${stats.dnsBlocked} · 连接拦截 ${stats.connBlocked}（阻断率 $rate）"
        } else {
            "已拦截 0 次 · 域名与连接级广告过滤已就绪"
        }

        val toggleIntent = Intent(this, DragnetVpnService::class.java).apply {
            action = if (isPaused) ACTION_RESUME else ACTION_PAUSE
            if (!isPaused) putExtra(EXTRA_DURATION_SEC, 300L)
        }
        val togglePi = PendingIntent.getService(
            this, 1, toggleIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val stopPi = PendingIntent.getService(
            this, 2,
            Intent(this, DragnetVpnService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            // Android 12+ 立即展示常驻通知，不延迟 10 秒
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder
            .setContentTitle(title)
            .setContentText(content)
            .setSmallIcon(R.drawable.ic_dragnet_tile)
            .setContentIntent(pi)
            .setOngoing(true)
            .setAutoCancel(false)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .addAction(
                Notification.Action.Builder(
                    null,
                    if (isPaused) "立即恢复" else "暂停 5 分钟",
                    togglePi
                ).build()
            )
            .addAction(
                Notification.Action.Builder(null, "停止", stopPi).build()
            )
            .build()
    }

    companion object {
        const val TAG = "Dragnet"
        const val ACTION_START = "com.dragnet.app.START"
        const val ACTION_STOP = "com.dragnet.app.STOP"
        const val ACTION_PAUSE = "com.dragnet.app.PAUSE"
        const val ACTION_RESUME = "com.dragnet.app.RESUME"
        const val ACTION_BIND = "com.dragnet.app.BIND"
        const val EXTRA_DURATION_SEC = "duration_sec"
        const val KEY_METHOD = "method"
        const val KEY_DOMAIN = "domain"
        const val KEY_CURSOR = "cursor"
        const val KEY_DIR = "dir"
        const val KEY_DURATION = "duration"
        const val KEY_DNS = "dns"
        const val KEY_S = "result_s"
        const val KEY_I = "result_i"
        const val KEY_L = "result_l"
        const val KEY_ERR = "result_err"
        const val MTU = 1500
        const val DNS_UP = "223.5.5.5:53"
        const val CHANNEL_ID = "dragnet"
        const val NOTIFY_ID = 1
        const val STATS_NOTIF_INTERVAL_MS = 3000L

        /** 最近一次内核启动错误码（0=成功/未失败），IPC lastStartRc 透出。 */
        @Volatile
        var lastStartRc: Int = 0
    }
}

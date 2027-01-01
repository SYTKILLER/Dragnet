package com.march.dragnet_app

import android.app.Activity
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Uri
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.atomic.AtomicInteger

/**
 * Flutter 主界面 + 原生桥（dragnet/native）。
 * 内核 JNI 类固定在 com.dragnet.app 包（符号名按 JNI 约定生成）。
 *
 * 自 2026-11-11（M6-A）起 Go 内核运行在独立 :vpn 进程（与 Dart VM 隔离，
 * 对齐鸿蒙壳架构）：本类只做 Messenger IPC 客户端，通道契约（方法名/参数/
 * 返回值）与旧同进程直调 JNI 实现完全一致，Dart 侧零改动。
 */
class MainActivity : FlutterActivity() {

    private var pendingStartResult: MethodChannel.Result? = null
    private var waitingNotifBeforeVpn = false

    // ---- :vpn 进程 IPC（Messenger）----
    private var vpnMessenger: Messenger? = null
    private var vpnBound = false

    private class PendingReq(
        val seq: Int,
        val data: Bundle,
        val result: MethodChannel.Result,
        var done: Boolean = false,
    )

    /** 待连接后发送的请求队列。 */
    private val queued = mutableListOf<PendingReq>()
    /** 已发出、等回复的请求（超时/断连时回落 null）。 */
    private val inFlight = mutableListOf<PendingReq>()
    private val seqGen = AtomicInteger(0)
    private val mainHandler = Handler(Looper.getMainLooper())

    /** 服务回复统一落在主线程（MethodChannel.Result 非线程安全）。 */
    private val replyMessenger =
        Messenger(object : Handler(Looper.getMainLooper()) {
            override fun handleMessage(msg: Message) {
                val req = inFlight.firstOrNull { it.seq == msg.arg1 } ?: return
                inFlight.remove(req)
                completeReq(req) {
                    val b = msg.data
                    if (b?.containsKey(KEY_ERR) == true) {
                        req.result.error("native", b.getString(KEY_ERR), null)
                    } else if (b?.containsKey(KEY_S) == true) {
                        req.result.success(b.getString(KEY_S))
                    } else if (b?.containsKey(KEY_I) == true) {
                        req.result.success(b.getInt(KEY_I))
                    } else if (b?.containsKey(KEY_L) == true) {
                        req.result.success(b.getLong(KEY_L))
                    } else {
                        req.result.success(null)
                    }
                }
            }
        })

    private val vpnConnection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName, service: IBinder) {
            vpnMessenger = Messenger(service)
            flushPending()
        }

        override fun onServiceDisconnected(name: ComponentName) {
            vpnMessenger = null
            // :vpn 进程消亡（被杀/崩溃）：挂起请求按"引擎未运行"口径回落 null，
            // 避免 Dart 侧轮询堆积；BIND_AUTO_CREATE 下系统自动重连。
            drainPending()
        }
    }

    private fun completeReq(req: PendingReq, block: () -> Unit) {
        if (req.done) return
        req.done = true
        block()
    }

    private fun flushPending() {
        val m = vpnMessenger ?: return
        val cur = queued.toList()
        queued.clear()
        for (req in cur) {
            val msg = Message.obtain()
            msg.arg1 = req.seq
            msg.data = req.data
            msg.replyTo = replyMessenger
            inFlight.add(req)
            mainHandler.postDelayed({
                // 超时：按"引擎未运行"回落 null（已被回复则 no-op）
                if (inFlight.remove(req)) completeReq(req) { req.result.success(null) }
            }, IPC_TIMEOUT_MS)
            try {
                m.send(msg)
            } catch (e: Exception) {
                if (inFlight.remove(req)) {
                    completeReq(req) { req.result.error("ipc", "send failed: ${e.message}", null) }
                }
            }
        }
    }

    private fun drainPending() {
        val cur = (queued + inFlight).toList()
        queued.clear()
        for (req in cur) completeReq(req) { req.result.success(null) }
        inFlight.clear()
    }

    /** 经 :vpn 进程 IPC 调引擎方法；未连接时入队（连接后 flush，6s 超时回落 null）。 */
    private fun ipcCall(method: String, result: MethodChannel.Result, fill: (Bundle) -> Unit = {}) {
        val data = Bundle().apply {
            putString(KEY_METHOD, method)
            fill(this)
        }
        queued.add(PendingReq(seqGen.incrementAndGet(), data, result))
        bindVpn()
        flushPending()
    }

    private fun bindVpn() {
        if (vpnBound) return
        vpnBound = true
        val intent = Intent(this, com.dragnet.app.DragnetVpnService::class.java)
            .setAction(com.dragnet.app.DragnetVpnService.ACTION_BIND)
        bindService(intent, vpnConnection, Context.BIND_AUTO_CREATE)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        bindVpn()
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startBlock" -> handleStartBlock(result)
                    "stopBlock" -> {
                        startService(
                            Intent(this, com.dragnet.app.DragnetVpnService::class.java)
                                .setAction(com.dragnet.app.DragnetVpnService.ACTION_STOP)
                        )
                        result.success(true)
                    }
                    // 引擎类方法全部走 :vpn IPC（stats/ruleInfo/match/logs/
                    // lastError/reloadRules/lastStartRc）
                    "stats" -> ipcCall("stats", result)
                    "ruleInfo" -> ipcCall("ruleInfo", result)
                    "match" -> ipcCall("match", result) {
                        it.putString(KEY_DOMAIN, call.argument<String>("domain") ?: "")
                    }
                    "logs" -> ipcCall("logs", result) {
                        // Dart int 经标准编解码可能是 Integer 或 Long，统一取 Number。
                        it.putLong(KEY_CURSOR, call.argument<Number>("cursor")?.toLong() ?: 0L)
                    }
                    "lastError" -> ipcCall("lastError", result)
                    "reloadRules" -> ipcCall("reloadRules", result) {
                        it.putString(KEY_DIR, call.argument<String>("dir") ?: "")
                    }
                    "lastStartRc" -> ipcCall("lastStartRc", result)
                    "setPause" -> ipcCall("setPause", result) {
                        it.putLong(
                            KEY_DURATION,
                            call.argument<Number>("durationSec")?.toLong() ?: 0L
                        )
                    }
                    "probeDns" -> ipcCall("probeDns", result) {
                        it.putString(KEY_DNS, call.argument<String>("dns") ?: "")
                    }
                    "installedApps" -> loadInstalledAppsAsync(result)
                    "systemHealth" -> result.success(readSystemHealthJson())
                    "openSystemSettings" -> {
                        val target = call.argument<String>("target") ?: ""
                        val url = call.argument<String>("url")
                        result.success(openSystemTarget(target, url))
                    }
                    "rulesDir" -> result.success(File(filesDir, "rules").absolutePath)
                    else -> result.notImplemented()
                }
            }
    }

    private fun handleStartBlock(result: MethodChannel.Result) {
        // API 33+ 常驻保活通知需先申请通知权限；与 VPN 授权串行，避免两个系统弹窗互相覆盖
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission("android.permission.POST_NOTIFICATIONS") != PackageManager.PERMISSION_GRANTED
        ) {
            pendingStartResult = result
            waitingNotifBeforeVpn = true
            requestPermissions(arrayOf("android.permission.POST_NOTIFICATIONS"), REQ_NOTIF)
            return
        }
        continueStartVpnFlow(result)
    }

    private fun continueStartVpnFlow(result: MethodChannel.Result) {
        val intent = VpnService.prepare(this)
        if (intent == null) {
            startVpnService()
            result.success(true)
        } else {
            pendingStartResult = result
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_VPN)
        }
    }

    private fun startVpnService() {
        val intent = Intent(this, com.dragnet.app.DragnetVpnService::class.java)
            .setAction(com.dragnet.app.DragnetVpnService.ACTION_START)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(intent)
        } else {
            startService(intent)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_NOTIF && waitingNotifBeforeVpn) {
            waitingNotifBeforeVpn = false
            val pending = pendingStartResult
            pendingStartResult = null
            if (pending != null) {
                // 无论用户是否授予通知权限，均继续启动本地拦截（fail-open）
                continueStartVpnFlow(pending)
            }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_VPN) {
            val granted = resultCode == Activity.RESULT_OK
            if (granted) startVpnService()
            pendingStartResult?.success(granted)
            pendingStartResult = null
        }
    }

    /** 后台线程枚举已安装应用（排除自身），供分应用绕过页面展示与勾选。 */
    private fun loadInstalledAppsAsync(result: MethodChannel.Result) {
        Thread {
            try {
                val pm = packageManager
                val apps = pm.getInstalledApplications(0)
                val items = apps
                    .filter { it.packageName != packageName }
                    .map { info ->
                        val label = try {
                            pm.getApplicationLabel(info).toString().trim()
                        } catch (_: Exception) {
                            ""
                        }
                        val isSys = (info.flags and ApplicationInfo.FLAG_SYSTEM) != 0
                        Triple(info.packageName, if (label.isEmpty()) info.packageName else label, isSys)
                    }
                    .sortedWith(compareBy<Triple<String, String, Boolean>> { it.third }
                        .thenBy { it.second.lowercase() })

                val arr = JSONArray()
                for ((pkg, label, isSys) in items) {
                    arr.put(
                        JSONObject()
                            .put("pkg", pkg)
                            .put("label", label)
                            .put("system", isSys)
                    )
                }
                val json = arr.toString()
                mainHandler.post { result.success(json) }
            } catch (e: Exception) {
                mainHandler.post { result.error("apps", "failed to load apps: ${e.message}", null) }
            }
        }.start()
    }

    /**
     * 系统环境体检（只读查询，不修改任何网络/系统配置）：
     * - private_dns_active: 系统是否开启私人 DNS（DoT:853 会绕过罗网 DNS 拦截）
     * - ignoring_battery_opt: 是否已豁免电池优化（防国产 ROM 杀后台）
     */
    private fun readSystemHealthJson(): String {
        var privateDnsActive = false
        var privateDnsServer = ""
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            try {
                val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                val lp = cm?.getLinkProperties(cm.activeNetwork)
                if (lp != null) {
                    privateDnsActive = lp.isPrivateDnsActive
                    privateDnsServer = lp.privateDnsServerName ?: ""
                }
            } catch (_: Exception) {
                // 权限/系统受限时回退默认 false
            }
        }
        var ignoringBattery = true
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
            if (pm != null) {
                ignoringBattery = pm.isIgnoringBatteryOptimizations(packageName)
            }
        } catch (_: Exception) {
            ignoringBattery = true
        }
        return JSONObject()
            .put("private_dns_active", privateDnsActive)
            .put("private_dns_server", privateDnsServer)
            .put("ignoring_battery_opt", ignoringBattery)
            .toString()
    }

    private fun openSystemTarget(target: String, url: String?): Boolean {
        val candidates = when (target) {
            "private_dns" -> listOf(
                Intent(Settings.ACTION_WIRELESS_SETTINGS),
                Intent(Settings.ACTION_SETTINGS),
            )
            "battery" -> listOf(
                Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS),
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")),
            )
            "vpn" -> listOf(
                Intent(Settings.ACTION_VPN_SETTINGS),
                Intent(Settings.ACTION_SETTINGS),
            )
            "url" -> if (!url.isNullOrBlank()) {
                listOf(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
            } else {
                emptyList()
            }
            else -> emptyList()
        }
        for (intent in candidates) {
            try {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(intent)
                return true
            } catch (_: Exception) {
                // 尝试下一候选 Intent
            }
        }
        return false
    }

    private companion object {
        const val CHANNEL = "dragnet/native"
        const val REQ_VPN = 20260
        const val REQ_NOTIF = 20261
        const val KEY_METHOD = com.dragnet.app.DragnetVpnService.KEY_METHOD
        const val KEY_DOMAIN = com.dragnet.app.DragnetVpnService.KEY_DOMAIN
        const val KEY_CURSOR = com.dragnet.app.DragnetVpnService.KEY_CURSOR
        const val KEY_DIR = com.dragnet.app.DragnetVpnService.KEY_DIR
        const val KEY_DURATION = com.dragnet.app.DragnetVpnService.KEY_DURATION
        const val KEY_DNS = com.dragnet.app.DragnetVpnService.KEY_DNS
        const val KEY_S = com.dragnet.app.DragnetVpnService.KEY_S
        const val KEY_I = com.dragnet.app.DragnetVpnService.KEY_I
        const val KEY_L = com.dragnet.app.DragnetVpnService.KEY_L
        const val KEY_ERR = com.dragnet.app.DragnetVpnService.KEY_ERR
        const val IPC_TIMEOUT_MS = 6000L
    }
}

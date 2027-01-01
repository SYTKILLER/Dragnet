package com.dragnet.app

import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import java.io.File

/**
 * 下拉快捷开关磁贴：无需打开主界面即可一键启停罗网拦截，并在 Android 10+
 * 副标题实时展示状态（防护中 / 已暂停 / 已停止）。
 *
 * 通过 filesDir/state/vpn-status.txt 与独立 :vpn 进程同步运行态，避免同步
 * 阻塞绑定跨进程服务。
 */
class DragnetTileService : TileService() {

    override fun onStartListening() {
        super.onStartListening()
        syncTileUi()
    }

    override fun onClick() {
        super.onClick()
        val status = readVpnStatus(this)
        if (status.running) {
            val stopIntent = Intent(this, DragnetVpnService::class.java)
                .setAction(DragnetVpnService.ACTION_STOP)
            startService(stopIntent)
            updateTile(running = false, paused = false)
            return
        }

        // 若尚未获得系统 VPN 授权，拉起主界面由用户确认
        val prepare = VpnService.prepare(this)
        if (prepare != null) {
            val launch = Intent(this, com.march.dragnet_app.MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                val pi = PendingIntent.getActivity(
                    this,
                    REQUEST_LAUNCH,
                    launch,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
                startActivityAndCollapse(pi)
            } else {
                @Suppress("DEPRECATION")
                startActivityAndCollapse(launch)
            }
            return
        }

        val startIntent = Intent(this, DragnetVpnService::class.java)
            .setAction(DragnetVpnService.ACTION_START)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(startIntent)
        } else {
            startService(startIntent)
        }
        updateTile(running = true, paused = false)
    }

    private fun syncTileUi() {
        val status = readVpnStatus(this)
        val nowSec = System.currentTimeMillis() / 1000L
        val paused = status.running && status.pausedUntil > nowSec
        updateTile(running = status.running, paused = paused)
    }

    private fun updateTile(running: Boolean, paused: Boolean) {
        val tile = qsTile ?: return
        tile.label = "罗网"
        tile.state = if (running) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = when {
                !running -> "已停止"
                paused -> "已暂停"
                else -> "防护中"
            }
        }
        tile.updateTile()
    }

    data class VpnStatusSnapshot(val running: Boolean, val pausedUntil: Long)

    companion object {
        private const val STATUS_REL_PATH = "state/vpn-status.txt"
        private const val REQUEST_LAUNCH = 20269

        fun writeVpnStatus(context: Context, running: Boolean, pausedUntil: Long) {
            try {
                val f = File(context.filesDir, STATUS_REL_PATH)
                f.parentFile?.mkdirs()
                val tmp = File(f.parentFile, "${f.name}.tmp")
                tmp.writeText("running=${if (running) 1 else 0};paused=$pausedUntil")
                tmp.renameTo(f)
            } catch (_: Exception) {
                // 非关键路径：不影响 VPN 本身运行
            }
        }

        fun readVpnStatus(context: Context): VpnStatusSnapshot {
            return try {
                val f = File(context.filesDir, STATUS_REL_PATH)
                if (!f.exists()) return VpnStatusSnapshot(false, 0L)
                val map = f.readText()
                    .split(';')
                    .mapNotNull { part ->
                        val i = part.indexOf('=')
                        if (i <= 0) null else part.substring(0, i) to part.substring(i + 1)
                    }
                    .toMap()
                val running = map["running"] == "1"
                val paused = map["paused"]?.toLongOrNull() ?: 0L
                VpnStatusSnapshot(running, if (running) paused else 0L)
            } catch (_: Exception) {
                VpnStatusSnapshot(false, 0L)
            }
        }

        fun requestSync(context: Context) {
            try {
                requestListeningState(
                    context,
                    ComponentName(context, DragnetTileService::class.java),
                )
            } catch (_: Exception) {
                // 无磁贴或系统限制时静默忽略
            }
        }
    }
}

package com.qyreader.qy_reader

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

/** 用户发起的 AI 网络任务。通知不包含书名、选区或提问内容。 */
class AiRequestService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                getSystemService(NotificationManager::class.java).createNotificationChannel(
                    NotificationChannel(CHANNEL, "AI 问答", NotificationManager.IMPORTANCE_LOW)
                )
            }
            val open = PendingIntent.getActivity(
                this, ID, Intent(this, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            val notification = NotificationCompat.Builder(this, CHANNEL)
                .setSmallIcon(android.R.drawable.stat_notify_sync)
                .setContentTitle("AI 正在处理请求")
                .setContentText("点此返回 QYReader")
                .setContentIntent(open)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setSilent(true)
                .build()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            } else {
                startForeground(ID, notification)
            }
            running = this
            if (wanted) {
                if (wakeLock?.isHeld != true) {
                    val power = getSystemService(PowerManager::class.java)
                    wakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "QYReader:ai").apply {
                        acquire(6 * 60 * 60 * 1000L)
                    }
                }
            } else {
                stopSelf(startId)
            }
        } catch (e: RuntimeException) {
            Log.w("QyAiService", "无法启用 AI 后台服务", e)
            stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        stopSelf()
    }

    override fun onDestroy() {
        if (running === this) running = null
        if (wakeLock?.isHeld == true) wakeLock?.release()
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL = "qyreader_ai_requests"
        private const val ID = 3208
        private var wanted = false
        private var running: AiRequestService? = null

        /** 通道与 Service 回调均在主线程。极短请求也要先完成前台提升再停服务。 */
        fun setActive(context: Context, active: Boolean) {
            wanted = active
            if (active) {
                ContextCompat.startForegroundService(context, Intent(context, AiRequestService::class.java))
            } else {
                running?.stopSelf()
            }
        }
    }
}

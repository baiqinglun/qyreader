package com.qyreader.qy_reader

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * 听书前台服务：朗读期间让进程保持前台服务优先级，并持有一把局部唤醒锁。
 *
 * 没有它的时候：熄屏 / 切后台后应用进程会被系统（尤其 MIUI）降级成可冻结的
 * 缓存进程——引擎把当前这句读完，完成回调回到 Dart 时进程已经被冻住，下一句
 * 永远发不出去，表现为「听书总是断开」。前台服务 + 唤醒锁是听书类应用的标准
 * 做法：进程不会被回收，句间空窗里 CPU 也不会休眠。
 *
 * 通知栏给「暂停/继续」「停止」两个按钮，动作经 [TtsPlaybackBridge] 交给 Dart。
 * 所有入口都吞掉异常：保活失败最多退回「没有保活」，不能让听书本身出错。
 */
class TtsPlaybackService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null

    /**
     * 是否已经调过 startForeground。停服务之前如果还没调过，要先补一次：
     * startForegroundService 起的服务没调 startForeground 就被停掉，系统会
     * 直接杀应用（「did not then call Service.startForeground()」）。
     */
    private var foreground = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        ensureChannel()
        // Dart 侧不在了（引擎随 Activity 销毁）：通知栏按钮直接收尾
        TtsPlaybackBridge.fallback = { action ->
            if (action == TtsPlaybackBridge.ACTION_STOP) stopPlayback()
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action
        try {
            when (action) {
                ACTION_STOP -> {
                    // 通知栏的「停止」是 getForegroundService 起来的：没在前台就先补一次
                    if (!foreground) goForeground()
                    stopPlayback()
                }
                // 通知栏「暂停/继续」：转给 Dart；通知文案等 Dart 回传状态时再改
                ACTION_TOGGLE -> {
                    goForeground()
                    TtsPlaybackBridge.dispatch(TtsPlaybackBridge.ACTION_TOGGLE)
                }
                ACTION_SYNC -> {
                    val playing = intent?.getBooleanExtra(EXTRA_PLAYING, true) ?: true
                    lastPlaying = playing
                    intent?.getStringExtra(EXTRA_TITLE)?.let { lastTitle = it }
                    goForeground()
                    if (lastPlaying) acquireWakeLock() else releaseWakeLock()
                }
                // 服务被系统重建（intent 为 null）：状态未知，按上次的状态恢复保活
                else -> {
                    goForeground()
                    if (lastPlaying) acquireWakeLock() else releaseWakeLock()
                }
            }
        } catch (e: Throwable) {
            Log.w(TAG, "听书前台服务出错：$e")
            // 起不来就尽早退出：留着半启动的服务只会招来系统的超时崩溃
            if (foreground) {
                stopForeground(STOP_FOREGROUND_REMOVE)
                foreground = false
            }
            stopSelf()
        }
        return START_NOT_STICKY
    }

    /** 撤通知、放唤醒锁、停服务。 */
    private fun stopPlayback() {
        releaseWakeLock()
        if (foreground) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            foreground = false
        }
        stopSelf()
    }

    private fun goForeground() {
        val notification = buildNotification(lastPlaying, lastTitle)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        foreground = true
    }

    private fun acquireWakeLock() {
        if (wakeLock?.isHeld == true) return
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            val lock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "QYReader:tts")
            // 带超时：即使收尾路径漏了，系统也会在时限后自动释放
            lock.acquire(WAKE_LOCK_TIMEOUT_MS)
            wakeLock = lock
        } catch (e: Throwable) {
            Log.w(TAG, "唤醒锁获取失败：$e")
        }
    }

    private fun releaseWakeLock() {
        try {
            val lock = wakeLock
            if (lock?.isHeld == true) lock.release()
        } catch (e: Throwable) {
            Log.w(TAG, "唤醒锁释放失败：$e")
        } finally {
            wakeLock = null
        }
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "听书",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "朗读进行中显示，可从通知栏暂停或停止"
            setSound(null, null)
            enableVibration(false)
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun buildNotification(playing: Boolean, title: String): Notification {
        val open = PendingIntent.getActivity(
            this,
            1,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        fun service(action: String, code: Int): PendingIntent {
            val intent = Intent(this, TtsPlaybackService::class.java).setAction(action)
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                PendingIntent.getForegroundService(this, code, intent, flags)
            } else {
                PendingIntent.getService(this, code, intent, flags)
            }
        }
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_tts_notification)
            .setContentTitle(if (playing) "正在朗读" else "朗读已暂停")
            .setContentText(title)
            .setStyle(NotificationCompat.BigTextStyle().bigText(title))
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_TRANSPORT)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setSound(null)
            .setVibrate(null)
            .addAction(
                if (playing) R.drawable.ic_tts_pause else R.drawable.ic_tts_play,
                if (playing) "暂停" else "继续",
                service(ACTION_TOGGLE, 2),
            )
            .addAction(R.drawable.ic_tts_stop, "停止", service(ACTION_STOP, 3))
            .build()
    }

    /** 从最近任务划掉：引擎随 Activity 销毁，听书已不可能继续，别留一条僵尸通知。 */
    override fun onTaskRemoved(rootIntent: Intent?) {
        stopPlayback()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        releaseWakeLock()
        super.onDestroy()
    }

    companion object {
        private const val TAG = "QyTtsService"

        const val ACTION_SYNC = "com.qyreader.qy_reader.tts.SYNC"
        const val ACTION_TOGGLE = "com.qyreader.qy_reader.tts.TOGGLE"
        const val ACTION_STOP = "com.qyreader.qy_reader.tts.STOP"
        const val EXTRA_PLAYING = "playing"
        const val EXTRA_TITLE = "title"

        private const val CHANNEL_ID = "qyreader_tts"
        private const val NOTIFICATION_ID = 7301
        private const val WAKE_LOCK_TIMEOUT_MS = 12 * 60 * 60 * 1000L

        /** 上一次同步过来的状态：通知栏按钮回来时服务可能已被重建，靠它拼出通知。 */
        @Volatile
        private var lastPlaying = true

        @Volatile
        private var lastTitle = "正在朗读"
    }
}

/** 服务 → Flutter 的动作转发（通知栏按钮 → Dart）。 */
object TtsPlaybackBridge {
    const val ACTION_TOGGLE = "toggle"
    const val ACTION_STOP = "stop"

    /** Dart 侧在线时的动作入口（MainActivity 注册）。 */
    @Volatile
    var sink: ((String) -> Unit)? = null

    /** Dart 侧不在时的兜底（服务自己收尾）。 */
    @Volatile
    var fallback: ((String) -> Unit)? = null

    fun dispatch(action: String) {
        val target = sink ?: fallback
        try {
            target?.invoke(action)
        } catch (e: Throwable) {
            Log.w("QyTtsService", "听书动作转发失败：$e")
        }
    }
}

/**
 * 听书保活通道（`qyreader/tts_playback`）。
 *
 * Dart → 原生：`sync {playing, title}`（朗读中：起/更新前台服务）、`stop`（撤服务）。
 * 原生 → Dart：`action`（`toggle` / `stop`，通知栏按钮）。
 */
object TtsPlaybackChannel {
    private const val NAME = "qyreader/tts_playback"
    private const val PREFS = "qyreader_tts"
    private const val KEY_NOTIF_ASKED = "notif_asked"
    private const val REQ_NOTIFICATION = 7302

    fun register(activity: Activity, messenger: BinaryMessenger) {
        val channel = MethodChannel(messenger, NAME)
        TtsPlaybackBridge.sink = { action -> channel.invokeMethod("action", action) }
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "sync" -> {
                        val args = call.arguments as? Map<*, *>
                        val playing = args?.get("playing") as? Boolean ?: true
                        val title = args?.get("title") as? String ?: ""
                        // Android 13+ 没有通知权限时前台服务照常运行，只是通知不显示；
                        // 问一次（只问一次），用户拒绝也不影响听书。
                        askNotificationPermissionOnce(activity)
                        ContextCompat.startForegroundService(
                            activity,
                            Intent(activity, TtsPlaybackService::class.java)
                                .setAction(TtsPlaybackService.ACTION_SYNC)
                                .putExtra(TtsPlaybackService.EXTRA_PLAYING, playing)
                                .putExtra(TtsPlaybackService.EXTRA_TITLE, title),
                        )
                        result.success(true)
                    }
                    "stop" -> {
                        // 听书在后台停（定时到点 / 读完 / 引擎出错）时应用可能不在前台：
                        // 走 startForegroundService（服务自己会立刻撤通知并退出）。
                        ContextCompat.startForegroundService(
                            activity,
                            Intent(activity, TtsPlaybackService::class.java)
                                .setAction(TtsPlaybackService.ACTION_STOP),
                        )
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Throwable) {
                // 不允许起前台服务（系统限制）等：退回「没有保活」，听书照常
                Log.w("QyTtsService", "听书保活不可用：$e")
                result.success(false)
            }
        }
    }

    /** Activity 销毁（引擎随之销毁）：清掉 Dart 入口并撤服务。 */
    fun release(context: Context) {
        TtsPlaybackBridge.sink = null
        try {
            context.stopService(Intent(context, TtsPlaybackService::class.java))
        } catch (e: Throwable) {
            Log.w("QyTtsService", "停听书服务失败：$e")
        }
    }

    private fun askNotificationPermissionOnce(activity: Activity) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val granted = activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        if (granted) return
        val prefs = activity.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (prefs.getBoolean(KEY_NOTIF_ASKED, false)) return
        prefs.edit().putBoolean(KEY_NOTIF_ASKED, true).apply()
        activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQ_NOTIFICATION)
    }
}

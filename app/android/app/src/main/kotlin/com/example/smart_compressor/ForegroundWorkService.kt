package com.example.smart_compressor

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.SystemClock
import kotlinx.coroutines.CompletableDeferred

internal class ForegroundWorkService : Service() {
    private var owned: Work? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val work = current
        if (work == null || intent?.getLongExtra("work", -1) != work.token) {
            stopSelf(startId)
            return START_NOT_STICKY
        }
        owned = work
        val types = if (Build.VERSION.SDK_INT >= 35) {
            (if (work.local) ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROCESSING else 0) or
                (if (work.remote) ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC else 0)
        } else {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
        }
        try {
            startForeground(NOTIFICATION, notification(), types)
            work.promoted = true
            work.ready.complete(true)
        } catch (_: RuntimeException) {
            current = null
            work.ready.complete(false)
            stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf(startId)
        interrupt("background_timeout")
    }

    override fun onDestroy() {
        interrupt("background_stopped")
        super.onDestroy()
    }

    private fun interrupt(reason: String) {
        val work = owned ?: return
        if (current !== work) return
        current = null
        work.ready.complete(false)
        if (work.promoted) work.interrupted(reason)
    }

    private fun notification(): Notification {
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, "Обработка файлов", NotificationManager.IMPORTANCE_LOW),
        )
        val open = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java)
                .addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP,
                ),
            PendingIntent.FLAG_IMMUTABLE,
        )
        return Notification.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_upload)
            .setContentTitle("Обработка файлов")
            .setContentText("Ход работы и отмена в очереди")
            .setContentIntent(open)
            .setOngoing(true)
            .setShowWhen(false)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .build()
    }

    // Service lifecycle, Flutter channel calls and interruption callbacks all run on the main thread.
    class Work(val local: Boolean, val remote: Boolean, val interrupted: (String) -> Unit) {
        val token = SystemClock.elapsedRealtimeNanos()
        val ready = CompletableDeferred<Boolean>()
        var promoted = false
    }

    companion object {
        private const val CHANNEL = "file_processing"
        private const val NOTIFICATION = 440
        private var current: Work? = null

        fun begin(context: Context, work: Work) {
            if (current != null) {
                work.ready.complete(false)
                return
            }
            current = work
            try {
                context.startForegroundService(
                    Intent(context, ForegroundWorkService::class.java).putExtra("work", work.token),
                )
            } catch (_: RuntimeException) {
                current = null
                work.ready.complete(false)
            }
        }

        fun end(context: Context, work: Work) {
            if (current !== work) return
            current = null
            work.ready.complete(false)
            context.stopService(Intent(context, ForegroundWorkService::class.java))
        }
    }
}

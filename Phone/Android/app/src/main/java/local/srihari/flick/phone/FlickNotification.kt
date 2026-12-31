package local.srihari.flick.phone

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import androidx.core.content.ContextCompat

object FlickNotification {
    private const val CHANNEL = "flick-work"
    const val STOP_ACTION = "local.srihari.flick.phone.STOP"
    private const val ID = 17

    fun showWorking(context: Context) {
        val manager = context.getSystemService(NotificationManager::class.java)
        if (android.os.Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(NotificationChannel(CHANNEL, "Flick work", NotificationManager.IMPORTANCE_LOW))
        }
        if (android.os.Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) return
        val stop = PendingIntent.getBroadcast(
            context,
            1,
            Intent(context, StopReceiver::class.java).setAction(STOP_ACTION),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        manager.notify(
            ID,
            android.app.Notification.Builder(context, CHANNEL)
                .setSmallIcon(R.drawable.ic_mark)
                .setContentTitle("Flick is working")
                .setContentText("Stop before the next touch")
                .setOngoing(true)
                .addAction(android.app.Notification.Action.Builder(null, "Stop", stop).build())
                .build(),
        )
    }

    fun clear(context: Context) {
        context.getSystemService(NotificationManager::class.java).cancel(ID)
    }
}

class StopReceiver : android.content.BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action == FlickNotification.STOP_ACTION) FlickAccessibilityService.current?.task?.stop()
    }
}

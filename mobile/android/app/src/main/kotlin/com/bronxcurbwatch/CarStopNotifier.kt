package com.bronxcurbwatch

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

/**
 * The only thing the app does when the car stereo disconnects while the app is closed: it shows this notification.
 *
 * PRIVACY (finding 14): the app holds no background location permission, so a receiver cannot learn WHERE the car is.
 * The receiver records only the event time, and this high-priority notification asks the user to open the app. Tapping it
 * brings the app to the foreground, where one ordinary foreground location fix is read ("While using the app" permission)
 * and the curb is resolved. The notification carries no coordinates, no street and no plate. It times out after 30 minutes,
 * the same age after which a queued event is discarded, because later the phone will have walked away from the car.
 */
object CarStopNotifier {
    private const val CHANNEL = "curbwatch_car_stop"
    private const val ID = 7301
    private const val TIMEOUT_MS = 30 * 60_000L

    fun show(ctx: Context) {
        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(ctx, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) return // notifications refused: the event is still queued and handled when the app is next opened
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL, ctx.getString(R.string.car_stop_channel), NotificationManager.IMPORTANCE_HIGH),
            )
        }
        val launch = ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)
            ?.apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP) } ?: return
        val pi = PendingIntent.getActivity(ctx, 0, launch, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val n = NotificationCompat.Builder(ctx, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_parking)
            .setContentTitle(ctx.getString(R.string.car_stop_title))
            .setContentText(ctx.getString(R.string.car_stop_text))
            .setStyle(NotificationCompat.BigTextStyle().bigText(ctx.getString(R.string.car_stop_text)))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_STATUS)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setAutoCancel(true)
            .setTimeoutAfter(TIMEOUT_MS)
            .setContentIntent(pi)
            .build()
        runCatching { nm.notify(ID, n) }
    }

    fun cancel(ctx: Context) {
        (ctx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager)?.cancel(ID)
    }
}

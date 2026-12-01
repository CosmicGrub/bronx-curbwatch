package com.bronxcurbwatch

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.SystemClock
import android.view.View
import android.widget.RemoteViews
import com.bronxcurbwatch.auto.AutomotiveState

/**
 * Home-screen widget: where the car is parked and a live "time until you must move" countdown.
 * It renders from the same snapshot the car UI uses (AutomotiveState.session), so it needs no extra plumbing:
 * Dart pushes the session, AutomotiveState persists it and calls [refresh].
 */
class CurbWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        AutomotiveState.init(context)
        ids.forEach { manager.updateAppWidget(it, render(context)) }
    }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        if (intent.action == ACTION_EXPIRE) {
            AutomotiveState.init(context)
            refresh(context)
        }
    }

    companion object {
        fun refresh(context: Context) {
            val mgr = AppWidgetManager.getInstance(context)
            val ids = mgr.getAppWidgetIds(ComponentName(context, CurbWidgetProvider::class.java))
            if (ids.isEmpty()) return
            val views = render(context)
            ids.forEach { mgr.updateAppWidget(it, views) }
        }

        const val ACTION_EXPIRE = "com.bronxcurbwatch.WIDGET_EXPIRE"

        private fun render(context: Context): RemoteViews {
            val v = RemoteViews(context.packageName, R.layout.widget_curb)
            val s = AutomotiveState.session
            val open = PendingIntent.getActivity(
                context, 0, Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            v.setOnClickPendingIntent(R.id.widget_root, open)
            val now = System.currentTimeMillis()
            val m = if (s == null) WidgetModel.idle()
            else WidgetModel.of(s.title, s.sideName, s.statusLine, s.expiresAtMs, now)
            v.setTextViewText(R.id.widget_title, m.title)
            v.setTextViewText(R.id.widget_status, m.status)
            val left = m.countdownMs
            if (left == null) {
                v.setViewVisibility(R.id.widget_countdown, View.GONE)
            } else {
                v.setViewVisibility(R.id.widget_countdown, View.VISIBLE)
                v.setChronometerCountDown(R.id.widget_countdown, true)
                v.setChronometer(R.id.widget_countdown, SystemClock.elapsedRealtime() + left, null, true)
            }
            scheduleExpiry(context, m.refreshAtMs)
            return v
        }

        /** Redraw once when the countdown ends (inexact alarm: needs no permission, may be late in Doze). */
        private fun scheduleExpiry(context: Context, atMs: Long?) {
            runCatching {
                val am = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
                val pi = PendingIntent.getBroadcast(
                    context, 1, Intent(context, CurbWidgetProvider::class.java).setAction(ACTION_EXPIRE),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
                if (atMs == null) am.cancel(pi) else am.set(AlarmManager.RTC, atMs, pi)
            }
        }
    }
}

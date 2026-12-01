package com.bronxcurbwatch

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

    companion object {
        fun refresh(context: Context) {
            val mgr = AppWidgetManager.getInstance(context)
            val ids = mgr.getAppWidgetIds(ComponentName(context, CurbWidgetProvider::class.java))
            if (ids.isEmpty()) return
            val views = render(context)
            ids.forEach { mgr.updateAppWidget(it, views) }
        }

        private fun render(context: Context): RemoteViews {
            val v = RemoteViews(context.packageName, R.layout.widget_curb)
            val s = AutomotiveState.session
            val open = PendingIntent.getActivity(
                context, 0, Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            v.setOnClickPendingIntent(R.id.widget_root, open)
            if (s == null) {
                v.setTextViewText(R.id.widget_title, "Bronx CurbWatch")
                v.setTextViewText(R.id.widget_status, "No car parked. Tap to open.")
                v.setViewVisibility(R.id.widget_countdown, View.GONE)
                return v
            }
            v.setTextViewText(R.id.widget_title, "Parked: ${s.title}")
            v.setTextViewText(R.id.widget_status, "${s.sideName} curb. ${s.statusLine}")
            val exp = s.expiresAtMs
            val left = if (exp == null) null else exp - System.currentTimeMillis()
            if (left != null && left > 0) {
                v.setViewVisibility(R.id.widget_countdown, View.VISIBLE)
                v.setChronometerCountDown(R.id.widget_countdown, true)
                v.setChronometer(R.id.widget_countdown, SystemClock.elapsedRealtime() + left, null, true)
            } else if (left != null) {
                v.setViewVisibility(R.id.widget_countdown, View.GONE)
                v.setTextViewText(R.id.widget_status, "Move now. ${s.statusLine}")
            } else {
                v.setViewVisibility(R.id.widget_countdown, View.GONE)
            }
            return v
        }
    }
}

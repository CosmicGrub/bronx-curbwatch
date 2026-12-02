package com.bronxcurbwatch

import android.Manifest
import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationManager
import android.os.Build
import android.os.SystemClock
import androidx.core.content.ContextCompat
import com.google.android.gms.location.ActivityRecognition
import com.google.android.gms.location.ActivityTransition
import com.google.android.gms.location.ActivityTransitionEvent
import com.google.android.gms.location.ActivityTransitionRequest
import com.google.android.gms.location.ActivityTransitionResult
import com.google.android.gms.location.DetectedActivity
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject

/**
 * Receives Google Play services Activity Recognition transitions (enter/exit of IN_VEHICLE, WALKING,
 * STILL, RUNNING, ON_BICYCLE) for the opt-in "detect parking from motion" feature. The registration is a
 * PendingIntent, so events arrive even when the app process was dead. Each event is stamped with the
 * best last-known location (no GPS tracking is started) and is delivered live when Flutter is up or
 * queued otherwise, mirroring [BluetoothAclReceiver]. Nothing leaves the device.
 */
class ActivityTransitionReceiver : BroadcastReceiver() {

    @SuppressLint("MissingPermission")
    override fun onReceive(context: Context, intent: Intent) {
        if (!ActivityTransitionResult.hasResult(intent)) return
        val res = ActivityTransitionResult.extractResult(intent) ?: return
        val loc = lastKnown(context)
        for (e in res.transitionEvents) {
            val name = activityName(e.activityType) ?: continue
            val event = HashMap<String, Any?>().apply {
                put("activity", name)
                put("transition", if (e.transitionType == ActivityTransition.ACTIVITY_TRANSITION_ENTER) "enter" else "exit")
                put("timestampMs", eventTimeMs(e))
                put("lat", loc?.latitude)
                put("lng", loc?.longitude)
                put("accuracyM", loc?.takeIf { it.hasAccuracy() }?.accuracy?.toDouble())
                put("fixAgeMs", loc?.let { (System.currentTimeMillis() - it.time).coerceAtLeast(0) })
            }
            val ch = bridge
            if (ch != null) {
                ch.invokeMethod("onActivityTransition", event, object : MethodChannel.Result {
                    override fun success(result: Any?) {}
                    override fun error(c: String, m: String?, d: Any?) = enqueue(context, event)
                    override fun notImplemented() = enqueue(context, event)
                })
            } else enqueue(context, event)
        }
    }

    private fun eventTimeMs(e: ActivityTransitionEvent): Long {
        val ageMs = (SystemClock.elapsedRealtimeNanos() - e.elapsedRealTimeNanos) / 1_000_000
        return System.currentTimeMillis() - ageMs.coerceAtLeast(0)
    }

    private fun activityName(type: Int): String? = when (type) {
        DetectedActivity.IN_VEHICLE -> "in_vehicle"
        DetectedActivity.ON_BICYCLE -> "on_bicycle"
        DetectedActivity.WALKING -> "walking"
        DetectedActivity.RUNNING -> "running"
        DetectedActivity.STILL -> "still"
        else -> null
    }

    @SuppressLint("MissingPermission")
    private fun lastKnown(ctx: Context): Location? {
        if (ContextCompat.checkSelfPermission(ctx, Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) return null
        val lm = ctx.getSystemService(Context.LOCATION_SERVICE) as LocationManager
        return listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER, LocationManager.PASSIVE_PROVIDER)
            .mapNotNull { runCatching { lm.getLastKnownLocation(it) }.getOrNull() }
            .filter { System.currentTimeMillis() - it.time < MAX_FIX_AGE_MS } // an older fix can be far from the car
            // getAccuracy() is 0.0 when the provider reports none: that must not win as "most accurate".
            .minByOrNull { if (it.hasAccuracy()) it.accuracy else Float.MAX_VALUE }
    }

    companion object {
        private const val PREFS = "curbwatch_motion"
        private const val ACTION = "com.bronxcurbwatch.ACTIVITY_TRANSITION"
        private const val MAX_FIX_AGE_MS = 90_000L
        private const val MAX_QUEUED_EVENT_AGE_MS = 30 * 60_000L
        @Volatile var bridge: MethodChannel? = null

        fun isEnabled(ctx: Context): Boolean = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean("enabled", false)
        private fun setEnabled(ctx: Context, v: Boolean) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean("enabled", v).apply()

        fun playServicesAvailable(ctx: Context): Boolean =
            GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(ctx) == ConnectionResult.SUCCESS

        fun hasPermission(ctx: Context): Boolean =
            Build.VERSION.SDK_INT < 29 ||
                ContextCompat.checkSelfPermission(ctx, Manifest.permission.ACTIVITY_RECOGNITION) == PackageManager.PERMISSION_GRANTED

        // The system fills the result into the intent extras, so the PendingIntent must be mutable on API 31+.
        private fun pendingIntent(ctx: Context): PendingIntent {
            val i = Intent(ctx, ActivityTransitionReceiver::class.java).setAction(ACTION)
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
            return PendingIntent.getBroadcast(ctx, 0, i, flags)
        }

        private fun request(): ActivityTransitionRequest {
            val types = listOf(
                DetectedActivity.IN_VEHICLE, DetectedActivity.WALKING, DetectedActivity.STILL,
                DetectedActivity.RUNNING, DetectedActivity.ON_BICYCLE,
            )
            val list = types.flatMap { t ->
                listOf(
                    ActivityTransition.Builder().setActivityType(t).setActivityTransition(ActivityTransition.ACTIVITY_TRANSITION_ENTER).build(),
                    ActivityTransition.Builder().setActivityType(t).setActivityTransition(ActivityTransition.ACTIVITY_TRANSITION_EXIT).build(),
                )
            }
            return ActivityTransitionRequest(list)
        }

        /** Registers for transitions. [done] gets true on success, false when permission / Play services are missing or the call fails. */
        @SuppressLint("MissingPermission")
        fun register(ctx: Context, done: (Boolean) -> Unit) {
            if (!hasPermission(ctx) || !playServicesAvailable(ctx)) { done(false); return }
            try {
                ActivityRecognition.getClient(ctx).requestActivityTransitionUpdates(request(), pendingIntent(ctx))
                    .addOnSuccessListener { setEnabled(ctx, true); done(true) }
                    .addOnFailureListener { done(false) }
            } catch (_: SecurityException) { done(false) }
        }

        @SuppressLint("MissingPermission")
        fun unregister(ctx: Context) {
            setEnabled(ctx, false)
            // Privacy: queued events carry locations; turning the feature off must not leave them behind.
            ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().remove("queue").apply()
            runCatching { ActivityRecognition.getClient(ctx).removeActivityTransitionUpdates(pendingIntent(ctx)) }
        }

        /**
         * "Delete all my data": stop the transition updates and erase everything this receiver stored (the enabled flag and
         * the queued events, which carry locations). True only when the write reached disk (commit) and nothing is left.
         */
        @SuppressLint("MissingPermission")
        @Synchronized
        fun wipe(ctx: Context): Boolean {
            runCatching { ActivityRecognition.getClient(ctx).removeActivityTransitionUpdates(pendingIntent(ctx)) }
            val p = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            return p.edit().clear().commit() && p.all.isEmpty()
        }

        @Synchronized
        fun enqueue(ctx: Context, event: Map<String, Any?>) {
            val p = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val arr = runCatching { JSONArray(p.getString("queue", "[]")) }.getOrDefault(JSONArray())
            val o = JSONObject()
            event.forEach { (k, v) -> o.put(k, v ?: JSONObject.NULL) }
            arr.put(o)
            while (arr.length() > 40) arr.remove(0)
            p.edit().putString("queue", arr.toString()).apply()
        }

        @Synchronized
        fun drain(ctx: Context): List<Map<String, Any?>> {
            val p = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val arr = runCatching { JSONArray(p.getString("queue", "[]")) }.getOrDefault(JSONArray())
            p.edit().remove("queue").apply()
            val cutoff = System.currentTimeMillis() - MAX_QUEUED_EVENT_AGE_MS
            return (0 until arr.length()).map { i ->
                val o = arr.getJSONObject(i)
                o.keys().asSequence().associateWith { k -> if (o.isNull(k)) null else o.get(k) }
            }.filter { ((it["timestampMs"] as? Number)?.toLong() ?: 0L) >= cutoff } // stale events are useless and hold old locations
        }
    }
}

/** Activity-recognition registrations do not survive a reboot or app update: re-arm when the user had it on. */
class ActivityBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_MY_PACKAGE_REPLACED ->
                if (ActivityTransitionReceiver.isEnabled(context)) {
                    // goAsync keeps the process alive until Play services has answered; register() calls the callback exactly once.
                    val pending = goAsync()
                    ActivityTransitionReceiver.register(context.applicationContext) { pending.finish() }
                }
        }
    }
}

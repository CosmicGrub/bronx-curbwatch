package com.bronxcurbwatch

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationManager
import android.os.Build
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject

/**
 * Manifest-registered (ACL broadcasts are exempt from the implicit-broadcast ban) so the car-stereo
 * disconnect that marks "I just parked" is captured even when the app process is dead. The event,
 * with the best last-known location, is delivered live when Flutter is up and queued otherwise.
 */
class BluetoothAclReceiver : BroadcastReceiver() {

    @SuppressLint("MissingPermission")
    override fun onReceive(context: Context, intent: Intent) {
        val connected = when (intent.action) {
            BluetoothDevice.ACTION_ACL_CONNECTED -> true
            BluetoothDevice.ACTION_ACL_DISCONNECTED -> false
            else -> return
        }
        val device: BluetoothDevice? = if (Build.VERSION.SDK_INT >= 33)
            intent.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE, BluetoothDevice::class.java)
        else @Suppress("DEPRECATION") intent.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE)
        val address = device?.address ?: return
        if (address != target(context)) return

        val loc = if (connected) null else lastKnown(context)
        val event = HashMap<String, Any?>().apply {
            put("type", if (connected) "connected" else "disconnected")
            put("address", address)
            put("timestampMs", System.currentTimeMillis())
            put("lat", loc?.latitude)
            put("lng", loc?.longitude)
            put("accuracyM", loc?.takeIf { it.hasAccuracy() }?.accuracy?.toDouble())
        }
        val ch = bridge
        if (ch != null) {
            ch.invokeMethod("onBluetoothEvent", event, object : MethodChannel.Result {
                override fun success(result: Any?) {}
                override fun error(c: String, m: String?, d: Any?) = enqueue(context, event)
                override fun notImplemented() = enqueue(context, event)
            })
        } else enqueue(context, event)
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
        private const val PREFS = "curbwatch_bt"
        private const val MAX_FIX_AGE_MS = 90_000L
        private const val MAX_QUEUED_EVENT_AGE_MS = 30 * 60_000L
        @Volatile var bridge: MethodChannel? = null

        fun target(ctx: Context): String? = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString("target", null)

        fun setTarget(ctx: Context, address: String?) {
            ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().apply {
                if (address == null) remove("target") else putString("target", address)
            }.apply()
        }

        /**
         * "Delete all my data": forget the chosen car stereo and any queued events (they carry locations).
         * True only when the write reached disk (commit) and nothing is left.
         */
        @Synchronized
        fun wipe(ctx: Context): Boolean {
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
            while (arr.length() > 20) arr.remove(0)
            p.edit().putString("queue", arr.toString()).apply()
        }

        @Synchronized
        fun drain(ctx: Context): List<Map<String, Any?>> {
            val p = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val arr = runCatching { JSONArray(p.getString("queue", "[]")) }.getOrDefault(JSONArray())
            p.edit().remove("queue").apply()
            // A disconnect queued hours ago must not start a parking session now (it also holds an old location).
            val cutoff = System.currentTimeMillis() - MAX_QUEUED_EVENT_AGE_MS
            return (0 until arr.length()).map { i ->
                val o = arr.getJSONObject(i)
                o.keys().asSequence().associateWith { k -> if (o.isNull(k)) null else o.get(k) }
            }.filter { ((it["timestampMs"] as? Number)?.toLong() ?: 0L) >= cutoff }
        }
    }
}

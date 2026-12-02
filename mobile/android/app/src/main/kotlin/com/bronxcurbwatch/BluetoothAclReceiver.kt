package com.bronxcurbwatch

import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject

/**
 * Manifest-registered (ACL broadcasts are exempt from the implicit-broadcast ban) so the car-stereo
 * disconnect that marks "I just parked" is captured even when the app process is dead. The event is delivered live
 * when Flutter is up and queued otherwise.
 *
 * PRIVACY / CAPABILITY CHANGE (finding 14): this receiver NO LONGER READS LOCATION. ACCESS_BACKGROUND_LOCATION was removed
 * from the manifest, and without it Android 10+ returns no fix to a background receiver anyway, so the old
 * getLastKnownLocation call only worked for users who had hand-granted "Allow all the time". The event now holds the time
 * and the device address only. The app reads one foreground fix when the user opens it, or taps the notification this
 * receiver posts ([CarStopNotifier]). Lost capability: a disconnect no longer pins the exact spot while the phone is in a
 * pocket; the spot is the position at the moment the user opens the app (if that is within a few minutes the app pins
 * it, otherwise it asks "Park here?").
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

        val event = HashMap<String, Any?>().apply {
            put("type", if (connected) "connected" else "disconnected")
            put("address", address)
            put("timestampMs", System.currentTimeMillis())
        }
        if (!connected) CarStopNotifier.show(context) // ask the user to open the app: the position is read there, in the foreground
        val ch = bridge
        if (ch != null) {
            ch.invokeMethod("onBluetoothEvent", event, object : MethodChannel.Result {
                override fun success(result: Any?) {}
                override fun error(c: String, m: String?, d: Any?) = enqueue(context, event)
                override fun notImplemented() = enqueue(context, event)
            })
        } else enqueue(context, event)
    }

    companion object {
        private const val PREFS = "curbwatch_bt"
        private const val MAX_QUEUED_EVENT_AGE_MS = 30 * 60_000L
        @Volatile var bridge: MethodChannel? = null

        fun target(ctx: Context): String? = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString("target", null)

        fun setTarget(ctx: Context, address: String?) {
            ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().apply {
                if (address == null) remove("target") else putString("target", address)
            }.apply()
        }

        /**
         * "Delete all my data": forget the chosen car stereo and any queued events (they hold only times and the device address).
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

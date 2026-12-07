package com.bronxcurbwatch.auto

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.CopyOnWriteArraySet

/** One selectable curb on the Android Auto place list. Keys mirror the Dart `AutomotiveBridge` payload. */
data class CurbItem(
    val segmentId: String,
    val oppositeSegmentId: String?,
    val title: String,
    val subtitle: String,
    val detail: String,
    val lat: Double,
    val lng: Double,
    val distanceM: Double,
    val verdict: String,          // "allowed" | "unsure" | "restricted" | "forbidden"
    val sideName: String,
    val oppositeSideName: String,
) {
    fun toJson(): JSONObject = JSONObject()
        .put("segmentId", segmentId).put("oppositeSegmentId", oppositeSegmentId ?: JSONObject.NULL)
        .put("title", title).put("subtitle", subtitle).put("detail", detail)
        .put("lat", lat).put("lng", lng).put("distanceM", distanceM).put("verdict", verdict)
        .put("sideName", sideName).put("oppositeSideName", oppositeSideName)

    companion object {
        fun fromMap(m: Map<*, *>): CurbItem? {
            val id = m["segmentId"] as? String ?: return null
            return CurbItem(
                segmentId = id,
                oppositeSegmentId = m["oppositeSegmentId"] as? String,
                title = m["title"] as? String ?: "Curb",
                subtitle = m["subtitle"] as? String ?: "",
                detail = m["detail"] as? String ?: "",
                lat = (m["lat"] as? Number)?.toDouble() ?: return null,
                lng = (m["lng"] as? Number)?.toDouble() ?: return null,
                distanceM = (m["distanceM"] as? Number)?.toDouble() ?: 0.0,
                verdict = m["verdict"] as? String ?: "restricted",
                sideName = m["sideName"] as? String ?: "Side A",
                oppositeSideName = m["oppositeSideName"] as? String ?: "Side B",
            )
        }

        fun fromJson(o: JSONObject): CurbItem? = fromMap(o.keys().asSequence().associateWith { k ->
            if (o.isNull(k)) null else o.get(k)
        })
    }
}

/** The active parking session mirrored from Flutter. */
data class ParkedSession(
    val segmentId: String,
    val title: String,
    val sideName: String,
    val oppositeSideName: String,
    val statusLine: String,
    val lat: Double,
    val lng: Double,
    val expiresAtMs: Long?,
) {
    fun toJson(): JSONObject = JSONObject()
        .put("segmentId", segmentId).put("title", title).put("sideName", sideName)
        .put("oppositeSideName", oppositeSideName).put("statusLine", statusLine)
        .put("lat", lat).put("lng", lng).put("expiresAtMs", expiresAtMs ?: JSONObject.NULL)

    companion object {
        fun fromMap(m: Map<*, *>): ParkedSession? {
            if (m["active"] == false) return null
            return ParkedSession(
                segmentId = m["segmentId"] as? String ?: return null,
                title = m["title"] as? String ?: "Parked car",
                sideName = m["sideName"] as? String ?: "Side A",
                oppositeSideName = m["oppositeSideName"] as? String ?: "Side B",
                statusLine = m["statusLine"] as? String ?: "",
                lat = (m["lat"] as? Number)?.toDouble() ?: 0.0,
                lng = (m["lng"] as? Number)?.toDouble() ?: 0.0,
                expiresAtMs = (m["expiresAtMs"] as? Number)?.toLong(),
            )
        }
    }
}

/**
 * Process-wide store shared by the Flutter activity and the Car App service.
 *
 * Dart pushes snapshots in (`updateNearbyCurbs`, `updateSession`); the car UI renders from here, so it
 * keeps working when the car launches the service while the phone UI is not running. Car actions go
 * out through the live MethodChannel when Flutter is up, otherwise they are queued in SharedPreferences
 * and drained by Dart on its next start (`drainPendingActions`).
 */
object AutomotiveState {
    private const val PREFS = "curbwatch_auto"
    private const val K_CURBS = "curbs"
    private const val K_SESSION = "session"
    private const val K_USER = "user"
    private const val K_AT = "curbsAtMs"
    private const val K_PENDING = "pending"
    private const val MAX_PENDING = 50
    private const val MAX_PENDING_AGE_MS = 30 * 60_000L
    /** Nearby curbs and the last user position are throw-away hand-off data: they are forgotten after this long. */
    private const val MAX_CURB_AGE_MS = 2 * 60 * 60_000L

    @Volatile var curbs: List<CurbItem> = emptyList(); private set
    @Volatile var curbsAtMs: Long = 0L; private set      // when the phone last pushed curbs (0 = never); shown as data age in the car
    @Volatile var session: ParkedSession? = null; private set
    @Volatile var userLat: Double? = null; private set
    @Volatile var userLng: Double? = null; private set
    @Volatile var channel: MethodChannel? = null

    private var loaded = false
    private val listeners = CopyOnWriteArraySet<() -> Unit>()
    private val main = Handler(Looper.getMainLooper())

    @Synchronized
    fun init(ctx: Context) {
        if (loaded) return
        val p = ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        runCatching {
            val arr = JSONArray(p.getString(K_CURBS, "[]"))
            curbs = (0 until arr.length()).mapNotNull { CurbItem.fromJson(arr.getJSONObject(it)) }
        }
        curbsAtMs = p.getLong(K_AT, 0L)
        if (curbsAtMs > 0L && System.currentTimeMillis() - curbsAtMs > MAX_CURB_AGE_MS) {
            // Stale hand-off data: drop it from memory and from disk instead of keeping a location trail on the phone.
            curbs = emptyList(); curbsAtMs = 0L
            p.edit().remove(K_CURBS).remove(K_USER).remove(K_AT).apply()
        } else {
            runCatching {
                p.getString(K_USER, null)?.let { u ->
                    val o = JSONObject(u); userLat = o.getDouble("lat"); userLng = o.getDouble("lng")
                }
            }
        }
        runCatching {
            p.getString(K_SESSION, null)?.let { s ->
                val o = JSONObject(s)
                session = ParkedSession.fromMap(o.keys().asSequence().associateWith { k -> if (o.isNull(k)) null else o.get(k) })
            }
        }
        loaded = true
    }

    fun addListener(l: () -> Unit) { listeners.add(l) }
    fun removeListener(l: () -> Unit) { listeners.remove(l) }
    private fun notifyChanged() = main.post { listeners.forEach { it() } }

    fun updateCurbs(ctx: Context, items: List<CurbItem>, lat: Double?, lng: Double?) {
        init(ctx)
        curbs = items
        curbsAtMs = System.currentTimeMillis()
        userLat = lat; userLng = lng
        val p = ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
        p.putString(K_CURBS, JSONArray(items.map { it.toJson() }).toString())
        p.putLong(K_AT, curbsAtMs)
        if (lat != null && lng != null) p.putString(K_USER, JSONObject().put("lat", lat).put("lng", lng).toString()) else p.remove(K_USER)
        p.apply()
        notifyChanged()
    }

    fun updateSession(ctx: Context, s: ParkedSession?) {
        init(ctx)
        session = s
        val p = ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
        if (s == null) p.remove(K_SESSION) else p.putString(K_SESSION, s.toJson().toString())
        p.apply()
        runCatching { com.bronxcurbwatch.CurbWidgetProvider.refresh(ctx.applicationContext) }
        notifyChanged()
    }

    /**
     * Car -> Flutter. Falls back to a durable queue when no Dart handler answers.
     * [onResult] runs on the main thread with true when the app handled it, false when it was only queued
     * (the phone app is not running; the action applies when it next opens, for up to 30 minutes).
     */
    fun dispatch(ctx: Context, method: String, args: Map<String, Any?>, onResult: ((Boolean) -> Unit)? = null) {
        val ch = channel
        if (ch == null) { enqueue(ctx, method, args); main.post { onResult?.invoke(false) }; return }
        main.post {
            ch.invokeMethod(method, args, object : MethodChannel.Result {
                override fun success(result: Any?) { onResult?.invoke(true) }
                override fun error(code: String, message: String?, details: Any?) { enqueue(ctx, method, args); onResult?.invoke(false) }
                override fun notImplemented() { enqueue(ctx, method, args); onResult?.invoke(false) }
            })
        }
    }

    @Synchronized
    private fun enqueue(ctx: Context, method: String, args: Map<String, Any?>) {
        val p = ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val arr = runCatching { JSONArray(p.getString(K_PENDING, "[]")) }.getOrDefault(JSONArray())
        arr.put(JSONObject().put("method", method).put("args", JSONObject(args.filterValues { it != null })).put("ts", System.currentTimeMillis()))
        while (arr.length() > MAX_PENDING) arr.remove(0)
        p.edit().putString(K_PENDING, arr.toString()).apply()
    }

    @Synchronized
    fun drainPending(ctx: Context): List<Map<String, Any?>> {
        val p = ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val arr = runCatching { JSONArray(p.getString(K_PENDING, "[]")) }.getOrDefault(JSONArray())
        p.edit().remove(K_PENDING).apply()
        // A "park here" / "departure" tapped in the car hours ago must not be replayed as if it just happened.
        val cutoff = System.currentTimeMillis() - MAX_PENDING_AGE_MS
        return (0 until arr.length()).map { i -> arr.getJSONObject(i) }
            .filter { it.optLong("ts", 0L) >= cutoff }
            .map { o ->
                val a = o.getJSONObject("args")
                mapOf("method" to o.getString("method"), "args" to a.keys().asSequence().associateWith { k -> a.get(k) })
            }
    }

    /**
     * "Delete all my data": forget the last map position, nearby curbs, parked session and queued car actions.
     * Returns true only when the write reached disk (commit, not the asynchronous apply) and nothing is left in the file.
     */
    @Synchronized
    fun wipe(ctx: Context): Boolean {
        curbs = emptyList(); curbsAtMs = 0L; session = null; userLat = null; userLng = null
        val p = ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val clean = p.edit().clear().commit() && p.all.isEmpty()
        runCatching { com.bronxcurbwatch.CurbWidgetProvider.refresh(ctx.applicationContext) }
        notifyChanged()
        return clean
    }
}

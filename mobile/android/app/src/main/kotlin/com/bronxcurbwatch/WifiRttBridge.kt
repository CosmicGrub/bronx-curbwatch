package com.bronxcurbwatch

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.net.wifi.ScanResult
import android.net.wifi.WifiManager
import android.net.wifi.rtt.RangingRequest
import android.net.wifi.rtt.RangingResult
import android.net.wifi.rtt.RangingResultCallback
import android.net.wifi.rtt.WifiRttManager
import android.os.Build
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executor

/**
 * Channel `com.bronxcurbwatch/rtt`
 *   scan()                       -> [{ssid,bssid,rssi,mc}]   (last scan results; triggers a throttled rescan)
 *   range({bssids:[...]})        -> [{bssid,distanceMm,stdDevMm,rssi}]  IEEE 802.11mc FTM ranging
 *   capabilities()               -> {rtt: bool, wifiEnabled: bool, sdk: int}
 */
class WifiRttBridge(private val ctx: Context) : MethodChannel.MethodCallHandler {

    private val wifi = ctx.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
    // MethodChannel.Result must be completed on the platform (main) thread. Ranging callbacks run on this executor, so it is
    // the main executor: a worker-thread executor made result.success() run off the UI thread.
    private val executor: Executor = ContextCompat.getMainExecutor(ctx)

    private fun hasLocation() = ContextCompat.checkSelfPermission(ctx, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED

    @SuppressLint("MissingPermission")
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "capabilities" -> result.success(mapOf(
                "rtt" to (Build.VERSION.SDK_INT >= 28 && ctx.packageManager.hasSystemFeature(PackageManager.FEATURE_WIFI_RTT)),
                "wifiEnabled" to wifi.isWifiEnabled,
                "sdk" to Build.VERSION.SDK_INT,
            ))
            "scan" -> {
                if (!hasLocation()) { result.error("permission", "ACCESS_FINE_LOCATION required", null); return }
                @Suppress("DEPRECATION") runCatching { wifi.startScan() }
                result.success(wifi.scanResults.map { it.toMap() })
            }
            "range" -> range(call, result)
            else -> result.notImplemented()
        }
    }

    private fun ScanResult.toMap(): Map<String, Any?> = mapOf(
        "ssid" to (if (Build.VERSION.SDK_INT >= 33) wifiSsid?.toString()?.trim('"') else @Suppress("DEPRECATION") SSID),
        "bssid" to BSSID?.lowercase(),
        "rssi" to level,
        "mc" to (Build.VERSION.SDK_INT >= 28 && is80211mcResponder),
    )

    @SuppressLint("MissingPermission")
    private fun range(call: MethodCall, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 28 || !ctx.packageManager.hasSystemFeature(PackageManager.FEATURE_WIFI_RTT)) {
            result.success(emptyList<Map<String, Any?>>()); return
        }
        if (!hasLocation()) { result.error("permission", "ACCESS_FINE_LOCATION required", null); return }
        val rtt = ctx.getSystemService(Context.WIFI_RTT_RANGING_SERVICE) as? WifiRttManager
        if (rtt == null || !rtt.isAvailable) { result.success(emptyList<Map<String, Any?>>()); return }

        val wanted = (call.argument<List<String>>("bssids") ?: emptyList()).map { it.lowercase() }.toSet()
        val aps = wifi.scanResults.filter { it.is80211mcResponder && (wanted.isEmpty() || it.BSSID?.lowercase() in wanted) }
            .sortedByDescending { it.level }.take(RangingRequest.getMaxPeers())
        if (aps.isEmpty()) { result.success(emptyList<Map<String, Any?>>()); return }

        val req = RangingRequest.Builder().addAccessPoints(aps).build()
        rtt.startRanging(req, executor, object : RangingResultCallback() {
            override fun onRangingFailure(code: Int) = result.success(emptyList<Map<String, Any?>>())
            override fun onRangingResults(results: MutableList<RangingResult>) {
                result.success(results.filter { it.status == RangingResult.STATUS_SUCCESS }.map {
                    mapOf("bssid" to it.macAddress?.toString()?.lowercase(), "distanceMm" to it.distanceMm,
                        "stdDevMm" to it.distanceStdDevMm, "rssi" to it.rssi)
                })
            }
        })
    }
}

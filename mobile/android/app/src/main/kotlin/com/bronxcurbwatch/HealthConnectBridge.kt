package com.bronxcurbwatch

import android.app.Activity
import android.content.Intent
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.PermissionController
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.StepsRecord
import androidx.health.connect.client.request.AggregateRequest
import androidx.health.connect.client.time.TimeRangeFilter
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import java.time.LocalDate
import java.time.ZoneId

/**
 * Samsung Health / Galaxy Watch steps, through Android's Health Connect (Samsung Health writes the watch's steps there).
 * Shares the channel `com.bronxcurbwatch/steps` (see [StepCounterBridge], which forwards the `hc*` methods here):
 *   hcStatus()            -> int    3 ready, 2 needs an update, 1 not available
 *   hcHasPermission()     -> bool   READ_STEPS already allowed
 *   hcRequestPermission() -> bool   shows the system's one-time sheet; true when allowed
 *   hcDailySteps(days)    -> list   step totals, index 0 = today; null entries when a day can't be read
 *
 * Read only, steps only, foreground only, on this phone. Health Connect merges the watch and the phone itself, so the
 * totals never count a step twice.
 */
class HealthConnectBridge(private val activity: Activity) {
    private val permission = HealthPermission.getReadPermission(StepsRecord::class)
    private val contract = PermissionController.createRequestPermissionResultContract()
    private var pending: MethodChannel.Result? = null
    private val scope = CoroutineScope(Dispatchers.Main)

    private fun client(): HealthConnectClient? =
        if (HealthConnectClient.getSdkStatus(activity) == HealthConnectClient.SDK_AVAILABLE) HealthConnectClient.getOrCreate(activity) else null

    fun handle(method: String, days: Int, result: MethodChannel.Result): Boolean {
        when (method) {
            "hcStatus" -> result.success(HealthConnectClient.getSdkStatus(activity))
            "hcHasPermission" -> scope.launch {
                result.success(try { client()?.permissionController?.getGrantedPermissions()?.contains(permission) == true } catch (e: Exception) { false })
            }
            "hcRequestPermission" -> requestPermission(result)
            "hcDailySteps" -> scope.launch { result.success(dailySteps(days.coerceIn(1, 7))) }
            else -> return false
        }
        return true
    }

    private fun requestPermission(result: MethodChannel.Result) {
        if (client() == null) { result.success(false); return }
        if (pending != null) { result.success(false); return }
        scope.launch {
            val c = client()
            if (c?.permissionController?.getGrantedPermissions()?.contains(permission) == true) { result.success(true); return@launch }
            pending = result
            try {
                activity.startActivityForResult(contract.createIntent(activity, setOf(permission)), REQUEST)
            } catch (e: Exception) {
                pending = null
                result.success(false)
            }
        }
    }

    /** Called from MainActivity.onActivityResult. Returns true when the result was ours. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST) return false
        val r = pending ?: return true
        pending = null
        r.success(try { contract.parseResult(resultCode, data).contains(permission) } catch (e: Exception) { false })
        return true
    }

    private suspend fun dailySteps(days: Int): List<Long?> {
        val c = client() ?: return List(days) { null }
        val zone = ZoneId.systemDefault()
        val today = LocalDate.now(zone)
        return List(days) { i ->
            try {
                val d = today.minusDays(i.toLong())
                val agg = c.aggregate(AggregateRequest(
                    metrics = setOf(StepsRecord.COUNT_TOTAL),
                    timeRangeFilter = TimeRangeFilter.between(d.atStartOfDay(zone).toLocalDateTime(), d.plusDays(1).atStartOfDay(zone).toLocalDateTime())))
                agg[StepsRecord.COUNT_TOTAL] ?: 0L
            } catch (e: Exception) {
                null
            }
        }
    }

    private companion object { const val REQUEST = 7311 }
}

// Host check for the Android widget's pure model (no Android, no JUnit). Run: bash tools/gaps/check_widget_model.sh
import com.bronxcurbwatch.WidgetModel

private var failures = 0
private fun check(name: String, ok: Boolean) { println((if (ok) "PASS " else "FAIL ") + name); if (!ok) failures++ }

fun main() {
    val now = 1_000_000L
    val idle = WidgetModel.idle()
    check("idle title/status", idle.title == "Bronx CurbWatch" && idle.status == "No car parked. Tap to open." && idle.countdownMs == null && idle.refreshAtMs == null)

    val live = WidgetModel.of("Webster Ave", "North", "Allowed until 4 PM", now + 90_000, now)
    check("live: countdown equals time left", live.countdownMs == 90_000L)
    check("live: redraw scheduled just after the deadline", live.refreshAtMs == now + 91_000)
    check("live: title and status carry block, side, verdict", live.title == "Parked: Webster Ave" && live.status == "North curb. Allowed until 4 PM")

    val expired = WidgetModel.of("Webster Ave", "North", "Allowed until 4 PM", now - 1, now)
    check("expired: says Move now, no countdown, no further alarm", expired.status.startsWith("Move now.") && expired.countdownMs == null && expired.refreshAtMs == null)
    check("exactly at the deadline counts as expired", WidgetModel.of("A", "N", "x", now, now).countdownMs == null)

    val noDeadline = WidgetModel.of("A", "South", "No rule found", null, now)
    check("no deadline: status only", noDeadline.countdownMs == null && noDeadline.refreshAtMs == null && noDeadline.status == "South curb. No rule found")
    check("blank status line: no trailing space", WidgetModel.of("A", "South", "  ", null, now).status == "South curb.")
    check("blank status when expired", WidgetModel.of("A", "South", "", now - 5, now).status == "Move now.")
    if (failures > 0) { println("$failures failed"); kotlin.system.exitProcess(1) }
    println("all widget model checks passed")
}

package com.bronxcurbwatch

/** What the home-screen widget shows. Pure (no Android classes) so it is unit-testable on the JVM. */
data class WidgetModel(
    val title: String,
    val status: String,
    /** Milliseconds until the deadline, shown as a live countdown; null = no countdown. */
    val countdownMs: Long?,
    /** When the widget must be redrawn so an expired countdown does not run into negative time; null = never. */
    val refreshAtMs: Long?,
) {
    companion object {
        const val IDLE_TITLE = "Bronx CurbWatch"
        const val IDLE_STATUS = "No car parked. Tap to open."

        fun idle() = WidgetModel(IDLE_TITLE, IDLE_STATUS, null, null)

        fun of(title: String, sideName: String, statusLine: String, expiresAtMs: Long?, nowMs: Long): WidgetModel {
            val head = "Parked: $title"
            val line = statusLine.trim()
            val base = if (line.isEmpty()) "$sideName curb." else "$sideName curb. $line"
            if (expiresAtMs == null) return WidgetModel(head, base, null, null)
            val left = expiresAtMs - nowMs
            // Deadline passed (or is this second): say so plainly and drop the countdown; a Chronometer would show -0:01.
            if (left <= 0) return WidgetModel(head, if (line.isEmpty()) "Move now." else "Move now. $line", null, null)
            return WidgetModel(head, base, left, expiresAtMs + 1_000L)
        }
    }
}

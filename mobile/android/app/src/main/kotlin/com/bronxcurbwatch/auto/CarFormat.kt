package com.bronxcurbwatch.auto

/** Pure text helpers for the car screens (JVM-testable; no Android types). */
object CarFormat {
    const val STALE_AFTER_MS = 10 * 60_000L
    const val DISCLAIMER_TITLE = "Street signs always rule"
    const val DISCLAIMER_TEXT = "Read the posted sign before you leave the car."

    /** Age of the phone's last push: "now", "12 min ago", "2 h ago", or "no phone data". */
    fun ageLabel(nowMs: Long, atMs: Long): String {
        if (atMs <= 0L) return "no phone data"
        val min = ((nowMs - atMs).coerceAtLeast(0L)) / 60_000L
        return when {
            min < 1 -> "now"
            min < 60 -> "$min min ago"
            min < 24 * 60 -> "${min / 60} h ago"
            else -> "${min / (24 * 60)} d ago"
        }
    }

    fun isStale(nowMs: Long, atMs: Long): Boolean = atMs <= 0L || nowMs - atMs > STALE_AFTER_MS

    /** Header title of the list screen: carries the disclaimer and the data age (the template has no footer). Kept short for the car header. */
    fun listTitle(nowMs: Long, atMs: Long): String =
        if (isStale(nowMs, atMs)) "OLD DATA ${ageLabel(nowMs, atMs)} · signs rule"
        else "Signs rule · updated ${ageLabel(nowMs, atMs)}"
}

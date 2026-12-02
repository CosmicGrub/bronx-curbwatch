package com.bronxcurbwatch.auto

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CarFormatTest {
    private val t0 = 1_000_000_000_000L

    @Test fun ageLabels() {
        assertEquals("no phone data", CarFormat.ageLabel(t0, 0L))
        assertEquals("now", CarFormat.ageLabel(t0, t0 - 30_000))
        assertEquals("5 min ago", CarFormat.ageLabel(t0, t0 - 5 * 60_000))
        assertEquals("2 h ago", CarFormat.ageLabel(t0, t0 - 125 * 60_000))
        assertEquals("3 d ago", CarFormat.ageLabel(t0, t0 - 3 * 24 * 60 * 60_000L))
        assertEquals("now", CarFormat.ageLabel(t0, t0 + 60_000)) // clock skew never goes negative
    }

    @Test fun staleness() {
        assertFalse(CarFormat.isStale(t0, t0 - 9 * 60_000))
        assertTrue(CarFormat.isStale(t0, t0 - 11 * 60_000))
        assertTrue(CarFormat.isStale(t0, 0L))
    }

    @Test fun titleCarriesDisclaimerAndAgeAndStaysShort() {
        val fresh = CarFormat.listTitle(t0, t0 - 2 * 60_000)
        val old = CarFormat.listTitle(t0, t0 - 3 * 60 * 60_000)
        assertTrue(fresh.contains("Signs rule") && fresh.contains("2 min ago"))
        assertTrue(old.startsWith("OLD DATA") && old.contains("signs rule"))
        assertTrue(fresh.length <= 40 && old.length <= 40)
    }
}

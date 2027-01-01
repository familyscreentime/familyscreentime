package org.familyscreentime

import org.junit.Assert.assertEquals
import org.junit.Test

class RestartDelayTest {
    @Test
    fun startsAgainSoonThenLessOften() {
        val d = RestartDelay()
        d.connected(0)
        assertEquals(1_000L, d.gone(600_000))
        // Gone again before it even connected.
        assertEquals(2_000L, d.gone(603_000))
        assertEquals(4_000L, d.gone(606_000))
        d.connected(611_000)
        assertEquals(8_000L, d.gone(615_000))
        assertEquals(15_000L, d.gone(625_000))
        assertEquals(15_000L, d.gone(641_000))
        // It ran for a while: soon again.
        d.connected(660_000)
        assertEquals(1_000L, d.gone(720_000))
    }
}

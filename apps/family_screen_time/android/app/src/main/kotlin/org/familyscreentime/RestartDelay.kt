package org.familyscreentime

/**
 * How long to wait before starting the monitor again once Android stopped
 * it: a second at first, twice as long each time it goes again within a
 * minute, so that a device out of memory is not kept busy starting it.
 */
internal class RestartDelay {
    private var connectedAt: Long? = null
    private var delay = 0L

    fun connected(now: Long) {
        connectedAt = now
    }

    /** The monitor went at [now] (before it connected, maybe): the wait. */
    fun gone(now: Long): Long {
        val since = connectedAt
        connectedAt = null
        delay = if (delay == 0L || (since != null && now - since >= STEADY_MS)) {
            FIRST_MS
        } else {
            (delay * 2).coerceAtMost(LONGEST_MS)
        }
        return delay
    }

    companion object {
        const val FIRST_MS = 1_000L
        const val LONGEST_MS = 15_000L
        const val STEADY_MS = 60_000L
    }
}

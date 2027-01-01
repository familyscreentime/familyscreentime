package org.familyscreentime

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.IBinder

/**
 * Keeps the monitor among the last processes Android stops for memory.
 *
 * Android stops the processes with the highest `oom_score_adj` first. A
 * foreground service alone is at 200, so during a heavy game the `:monitor`
 * process went first, many times in a row. The main process is at 100, like
 * a visible app, since the system itself binds its accessibility service. A
 * process bound by another gets that one's rank, 100 at best: the main
 * process binds the monitor.
 *
 * Nothing goes through this binding, and it never starts the monitor (no
 * `BIND_AUTO_CREATE`), so that the monitor can still stop by itself on a
 * parent's device.
 */
internal object MonitorHold {
    private var bound = false

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, binder: IBinder?) {}

        // Stopped by Android: the binding holds when the monitor is back.
        override fun onServiceDisconnected(name: ComponentName?) {}

        // Stopped for good: bound again when a monitor next connects.
        override fun onBindingDied(name: ComponentName?) {
            release()
        }
    }

    private lateinit var app: Context

    /** The monitor runs: held from now on. */
    fun hold(context: Context) {
        if (bound) return
        app = context.applicationContext
        bound = try {
            app.bindService(
                Intent(app, MonitorService::class.java),
                connection,
                Context.BIND_IMPORTANT,
            )
        } catch (e: SecurityException) {
            false
        }
        if (!bound) {
            Diag.w("Monitor not held")
            release(force = true)
        }
    }

    private fun release(force: Boolean = false) {
        if (!bound && !force) return
        bound = false
        try {
            app.unbindService(connection)
        } catch (e: IllegalArgumentException) {
            // Not bound any more.
        }
    }
}

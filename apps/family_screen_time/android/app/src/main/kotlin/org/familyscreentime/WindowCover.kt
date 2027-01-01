package org.familyscreentime

import android.content.Context
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Rect
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.TextView

/**
 * Covers the window of a blocked app that stays on screen (a floating
 * video Android would not close), so that the video cannot be watched:
 * an opaque box over that window alone, which follows it. The rest of the
 * screen stays usable, and touches go through, so that the child can
 * still drag the window away to close it.
 */
class WindowCover(private val context: Context) {

    private var view: TextView? = null
    private var target: OverlayHost.Target? = null
    private var params: WindowManager.LayoutParams? = null

    val isShown: Boolean get() = view != null

    /** Covers [bounds] (screen coordinates), saying [text]; moved if already shown. */
    fun show(bounds: Rect, text: String) {
        val host = OverlayHost.current(context) ?: return
        val shown = view
        val p = params
        if (shown != null && p != null && host.context === target?.context) {
            shown.text = text
            if (p.x != bounds.left || p.y != bounds.top ||
                p.width != bounds.width() || p.height != bounds.height()
            ) {
                place(p, bounds)
                try {
                    host.windowManager.updateViewLayout(shown, p)
                } catch (e: Exception) {
                    hide()
                }
            }
            return
        }
        hide()
        val v = TextView(host.context).apply {
            this.text = text
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            gravity = Gravity.CENTER
            setBackgroundColor(Color.rgb(12, 16, 28))
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        val lp = WindowManager.LayoutParams(
            bounds.width(),
            bounds.height(),
            host.type,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE,
            PixelFormat.OPAQUE,
        ).apply { gravity = Gravity.TOP or Gravity.START }
        OverlayHost.fullScreen(lp)
        place(lp, bounds)
        try {
            host.windowManager.addView(v, lp)
            view = v
            target = host
            params = lp
        } catch (e: Exception) {
            Diag.w("Window cover not shown", e)
        }
    }

    private fun place(p: WindowManager.LayoutParams, bounds: Rect) {
        p.x = bounds.left
        p.y = bounds.top
        p.width = bounds.width()
        p.height = bounds.height()
    }

    fun hide() {
        val v = view ?: return
        try {
            target?.windowManager?.removeView(v)
        } catch (e: Exception) {
            // Already gone, with the service that showed it.
        }
        view = null
        target = null
        params = null
    }
}

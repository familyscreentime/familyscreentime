package org.familyscreentime

import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.RemoteException
import android.os.SystemClock

/**
 * The main process's side of the monitor: it knows the app in front (from
 * the accessibility service), and carries out what the rule engine decides
 * in the `:monitor` process: block screens, warnings, the floating
 * countdown, the device lock and the volume cap.
 *
 * It keeps what it was told while the monitor is away (stopped by Android
 * for memory, say): the device stays locked, and an app blocked in the last
 * hours is blocked again, until the monitor is back and decides again.
 */
@Suppress("StaticFieldLeak") // The application context only.
internal object Enforcer {
    private lateinit var app: Context
    private val main = Handler(Looper.getMainLooper())

    private lateinit var overlay: CountdownOverlay
    private lateinit var banner: WarningBanner
    private lateinit var blockNotice: BlockOverlay
    private lateinit var deviceLock: DeviceLockOverlay
    private lateinit var eyeBreak: EyeBreakOverlay
    private lateinit var browserWatch: BrowserWatch
    private lateinit var soundSources: SoundSources
    lateinit var volume: VolumeGuard
        private set

    /** The monitor's messenger, while it is connected. */
    private var monitor: Messenger? = null
    private var lastForeground: String? = null
    private var screenOn = true

    private var deviceLocked = false

    /**
     * The app in front when the eye break's veil paused what it played
     * with the pause key (see [veilPause]): played again when the veil
     * ends, if nothing changed meanwhile.
     */
    private var resumeAfterVeil: String? = null

    /** Audio focus held while the veil is shown (see [veilPause]). */
    private var veilFocus: Any? = null
    private val focusListener =
        android.media.AudioManager.OnAudioFocusChangeListener { }
    private var lockTexts = DeviceLockOverlay.Texts("", "", "")
    private var lockExempt: List<String> = emptyList()
    private var settingsTitle = ""
    private var settingsMessage = ""

    /** Apps blocked lately, with the notice shown, for while the monitor is away. */
    private val recentBlocks = HashMap<String, Pair<Long, Bundle>>()
    private const val MEMORY_LOG_MS = 20_000L
    private const val RECENT_BLOCK_MS = 3 * 60 * 60 * 1000L

    private var started = false

    /** A phone call rings or goes on, as last checked. */
    private var phoneCall = false
    private var lastMonitorStart = 0L

    fun get(context: Context): Enforcer {
        if (started) return this
        Diag.init(context)
        started = true
        app = context.applicationContext
        overlay = CountdownOverlay(app)
        banner = WarningBanner(app)
        blockNotice = BlockOverlay(app)
        deviceLock = DeviceLockOverlay(app)
        eyeBreak = EyeBreakOverlay(
            app,
            onAnswer = { choice ->
                send("eyeBreak", Bundle().apply { putString("action", choice) })
            },
            onVeilEnd = { done -> veilEnd(done) },
        )
        soundSources = SoundSources(
            app,
            front = { lastForeground },
            keyboard = { ForegroundAccessibilityService.instance?.keyboardShown() == true },
        )
        soundSources.onChange = { keepSilent() }
        browserWatch = BrowserWatch(
            app,
            send = { sample -> send("browserActivity", sample) },
            media = { pkg, playing ->
                send(
                    "browserMedia",
                    Bundle().apply {
                        putString("package", pkg)
                        putBoolean("playing", playing)
                    },
                )
            },
            startedIn = { pkg -> soundSources.playsFrom(pkg) },
            keyboard = { ForegroundAccessibilityService.instance?.keyboardShown() == true },
        )
        volume = VolumeGuard(app)
        Shared.createChannels(app)
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_USER_PRESENT)
        }
        if (Build.VERSION.SDK_INT >= 33) {
            app.registerReceiver(screenReceiver, filter, Context.RECEIVER_EXPORTED)
        } else {
            app.registerReceiver(screenReceiver, filter)
        }
        screenOn = Shared.screenInUse(app)
        main.postDelayed(safetyWatcher, SAFETY_POLL_MS)
        Diag.i("Enforcer started")
        return this
    }

    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                Intent.ACTION_SCREEN_OFF -> setScreen(false)
                Intent.ACTION_SCREEN_ON -> if (!keyguardLocked()) setScreen(true)
                Intent.ACTION_USER_PRESENT -> setScreen(true)
            }
            updateDeviceLock()
        }
    }

    private fun setScreen(on: Boolean) {
        if (on != screenOn) Diag.i(if (on) "Screen in use" else "Screen off or locked")
        if (!on) {
            screenOn = false
            lastForeground = null
            lastVisible = emptyList()
            eyeBreak.hide()
            browserWatch.foreground(null)
            return
        }
        screenOn = true
        confirmSoon()
    }

    /**
     * Catches up with a screen broadcast missed or misleading (see
     * [Shared.screenInUse]): a screen believed off would otherwise let
     * every app through, uncounted, until it is turned off and on again.
     */
    private fun checkScreen(lookUp: Boolean = true) {
        val inUse = Shared.screenInUse(app)
        if (inUse == screenOn) return
        Diag.w("Screen state corrected: ${if (inUse) "in use" else "off or locked"}")
        if (!inUse) {
            setScreen(false)
        } else {
            screenOn = true
            // Unlocked a while ago, maybe: the app in front came there then.
            if (lookUp) {
                Shared.foregroundFromUsageStats(app, Shared.SINCE_UNLOCK_MS)?.let { onForegroundApp(it) }
            }
        }
        updateDeviceLock()
    }

    /**
     * While uninstall protection is on, watches for Android's safety center,
     * which hides from accessibility services since Android 14.
     */
    private val safetyWatcher = object : Runnable {
        override fun run() {
            // A phone call began or ended: nothing may cover it.
            val call = Calls.phoneCall(app)
            if (call != phoneCall) {
                phoneCall = call
                Diag.i(if (call) "Phone call" else "Phone call ended")
                if (call) clearForCall()
                updateDeviceLock()
            }
            checkScreen()
            reconcile()
            val accessibility = ForegroundAccessibilityService.instance
            if (screenOn && accessibility != null && ProtectionGuard.safetyCenterInFront(app)) {
                accessibility.closeProtected()
            }
            main.postDelayed(this, SAFETY_POLL_MS)
        }
    }

    private fun keyguardLocked(): Boolean =
        (app.getSystemService(Context.KEYGUARD_SERVICE) as android.app.KeyguardManager)
            .isKeyguardLocked

    // --- From the accessibility service ---------------------------------------

    /**
     * Another app came in front, seen by the accessibility service, or by
     * the monitor ([fromMonitor]) when that service is not running.
     */
    fun onForegroundApp(pkg: String, fromMonitor: Boolean = false) {
        main.post {
            // A volume raised in parent mode comes back under the cap.
            volume.enforce()
            // Screen off or locked: a window shown then (an alarm getting
            // ready, say) is no use of the device. The app in front is
            // looked up again once the screen is unlocked.
            if (!screenOn) checkScreen(lookUp = false)
            if (!screenOn) return@post
            if (pkg == lastForeground) return@post
            lastForeground = pkg
            // A call's screen: whatever covered the screen goes.
            if (Calls.isScreen(app, pkg)) clearForCall()
            browserWatch.foreground(pkg)
            updateDeviceLock()
            if (fromMonitor) return@post
            if (!send("foreground", Bundle().apply { putString("package", pkg) })) {
                // The monitor is away: an app blocked lately stays blocked.
                blockAgain(pkg)
                startMonitor()
            }
        }
    }

    /** Apps on screen, as last told to the monitor. */
    private var lastVisible: List<String> = emptyList()

    /**
     * The apps with a window on screen (split screen, floating windows…),
     * from the accessibility service: told to the monitor when they change.
     */
    fun visibleApps(apps: List<String>) {
        main.post {
            val sorted = apps.sorted()
            if (sorted == lastVisible) return@post
            lastVisible = sorted
            send("visible", Bundle().apply { putStringArrayList("packages", ArrayList(sorted)) })
        }
    }

    /** A scroll in some app: measured if it is a browser in front. */
    fun onScroll(event: android.view.accessibility.AccessibilityEvent) {
        if (started && screenOn) browserWatch.onScroll(event)
    }

    /** Unlocked just now: the app in front, once Android has noted it. */
    private fun confirmSoon() {
        main.postDelayed({ confirmForeground() }, UNLOCK_CHECK_MS)
    }

    /**
     * The app in front according to the usage statistics, after a window
     * change that named none: the last that came there [since] then, when
     * given (see [ForegroundAccessibilityService.confirmSoon]).
     */
    fun confirmForeground(since: Long? = null) {
        if (!screenOn) return
        Shared.foregroundFromUsageStats(app, since = since)?.let { onForegroundApp(it) }
    }

    /** The app whose window had the focus at the last check, not yet taken. */
    private var focusSeen: String? = null
    private var reconcileTicks = 0

    /**
     * Every few seconds, checks the app in front against the one whose
     * window has the focus. A window change missed or misread (an app
     * opened in a floating window, an arrival Android noted late…) would
     * otherwise leave the app left behind in front until the screen goes
     * off: its time counted for the app really used, and its limit applied
     * to it. Taken when seen twice in a row, so that a passing window does
     * not count. The list of the apps on screen is looked at again too.
     */
    private fun reconcile() {
        if (++reconcileTicks < RECONCILE_TICKS) return
        reconcileTicks = 0
        val accessibility = ForegroundAccessibilityService.instance
        if (!screenOn || accessibility == null) {
            focusSeen = null
            return
        }
        accessibility.visibleSoon()
        val focus = accessibility.focusedApp()
        if (focus == null || focus == lastForeground) {
            focusSeen = null
            return
        }
        if (focus != focusSeen) {
            focusSeen = focus
            return
        }
        focusSeen = null
        Diag.w("App in front corrected: $lastForeground -> $focus")
        onForegroundApp(focus)
    }

    /** The accessibility service started or stopped. */
    fun accessibilityChanged() {
        main.post {
            // Floating windows move to the layer now available.
            overlay.rehost()
            banner.hide()
            sendStatus()
        }
    }

    private fun sendStatus() {
        send(
            "status",
            Bundle().apply {
                putBoolean("accessibility", ForegroundAccessibilityService.instance != null)
                putString("foreground", lastForeground)
                putStringArrayList("visible", ArrayList(lastVisible))
            },
        )
    }

    // --- The monitor ----------------------------------------------------------

    /** The monitor connected, or connected again. */
    fun monitorConnected(messenger: Messenger) {
        monitor = messenger
        Diag.i("Monitor connected")
        main.removeCallbacks(restartMonitor)
        restarts.connected(SystemClock.elapsedRealtime())
        MonitorHold.hold(app)
        main.removeCallbacks(memoryLog)
        main.postDelayed(memoryLog, MEMORY_LOG_MS)
        sendStatus()
    }

    fun monitorGone() {
        monitor = null
        Diag.w("Monitor gone")
        if (!Health.monitorWanted(app)) return
        // Android starts it again too, but later each time it stops it
        // (up to minutes): asked at once here, nothing is missed meanwhile.
        main.removeCallbacks(restartMonitor)
        main.postDelayed(restartMonitor, restarts.gone(SystemClock.elapsedRealtime()))
        // Memory is short: this process may be the next to go.
        Watchdog.soon(app, Watchdog.BOTH_GONE_MS)
    }

    private val restarts = RestartDelay()

    private val restartMonitor = Runnable {
        if (monitor == null && Health.monitorWanted(app)) MonitorService.start(app)
    }

    /** This process's memory and rank, in the diagnostic log. */
    private val memoryLog = Runnable { Health.logMemory() }

    val monitorConnected: Boolean get() = monitor != null

    /** Sends [cmd] to the monitor; whether it is there. */
    fun send(cmd: String, data: Bundle = Bundle()): Boolean {
        val m = monitor ?: return false
        return try {
            m.send(Message.obtain(null, MSG).apply { this.data = data.apply { putString("cmd", cmd) } })
            true
        } catch (e: RemoteException) {
            monitor = null
            false
        }
    }

    /** The monitor reads the settings again; started if it is not running. */
    fun reloadMonitor() {
        if (!send("reload")) startMonitor()
    }

    private fun startMonitor() {
        val now = SystemClock.elapsedRealtime()
        if (now - lastMonitorStart < 10_000 || !Health.monitorWanted(app)) return
        lastMonitorStart = now
        MonitorService.start(app)
    }

    /** What the monitor asks. */
    fun handle(data: Bundle) {
        when (data.getString("cmd")) {
            "foreground" -> data.getString("package")?.let { onForegroundApp(it, fromMonitor = true) }
            "block" -> block(data)
            "unblock" -> {
                recentBlocks.clear()
                uncoverWindows()
                BlockActivity.dismiss()
                blockNotice.hide()
            }
            "warn" -> {
                // An eye break's reminder: like the notice, it goes with the break.
                val eye = data.getBoolean("eyeBreak", false)
                warn(data.getString("title") ?: "", data.getString("text") ?: "", Shared.long(data, "until"), eye)
            }
            "overlay" -> overlay.show(
                Shared.long(data, "endsAt") ?: 0L,
                data.getString("style") ?: "digits",
            )
            "overlayHide" -> overlay.hide()
            "lockState" -> lockState(data)
            "volumeCap" -> volume.set(
                Shared.int(data, "headphones"),
                Shared.int(data, "speaker"),
                data.getString("message") ?: "",
            )
            "eyeNotice" -> eyeNotice(data)
            "eyeVeil" -> eyeVeil(data)
            "eyeHide" -> {
                eyeBreak.hide(ended = true)
                cancelEyeWarning()
            }
            // A video in a browser with no time left: paused, and said why.
            "pauseMedia" -> {
                if (!ProtectionGuard.allowed()) {
                    resumeAfterVeil = null
                    pauseMedia()
                    warn(data.getString("title") ?: "", data.getString("text") ?: "")
                }
            }
            "familyChanged" -> PlatformBridge.uiChannel?.invokeMethod("familyChanged", null)
            "restart" -> restartForAccessibility()
        }
    }

    private fun lockState(data: Bundle) {
        ProtectionGuard.settingsLocked = data.getBoolean("settingsLocked", false)
        deviceLocked = data.getBoolean("deviceLocked", false)
        lockTexts = DeviceLockOverlay.Texts(
            data.getString("title") ?: "",
            data.getString("message") ?: "",
            data.getString("open") ?: "",
        )
        lockExempt = data.getStringArrayList("exempt") ?: emptyList()
        settingsTitle = data.getString("settingsTitle") ?: ""
        settingsMessage = data.getString("settingsMessage") ?: ""
        updateDeviceLock()
        // Settings already open when they close: leave them.
        if (ProtectionGuard.settingsLocked && !ProtectionGuard.allowed() &&
            lastForeground in ProtectionGuard.settingsPackages
        ) {
            ForegroundAccessibilityService.instance?.closeSettings()
        }
    }

    /**
     * Android binds the accessibility service again when this process
     * starts: it restarts (the monitor's link starts it again at once),
     * unless the child is using the app's own screens.
     */
    private fun restartForAccessibility() {
        if (ForegroundAccessibilityService.instance != null) return
        if (MainActivity.visible || !Health.mayRestartFor(app)) return
        Diag.w("Restarting the main process to get the accessibility service back")
        Watchdog.soon(app)
        main.postDelayed({ android.os.Process.killProcess(android.os.Process.myPid()) }, 500)
    }

    // --- What it shows --------------------------------------------------------

    /**
     * Sends the child home and says why. With the accessibility service, the
     * notice is drawn over the home screen; otherwise a full-screen activity
     * covers the blocked app.
     */
    private fun block(data: Bundle) {
        // Parent mode: nothing closes, whatever the time (system screens
        // such as device administration may belong to apps with no time
        // left). The monitor checks again when parent mode ends.
        if (ProtectionGuard.allowed()) return
        val app = data.getString("package") ?: lastForeground
        // A call is never closed, whatever the time left.
        if (Calls.isScreen(this.app, app)) return
        banner.hide()
        eyeBreak.hide()
        Diag.i(
            "Block $app: ${data.getString("title")}" +
                if (ForegroundAccessibilityService.instance == null) " (no accessibility)" else "",
        )
        if (app != null) {
            recentBlocks[app] = SystemClock.elapsedRealtime() to Bundle(data)
            // Its window may stay on screen all the same: looked at again.
            watchWindows()
            // Already covered, its window not closing: the cover says it,
            // with no notice every 30 s.
            if (app != lastForeground && app in covers) {
                closePictureInPicture(app)
                return
            }
        }
        val title = data.getString("title") ?: ""
        val text = noticeText(data, app)
        val ok = data.getString("ok") ?: "OK"
        val home = data.getString("home") ?: "OK"
        val open = data.getString("open") ?: "Family Screen Time"
        val accessibility = ForegroundAccessibilityService.instance
        // Only in a floating video window, beside the app in front: that
        // window closes, the app in front stays.
        if (accessibility != null && app != null && app != lastForeground &&
            accessibility.closePictureInPicture { it == app }
        ) {
            if (!blockNotice.show(title, text, ok, open)) warn(title, text)
            return
        }
        accessibility?.goHome()
        // Leaving a video for the home screen may float it in a small
        // window (picture in picture): closed as it appears.
        if (app != null) {
            for (delay in PIP_CHECKS_MS) {
                main.postDelayed({ closePictureInPicture(app) }, delay)
            }
        }
        // Without the accessibility service, a floating window cannot be
        // closed: what the blocked app still plays is paused (but music
        // in "listen only", which goes on in the background).
        if (accessibility == null && app != null && !data.getBoolean("keepPlaying", false)) {
            for (delay in PIP_CHECKS_MS) {
                main.postDelayed({
                    if (ForegroundAccessibilityService.instance == null &&
                        lastForeground != app && soundSources.playsFrom(app)
                    ) {
                        Diag.i("Paused what $app still played, closed")
                        pauseMedia()
                    }
                }, delay)
            }
        }
        // The device lock says it all: shown now, or as soon as the child
        // unlocks the screen. The block notice before it would show two
        // screens one after the other.
        if (deviceLocked) {
            updateDeviceLock()
            if (deviceLock.isShown || keyguardLocked() || !screenOn) return
        }
        if (accessibility != null && blockNotice.show(title, text, ok, open)) return
        // Activities may be started from an accessibility service, or from
        // an app that may draw over other apps.
        val starter: Context = accessibility ?: this.app
        try {
            BlockActivity.show(starter, title, text, home, open, Shared.long(data, "until") ?: 0L)
        } catch (e: Exception) {
            warn(title, text)
        }
    }

    /** The block notice's text: why, and that [app] was closed. */
    private fun noticeText(data: Bundle, app: String?): String {
        val message = data.getString("message") ?: ""
        val closed = data.getString("closed")
        return if (closed != null && app != null) {
            "$message\n${closed.replace("{app}", appLabel(app))}"
        } else {
            message
        }
    }

    private var windowWatchPending = false
    private var coverPending = false

    /**
     * Blocked apps whose window would not go, as last seen, with the cover
     * over it (see [stubbornWindows]).
     */
    private val covers = HashMap<String, WindowCover>()

    /** Looks shortly whether the windows of the apps just blocked went. */
    private fun watchWindows(delay: Long = WINDOW_WATCH_MS) {
        if (windowWatchPending) return
        windowWatchPending = true
        main.postDelayed(windowWatch, delay)
    }

    private val windowWatch = Runnable {
        windowWatchPending = false
        if (stubbornWindows()) watchWindows(WINDOW_FOLLOW_MS)
    }

    /**
     * The windows of the apps the monitor blocked a moment ago that are
     * still on screen beside the one in front: a floating video window
     * Android would not dismiss (a Samsung on Android 16 ignores the
     * request), a pop-up or split-screen window, which going home does not
     * close. Each is covered by an opaque box that follows it, so the video
     * cannot be watched; the block notice says why the first time. What
     * plays is stopped (audio focus taken, and the pause key), again each
     * time it plays again. Whether one is still there, to look again
     * shortly.
     *
     * The monitor says it again at each evaluation (at least every 30 s)
     * while the app has no time left: a block older than [FRESH_BLOCK_MS]
     * no longer counts (time given since, or the monitor away).
     */
    private fun stubbornWindows(): Boolean {
        val accessibility = ForegroundAccessibilityService.instance
        if (accessibility == null || !screenOn || phoneCall || ProtectionGuard.allowed()) {
            uncoverWindows()
            return false
        }
        val now = SystemClock.elapsedRealtime()
        val seen = HashSet<String>()
        for ((pkg, block) in recentBlocks.toList()) {
            val (at, data) = block
            // In front: the monitor's block screen deals with it.
            if (now - at > FRESH_BLOCK_MS || pkg == lastForeground) continue
            val bounds = accessibility.windowBoundsOf(pkg) ?: continue
            seen.add(pkg)
            accessibility.closePictureInPicture { it == pkg }
            val title = data.getString("title") ?: ""
            val first = pkg !in covers
            if (first) Diag.w("Window of $pkg still on screen after its block: covered")
            covers.getOrPut(pkg) { WindowCover(app) }.show(bounds, title)
            // Android does not say which app plays: whatever plays is
            // stopped while the window stays (music too, until it is closed).
            if (audio().isMusicActive) silenceWindows()
            if (first && !deviceLocked) {
                val text = noticeText(data, pkg)
                val shown = blockNotice.show(
                    title,
                    text,
                    data.getString("ok") ?: "OK",
                    data.getString("open") ?: "Family Screen Time",
                    opaque = true,
                )
                if (!shown) warn(title, text)
            }
        }
        for (pkg in covers.keys.toList()) {
            if (pkg !in seen) covers.remove(pkg)?.hide()
        }
        if (seen.isEmpty()) releaseFocus(::windowFocus)
        return seen.isNotEmpty()
    }

    /** The covers go, and the audio focus they held. */
    private fun uncoverWindows() {
        for (c in covers.values) c.hide()
        covers.clear()
        releaseFocus(::windowFocus)
    }

    /** Audio focus held while a blocked app's window stays (see [stubbornWindows]). */
    private var windowFocus: Any? = null

    /**
     * Stops what plays beside a covered window: players that heed the audio
     * focus stop when it is taken (and do not start again by themselves),
     * the others get the pause key. Taken back by a player started again:
     * asked again.
     */
    private fun silenceWindows() {
        releaseFocus(::windowFocus)
        windowFocus = takeFocus()
        pauseMedia()
    }

    /** Closes [pkg]'s floating video window, if it has one. */
    private fun closePictureInPicture(pkg: String) {
        ForegroundAccessibilityService.instance?.closePictureInPicture { it == pkg }
    }

    /**
     * A window appeared or went: a floating video window of an app blocked
     * in the last minutes is closed (started again from the notification,
     * say).
     */
    fun checkPictureInPicture() {
        // A covered window moved, or went: the cover follows, once the
        // windows settle (the cover's own changes come here too).
        if (covers.isNotEmpty() && !coverPending) {
            coverPending = true
            main.postDelayed({
                coverPending = false
                if (covers.isNotEmpty()) stubbornWindows()
            }, COVER_FOLLOW_MS)
        }
        if (ProtectionGuard.allowed() || recentBlocks.isEmpty()) return
        val now = SystemClock.elapsedRealtime()
        ForegroundAccessibilityService.instance?.closePictureInPicture { pkg ->
            val at = recentBlocks[pkg]?.first
            at != null && now - at < PIP_WATCH_MS
        }
    }

    /**
     * Pauses what is playing (a floating video that would not close): the
     * media session in use gets the pause key.
     */
    fun pauseMedia() {
        val audio = audio()
        for (action in listOf(android.view.KeyEvent.ACTION_DOWN, android.view.KeyEvent.ACTION_UP)) {
            audio.dispatchMediaKeyEvent(
                android.view.KeyEvent(action, android.view.KeyEvent.KEYCODE_MEDIA_PAUSE),
            )
        }
    }

    /** An app blocked lately, opened while the monitor is away. */
    private fun blockAgain(pkg: String) {
        val (at, data) = recentBlocks[pkg] ?: return
        if (SystemClock.elapsedRealtime() - at > RECENT_BLOCK_MS) {
            recentBlocks.remove(pkg)
            return
        }
        Diag.i("Blocked again while the monitor is away: $pkg")
        block(Bundle(data).apply { putString("package", pkg) })
    }

    /** Settings closed while there is no time left: says why. */
    fun showSettingsNotice() {
        if (deviceLocked) return
        val shown = blockNotice.show(
            settingsTitle,
            settingsMessage,
            app.getString(android.R.string.ok),
            app.getString(R.string.protected_open),
        )
        if (!shown) warn(settingsTitle, settingsMessage)
    }

    /** A protected settings page was just closed: says why. */
    fun showProtectedNotice() {
        val shown = blockNotice.show(
            app.getString(R.string.protected_title),
            app.getString(R.string.protected_message),
            app.getString(android.R.string.ok),
            app.getString(R.string.protected_open),
        )
        if (!shown) warn(app.getString(R.string.protected_title), app.getString(R.string.protected_message))
    }

    /**
     * Shows or hides the device lock: shown while the device is locked,
     * unlocked by the child (not on the lock screen), and neither an app
     * kept available, this app nor parent mode is in front.
     */
    fun updateDeviceLock() {
        if (!started) return
        val fg = lastForeground
        val exempt = fg != null && (
            fg == app.packageName || fg in lockExempt || Calls.isScreen(app, fg)
            )
        // During a phone call, the lock steps aside whatever is in front:
        // the call's screen may be one no list knows.
        val show = deviceLocked && screenOn && !keyguardLocked() &&
            !exempt && !phoneCall && !ProtectionGuard.allowed()
        if (show) {
            banner.hide()
            blockNotice.hide()
            eyeBreak.hide()
            deviceLock.show(lockTexts, lockExempt)
        } else {
            deviceLock.hide()
        }
        keepSilent()
    }

    /** Audio focus held while the device is locked (see [keepSilent]). */
    private var lockFocus: Any? = null

    /**
     * While the device is locked, no media plays but from the apps kept
     * available: the player of Android's lock screen or of the
     * notifications would start music again, unseen by the lock. What
     * plays is paused, and the audio focus held, so that players that
     * heed it stop (and do not start again by themselves once it goes).
     * Not during a call, nor in parent mode.
     */
    private fun keepSilent() {
        if (!started) return
        val silent = deviceLocked && !phoneCall && !ProtectionGuard.allowed()
        if (!silent) {
            releaseLockFocus()
            return
        }
        val allowed = { pkg: String -> pkg == app.packageName || pkg in lockExempt }
        if (!soundSources.playsBeside(allowed)) return
        Diag.i("Media paused: the device is locked")
        // Taken back by the player that started: asked again.
        releaseLockFocus()
        lockFocus = takeFocus()
        // Players without a care for the focus: the pause key too.
        pauseMedia()
    }

    private val lockFocusListener =
        android.media.AudioManager.OnAudioFocusChangeListener { }

    private fun releaseLockFocus() = releaseFocus(::lockFocus)

    /**
     * Takes the audio focus for media, so that players that heed it stop;
     * what to give back later, or `null` when it was refused.
     */
    private fun takeFocus(): Any? {
        val audio = audio()
        return try {
            if (Build.VERSION.SDK_INT >= 26) {
                val request = android.media.AudioFocusRequest.Builder(
                    android.media.AudioManager.AUDIOFOCUS_GAIN,
                )
                    .setAudioAttributes(
                        android.media.AudioAttributes.Builder()
                            .setUsage(android.media.AudioAttributes.USAGE_MEDIA)
                            .build(),
                    )
                    .setOnAudioFocusChangeListener(lockFocusListener)
                    .build()
                if (audio.requestAudioFocus(request) ==
                    android.media.AudioManager.AUDIOFOCUS_REQUEST_GRANTED
                ) {
                    request
                } else {
                    null
                }
            } else {
                @Suppress("DEPRECATION")
                if (audio.requestAudioFocus(
                        lockFocusListener,
                        android.media.AudioManager.STREAM_MUSIC,
                        android.media.AudioManager.AUDIOFOCUS_GAIN,
                    ) == android.media.AudioManager.AUDIOFOCUS_REQUEST_GRANTED
                ) {
                    lockFocusListener
                } else {
                    null
                }
            }
        } catch (e: Exception) {
            // The pause key, then.
            null
        }
    }

    /** Gives back the audio focus held in [holder], if any. */
    private fun releaseFocus(holder: kotlin.reflect.KMutableProperty0<Any?>) {
        val focus = holder.get() ?: return
        holder.set(null)
        val audio = audio()
        try {
            if (Build.VERSION.SDK_INT >= 26 && focus is android.media.AudioFocusRequest) {
                audio.abandonAudioFocusRequest(focus)
            } else {
                @Suppress("DEPRECATION")
                audio.abandonAudioFocus(lockFocusListener)
            }
        } catch (e: Exception) {
            // Taken back with the process anyway.
        }
    }

    /**
     * Shows the warning on screen, over full-screen apps too; it is also
     * kept, quietly, in the notifications. Without any overlay layer, the
     * notification pops up instead.
     */
    /**
     * [until]: when what it says is out of date (the time it announces is
     * over, the eye break is past); the notification then goes by itself.
     * [eyeBreak]: it is about an eye break, and goes when the break ends.
     */
    private fun warn(title: String, text: String, until: Long? = null, eyeBreak: Boolean = false) {
        val shown = banner.show(title, text)
        Diag.i("Warning ${if (shown) "on screen" else "as a notification"}: $title")
        val builder = Shared.builder(app, if (shown) Shared.SHOWN_WARNING_CHANNEL else Shared.WARNING_CHANNEL)
            .setSmallIcon(android.R.drawable.ic_lock_idle_alarm)
            .setContentTitle(title)
            .setContentText(text)
            .setContentIntent(Shared.openAppIntent(app))
            .setAutoCancel(true)
        if (until != null && Build.VERSION.SDK_INT >= 26) {
            builder.setTimeoutAfter(maxOf(1_000L, until - System.currentTimeMillis()))
        }
        Shared.notificationManager(app).notify(Shared.WARNING_ID, builder.build())
        eyeWarning = eyeBreak
    }

    /** The notification shown last is about an eye break (see [warn]). */
    private var eyeWarning = false

    /** The eye break is over: its notification, if it is the one shown, goes. */
    private fun cancelEyeWarning() {
        if (!eyeWarning) return
        eyeWarning = false
        Shared.notificationManager(app).cancel(Shared.WARNING_ID)
    }

    /**
     * Whether an eye break must wait: a call going on (voice or video),
     * the device lock or parent mode on screen. The monitor tries again
     * a little later.
     */
    private fun eyeBreakWaits(): Boolean {
        return Calls.anyCall(app) || Calls.isScreen(app, lastForeground) || deviceLock.isShown ||
            ProtectionGuard.allowed() || !screenOn
    }

    private fun eyeNotice(data: Bundle) {
        if (eyeBreakWaits()) {
            eyeBreak.hide()
            send("eyeBreak", Bundle().apply { putString("action", "busy") })
            return
        }
        val title = data.getString("title") ?: ""
        val text = data.getString("text") ?: ""
        val endsAt = Shared.long(data, "endsAt") ?: 0L
        val shown = eyeBreak.showNotice(
            title,
            text,
            data.getString("now") ?: "OK",
            data.getString("later"),
            endsAt,
        )
        // No overlay layer: a notification, and no veil after it. It goes
        // a minute after the break was due, or with the break.
        if (!shown) warn(title, text, maxOf(endsAt, System.currentTimeMillis()) + EYE_WARNING_MS, eyeBreak = true)
    }

    private fun eyeVeil(data: Bundle) {
        if (eyeBreakWaits()) {
            eyeBreak.hide()
            send("eyeBreak", Bundle().apply { putString("action", "busy") })
            return
        }
        val endsAt = Shared.long(data, "endsAt") ?: 0L
        val playing = audio().isMusicActive
        val here = soundSources.fromFront(lastForeground)
        val shown = eyeBreak.showVeil(
            data.getString("title") ?: "",
            data.getString("text") ?: "",
            endsAt,
        )
        if (!shown || endsAt <= System.currentTimeMillis()) return
        // Music started in another app goes on: there is nothing to watch.
        // (Game sounds too: nothing is paused for them.)
        if (playing && here == false) return
        // The eyes rest: a video under the veil would go on unseen.
        veilPause(playing)
    }

    /**
     * Pauses what plays under the veil. The audio focus first, as a call
     * or a spoken direction takes it: players pause by themselves, and
     * play again by themselves once it is given back, the pause key not
     * reaching every one (video players without a media session). Without
     * the focus (refused from the background on some versions), the pause
     * key, and the play key after.
     */
    private fun veilPause(playing: Boolean) {
        if (veilFocus != null) return
        val audio = audio()
        val attributes = android.media.AudioAttributes.Builder()
            .setUsage(android.media.AudioAttributes.USAGE_MEDIA)
            .setContentType(android.media.AudioAttributes.CONTENT_TYPE_SPEECH)
            .build()
        val granted = try {
            if (Build.VERSION.SDK_INT >= 26) {
                val request = android.media.AudioFocusRequest.Builder(
                    android.media.AudioManager.AUDIOFOCUS_GAIN_TRANSIENT,
                )
                    .setAudioAttributes(attributes)
                    .setOnAudioFocusChangeListener(focusListener)
                    .build()
                if (audio.requestAudioFocus(request) ==
                    android.media.AudioManager.AUDIOFOCUS_REQUEST_GRANTED
                ) {
                    veilFocus = request
                }
            } else {
                @Suppress("DEPRECATION")
                if (audio.requestAudioFocus(
                        focusListener,
                        android.media.AudioManager.STREAM_MUSIC,
                        android.media.AudioManager.AUDIOFOCUS_GAIN_TRANSIENT,
                    ) == android.media.AudioManager.AUDIOFOCUS_REQUEST_GRANTED
                ) {
                    veilFocus = focusListener
                }
            }
            veilFocus != null
        } catch (e: Exception) {
            false
        }
        resumeAfterVeil = null
        if (granted) return
        pauseMedia()
        if (playing) resumeAfterVeil = lastForeground
    }

    /**
     * The veil went: the audio focus is given back (players paused for it
     * play again by themselves). Paused with the pause key instead, what
     * it paused plays again when its countdown was over ([done]), if the
     * same app is still in front and nothing else came (a call, the device
     * lock, the screen going off) and it does not play again already.
     */
    private fun veilEnd(done: Boolean) {
        val audio = audio()
        veilFocus?.let { focus ->
            veilFocus = null
            try {
                if (Build.VERSION.SDK_INT >= 26 &&
                    focus is android.media.AudioFocusRequest
                ) {
                    audio.abandonAudioFocusRequest(focus)
                } else {
                    @Suppress("DEPRECATION")
                    audio.abandonAudioFocus(focusListener)
                }
            } catch (e: Exception) {
                // Taken back with the process anyway.
            }
        }
        val pkg = resumeAfterVeil ?: return
        resumeAfterVeil = null
        if (!done) return
        if (!screenOn || keyguardLocked() || pkg != lastForeground) return
        if (deviceLocked || phoneCall || Calls.anyCall(app)) return
        // The app in front plays again already.
        if (soundSources.fromFront(pkg) ?: audio.isMusicActive) return
        for (action in listOf(android.view.KeyEvent.ACTION_DOWN, android.view.KeyEvent.ACTION_UP)) {
            audio.dispatchMediaKeyEvent(
                android.view.KeyEvent(action, android.view.KeyEvent.KEYCODE_MEDIA_PLAY),
            )
        }
    }

    private fun audio() =
        app.getSystemService(Context.AUDIO_SERVICE) as android.media.AudioManager

    /** A call comes in front: the block notice, the eye break and the block screen go. */
    private fun clearForCall() {
        blockNotice.hide()
        eyeBreak.hide()
        BlockActivity.dismiss()
        deviceLock.hide()
    }

    private fun appLabel(pkg: String): String = try {
        val pm = app.packageManager
        pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString()
    } catch (e: Exception) {
        pkg
    }

    const val MSG = 1

    /** When to look for a floating video window after a block. */
    private val PIP_CHECKS_MS = listOf(600L, 1_500L, 3_000L)

    /** How long after a block a floating video window of the app is closed. */
    private const val PIP_WATCH_MS = 10 * 60 * 1000L

    /**
     * When to look whether a blocked app's window went: after the
     * floating window checks ([PIP_CHECKS_MS]), then as often while it stays.
     */
    private const val WINDOW_WATCH_MS = 3_500L

    /** How often a covered window is looked at again, while it stays. */
    private const val WINDOW_FOLLOW_MS = 2_000L

    /** How soon a cover follows its window after a change of windows. */
    private const val COVER_FOLLOW_MS = 150L

    /** How long a block from the monitor counts for a window that stays. */
    private const val FRESH_BLOCK_MS = 45_000L
    private const val TAG = "FamilyScreenTime"
    private const val SAFETY_POLL_MS = 1_000L

    /** How long an eye break's notice stays in the notifications after the break was due. */
    private const val EYE_WARNING_MS = 60_000L

    /** How often (in [SAFETY_POLL_MS]) the app in front is checked, see [reconcile]. */
    private const val RECONCILE_TICKS = 3
    private const val UNLOCK_CHECK_MS = 500L
}

/**
 * The [Enforcer]'s door for the monitor, which binds to it from its own
 * process: messages both ways, each a `cmd` and its data.
 */
class EnforcerService : Service() {
    private val incoming = Messenger(
        Handler(Looper.getMainLooper()) { msg ->
            val data = msg.data ?: return@Handler true
            if (data.getString("cmd") == "hello") {
                msg.replyTo?.let { Enforcer.monitorConnected(it) }
            } else {
                Enforcer.handle(data)
            }
            true
        },
    )

    override fun onCreate() {
        super.onCreate()
        Enforcer.get(this)
    }

    override fun onBind(intent: Intent?): IBinder = incoming.binder

    override fun onUnbind(intent: Intent?): Boolean {
        Enforcer.monitorGone()
        return false
    }
}

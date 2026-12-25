package site.lynkco.xboxpad.z10.services

import android.content.Context
import android.database.ContentObserver
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log

/**
 * Monitors Lynk & Co Z10 OEM Settings.Global.car_restriction_state (0/1=parked/P-gear, 2/3=driving).
 * When state >= 2, blocks touch and physical gamepad input and mutes audio orthogonally
 * while keeping the WebRTC stream alive so returning to P-gear resumes seamlessly.
 */
class DrivingRestrictionGuard(
    context: Context,
    private val onStateChanged: (state: Int, restricted: Boolean) -> Unit
) {
    private val appContext = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private var started = false

    @Volatile
    var currentState: Int = 0
        private set

    val isRestricted: Boolean
        get() = isRestrictedState(currentState)

    private val observer = object : ContentObserver(mainHandler) {
        override fun onChange(selfChange: Boolean) {
            refreshState(forceNotify = false)
        }
    }

    private val pollRunnable = object : Runnable {
        override fun run() {
            if (!started) return
            refreshState(forceNotify = false)
            mainHandler.postDelayed(this, POLL_INTERVAL_MS)
        }
    }

    fun start() {
        if (started) return
        started = true
        try {
            val uri = Settings.Global.getUriFor(SETTING_KEY)
            appContext.contentResolver.registerContentObserver(uri, false, observer)
        } catch (e: Exception) {
            Log.w(TAG, "registerContentObserver failed: ${e.message}")
        }
        refreshState(forceNotify = true)
        mainHandler.postDelayed(pollRunnable, POLL_INTERVAL_MS)
    }

    fun stop() {
        if (!started) return
        started = false
        mainHandler.removeCallbacks(pollRunnable)
        try {
            appContext.contentResolver.unregisterContentObserver(observer)
        } catch (_: Exception) {
            // Ignore
        }
    }

    fun refreshState(forceNotify: Boolean = false) {
        val next = readCarRestrictionState(appContext)
        val changed = next != currentState
        currentState = next
        if (changed || forceNotify) {
            val restricted = isRestrictedState(next)
            Log.i(TAG, "car_restriction_state=$next restricted=$restricted")
            onStateChanged(next, restricted)
        }
    }

    companion object {
        private const val TAG = "DrivingGuard"
        const val SETTING_KEY = "car_restriction_state"
        private const val POLL_INTERVAL_MS = 1000L

        fun isRestrictedState(state: Int): Boolean = state >= 2

        fun describeState(state: Int): String = when (state) {
            0 -> "驻车 P 挡 (状态 0 · 允许娱乐)"
            1 -> "驻车待命 (状态 1 · 允许娱乐)"
            2 -> "行车限制 (状态 2 · 画面已锁定)"
            3 -> "高速行车限制 (状态 3 · 画面已锁定)"
            else -> if (state >= 2) "行车限制 (状态 $state · 画面已锁定)" else "驻车可用 (状态 $state)"
        }

        fun readCarRestrictionState(context: Context): Int = try {
            Settings.Global.getInt(context.contentResolver, SETTING_KEY, 0)
        } catch (_: Exception) {
            0
        }
    }
}

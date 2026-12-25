package com.cdcloud.medarchive.ui

import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf

/**
 * 顶层窗口感知的 Snackbar 分发：弹窗（全屏 Dialog 独立窗口）打开时把提示投到最上层弹窗自己的 SnackbarHost，
 * 避免 Activity Scaffold 的 Snackbar 被 Dialog 遮住看不见。
 */
class FeedbackBus(private val rootHost: SnackbarHostState) {
    private val lock = Any()
    private val dialogHosts = ArrayList<SnackbarHostState>()

    fun register(host: SnackbarHostState) {
        synchronized(lock) { if (host !in dialogHosts) dialogHosts.add(host) }
    }

    fun unregister(host: SnackbarHostState) {
        synchronized(lock) { dialogHosts.remove(host) }
    }

    suspend fun show(
        message: String,
        actionLabel: String? = null,
        duration: SnackbarDuration = SnackbarDuration.Short
    ): SnackbarResult {
        val target = synchronized(lock) { dialogHosts.lastOrNull() } ?: rootHost
        return target.showSnackbar(message = message, actionLabel = actionLabel, duration = duration)
    }
}

val LocalFeedbackBus = staticCompositionLocalOf<FeedbackBus?> { null }

@Composable
fun rememberDialogSnackbarState(): SnackbarHostState {
    val bus = LocalFeedbackBus.current
    val state = remember { SnackbarHostState() }
    DisposableEffect(bus, state) {
        bus?.register(state)
        onDispose { bus?.unregister(state) }
    }
    return state
}

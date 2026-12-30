package com.cdcloud.medarchive.ui

import android.view.ViewParent
import android.view.Window
import android.view.WindowManager
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.AlertDialogDefaults
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.DialogWindowProvider
import androidx.compose.ui.window.SecureFlagPolicy
import androidx.core.view.WindowCompat

private tailrec fun findDialogWindow(parent: ViewParent?): Window? = when {
    parent == null -> null
    parent is DialogWindowProvider -> parent.window
    else -> findDialogWindow(parent.parent)
}

@Composable
fun DialogImeResizeEffect() {
    val view = LocalView.current
    SideEffect {
        val w = findDialogWindow(view.parent) ?: return@SideEffect
        WindowCompat.setDecorFitsSystemWindows(w, false)
        w.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
    }
}

@Composable
fun DialogImeFullscreenEffect() {
    val view = LocalView.current
    SideEffect {
        val w = findDialogWindow(view.parent) ?: return@SideEffect
        WindowCompat.setDecorFitsSystemWindows(w, false)
        w.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_NOTHING)
    }
}

/**
 * 与 Material3 AlertDialog 同参数的键盘自适应版本。
 * 关键差异：底部按钮固定在 text 滚动区之外，弹窗最大高度随键盘可用空间收缩，
 * 避免 Android 12+ 默认 adjust=pan 弹窗被软键盘盖住「取消/保存」。
 */
/** 当 RootHost 顶层弹窗激活时置 true：仅挂起页面级 AppAlertDialog 的窗口挂载，调用方自身 remember/协程不销毁。 */
val LocalSuppressPageDialogs = staticCompositionLocalOf { false }

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun AppAlertDialog(
    onDismissRequest: () -> Unit,
    confirmButton: @Composable () -> Unit,
    modifier: Modifier = Modifier,
    dismissButton: (@Composable () -> Unit)? = null,
    icon: (@Composable () -> Unit)? = null,
    title: (@Composable () -> Unit)? = null,
    text: (@Composable () -> Unit)? = null,
    shape: Shape = AlertDialogDefaults.shape,
    containerColor: Color = AlertDialogDefaults.containerColor,
    iconContentColor: Color = AlertDialogDefaults.iconContentColor,
    titleContentColor: Color = AlertDialogDefaults.titleContentColor,
    textContentColor: Color = AlertDialogDefaults.textContentColor,
    tonalElevation: Dp = AlertDialogDefaults.TonalElevation,
    properties: DialogProperties = DialogProperties()
) {
    if (LocalSuppressPageDialogs.current) return
    Dialog(
        onDismissRequest = onDismissRequest,
        properties = DialogProperties(
            dismissOnBackPress = properties.dismissOnBackPress,
            dismissOnClickOutside = false,
            securePolicy = properties.securePolicy,
            usePlatformDefaultWidth = properties.usePlatformDefaultWidth,
            decorFitsSystemWindows = false
        )
    ) {
        DialogImeResizeEffect()
        val imeVisible = WindowInsets.ime.getBottom(LocalDensity.current) > 0
        Box(
            modifier = Modifier
                .fillMaxSize()
                .clickable(
                    interactionSource = remember { MutableInteractionSource() },
                    indication = null
                ) {
                    if (properties.dismissOnClickOutside) onDismissRequest()
                }
                .imePadding()
                .safeDrawingPadding()
                .padding(horizontal = 24.dp, vertical = if (imeVisible) 8.dp else 20.dp),
            contentAlignment = Alignment.Center
        ) {
            Surface(
                modifier = modifier
                    .fillMaxWidth()
                    .widthIn(max = 560.dp)
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null
                    ) {},
                shape = shape,
                color = containerColor,
                tonalElevation = tonalElevation
            ) {
                Column(Modifier.padding(horizontal = 24.dp, vertical = if (imeVisible) 14.dp else 22.dp)) {
                    if (icon != null) {
                        Box(Modifier.fillMaxWidth().padding(bottom = if (imeVisible) 8.dp else 12.dp), contentAlignment = Alignment.CenterStart) {
                            CompositionLocalProvider(LocalContentColor provides iconContentColor) { icon() }
                        }
                    }
                    if (title != null) {
                        Box(
                            Modifier.fillMaxWidth().padding(bottom = if (text != null) (if (imeVisible) 8.dp else 12.dp) else 0.dp)
                        ) {
                            CompositionLocalProvider(
                                LocalContentColor provides titleContentColor,
                                LocalTextStyle provides MaterialTheme.typography.headlineSmall
                            ) { title() }
                        }
                    }
                    if (text != null) {
                        Box(
                            Modifier.weight(1f, fill = false).fillMaxWidth(),
                            contentAlignment = Alignment.TopStart
                        ) {
                            CompositionLocalProvider(
                                LocalContentColor provides textContentColor,
                                LocalTextStyle provides MaterialTheme.typography.bodyMedium
                            ) { text() }
                        }
                    }
                    FlowRow(
                        modifier = Modifier.fillMaxWidth().padding(top = if (imeVisible) 10.dp else 16.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
                        verticalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        dismissButton?.invoke()
                        confirmButton()
                    }
                }
            }
        }
    }
}

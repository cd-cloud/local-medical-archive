package com.cdcloud.medarchive.ui

import kotlinx.coroutines.CancellationException

/**
 * 与 runCatching 类似，但会把 CancellationException 原样抛出：
 * 协程被取消（如分享页/弹窗销毁、ViewModel 清理）时绝不当成普通业务失败继续执行或弹出误导提示。
 */
suspend fun <T> runCancellableCatching(block: suspend () -> T): Result<T> =
    try {
        Result.success(block())
    } catch (e: CancellationException) {
        throw e
    } catch (e: Throwable) {
        Result.failure(e)
    }

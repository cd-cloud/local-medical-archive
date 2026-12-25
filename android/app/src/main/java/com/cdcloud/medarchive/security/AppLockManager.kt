package com.cdcloud.medarchive.security

import android.content.Context
import android.content.SharedPreferences
import android.os.Handler
import android.os.Looper
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

class AppLockManager(context: Context) {
    private val prefs: SharedPreferences =
        context.getSharedPreferences("medarchive_prefs", Context.MODE_PRIVATE)

    private val _lockEnabled = MutableStateFlow(prefs.getBoolean(KEY_LOCK_ENABLED, false))
    val lockEnabled: StateFlow<Boolean> = _lockEnabled

    private val _isLocked = MutableStateFlow(_lockEnabled.value)
    val isLocked: StateFlow<Boolean> = _isLocked

    @Volatile
    var lastAuthMessage: String? = null
        private set

    private val handler = Handler(Looper.getMainLooper())
    private val delayedLockRunnable = Runnable {
        if (_lockEnabled.value) _isLocked.value = true
    }

    var selectedMemberId: String?
        get() = prefs.getString(KEY_MEMBER_ID, null)
        set(value) = prefs.edit().putString(KEY_MEMBER_ID, value).apply()

    fun setLockEnabled(enabled: Boolean) {
        prefs.edit().putBoolean(KEY_LOCK_ENABLED, enabled).apply()
        _lockEnabled.value = enabled
        if (!enabled) {
            handler.removeCallbacks(delayedLockRunnable)
            _isLocked.value = false
        }
    }

    /** 短时跳自家拍照或系统选图 20 秒内回来不反复锁；超过宽限或冷启动仍正常锁定（FLAG_SECURE 已挡后台缩略图） */
    fun onBackground() {
        if (_lockEnabled.value) handler.postDelayed(delayedLockRunnable, BACKGROUND_GRACE_MS)
    }

    fun onForeground() {
        handler.removeCallbacks(delayedLockRunnable)
    }

    fun lockNow() {
        handler.removeCallbacks(delayedLockRunnable)
        if (_lockEnabled.value) _isLocked.value = true
    }

    fun canAuthenticate(context: Context): Boolean {
        val bm = BiometricManager.from(context)
        return bm.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG or BiometricManager.Authenticators.DEVICE_CREDENTIAL) ==
            BiometricManager.BIOMETRIC_SUCCESS
    }

    fun authenticate(activity: FragmentActivity, onResult: (Boolean) -> Unit) {
        val executor = ContextCompat.getMainExecutor(activity)
        val prompt = BiometricPrompt(activity, executor, object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                lastAuthMessage = null
                _isLocked.value = false
                onResult(true)
            }

            override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                lastAuthMessage = when (errorCode) {
                    BiometricPrompt.ERROR_NEGATIVE_BUTTON,
                    BiometricPrompt.ERROR_USER_CANCELED -> null
                    BiometricPrompt.ERROR_LOCKOUT,
                    BiometricPrompt.ERROR_LOCKOUT_PERMANENT -> "尝试次数过多，请稍后再试或使用系统锁屏密码"
                    else -> errString.toString()
                }
                onResult(false)
            }
        })
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle("解锁就诊档案")
            .setSubtitle("验证指纹、面容或锁屏密码以保护家人病历隐私")
            .setAllowedAuthenticators(
                BiometricManager.Authenticators.BIOMETRIC_STRONG or BiometricManager.Authenticators.DEVICE_CREDENTIAL
            )
            .build()
        prompt.authenticate(info)
    }

    companion object {
        private const val KEY_LOCK_ENABLED = "lock_enabled"
        private const val KEY_MEMBER_ID = "selected_member_id"
        private const val BACKGROUND_GRACE_MS = 20_000L
    }
}

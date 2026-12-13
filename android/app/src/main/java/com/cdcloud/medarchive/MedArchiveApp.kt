package com.cdcloud.medarchive

import android.app.Application
import com.cdcloud.medarchive.data.ArchiveRepository
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

class MedArchiveApp : Application() {
    val appScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val repository: ArchiveRepository by lazy { ArchiveRepository(this) }
    val lockManager: com.cdcloud.medarchive.security.AppLockManager by lazy {
        com.cdcloud.medarchive.security.AppLockManager(this)
    }

    override fun onCreate() {
        super.onCreate()
        appScope.launch(Dispatchers.IO) { repository.ensureSeedIndicators() }
    }
}

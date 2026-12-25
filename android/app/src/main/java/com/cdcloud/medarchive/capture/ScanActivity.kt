package com.cdcloud.medarchive.capture

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.enableEdgeToEdge
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageCapture
import androidx.camera.core.ImageCaptureException
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import com.cdcloud.medarchive.ui.AppAlertDialog as AlertDialog
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.delay
import java.io.File

class ScanActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        window.navigationBarColor = android.graphics.Color.BLACK
        window.statusBarColor = android.graphics.Color.TRANSPARENT
        androidx.core.view.WindowCompat.getInsetsController(window, window.decorView).apply {
            isAppearanceLightStatusBars = false
            isAppearanceLightNavigationBars = false
        }
        setContent {
            com.cdcloud.medarchive.ui.MedArchiveTheme {
                ScanScreen(
                    onDone = { paths ->
                        setResult(RESULT_OK, Intent().putStringArrayListExtra(EXTRA_PAGES, ArrayList(paths)))
                        finish()
                    },
                    onCancel = { finish() }
                )
            }
        }
    }

    companion object {
        const val EXTRA_PAGES = "scanned_pages"
    }
}

@Composable
private fun ScanScreen(onDone: (List<String>) -> Unit, onCancel: () -> Unit) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    fun isCameraGranted() = ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
    var hasPermission by remember { mutableStateOf(isCameraGranted()) }
    var permissionDenied by remember { mutableStateOf(false) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        hasPermission = granted
        permissionDenied = !granted
    }
    LaunchedEffect(Unit) { if (!hasPermission) launcher.launch(Manifest.permission.CAMERA) }
    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) {
                val granted = isCameraGranted()
                hasPermission = granted
                if (granted) permissionDenied = false
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    val pages = remember { mutableStateListOf<String>() }
    var capturing by remember { mutableStateOf(false) }
    var lastThumb by remember { mutableStateOf<android.graphics.Bitmap?>(null) }
    var showExitConfirm by remember { mutableStateOf(false) }
    var lastRemovedPath by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(Unit) {
        kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            val cutoff = System.currentTimeMillis() - 24 * 3600_000L
            context.cacheDir.listFiles { f -> f.name.startsWith("scan_") && f.lastModified() < cutoff }?.forEach {
                runCatching { it.delete() }
            }
        }
    }

    LaunchedEffect(pages.size) {
        lastThumb = if (pages.isEmpty()) null else kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            runCatching {
                val path = pages.last()
                val bounds = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
                android.graphics.BitmapFactory.decodeFile(path, bounds)
                var sample = 1
                while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= 240) sample *= 2
                android.graphics.BitmapFactory.decodeFile(path, android.graphics.BitmapFactory.Options().apply { inSampleSize = sample })
            }.getOrNull()
        }
    }

    val lockManager = (context.applicationContext as com.cdcloud.medarchive.MedArchiveApp).lockManager
    val lockEnabled by lockManager.lockEnabled.collectAsStateWithLifecycle()
    val isLocked by lockManager.isLocked.collectAsStateWithLifecycle()
    var handedOffForLock by remember { mutableStateOf(false) }

    LaunchedEffect(lockEnabled) {
        val w = (context as? android.app.Activity)?.window
        if (w != null) {
            if (lockEnabled) w.setFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE, android.view.WindowManager.LayoutParams.FLAG_SECURE)
            else w.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
        }
    }

    LaunchedEffect(isLocked, lockEnabled) {
        if (isLocked && lockEnabled && !handedOffForLock) {
            handedOffForLock = true
            if (pages.isNotEmpty()) onDone(pages.toList()) else onCancel()
        }
    }

    fun discardAllAndCancel() {
        pages.forEach { runCatching { File(it).delete() } }
        lastRemovedPath?.let { runCatching { File(it).delete() } }
        pages.clear()
        lastRemovedPath = null
        onCancel()
    }

    fun requestClose() {
        if (pages.isNotEmpty() || lastRemovedPath != null) showExitConfirm = true else onCancel()
    }
    BackHandler { requestClose() }

    val imageCapture = remember {
        ImageCapture.Builder().setCaptureMode(ImageCapture.CAPTURE_MODE_MINIMIZE_LATENCY).build()
    }

    Box(modifier = Modifier.fillMaxSize().background(Color.Black)) {
        if (hasPermission) {
            AndroidView(
                factory = { ctx ->
                    val view = PreviewView(ctx)
                    val future = ProcessCameraProvider.getInstance(ctx)
                    future.addListener({
                        val provider = future.get()
                        val preview = Preview.Builder().build().also { it.setSurfaceProvider(view.surfaceProvider) }
                        runCatching {
                            provider.unbindAll()
                            provider.bindToLifecycle(lifecycleOwner, CameraSelector.DEFAULT_BACK_CAMERA, preview, imageCapture)
                        }
                    }, ContextCompat.getMainExecutor(ctx))
                    view
                },
                modifier = Modifier.fillMaxSize()
            )
        } else {
            Surface(
                color = Color(0xEE1B1F1E), shape = RoundedCornerShape(18.dp),
                modifier = Modifier.align(Alignment.Center).padding(horizontal = 24.dp).fillMaxWidth()
            ) {
                Column(
                    modifier = Modifier.padding(20.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Text("开启相机权限就能拍报告", color = Color.White, fontSize = 18.sp, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
                    Text(
                        "1. 点下方「去设置开启相机」\n2. 在系统页点「权限」→ 打开「相机」\n3. 返回本页即可拍照（照片只存本机）",
                        color = Color.White.copy(alpha = 0.86f), fontSize = 15.sp, lineHeight = 22.sp
                    )
                    Button(
                        onClick = {
                            runCatching {
                                context.startActivity(
                                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null))
                                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                )
                            }.onFailure {
                                Toast.makeText(context, "无法打开系统设置，请在系统设置里允许相机权限", Toast.LENGTH_LONG).show()
                            }
                        },
                        modifier = Modifier.fillMaxWidth().height(50.dp)
                    ) { Text("去设置开启相机") }
                    OutlinedButton(
                        onClick = { launcher.launch(Manifest.permission.CAMERA) },
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = Color.White),
                        modifier = Modifier.fillMaxWidth()
                    ) { Text(if (permissionDenied) "再次请求权限" else "授权相机权限") }
                }
            }
        }

        // 固定三槽顶栏：中间提示位置不再因「完成」按钮出现而跳动；深色半透明底衬保证白纸取景时白字清晰
        Box(modifier = Modifier.fillMaxWidth().align(Alignment.TopCenter).background(Color(0xC2141817)).statusBarsPadding()) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Box(modifier = Modifier.width(92.dp), contentAlignment = Alignment.CenterStart) {
                TextButton(onClick = { requestClose() }) { Text("关闭", color = Color.White, fontSize = 16.sp) }
            }
            Box(modifier = Modifier.weight(1f), contentAlignment = Alignment.Center) {
                if (hasPermission) {
                    Text(
                        if (pages.isEmpty()) "对准单据，逐张拍照" else "已拍 ${pages.size} 张，可继续拍或点完成",
                        color = Color.White, fontSize = 14.sp, maxLines = 2, textAlign = TextAlign.Center
                    )
                }
            }
            Box(modifier = Modifier.width(92.dp), contentAlignment = Alignment.CenterEnd) {
                if (pages.isNotEmpty()) {
                    Button(
                        onClick = { onDone(pages.toList()) },
                        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 8.dp)
                    ) { Text("完成(${pages.size})", maxLines = 1, fontSize = 14.sp) }
                }
            }
        }
        }

        Box(modifier = Modifier.fillMaxWidth().align(Alignment.BottomCenter).background(Color(0xC2141817)).navigationBarsPadding()) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(top = 8.dp, bottom = 20.dp, start = 20.dp, end = 20.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            if (lastRemovedPath != null) {
                Surface(color = Color(0xE6222826), shape = RoundedCornerShape(12.dp)) {
                    Row(
                        Modifier.fillMaxWidth().padding(start = 12.dp, end = 4.dp, top = 2.dp, bottom = 2.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text("已移除最后 1 张", color = Color.White, fontSize = 14.sp, modifier = Modifier.weight(1f))
                        TextButton(
                            enabled = !capturing,
                            onClick = {
                                val p = lastRemovedPath ?: return@TextButton
                                if (File(p).exists()) pages.add(p)
                                lastRemovedPath = null
                            }
                        ) { Text("撤销", color = Color(0xFF7CE5CF), fontSize = 15.sp) }
                    }
                }
            }
            if (hasPermission) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Box(modifier = Modifier.width(100.dp), contentAlignment = Alignment.Center) {
                        if (pages.isNotEmpty()) {
                            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                                val bmp = lastThumb
                                if (bmp != null) {
                                    androidx.compose.foundation.Image(
                                        bitmap = bmp.asImageBitmap(), contentDescription = "上一张已拍缩略图",
                                        contentScale = androidx.compose.ui.layout.ContentScale.Crop,
                                        modifier = Modifier.size(50.dp).border(1.dp, Color.White.copy(alpha = 0.6f), RoundedCornerShape(6.dp))
                                    )
                                }
                                TextButton(
                                    enabled = !capturing,
                                    onClick = {
                                        val lastPath = pages.removeLastOrNull()
                                        if (lastPath != null) {
                                            lastRemovedPath = lastPath
                                        }
                                    },
                                    contentPadding = PaddingValues(horizontal = 4.dp, vertical = 2.dp),
                                    modifier = Modifier.heightIn(min = 44.dp)
                                ) {
                                    Text("重拍上一张", color = Color.White, fontSize = 14.sp, maxLines = 1)
                                }
                            }
                        }
                    }
                    Box(
                        modifier = Modifier
                            .size(74.dp)
                            .border(4.dp, if (capturing) Color.Gray else Color.White, CircleShape)
                            .padding(6.dp)
                    ) {
                        FilledTonalButton(
                            onClick = {
                                if (capturing) return@FilledTonalButton
                                capturing = true
                                val file = File(context.cacheDir, "scan_${System.currentTimeMillis()}.jpg")
                                val opts = ImageCapture.OutputFileOptions.Builder(file).build()
                                imageCapture.takePicture(opts, ContextCompat.getMainExecutor(context), object : ImageCapture.OnImageSavedCallback {
                                    override fun onImageSaved(output: ImageCapture.OutputFileResults) {
                                        pages.add(file.absolutePath)
                                        val replaced = lastRemovedPath
                                        if (replaced != null && replaced != file.absolutePath) runCatching { File(replaced).delete() }
                                        lastRemovedPath = null
                                        capturing = false
                                    }

                                    override fun onError(exception: ImageCaptureException) {
                                        capturing = false
                                        Toast.makeText(context, "拍摄失败：旧照片已保留可点撤销恢复（${exception.message}）", Toast.LENGTH_LONG).show()
                                    }
                                })
                            },
                            enabled = hasPermission && !capturing,
                            shape = CircleShape,
                            modifier = Modifier.fillMaxSize().semantics { contentDescription = "拍照快门" },
                            contentPadding = PaddingValues(0.dp)
                        ) {}
                    }
                    Spacer(modifier = Modifier.width(100.dp))
                }
            }
        }
        }
    }

    if (showExitConfirm) {
        val removedExtra = if (lastRemovedPath != null) 1 else 0
        AlertDialog(
            onDismissRequest = { showExitConfirm = false },
            title = { Text(if (pages.isNotEmpty()) "已拍 ${pages.size} 张还没保存" else "还有 1 张刚移除的照片未恢复") },
            text = {
                Text(
                    if (removedExtra > 0 && pages.isNotEmpty()) "现在离开的话，已拍的 ${pages.size} 张照片和刚移除待撤销的 1 张都不会存进档案。确定要放弃它们吗？"
                    else "现在离开的话，已拍好的这 ${pages.size} 张照片不会存进档案。确定要放弃它们吗？"
                )
            },
            confirmButton = {
                TextButton(onClick = { showExitConfirm = false; discardAllAndCancel() }) {
                    Text(if (pages.isEmpty()) "放弃这张照片" else "放弃这 ${pages.size} 张", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = {
                Button(onClick = { showExitConfirm = false }) { Text("继续拍摄保存") }
            }
        )
    }
}

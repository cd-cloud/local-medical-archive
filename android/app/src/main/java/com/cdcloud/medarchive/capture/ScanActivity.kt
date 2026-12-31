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
import androidx.activity.result.PickVisualMediaRequest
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
import kotlinx.coroutines.launch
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
    val scope = rememberCoroutineScope()
    var importingGallery by remember { mutableStateOf(false) }
    fun importGalleryUris(uris: List<Uri>) {
        if (uris.isEmpty() || importingGallery) return
        importingGallery = true
        scope.launch {
            val limit = uris.size.coerceAtMost(10)
            val copied = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                val out = ArrayList<String>()
                uris.take(10).forEach { uri ->
                    val dest = File(context.cacheDir, "scan_${System.currentTimeMillis()}_${out.size}.jpg")
                    val ok = runCatching {
                        val input = context.contentResolver.openInputStream(uri) ?: return@runCatching false
                        val written: Boolean = input.use { ins ->
                            java.io.FileOutputStream(dest).use { fos ->
                                val buf = ByteArray(64 * 1024)
                                var total = 0L
                                var overflow = false
                                while (!overflow) {
                                    val n = ins.read(buf)
                                    if (n < 0) break
                                    total += n
                                    if (total > 40L * 1024 * 1024) overflow = true else fos.write(buf, 0, n)
                                }
                                !overflow && total > 0L
                            }
                        }
                        if (!written) return@runCatching false
                        val opts = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
                        android.graphics.BitmapFactory.decodeFile(dest.absolutePath, opts)
                        opts.outWidth > 0 && opts.outHeight > 0
                    }.getOrDefault(false)
                    if (ok) out.add(dest.absolutePath) else runCatching { dest.delete() }
                }
                out
            }
            importingGallery = false
            if (copied.isNotEmpty()) {
                pages.addAll(copied)
                lastRemovedPath = null
            }
            if (copied.size < limit) {
                Toast.makeText(context, "有 ${limit - copied.size} 张图片无法读取，未导入", Toast.LENGTH_LONG).show()
            }
        }
    }
    val galleryLauncher = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(maxItems = 10)) { uris ->
        importGalleryUris(uris)
    }
    fun launchGalleryPicker() {
        if (importingGallery) return
        runCatching { galleryLauncher.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }
            .onFailure { Toast.makeText(context, "无法打开相册：${it.message ?: "请稍后重试"}", Toast.LENGTH_LONG).show() }
    }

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
                    Text("相机权限未开启", color = Color.White, fontSize = 18.sp, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
                    Text(
                        "开启相机权限后可直接拍照；也可以不授权相机，直接选相册照片导入（照片只存本机）",
                        color = Color.White.copy(alpha = 0.86f), fontSize = 15.sp, lineHeight = 22.sp
                    )
                    Button(
                        onClick = { launchGalleryPicker() },
                        enabled = !importingGallery,
                        modifier = Modifier.fillMaxWidth().height(50.dp)
                    ) { Text(if (importingGallery) "正在读取图片…" else "从相册选图导入", maxLines = 1) }
                    OutlinedButton(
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
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = Color.White),
                        modifier = Modifier.fillMaxWidth()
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
                        if (pages.isEmpty()) "对准单据拍照" else "已拍 ${pages.size} 张",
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

        Box(
            modifier = Modifier
                .fillMaxWidth()
                .align(Alignment.BottomCenter)
                .background(Color(0xC2141817))
                .navigationBarsPadding()
                .height(122.dp)
        ) {
            if (hasPermission) {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 20.dp).fillMaxSize(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Box(modifier = Modifier.width(100.dp).height(94.dp), contentAlignment = Alignment.BottomCenter) {
                        Column(
                            modifier = Modifier.fillMaxSize(),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.Bottom
                        ) {
                            Box(modifier = Modifier.size(50.dp), contentAlignment = Alignment.Center) {
                                val bmp = lastThumb
                                when {
                                    pages.isNotEmpty() && bmp != null -> androidx.compose.foundation.Image(
                                        bitmap = bmp.asImageBitmap(),
                                        contentDescription = "上一张已拍缩略图",
                                        contentScale = androidx.compose.ui.layout.ContentScale.Crop,
                                        modifier = Modifier.size(50.dp).border(1.dp, Color.White.copy(alpha = 0.6f), RoundedCornerShape(6.dp))
                                    )
                                    pages.isNotEmpty() -> Surface(
                                        modifier = Modifier.size(50.dp),
                                        shape = RoundedCornerShape(6.dp),
                                        color = Color.White.copy(alpha = 0.14f)
                                    ) {}
                                }
                            }
                            Box(modifier = Modifier.fillMaxWidth().height(44.dp), contentAlignment = Alignment.Center) {
                                if (pages.isNotEmpty()) {
                                    TextButton(
                                        enabled = !capturing,
                                        onClick = {
                                            val lastPath = pages.removeLastOrNull()
                                            if (lastPath != null) lastRemovedPath = lastPath
                                        },
                                        contentPadding = PaddingValues(horizontal = 4.dp, vertical = 2.dp),
                                        modifier = Modifier.height(44.dp)
                                    ) { Text("重拍上一张", color = Color.White, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis) }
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
                    Box(modifier = Modifier.width(100.dp).height(94.dp), contentAlignment = Alignment.BottomCenter) {
                        Box(modifier = Modifier.fillMaxWidth().height(44.dp), contentAlignment = Alignment.Center) {
                            TextButton(
                                onClick = { launchGalleryPicker() },
                                enabled = !capturing && !importingGallery,
                                contentPadding = PaddingValues(horizontal = 4.dp, vertical = 2.dp),
                                modifier = Modifier.height(44.dp)
                            ) {
                                Text(
                                    if (importingGallery) "读取中…" else "相册选图",
                                    color = Color.White, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis
                                )
                            }
                        }
                    }
                }
            }
        }
        if (lastRemovedPath != null && hasPermission) {
            Surface(
                color = Color(0xF2222826),
                shape = RoundedCornerShape(12.dp),
                shadowElevation = 6.dp,
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .navigationBarsPadding()
                    .padding(bottom = 134.dp, start = 20.dp, end = 20.dp)
                    .fillMaxWidth()
                    .height(44.dp)
            ) {
                Row(
                    Modifier.fillMaxSize().padding(start = 12.dp, end = 4.dp),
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
    }

    if (showExitConfirm) {
        val removedExtra = if (lastRemovedPath != null) 1 else 0
        val totalAbandoned = pages.size + removedExtra
        AlertDialog(
            onDismissRequest = { showExitConfirm = false },
            title = { Text("放弃这 $totalAbandoned 张未保存的照片？") },
            text = {
                Text(
                    if (removedExtra > 0 && pages.isNotEmpty()) "现在离开的话，已拍的 ${pages.size} 张照片和刚移除待撤销的 1 张（共 $totalAbandoned 张）都不会存进档案。"
                    else if (removedExtra > 0) "现在离开的话，刚移除待撤销的这 1 张照片不会存进档案。"
                    else "现在离开的话，已拍的 ${pages.size} 张照片不会存进档案。"
                )
            },
            confirmButton = {
                TextButton(onClick = { showExitConfirm = false; discardAllAndCancel() }) {
                    Text("放弃这 $totalAbandoned 张", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = {
                Button(onClick = { showExitConfirm = false }) { Text("继续拍摄保存") }
            }
        )
    }
}

package com.cdcloud.medarchive.ocr

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.ParcelFileDescriptor
import androidx.exifinterface.media.ExifInterface
import com.cdcloud.medarchive.core.backup.BackupIdMapper
import com.cdcloud.medarchive.core.stitch.OverlapMatcher
import com.google.mlkit.vision.common.InputImage
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.encryption.InvalidPasswordException
import com.tom_roush.pdfbox.text.PDFTextStripper
import com.google.mlkit.vision.text.Text
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.tasks.await
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.File
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * 纯本机离线中文 OCR 与连续截图拼接管线：
 * - 内置 ML Kit 中文模型，无需 Google Play 服务；
 * - 所有图片经 BitmapFactory.inSampleSize 降采样解码，杜绝大图 OOM；
 * - 最多 2 个并发识别，平摊批量导入内存峰值。
 */
object DocumentPipeline {
    private val recognizer by lazy {
        TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build())
    }
    private val ocrSemaphore = Semaphore(2)

    data class PreparedFile(
        val bytes: ByteArray, val name: String, val mime: String,
        val mergedCount: Int = 0, val sourcePaths: List<String> = emptyList()
    )

    fun decodeDownsampled(bytes: ByteArray, maxDim: Int = 2800): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        val isLong = bounds.outHeight.toDouble() / bounds.outWidth > 2.4
        val cap = if (isLong) 8000 else maxDim
        var sample = 1
        while (max(bounds.outWidth, bounds.outHeight) / (sample * 2) >= cap) sample *= 2
        val opts = BitmapFactory.Options().apply {
            inSampleSize = sample
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
    }

    fun toJpeg(bitmap: Bitmap, quality: Int = 88): ByteArray {
        val bos = ByteArrayOutputStream()
        // JPEG 不支持透明通道：直接压缩会把 PNG 截图的透明区域变成黑底，先铺白底再压缩
        if (bitmap.hasAlpha()) {
            val flattened = Bitmap.createBitmap(bitmap.width, bitmap.height, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(flattened)
            canvas.drawColor(Color.WHITE)
            canvas.drawBitmap(bitmap, 0f, 0f, null)
            flattened.compress(Bitmap.CompressFormat.JPEG, quality, bos)
            flattened.recycle()
        } else {
            bitmap.compress(Bitmap.CompressFormat.JPEG, quality, bos)
        }
        return bos.toByteArray()
    }

    private fun isPdfBytes(bytes: ByteArray): Boolean =
        bytes.size >= 5 && bytes[0] == '%'.code.toByte() && bytes[1] == 'P'.code.toByte() &&
            bytes[2] == 'D'.code.toByte() && bytes[3] == 'F'.code.toByte() && bytes[4] == '-'.code.toByte()

    const val MAX_IMPORT_FILE_BYTES: Long = 128L * 1024 * 1024

    internal fun readBytesBounded(input: java.io.InputStream, maxBytes: Long): ByteArray? {
        val out = ByteArrayOutputStream()
        val buf = ByteArray(64 * 1024)
        var total = 0L
        while (true) {
            val n = input.read(buf)
            if (n < 0) break
            total += n
            if (total > maxBytes) return null
            out.write(buf, 0, n)
        }
        return out.toByteArray()
    }

    /** 结构校验 PDF：加密但可解析的 PDF 返回 null（留给用户密码解锁）；纯损坏/非 PDF 返回原因 */
    fun pdfValidationError(context: Context, bytes: ByteArray): String? {
        if (!isPdfBytes(bytes)) return "不是有效的 PDF 文件"
        ensurePdfBox(context)
        return try {
            PDDocument.load(bytes, "").use { doc ->
                if (doc.numberOfPages <= 0) "PDF 文件没有页面" else null
            }
        } catch (e: InvalidPasswordException) {
            null
        } catch (e: Exception) {
            "PDF 文件已损坏，无法读取"
        }
    }

    fun readUriDownsampled(context: Context, uri: Uri, mime: String?): PreparedFile? {
        val raw = context.contentResolver.openInputStream(uri)?.use { readBytesBounded(it, MAX_IMPORT_FILE_BYTES) } ?: return null
        val name = queryDisplayName(context, uri) ?: "导入报告.pdf"
        if (mime == "application/pdf" || isPdfBytes(raw) || name.endsWith(".pdf", ignoreCase = true)) {
            if (pdfValidationError(context, raw) != null) return null
            val pdfName = if (name.endsWith(".pdf", ignoreCase = true)) name else name.substringBeforeLast('.') + ".pdf"
            return PreparedFile(raw, pdfName, "application/pdf")
        }
        val bmp = decodeDownsampled(raw) ?: return null
        val oriented = applyExif(raw, bmp)
        val imgName = queryDisplayName(context, uri) ?: "相册照片.jpg"
        return PreparedFile(toJpeg(oriented), imgName, "image/jpeg")
    }

    /** 读取已暂存到应用私有目录的分享文件（保留 EXIF 方向与白底；按文件头识别伪装成 octet-stream 的 PDF） */
    fun readStagedFileDownsampled(context: Context, file: File, displayName: String, mime: String): PreparedFile? {
        if (file.length() <= 0L || file.length() > MAX_IMPORT_FILE_BYTES) return null
        val raw = runCatching { file.inputStream().use { readBytesBounded(it, MAX_IMPORT_FILE_BYTES) } }.getOrNull() ?: return null
        if (mime == "application/pdf" || isPdfBytes(raw) || displayName.endsWith(".pdf", ignoreCase = true)) {
            if (pdfValidationError(context, raw) != null) return null
            val pdfName = if (displayName.endsWith(".pdf", ignoreCase = true)) displayName else displayName.substringBeforeLast('.') + ".pdf"
            return PreparedFile(raw, pdfName, "application/pdf", sourcePaths = listOf(file.absolutePath))
        }
        val bmp = decodeDownsampled(raw) ?: return null
        return PreparedFile(toJpeg(applyExif(raw, bmp)), displayName, "image/jpeg", sourcePaths = listOf(file.absolutePath))
    }

    private fun applyExif(raw: ByteArray, src: Bitmap): Bitmap {
        val rotation = runCatching {
            val input = java.io.ByteArrayInputStream(raw)
            when (ExifInterface(input).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)) {
                ExifInterface.ORIENTATION_ROTATE_90 -> 90f
                ExifInterface.ORIENTATION_ROTATE_180 -> 180f
                ExifInterface.ORIENTATION_ROTATE_270 -> 270f
                else -> 0f
            }
        }.getOrDefault(0f)
        if (rotation == 0f) return src
        val m = Matrix().apply { postRotate(rotation) }
        return Bitmap.createBitmap(src, 0, 0, src.width, src.height, m, true)
    }

    fun queryDisplayName(context: Context, uri: Uri): String? = runCatching {
        context.contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0) else null
        }
    }.getOrNull()

    /** 对连续竖屏截图按文字像素 IoU 检测重叠并拼接为长报告 */
    fun stitchConsecutiveImages(files: List<PreparedFile>): List<PreparedFile> {
        if (files.size < 2) return files
        val result = ArrayList<PreparedFile>()
        var current: PreparedFile? = null
        var currentBmp: Bitmap? = null
        var currentThumb: OverlapMatcher.GrayThumb? = null
        var groupCount = 0

        for (f in files) {
            if (f.mime == "application/pdf") {
                current?.let { result.add(it) }
                current = f; currentBmp = null; currentThumb = null; groupCount = 0
                continue
            }
            val nextBmp = decodeDownsampled(f.bytes)
            val nextThumb = nextBmp?.let { grayThumb(it, 160) }
            val curB = currentBmp
            val curT = currentThumb
            val curF = current
            if (curF != null && curB != null && curT != null && nextBmp != null && nextThumb != null &&
                curB.height > curB.width * 1.25 && nextBmp.height > nextBmp.width * 1.25 &&
                kotlin.math.abs(curB.width - nextBmp.width) <= max(4, (max(curB.width, nextBmp.width) * 0.03).toInt())
            ) {
                val est = OverlapMatcher.findOverlap(curT, nextThumb, nextBmp.height)
                if (est != null && curB.height + nextBmp.height - est.estimatedFullOverlapPx <= 12000) {
                    val merged = renderStitched(curB, nextBmp, est.estimatedFullOverlapPx)
                    if (merged != null) {
                        currentBmp = merged
                        currentThumb = grayThumb(merged, 160)
                        groupCount += 1
                        current = PreparedFile(
                            toJpeg(merged), "拼接长报告.jpg", "image/jpeg",
                            (curF.mergedCount.takeIf { it > 0 } ?: 1) + 1,
                            curF.sourcePaths + f.sourcePaths
                        )
                        continue
                    }
                }
            }
            curF?.let { result.add(it) }
            current = f; currentBmp = nextBmp; currentThumb = nextThumb; groupCount = 1
        }
        current?.let { result.add(it) }
        return result
    }

    private fun grayThumb(src: Bitmap, targetW: Int): OverlapMatcher.GrayThumb? {
        val w = min(targetW, src.width)
        if (w < 32) return null
        val h = max(1, (src.height.toDouble() / src.width * w).roundToInt())
        if (h > 2400) return null
        val scaled = Bitmap.createScaledBitmap(src, w, h, true)
        val argb = IntArray(w * h)
        scaled.getPixels(argb, 0, w, 0, 0, w, h)
        val gray = ByteArray(w * h)
        for (i in argb.indices) {
            val c = argb[i]
            val r = (c shr 16) and 0xFF
            val g = (c shr 8) and 0xFF
            val b = c and 0xFF
            gray[i] = ((r * 299 + g * 587 + b * 114) / 1000).toByte()
        }
        if (scaled !== src) scaled.recycle()
        return OverlapMatcher.GrayThumb(w, h, gray)
    }

    private fun renderStitched(top: Bitmap, bottom: Bitmap, overlapPx: Int): Bitmap? {
        val width = min(top.width, bottom.width)
        val keepBottom = bottom.height - overlapPx
        if (keepBottom <= 16 || overlapPx < 0) return null
        val outHeight = com.cdcloud.medarchive.core.stitch.VerticalStitchPlanner.outputHeight(top.height, bottom.height, overlapPx)
        val out = Bitmap.createBitmap(width, outHeight, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(out)
        canvas.drawColor(Color.WHITE)
        // 上图绘制在 [0, top.height)；下图用源矩形裁掉顶部 overlapPx 重叠区后，从 top.height 开始绘制，绝不覆盖上图或留尾部空白
        canvas.drawBitmap(
            top,
            android.graphics.Rect(0, 0, width, top.height),
            android.graphics.Rect(0, 0, width, top.height),
            null
        )
        canvas.drawBitmap(
            bottom,
            android.graphics.Rect(0, overlapPx, width, bottom.height),
            android.graphics.Rect(0, top.height, width, outHeight),
            null
        )
        return out
    }

    class EncryptedPdfException : Exception("PDF_ENCRYPTED")

    private var pdfBoxInitialized = false
    private fun ensurePdfBox(context: Context) {
        if (!pdfBoxInitialized) {
            PDFBoxResourceLoader.init(context.applicationContext)
            pdfBoxInitialized = true
        }
    }

    suspend fun recognizeBytes(bytes: ByteArray, mime: String, context: Context, pdfPassword: String? = null): Pair<String, String> =
        ocrSemaphore.withPermit {
            withContext(Dispatchers.IO) {
                if (mime == "application/pdf") recognizePdf(bytes, context, pdfPassword) else {
                    val bmp = decodeDownsampled(bytes, maxDim = 2800) ?: error("无法解码图片")
                    try {
                        val text = recognizeBitmap(bmp)
                        if (text.isBlank()) error("未识别到文字，请使用清晰照片")
                        text to "mlkit_chinese"
                    } finally {
                        bmp.recycle()
                    }
                }
            }
        }

    /** 用密码在本机解锁加密 PDF：返回解密后的 PDF 字节与提取文本 */
    suspend fun unlockPdfBytes(bytes: ByteArray, password: String, context: Context): Pair<ByteArray, Pair<String, String>> =
        withContext(Dispatchers.IO) {
            ensurePdfBox(context)
            val decrypted = ByteArrayOutputStream()
            val nativeText: String
            PDDocument.load(bytes, password).use { doc ->
                doc.isAllSecurityToBeRemoved = true
                nativeText = runCatching { PDFTextStripper().getText(doc) }.getOrDefault("")
                doc.save(decrypted)
            }
            val plainBytes = decrypted.toByteArray()
            val result = if (BackupIdMapper.isUsablePdfNativeText(nativeText)) {
                nativeText to "pdfbox_native"
            } else {
                recognizePdf(plainBytes, context, null)
            }
            plainBytes to result
        }

    private fun tryNativePdfText(bytes: ByteArray, context: Context, password: String?): String? {
        ensurePdfBox(context)
        return try {
            PDDocument.load(bytes, password ?: "").use { doc ->
                if (doc.isEncrypted && password == null) throw EncryptedPdfException()
                val text = PDFTextStripper().getText(doc)
                if (BackupIdMapper.isUsablePdfNativeText(text)) text else null
            }
        } catch (_: InvalidPasswordException) {
            throw EncryptedPdfException()
        } catch (e: EncryptedPdfException) {
            throw e
        } catch (_: Exception) {
            null
        }
    }

    private suspend fun recognizePdf(bytes: ByteArray, context: Context, password: String?): Pair<String, String> {
        if (password == null) {
            tryNativePdfText(bytes, context, null)?.let { return it to "pdfbox_native" }
        }
        val unlockedBytes = if (password != null) {
            ensurePdfBox(context)
            val bos = ByteArrayOutputStream()
            PDDocument.load(bytes, password).use { doc ->
                doc.isAllSecurityToBeRemoved = true
                doc.save(bos)
            }
            bos.toByteArray()
        } else bytes
        return recognizePdfViaOcr(unlockedBytes)
    }

    private suspend fun recognizePdfViaOcr(bytes: ByteArray): Pair<String, String> {
        val tmp = File.createTempFile("lma_pdf_", ".pdf")
        try {
            tmp.writeBytes(bytes)
            ParcelFileDescriptor.open(tmp, ParcelFileDescriptor.MODE_READ_ONLY).use { pfd ->
                PdfRenderer(pfd).use { renderer ->
                    val pages = ArrayList<String>()
                    val totalPages = renderer.pageCount
                    val maxScanPages = 100
                    val count = min(totalPages, maxScanPages)
                    for (i in 0 until count) {
                        renderer.openPage(i).use { page ->
                            val maxDim = max(page.width, page.height).coerceAtLeast(1)
                            val scale = min(2.5f, 2200f / maxDim)
                            val w = (page.width * scale).roundToInt().coerceAtLeast(1)
                            val h = (page.height * scale).roundToInt().coerceAtLeast(1)
                            val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                            bmp.eraseColor(Color.WHITE)
                            page.render(bmp, null, null, PdfRenderer.Page.RENDER_MODE_FOR_PRINT)
                            try {
                                val text = recognizeBitmap(bmp)
                                if (text.isNotBlank()) pages.add(text)
                            } finally {
                                bmp.recycle()
                            }
                        }
                        if ((i + 1) % 4 == 0) kotlinx.coroutines.yield()
                    }
                    if (pages.isEmpty()) error("未能从 PDF 识别出文字")
                    if (totalPages > count) {
                        pages.add("[提示：该扫描 PDF 共 $totalPages 页，本次已识别前 $count 页]")
                        return pages.joinToString("\n\n") to "mlkit_chinese_pdf_partial"
                    }
                    return pages.joinToString("\n\n") to "mlkit_chinese_pdf"
                }
            }
        } finally {
            tmp.delete()
        }
    }

    private suspend fun recognizeBitmap(bitmap: Bitmap): String {
        val result: Text = recognizer.process(InputImage.fromBitmap(bitmap, 0)).await()
        // 按垂直中线聚类还原表格行（兼容轻微斜拍多列表格），再从左到右拼接单元格
        data class Cell(val midY: Float, val top: Float, val bottom: Float, val left: Float, val text: String)
        val cells = ArrayList<Cell>()
        for (block in result.textBlocks) {
            for (line in block.lines) {
                val box = line.boundingBox ?: continue
                cells.add(Cell(box.exactCenterY(), box.top.toFloat(), box.bottom.toFloat(), box.left.toFloat(), line.text.trim()))
            }
        }
        class RowGroup(val cells: MutableList<Cell>, var top: Float, var bottom: Float)
        cells.sortWith(compareBy<Cell> { it.midY }.thenBy { it.left })
        val rows = ArrayList<RowGroup>()
        for (cell in cells) {
            val idx = rows.indexOfLast { group ->
                val overlap = min(cell.bottom, group.bottom) - max(cell.top, group.top)
                val minH = min(cell.bottom - cell.top, group.bottom - group.top).coerceAtLeast(1f)
                overlap / minH > 0.45f
            }
            if (idx >= 0 && idx >= rows.size - 3) {
                rows[idx].cells.add(cell)
                rows[idx].top = min(rows[idx].top, cell.top)
                rows[idx].bottom = max(rows[idx].bottom, cell.bottom)
            } else {
                rows.add(RowGroup(arrayListOf(cell), cell.top, cell.bottom))
            }
        }
        return rows.joinToString("\n") { row ->
            row.cells.sortedBy { it.left }.joinToString(" ") { it.text }
        }
    }
}

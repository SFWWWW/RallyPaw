package com.goodbadminton.good_badminton_app

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import java.io.File
import java.nio.ByteBuffer
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToLong

/**
 * Android 原生硬件加速带标注视频编码器（显式精准 PTS，保证音画 100% 同步）：
 * - 在离屏 Bitmap Canvas 上高清抗锯齿绘制原画面 + 球场线 + ROI + 骨架 + 轨迹 + 迷你球场 + 统计面板
 * - 转 YUV420 (NV12 / I420 自适应) 送入 MediaCodec H.264 硬件编码器，显式指定精确帧时间戳
 * - 结束时自动通过 MediaExtractor + MediaMuxer 无损合流原视频音轨
 */
class AnnotatedVideoEncoder(
    private val finalOutputPath: String,
    srcWidth: Int,
    srcHeight: Int,
    private val fps: Double,
    private val audioSourcePath: String? = null,
) {
    // 宽高 16 像素对齐，兼容高通/麒麟/MTK 全系硬件编码器
    val videoWidth: Int = ((srcWidth + 15) / 16) * 16
    val videoHeight: Int = ((srcHeight + 15) / 16) * 16

    private val rawVideoPath: String = if (audioSourcePath != null) {
        "$finalOutputPath.video_only.mp4"
    } else {
        finalOutputPath
    }

    private var encoder: MediaCodec? = null
    private var muxer: MediaMuxer? = null
    private var videoTrackIndex = -1
    private var muxerStarted = false
    private var useSemiPlanar = true
    private var encodedFrameCount = 0
    private val bufferInfo = MediaCodec.BufferInfo()

    private var srcBitmap: Bitmap? = null
    private var srcPixels: IntArray? = null
    private var drawBitmap: Bitmap? = null
    private var drawCanvas: Canvas? = null
    private var drawPixels: IntArray? = null
    private var yuvScratch: ByteArray? = null

    private val courtOuterPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.rgb(0, 230, 118)
        strokeWidth = 2.6f
        style = Paint.Style.STROKE
    }
    private val courtInnerPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.argb(200, 0, 230, 118)
        strokeWidth = 1.6f
        style = Paint.Style.STROKE
    }
    private val roiPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.rgb(59, 130, 246)
        strokeWidth = 2.2f
        style = Paint.Style.STROKE
    }
    private val bonePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.rgb(0, 191, 255)
        strokeWidth = 2.4f
        strokeCap = Paint.Cap.ROUND
    }
    private val jointPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.rgb(255, 128, 0)
        style = Paint.Style.FILL
    }
    private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
    }
    private val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        textSize = 15f
    }
    private val hudBgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.argb(155, 0, 0, 0)
        style = Paint.Style.FILL
    }
    private val miniCourtLinePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.argb(190, 220, 220, 220)
        strokeWidth = 1.2f
        style = Paint.Style.STROKE
    }

    private val skeletonPairs = arrayOf(
        5 to 6, 5 to 7, 7 to 9, 6 to 8, 8 to 10,
        5 to 11, 6 to 12, 11 to 12,
        11 to 13, 13 to 15, 12 to 14, 14 to 16
    )

    fun start() {
        File(rawVideoPath).parentFile?.mkdirs()

        val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        val caps = codec.codecInfo.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_AVC)
        val colorFormat = selectColorFormat(caps.colorFormats)
        useSemiPlanar = (colorFormat == MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420SemiPlanar)

        val safeFps = fps.coerceIn(5.0, 60.0)
        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, videoWidth, videoHeight).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, colorFormat)
            setInteger(MediaFormat.KEY_BIT_RATE, max(1_600_000, videoWidth * videoHeight * 5))
            setInteger(MediaFormat.KEY_FRAME_RATE, safeFps.toInt().coerceAtLeast(1))
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }

        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        codec.start()

        encoder = codec
        muxer = MediaMuxer(rawVideoPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        videoTrackIndex = -1
        muxerStarted = false
        encodedFrameCount = 0

        drawBitmap = Bitmap.createBitmap(videoWidth, videoHeight, Bitmap.Config.ARGB_8888)
        drawCanvas = Canvas(drawBitmap!!)
        drawPixels = IntArray(videoWidth * videoHeight)
        yuvScratch = ByteArray(videoWidth * videoHeight * 3 / 2)
    }

    private fun selectColorFormat(formats: IntArray): Int {
        if (formats.contains(MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420SemiPlanar)) {
            return MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420SemiPlanar
        }
        if (formats.contains(MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Planar)) {
            return MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Planar
        }
        return MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible
    }

    /**
     * 将 RGB24 原图 + 叠加标注绘制并按精确 PTS 编码写入 H.264 码流。
     */
    @Suppress("UNCHECKED_CAST")
    fun encodeFrame(
        rgbBytes: ByteArray,
        srcW: Int,
        srcH: Int,
        timestampSec: Double?,
        overlay: Map<String, Any?>,
    ) {
        val codec = encoder ?: return
        val canvas = drawCanvas ?: return
        val bmpOut = drawBitmap ?: return
        val pixelsOut = drawPixels ?: return
        val yuv = yuvScratch ?: return

        // 1. RGB24 -> 源 Bitmap
        val sBmp = ensureSrcBitmap(srcW, srcH)
        val sPix = srcPixels!!
        val count = srcW * srcH
        var s = 0
        for (i in 0 until count) {
            val r = rgbBytes[s++].toInt() and 0xFF
            val g = rgbBytes[s++].toInt() and 0xFF
            val b = rgbBytes[s++].toInt() and 0xFF
            sPix[i] = (0xFF shl 24) or (r shl 16) or (g shl 8) or b
        }
        sBmp.setPixels(sPix, 0, srcW, 0, 0, srcW, srcH)

        // 2. 绘制底图 + 所有叠加标注层
        canvas.drawColor(Color.BLACK)
        canvas.drawBitmap(sBmp, null, Rect(0, 0, videoWidth, videoHeight), null)
        val sx = videoWidth.toFloat() / srcW.toFloat()
        val sy = videoHeight.toFloat() / srcH.toFloat()
        drawOverlays(canvas, sx, sy, overlay)

        // 3. ARGB -> YUV420 (NV12 / I420)
        bmpOut.getPixels(pixelsOut, 0, videoWidth, 0, 0, videoWidth, videoHeight)
        argbToYuv420(pixelsOut, videoWidth, videoHeight, yuv, useSemiPlanar)

        // 4. 喂入 MediaCodec（显式精确 PTS，音画严格同步）
        val ptsUs = if (timestampSec != null && timestampSec >= 0.0) {
            (timestampSec * 1_000_000.0).roundToLong()
        } else {
            (encodedFrameCount * 1_000_000.0 / fps.coerceAtLeast(1.0)).roundToLong()
        }

        val inIdx = codec.dequeueInputBuffer(15_000)
        if (inIdx >= 0) {
            val inBuf = codec.getInputBuffer(inIdx)!!
            inBuf.clear()
            inBuf.put(yuv, 0, min(yuv.size, inBuf.capacity()))
            codec.queueInputBuffer(inIdx, 0, yuv.size, ptsUs, 0)
            encodedFrameCount++
        }
        drainEncoder(false)
    }

    private fun argbToYuv420(
        argb: IntArray,
        w: Int,
        h: Int,
        out: ByteArray,
        semiPlanar: Boolean,
    ) {
        val frameSize = w * h
        var yIdx = 0
        var uvIdx = frameSize
        var uIdx = frameSize
        var vIdx = frameSize + frameSize / 4

        var idx = 0
        for (j in 0 until h) {
            for (i in 0 until w) {
                val px = argb[idx++]
                val r = (px shr 16) and 0xFF
                val g = (px shr 8) and 0xFF
                val b = px and 0xFF

                var y = ((66 * r + 129 * g + 25 * b + 128) shr 8) + 16
                if (y < 0) y = 0 else if (y > 255) y = 255
                out[yIdx++] = y.toByte()

                if ((j and 1) == 0 && (i and 1) == 0) {
                    var u = ((-38 * r - 74 * g + 112 * b + 128) shr 8) + 128
                    var v = ((112 * r - 94 * g - 18 * b + 128) shr 8) + 128
                    if (u < 0) u = 0 else if (u > 255) u = 255
                    if (v < 0) v = 0 else if (v > 255) v = 255
                    if (semiPlanar) {
                        out[uvIdx++] = u.toByte()
                        out[uvIdx++] = v.toByte()
                    } else {
                        out[uIdx++] = u.toByte()
                        out[vIdx++] = v.toByte()
                    }
                }
            }
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun drawOverlays(
        canvas: Canvas,
        sx: Float,
        sy: Float,
        overlay: Map<String, Any?>,
    ) {
        // 1. 球场 13 条投影线
        val courtLines = overlay["courtLines"] as? List<Double>
        if (courtLines != null && courtLines.size >= 5) {
            var i = 0
            while (i + 4 < courtLines.size) {
                val x1 = (courtLines[i] * sx).toFloat()
                val y1 = (courtLines[i + 1] * sy).toFloat()
                val x2 = (courtLines[i + 2] * sx).toFloat()
                val y2 = (courtLines[i + 3] * sy).toFloat()
                val weight = courtLines[i + 4]
                canvas.drawLine(x1, y1, x2, y2, if (weight >= 1.3) courtOuterPaint else courtInnerPaint)
                i += 5
            }
        }

        // 2. 蓝色姿态 ROI 框
        val roi = overlay["roi"] as? List<Double>
        if (roi != null && roi.size == 4) {
            canvas.drawRect(
                (roi[0] * sx).toFloat(),
                (roi[1] * sy).toFloat(),
                (roi[2] * sx).toFloat(),
                (roi[3] * sy).toFloat(),
                roiPaint
            )
        }

        // 3. 球员骨架 (COCO 17)
        val poses = overlay["poses"] as? List<List<Double>>
        if (poses != null) {
            for (kps in poses) {
                if (kps.size < 34) continue
                for ((a, b) in skeletonPairs) {
                    val ax = kps[a * 2]
                    val ay = kps[a * 2 + 1]
                    val bx = kps[b * 2]
                    val by = kps[b * 2 + 1]
                    if (ax > 1.0 && ay > 1.0 && bx > 1.0 && by > 1.0) {
                        canvas.drawLine(
                            (ax * sx).toFloat(),
                            (ay * sy).toFloat(),
                            (bx * sx).toFloat(),
                            (by * sy).toFloat(),
                            bonePaint
                        )
                    }
                }
                for (k in 0 until 17) {
                    val kx = kps[k * 2]
                    val ky = kps[k * 2 + 1]
                    if (kx > 1.0 && ky > 1.0) {
                        canvas.drawCircle((kx * sx).toFloat(), (ky * sy).toFloat(), 3.2f, jointPaint)
                    }
                }
            }
        }

        // 4. 球员移动轨迹（上半场黄青色，下半场品红色）
        val upperTraj = overlay["upperTraj"] as? List<Double>
        if (upperTraj != null) {
            drawPointTrail(canvas, upperTraj, sx, sy, Color.rgb(0, 255, 255), 2.2f, 5.2f)
        }
        val lowerTraj = overlay["lowerTraj"] as? List<Double>
        if (lowerTraj != null) {
            drawPointTrail(canvas, lowerTraj, sx, sy, Color.rgb(255, 0, 255), 2.2f, 5.2f)
        }

        // 5. 羽毛球轨迹（渐变半径 + 橙色最新点）
        val shuttleTraj = overlay["shuttleTraj"] as? List<Double>
        if (shuttleTraj != null && shuttleTraj.size >= 2) {
            drawPointTrail(canvas, shuttleTraj, sx, sy, Color.rgb(255, 108, 87), 2.8f, 6.2f)
            val lx = (shuttleTraj[shuttleTraj.size - 2] * sx).toFloat()
            val ly = (shuttleTraj[shuttleTraj.size - 1] * sy).toFloat()
            fillPaint.color = Color.rgb(255, 165, 0)
            canvas.drawCircle(lx, ly, 6.5f, fillPaint)
        }

        // 6. 右上角迷你球场轨迹图
        val showMini = (overlay["showMiniCourt"] as? Boolean) ?: false
        if (showMini) {
            val upperCourt = overlay["upperCourtTraj"] as? List<Double>
            val lowerCourt = overlay["lowerCourtTraj"] as? List<Double>
            drawMiniCourt(canvas, upperCourt, lowerCourt)
        }

        // 7. 左上角半透明实时运动统计 HUD
        val hudLines = overlay["hudLines"] as? List<String>
        if (hudLines != null && hudLines.isNotEmpty()) {
            drawStatsHud(canvas, hudLines)
        }

        // 8. v1.04 左下角独立实时击球球速框（每次击球后刷新为当前击球后初速）
        val shotSpeedBox = overlay["shotSpeedBox"] as? Map<String, Any?>
        if (shotSpeedBox != null) {
            drawShotSpeedBox(canvas, shotSpeedBox)
        }
    }

    private fun drawPointTrail(
        canvas: Canvas,
        flatXY: List<Double>,
        sx: Float,
        sy: Float,
        rgbColor: Int,
        minR: Float,
        maxR: Float,
    ) {
        val n = flatXY.size / 2
        if (n <= 0) return
        val rComp = Color.red(rgbColor)
        val gComp = Color.green(rgbColor)
        val bComp = Color.blue(rgbColor)
        for (i in 0 until n) {
            val frac = if (n == 1) 1f else i.toFloat() / (n - 1).toFloat()
            val radius = minR + frac * (maxR - minR)
            val alpha = (75 + frac * 180).toInt().coerceIn(0, 255)
            fillPaint.color = Color.argb(alpha, rComp, gComp, bComp)
            canvas.drawCircle(
                (flatXY[i * 2] * sx).toFloat(),
                (flatXY[i * 2 + 1] * sy).toFloat(),
                radius,
                fillPaint
            )
        }
    }

    private fun drawMiniCourt(
        canvas: Canvas,
        upperCourt: List<Double>?,
        lowerCourt: List<Double>?,
    ) {
        val miniH = min(videoHeight * 0.44f, 180f)
        val miniW = miniH * (6.1f / 13.4f)
        val pad = 10f
        val rect = RectF(videoWidth - miniW - pad, pad, videoWidth - pad, pad + miniH)
        canvas.drawRoundRect(rect, 8f, 8f, hudBgPaint)

        val inner = RectF(rect.left + 5f, rect.top + 5f, rect.right - 5f, rect.bottom - 5f)
        canvas.drawRect(inner, miniCourtLinePaint)
        val netY = inner.centerY()
        val dashPaint = Paint(miniCourtLinePaint).apply {
            pathEffect = DashPathEffect(floatArrayOf(5f, 4f), 0f)
        }
        canvas.drawLine(inner.left, netY, inner.right, netY, dashPaint)

        fun drawCourtPts(pts: List<Double>?, color: Int) {
            if (pts == null) return
            val n = pts.size / 2
            for (i in 0 until n) {
                val nx = (pts[i * 2] / 6.1).toFloat().coerceIn(0f, 1f)
                val ny = (pts[i * 2 + 1] / 13.4).toFloat().coerceIn(0f, 1f)
                val frac = if (n == 1) 1f else i.toFloat() / (n - 1).toFloat()
                fillPaint.color = color
                canvas.drawCircle(
                    inner.left + nx * inner.width(),
                    inner.top + ny * inner.height(),
                    1.6f + frac * 2.2f,
                    fillPaint
                )
            }
        }

        drawCourtPts(upperCourt, Color.rgb(0, 255, 255))
        drawCourtPts(lowerCourt, Color.rgb(255, 0, 255))
    }

    private fun drawStatsHud(canvas: Canvas, lines: List<String>) {
        val scale = (videoHeight / 540f).coerceIn(0.68f, 1.8f)
        textPaint.textSize = 13.5f * scale
        val lineH = 17.5f * scale
        val pad = 8f * scale

        var maxW = 0f
        for (line in lines) {
            val clean = line.removePrefix("[U]").removePrefix("[L]")
            maxW = max(maxW, textPaint.measureText(clean))
        }
        val boxRect = RectF(
            10f * scale,
            10f * scale,
            10f * scale + maxW + pad * 2,
            10f * scale + lines.size * lineH + pad * 1.6f
        )
        canvas.drawRoundRect(boxRect, 8f * scale, 8f * scale, hudBgPaint)

        var y = boxRect.top + pad + textPaint.textSize * 0.85f
        for ((idx, line) in lines.withIndex()) {
            textPaint.color = when {
                idx == 0 -> Color.rgb(255, 165, 0)
                line.startsWith("[U]") -> Color.rgb(0, 255, 255)
                line.startsWith("[L]") -> Color.rgb(255, 110, 255)
                else -> Color.WHITE
            }
            val clean = line.removePrefix("[U]").removePrefix("[L]")
            canvas.drawText(clean, boxRect.left + pad, y, textPaint)
            y += lineH
        }
    }

    private fun drawShotSpeedBox(canvas: Canvas, box: Map<String, Any?>) {
        val scale = (videoHeight / 540f).coerceIn(0.68f, 1.8f)
        val title = (box["title"] as? String) ?: "SHOT SPEED"
        val speedText = (box["speedText"] as? String) ?: "-- km/h"
        val hitterSide = (box["hitterSide"] as? String) ?: ""
        val hitterLabel = (box["hitterLabel"] as? String) ?: ""
        val hasSpeed = (box["hasSpeed"] as? Boolean) ?: false

        val pad = 9f * scale
        val stripeW = 4f * scale

        textPaint.typeface = Typeface.DEFAULT
        textPaint.textSize = 11.5f * scale
        val titleW = textPaint.measureText(title)

        textPaint.typeface = Typeface.DEFAULT_BOLD
        textPaint.textSize = 20f * scale
        val speedW = textPaint.measureText(speedText)

        textPaint.typeface = Typeface.DEFAULT
        textPaint.textSize = 11f * scale
        val subW = if (hitterLabel.isNotEmpty()) textPaint.measureText(hitterLabel) else 0f

        val contentW = max(max(titleW, speedW), subW)
        val boxW = max(112f * scale, contentW + pad * 2f + stripeW + 4f * scale)
        val boxH = (if (hitterLabel.isNotEmpty()) 58f else 44f) * scale

        val margin = 10f * scale
        val rect = RectF(
            margin,
            videoHeight.toFloat() - margin - boxH,
            margin + boxW,
            videoHeight.toFloat() - margin
        )
        canvas.drawRoundRect(rect, 8f * scale, 8f * scale, hudBgPaint)

        val accentColor = when (hitterSide) {
            "upper" -> Color.rgb(0, 255, 255)
            "lower" -> Color.rgb(255, 110, 255)
            else -> Color.rgb(0, 230, 118)
        }
        fillPaint.color = accentColor
        canvas.drawRoundRect(
            RectF(rect.left + 3f * scale, rect.top + 6f * scale, rect.left + 3f * scale + stripeW, rect.bottom - 6f * scale),
            2f * scale,
            2f * scale,
            fillPaint
        )

        val textX = rect.left + pad + stripeW
        var curY = rect.top + pad + 10f * scale

        textPaint.typeface = Typeface.DEFAULT
        textPaint.textSize = 11.5f * scale
        textPaint.color = Color.argb(215, 225, 232, 238)
        canvas.drawText(title, textX, curY, textPaint)

        curY += 21f * scale
        textPaint.typeface = Typeface.DEFAULT_BOLD
        textPaint.textSize = 20f * scale
        textPaint.color = if (hasSpeed) Color.rgb(255, 213, 79) else Color.argb(160, 200, 200, 200)
        canvas.drawText(speedText, textX, curY, textPaint)

        if (hitterLabel.isNotEmpty()) {
            curY += 14f * scale
            textPaint.typeface = Typeface.DEFAULT
            textPaint.textSize = 11f * scale
            textPaint.color = accentColor
            canvas.drawText(hitterLabel, textX, curY, textPaint)
        }

        // 重置默认字体以免影响下一帧常规 HUD
        textPaint.typeface = Typeface.DEFAULT
    }

    private fun ensureSrcBitmap(w: Int, h: Int): Bitmap {
        val existing = srcBitmap
        if (existing != null && existing.width == w && existing.height == h) {
            return existing
        }
        existing?.recycle()
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        srcBitmap = bmp
        srcPixels = IntArray(w * h)
        return bmp
    }

    private fun drainEncoder(endOfStream: Boolean) {
        val codec = encoder ?: return
        val m = muxer ?: return

        if (endOfStream) {
            val inIdx = codec.dequeueInputBuffer(15_000)
            if (inIdx >= 0) {
                codec.queueInputBuffer(inIdx, 0, 0, 0L, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
            }
        }

        while (true) {
            val outIdx = codec.dequeueOutputBuffer(bufferInfo, if (endOfStream) 10_000 else 0)
            if (outIdx == MediaCodec.INFO_TRY_AGAIN_LATER) {
                if (!endOfStream) break
            } else if (outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                if (!muxerStarted) {
                    videoTrackIndex = m.addTrack(codec.outputFormat)
                    m.start()
                    muxerStarted = true
                }
            } else if (outIdx >= 0) {
                val encodedData = codec.getOutputBuffer(outIdx)
                if (encodedData != null && bufferInfo.size > 0 &&
                    (bufferInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0 &&
                    muxerStarted
                ) {
                    encodedData.position(bufferInfo.offset)
                    encodedData.limit(bufferInfo.offset + bufferInfo.size)
                    m.writeSampleData(videoTrackIndex, encodedData, bufferInfo)
                }
                codec.releaseOutputBuffer(outIdx, false)
                if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                    break
                }
            }
        }
    }

    fun finish(): String {
        try {
            if (encodedFrameCount > 0) {
                drainEncoder(true)
            }
        } finally {
            runCatching { encoder?.stop() }
            runCatching { encoder?.release() }
            if (muxerStarted) {
                runCatching { muxer?.stop() }
            }
            runCatching { muxer?.release() }
            srcBitmap?.recycle()
            drawBitmap?.recycle()
            encoder = null
            muxer = null
            srcBitmap = null
            drawBitmap = null
            drawCanvas = null
            srcPixels = null
            drawPixels = null
            yuvScratch = null
        }

        if (audioSourcePath != null && File(audioSourcePath).exists() && rawVideoPath != finalOutputPath) {
            val merged = mergeAudioTrack(rawVideoPath, audioSourcePath, finalOutputPath)
            if (merged) {
                File(rawVideoPath).delete()
                return finalOutputPath
            } else {
                File(rawVideoPath).renameTo(File(finalOutputPath))
                return finalOutputPath
            }
        }
        return finalOutputPath
    }

    private fun mergeAudioTrack(videoOnlyPath: String, audioSrcPath: String, outPath: String): Boolean {
        val vExt = MediaExtractor()
        val aExt = MediaExtractor()
        var outMuxer: MediaMuxer? = null
        try {
            vExt.setDataSource(videoOnlyPath)
            aExt.setDataSource(audioSrcPath)

            var vTrackSrc = -1
            var vFormat: MediaFormat? = null
            for (i in 0 until vExt.trackCount) {
                val f = vExt.getTrackFormat(i)
                if ((f.getString(MediaFormat.KEY_MIME) ?: "").startsWith("video/")) {
                    vTrackSrc = i
                    vFormat = f
                    break
                }
            }

            var aTrackSrc = -1
            var aFormat: MediaFormat? = null
            for (i in 0 until aExt.trackCount) {
                val f = aExt.getTrackFormat(i)
                if ((f.getString(MediaFormat.KEY_MIME) ?: "").startsWith("audio/")) {
                    aTrackSrc = i
                    aFormat = f
                    break
                }
            }

            if (vTrackSrc < 0 || aTrackSrc < 0 || vFormat == null || aFormat == null) {
                return false
            }

            vExt.selectTrack(vTrackSrc)
            aExt.selectTrack(aTrackSrc)

            outMuxer = MediaMuxer(outPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            val vDst = outMuxer.addTrack(vFormat)
            val aDst = outMuxer.addTrack(aFormat)
            outMuxer.start()

            val buf = ByteBuffer.allocate(512 * 1024)
            val info = MediaCodec.BufferInfo()

            var maxVideoPts = 0L
            while (true) {
                val size = vExt.readSampleData(buf, 0)
                if (size < 0) break
                info.offset = 0
                info.size = size
                info.presentationTimeUs = vExt.sampleTime
                info.flags = vExt.sampleFlags
                if (info.presentationTimeUs > maxVideoPts) maxVideoPts = info.presentationTimeUs
                outMuxer.writeSampleData(vDst, buf, info)
                vExt.advance()
            }

            while (true) {
                val size = aExt.readSampleData(buf, 0)
                if (size < 0) break
                val pts = aExt.sampleTime
                if (maxVideoPts > 0 && pts > maxVideoPts) break
                info.offset = 0
                info.size = size
                info.presentationTimeUs = pts
                info.flags = aExt.sampleFlags
                outMuxer.writeSampleData(aDst, buf, info)
                aExt.advance()
            }

            outMuxer.stop()
            return File(outPath).exists() && File(outPath).length() > 0
        } catch (_: Exception) {
            return false
        } finally {
            runCatching { outMuxer?.release() }
            runCatching { vExt.release() }
            runCatching { aExt.release() }
        }
    }
}

package com.goodbadminton.good_badminton_app

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import ai.onnxruntime.TensorInfo
import android.graphics.Bitmap
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaScannerConnection
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

class MainActivity : FlutterActivity() {
    companion object {
        private const val MEDIA_CHANNEL = "com.goodbadminton/native_media"
        private const val ONNX_CHANNEL = "com.goodbadminton/native_onnx"
        private const val NCC_W = 96
        private const val NCC_H = 54
    }

    private val mediaExecutor = Executors.newSingleThreadExecutor()
    private val onnxExecutor = Executors.newSingleThreadExecutor()
    private val poseExecutor = Executors.newSingleThreadExecutor()
    private val ballExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    private val ortEnv: OrtEnvironment by lazy { OrtEnvironment.getEnvironment() }
    private val sessions = ConcurrentHashMap<Int, OrtSession>()
    private val sessionProviders = ConcurrentHashMap<Int, String>()
    private val sessionBuffers = ConcurrentHashMap<Int, FloatArray>()
    private val sessionInputSizes = ConcurrentHashMap<Int, Pair<Int, Int>>()
    private val sessionInputNames = ConcurrentHashMap<Int, String>()
    private val nextSessionId = AtomicInteger(1)

    // 用于单帧滑块预览的 MediaMetadataRetriever
    private var cachedRetrieverPath: String? = null
    private var cachedRetriever: MediaMetadataRetriever? = null

    // 用于顺序分析的 MediaCodec 硬件解码器与最新帧零拷贝缓存
    private var sequentialDecoder: SequentialVideoDecoder? = null
    @Volatile
    private var latestDecodedFrame: SequentialVideoDecoder.DecodedFrame? = null
    private var videoEncoder: AnnotatedVideoEncoder? = null

    // 球场模板图 96x54 归一化灰度向量（用于每帧 <0.1ms 快速 NCC 匹配）
    @Volatile
    private var templateNormGray: FloatArray? = null
    @Volatile
    private var templateNormDenom: Double = 0.0

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, MEDIA_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "probeVideo" -> handleProbeVideo(call, result)
                    "extractFramePng" -> handleExtractFramePng(call, result)
                    "extractFrameRgb" -> handleExtractFrameRgb(call, result)
                    "releaseVideo" -> handleReleaseVideo(result)
                    // 顺序硬件解码器接口（彻底替代 Retriever 逐帧分析）
                    "openSequentialDecoder" -> handleOpenSequentialDecoder(call, result)
                    "setTemplateRgb" -> handleSetTemplateRgb(call, result)
                    "readNextFrame" -> handleReadNextFrame(call, result)
                    "closeSequentialDecoder" -> handleCloseSequentialDecoder(result)
                    // 硬件 H.264 标注视频编码与相册保存
                    "startVideoEncoder" -> handleStartVideoEncoder(call, result)
                    "encodeCachedFrame" -> handleEncodeCachedFrame(call, result)
                    "finishVideoEncoder" -> handleFinishVideoEncoder(result)
                    "saveToPublicGallery" -> handleSaveToPublicGallery(call, result)
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, ONNX_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "loadModel" -> handleLoadModel(call, result)
                    "runInference" -> handleRunInference(call, result)
                    // 零拷贝极速原生 YOLO 推理接口（支持单跑与双模型并行 + 动态局部球 ROI）
                    "runYoloPoseOnCachedFrame" -> handleRunYoloPoseOnCachedFrame(call, result)
                    "runYoloBallOnCachedFrame" -> handleRunYoloBallOnCachedFrame(call, result)
                    "runParallelPoseAndBallOnCachedFrame" -> handleRunParallelPoseAndBallOnCachedFrame(call, result)
                    "releaseModel" -> handleReleaseModel(call, result)
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        releaseCachedRetriever()
        runCatching { videoEncoder?.finish() }
        videoEncoder = null
        runCatching { sequentialDecoder?.close() }
        sequentialDecoder = null
        latestDecodedFrame = null
        sessions.values.forEach { runCatching { it.close() } }
        sessions.clear()
        sessionBuffers.clear()
        sessionInputSizes.clear()
        sessionInputNames.clear()
        mediaExecutor.shutdownNow()
        onnxExecutor.shutdownNow()
        poseExecutor.shutdownNow()
        ballExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun getOrCreateRetriever(videoPath: String): MediaMetadataRetriever {
        if (cachedRetrieverPath == videoPath && cachedRetriever != null) {
            return cachedRetriever!!
        }
        releaseCachedRetriever()
        val retriever = MediaMetadataRetriever()
        retriever.setDataSource(videoPath)
        cachedRetriever = retriever
        cachedRetrieverPath = videoPath
        return retriever
    }

    private fun releaseCachedRetriever() {
        runCatching { cachedRetriever?.release() }
        cachedRetriever = null
        cachedRetrieverPath = null
    }

    private fun replySuccess(result: MethodChannel.Result, data: Any?) {
        mainHandler.post { result.success(data) }
    }

    private fun replyError(result: MethodChannel.Result, code: String, msg: String?) {
        mainHandler.post { result.error(code, msg ?: "Unknown native error", null) }
    }

    // ==================== 媒体探测与单帧预览 ====================

    private fun handleProbeVideo(call: MethodCall, result: MethodChannel.Result) {
        val videoPath = call.argument<String>("videoPath")
        if (videoPath.isNullOrEmpty()) {
            result.error("INVALID_ARGS", "videoPath is required", null)
            return
        }

        mediaExecutor.execute {
            val retriever = MediaMetadataRetriever()
            val extractor = MediaExtractor()
            try {
                retriever.setDataSource(videoPath)
                var width = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
                var height = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
                val rotation = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
                if (rotation == 90 || rotation == 270) {
                    val tmp = width
                    width = height
                    height = tmp
                }
                val durationMs = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
                val durationSec = durationMs / 1000.0
                val hasAudioMeta = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO) != null

                var fps = 30.0
                var hasAudio = hasAudioMeta
                runCatching {
                    extractor.setDataSource(videoPath)
                    for (i in 0 until extractor.trackCount) {
                        val format = extractor.getTrackFormat(i)
                        val mime = format.getString(MediaFormat.KEY_MIME) ?: continue
                        if (mime.startsWith("video/")) {
                            if (format.containsKey(MediaFormat.KEY_FRAME_RATE)) {
                                val fr = runCatching { format.getInteger(MediaFormat.KEY_FRAME_RATE).toDouble() }
                                    .getOrElse { format.getFloat(MediaFormat.KEY_FRAME_RATE).toDouble() }
                                if (fr > 0.0) fps = fr
                            }
                            if (width == 0 && format.containsKey(MediaFormat.KEY_WIDTH)) {
                                width = format.getInteger(MediaFormat.KEY_WIDTH)
                            }
                            if (height == 0 && format.containsKey(MediaFormat.KEY_HEIGHT)) {
                                height = format.getInteger(MediaFormat.KEY_HEIGHT)
                            }
                        } else if (mime.startsWith("audio/")) {
                            hasAudio = true
                        }
                    }
                }

                var totalFrames = 0
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    totalFrames = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_FRAME_COUNT)?.toIntOrNull() ?: 0
                }
                if (totalFrames <= 0 && durationSec > 0) {
                    totalFrames = (durationSec * fps).roundToInt().coerceAtLeast(1)
                }

                replySuccess(
                    result,
                    mapOf(
                        "width" to width,
                        "height" to height,
                        "fps" to fps,
                        "totalFrames" to totalFrames,
                        "durationSec" to durationSec,
                        "hasAudio" to hasAudio,
                    )
                )
            } catch (e: Exception) {
                replyError(result, "PROBE_FAILED", e.message)
            } finally {
                runCatching { retriever.release() }
                runCatching { extractor.release() }
            }
        }
    }

    private fun handleExtractFramePng(call: MethodCall, result: MethodChannel.Result) {
        val videoPath = call.argument<String>("videoPath")
        val timeUs = (call.argument<Number>("timeUs") ?: 0).toLong()
        val maxSide = (call.argument<Number>("maxSide") ?: 1280).toInt()
        if (videoPath.isNullOrEmpty()) {
            result.error("INVALID_ARGS", "videoPath is required", null)
            return
        }

        mediaExecutor.execute {
            try {
                val retriever = getOrCreateRetriever(videoPath)
                var bmp = retriever.getFrameAtTime(timeUs, MediaMetadataRetriever.OPTION_CLOSEST)
                    ?: retriever.getFrameAtTime(timeUs, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                if (bmp == null) {
                    replyError(result, "FRAME_NULL", "Unable to extract frame at $timeUs us")
                    return@execute
                }

                val scaled = scaleBitmapIfNeeded(bmp, maxSide)
                if (scaled !== bmp) bmp.recycle()
                bmp = scaled

                val outStream = ByteArrayOutputStream()
                bmp.compress(Bitmap.CompressFormat.PNG, 92, outStream)
                val w = bmp.width
                val h = bmp.height
                bmp.recycle()

                replySuccess(
                    result,
                    mapOf(
                        "width" to w,
                        "height" to h,
                        "pngBytes" to outStream.toByteArray(),
                    )
                )
            } catch (e: Exception) {
                replyError(result, "EXTRACT_PNG_FAILED", e.message)
            }
        }
    }

    private fun handleExtractFrameRgb(call: MethodCall, result: MethodChannel.Result) {
        val videoPath = call.argument<String>("videoPath")
        val timeUs = (call.argument<Number>("timeUs") ?: 0).toLong()
        val maxSide = (call.argument<Number>("maxSide") ?: 960).toInt()
        if (videoPath.isNullOrEmpty()) {
            result.error("INVALID_ARGS", "videoPath is required", null)
            return
        }

        mediaExecutor.execute {
            try {
                val retriever = getOrCreateRetriever(videoPath)
                var bmp = retriever.getFrameAtTime(timeUs, MediaMetadataRetriever.OPTION_CLOSEST)
                    ?: retriever.getFrameAtTime(timeUs, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                if (bmp == null) {
                    replySuccess(result, null)
                    return@execute
                }

                val scaled = scaleBitmapIfNeeded(bmp, maxSide)
                if (scaled !== bmp) bmp.recycle()
                bmp = scaled

                val w = bmp.width
                val h = bmp.height
                val pixels = IntArray(w * h)
                bmp.getPixels(pixels, 0, w, 0, 0, w, h)
                bmp.recycle()

                val rgb = ByteArray(w * h * 3)
                var dst = 0
                for (px in pixels) {
                    rgb[dst++] = ((px shr 16) and 0xFF).toByte()
                    rgb[dst++] = ((px shr 8) and 0xFF).toByte()
                    rgb[dst++] = (px and 0xFF).toByte()
                }

                replySuccess(
                    result,
                    mapOf(
                        "width" to w,
                        "height" to h,
                        "rgbBytes" to rgb,
                    )
                )
            } catch (e: Exception) {
                replyError(result, "EXTRACT_RGB_FAILED", e.message)
            }
        }
    }

    private fun handleReleaseVideo(result: MethodChannel.Result) {
        mediaExecutor.execute {
            releaseCachedRetriever()
            replySuccess(result, true)
        }
    }

    // ==================== MediaCodec 顺序硬件解码器 ====================

    private fun handleOpenSequentialDecoder(call: MethodCall, result: MethodChannel.Result) {
        val videoPath = call.argument<String>("videoPath")
        val maxSide = (call.argument<Number>("maxSide") ?: 640).toInt()
        val frameStep = (call.argument<Number>("frameStep") ?: 1).toInt().coerceAtLeast(1)
        if (videoPath.isNullOrEmpty()) {
            result.error("INVALID_ARGS", "videoPath is required", null)
            return
        }

        mediaExecutor.execute {
            try {
                runCatching { sequentialDecoder?.close() }
                latestDecodedFrame = null
                val decoder = SequentialVideoDecoder(videoPath, maxSide, frameStep)
                decoder.open()
                sequentialDecoder = decoder

                replySuccess(
                    result,
                    mapOf(
                        "width" to decoder.outputWidth,
                        "height" to decoder.outputHeight,
                        "sourceWidth" to decoder.sourceWidth,
                        "sourceHeight" to decoder.sourceHeight,
                        "fps" to decoder.fps,
                        "totalFrames" to decoder.totalFrames,
                        "durationSec" to decoder.durationSec,
                    )
                )
            } catch (e: Exception) {
                replyError(result, "OPEN_DECODER_FAILED", e.message)
            }
        }
    }

    private fun handleSetTemplateRgb(call: MethodCall, result: MethodChannel.Result) {
        val width = (call.argument<Number>("width") ?: 0).toInt()
        val height = (call.argument<Number>("height") ?: 0).toInt()
        val rgbBytes = call.argument<ByteArray>("rgbBytes")
        mediaExecutor.execute {
            if (rgbBytes == null || width <= 0 || height <= 0) {
                templateNormGray = null
                templateNormDenom = 0.0
                replySuccess(result, false)
                return@execute
            }
            val (vec, denom) = computeNormalizedGray(rgbBytes, width, height)
            templateNormGray = vec
            templateNormDenom = denom
            replySuccess(result, true)
        }
    }

    private fun handleReadNextFrame(call: MethodCall, result: MethodChannel.Result) {
        val includeRgb = call.argument<Boolean>("includeRgb") ?: false
        mediaExecutor.execute {
            try {
                val dec = sequentialDecoder
                if (dec == null) {
                    replySuccess(result, null)
                    return@execute
                }
                val frame = dec.readNextFrame()
                latestDecodedFrame = frame
                if (frame == null) {
                    replySuccess(result, null)
                    return@execute
                }

                val matchScore = computeNccWithTemplate(frame.rgbBytes, frame.width, frame.height)
                val map = HashMap<String, Any>(6)
                map["frameIndex"] = frame.frameIndex
                map["timestampSec"] = frame.timestampSec
                map["width"] = frame.width
                map["height"] = frame.height
                map["matchScore"] = matchScore
                if (includeRgb) {
                    map["rgbBytes"] = frame.rgbBytes
                }
                replySuccess(result, map)
            } catch (e: Exception) {
                replyError(result, "READ_FRAME_FAILED", e.message)
            }
        }
    }

    private fun handleCloseSequentialDecoder(result: MethodChannel.Result) {
        mediaExecutor.execute {
            runCatching { sequentialDecoder?.close() }
            sequentialDecoder = null
            latestDecodedFrame = null
            templateNormGray = null
            templateNormDenom = 0.0
            replySuccess(result, true)
        }
    }

    // ==================== 硬件 H.264 标注视频编码与相册导出 ====================

    private fun handleStartVideoEncoder(call: MethodCall, result: MethodChannel.Result) {
        val outputPath = call.argument<String>("outputPath")
        val width = (call.argument<Number>("width") ?: 640).toInt()
        val height = (call.argument<Number>("height") ?: 360).toInt()
        val fps = (call.argument<Number>("fps") ?: 30.0).toDouble()
        val audioSourcePath = call.argument<String>("audioSourcePath")
        if (outputPath.isNullOrEmpty()) {
            result.error("INVALID_ARGS", "outputPath is required", null)
            return
        }

        mediaExecutor.execute {
            try {
                runCatching { videoEncoder?.finish() }
                val enc = AnnotatedVideoEncoder(
                    finalOutputPath = outputPath,
                    srcWidth = width,
                    srcHeight = height,
                    fps = fps,
                    audioSourcePath = audioSourcePath,
                )
                enc.start()
                videoEncoder = enc
                replySuccess(result, true)
            } catch (e: Exception) {
                videoEncoder = null
                replyError(result, "ENCODER_START_FAILED", e.message)
            }
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun handleEncodeCachedFrame(call: MethodCall, result: MethodChannel.Result) {
        val timestampSec = (call.argument<Number>("timestampSec"))?.toDouble()
        val overlay = (call.argument<Map<String, Any?>>("overlay")) ?: emptyMap()
        mediaExecutor.execute {
            try {
                val enc = videoEncoder
                val frame = latestDecodedFrame
                if (enc == null || frame == null) {
                    replySuccess(result, false)
                    return@execute
                }
                enc.encodeFrame(frame.rgbBytes, frame.width, frame.height, timestampSec, overlay)
                replySuccess(result, true)
            } catch (e: Exception) {
                replyError(result, "ENCODE_FRAME_FAILED", e.message)
            }
        }
    }

    private fun handleFinishVideoEncoder(result: MethodChannel.Result) {
        mediaExecutor.execute {
            try {
                val enc = videoEncoder
                videoEncoder = null
                if (enc == null) {
                    replySuccess(result, null)
                    return@execute
                }
                val finalPath = enc.finish()
                replySuccess(result, finalPath)
            } catch (e: Exception) {
                replyError(result, "ENCODER_FINISH_FAILED", e.message)
            }
        }
    }

    private fun handleSaveToPublicGallery(call: MethodCall, result: MethodChannel.Result) {
        val srcPath = call.argument<String>("srcPath")
        val isVideo = call.argument<Boolean>("isVideo") ?: false
        if (srcPath.isNullOrEmpty() || !File(srcPath).exists()) {
            result.error("FILE_NOT_FOUND", "Source file not found: $srcPath", null)
            return
        }

        mediaExecutor.execute {
            try {
                val src = File(srcPath)
                val baseDir = Environment.getExternalStoragePublicDirectory(
                    if (isVideo) Environment.DIRECTORY_MOVIES else Environment.DIRECTORY_PICTURES
                )
                val targetDir = File(baseDir, "RallyPaw")
                targetDir.mkdirs()
                val dst = File(targetDir, src.name)
                src.copyTo(dst, overwrite = true)
                MediaScannerConnection.scanFile(
                    applicationContext,
                    arrayOf(dst.absolutePath),
                    null,
                    null
                )
                replySuccess(result, dst.absolutePath)
            } catch (e: Exception) {
                replyError(result, "SAVE_GALLERY_FAILED", e.message)
            }
        }
    }

    private fun computeNormalizedGray(rgb: ByteArray, w: Int, h: Int): Pair<FloatArray, Double> {
        val count = NCC_W * NCC_H
        val vec = FloatArray(count)
        var sum = 0.0
        var idx = 0
        for (sy in 0 until NCC_H) {
            val y = (((sy + 0.5) * h / NCC_H).toInt()).coerceIn(0, h - 1)
            for (sx in 0 until NCC_W) {
                val x = (((sx + 0.5) * w / NCC_W).toInt()).coerceIn(0, w - 1)
                val pIdx = (y * w + x) * 3
                val r = rgb[pIdx].toInt() and 0xFF
                val g = rgb[pIdx + 1].toInt() and 0xFF
                val b = rgb[pIdx + 2].toInt() and 0xFF
                val gray = (0.299 * r + 0.587 * g + 0.114 * b).toFloat()
                vec[idx++] = gray
                sum += gray
            }
        }
        val mean = (sum / count).toFloat()
        var sqSum = 0.0
        for (i in 0 until count) {
            val d = vec[i] - mean
            vec[i] = d
            sqSum += d * d
        }
        return Pair(vec, sqrt(sqSum))
    }

    private fun computeNccWithTemplate(rgb: ByteArray, w: Int, h: Int): Double {
        val tmpl = templateNormGray ?: return 1.0
        if (templateNormDenom <= 1e-6) return 1.0
        val (vec, denom) = computeNormalizedGray(rgb, w, h)
        if (denom <= 1e-6) return 0.0
        var dot = 0.0
        for (i in vec.indices) {
            dot += vec[i] * tmpl[i]
        }
        return (dot / (denom * templateNormDenom)).coerceIn(-1.0, 1.0)
    }

    private fun scaleBitmapIfNeeded(src: Bitmap, maxSide: Int): Bitmap {
        if (maxSide <= 0) return src
        val largest = max(src.width, src.height)
        if (largest <= maxSide) return src
        val ratio = maxSide.toFloat() / largest.toFloat()
        val newW = (src.width * ratio).roundToInt().coerceAtLeast(1)
        val newH = (src.height * ratio).roundToInt().coerceAtLeast(1)
        return Bitmap.createScaledBitmap(src, newW, newH, true)
    }

    // ==================== ONNX Runtime Android Native Bridge ====================

    private fun handleLoadModel(call: MethodCall, result: MethodChannel.Result) {
        val modelPath = call.argument<String>("modelPath")
        val providerPref = call.argument<String>("provider") ?: "auto"
        val requestedThreads = (call.argument<Number>("intraOpThreads"))?.toInt()
        if (modelPath.isNullOrEmpty()) {
            result.error("INVALID_ARGS", "modelPath is required", null)
            return
        }

        onnxExecutor.execute {
            try {
                val opts = OrtSession.SessionOptions()
                val availCores = Runtime.getRuntime().availableProcessors().coerceIn(2, 8)
                val threads = (requestedThreads ?: availCores.coerceAtMost(4)).coerceIn(1, availCores)
                opts.setIntraOpNumThreads(threads)
                opts.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)

                var activeProvider = "CPU (ARM NEON x$threads)"
                if ((providerPref == "gpuOrNpu" || providerPref == "auto") && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                    runCatching {
                        opts.addNnapi()
                        activeProvider = "NNAPI + CPU"
                    }
                }

                val session = ortEnv.createSession(modelPath, opts)
                val firstInput = session.inputInfo.entries.firstOrNull()
                val inputName = firstInput?.key ?: "images"
                val tensorInfo = firstInput?.value?.info as? TensorInfo
                val rawShape = tensorInfo?.shape
                val inH = if (rawShape != null && rawShape.size >= 4 && rawShape[2] > 0L) rawShape[2].toInt() else 640
                val inW = if (rawShape != null && rawShape.size >= 4 && rawShape[3] > 0L) rawShape[3].toInt() else 640

                val id = nextSessionId.getAndIncrement()
                sessions[id] = session
                sessionProviders[id] = activeProvider
                sessionInputNames[id] = inputName
                sessionInputSizes[id] = Pair(inW, inH)
                sessionBuffers[id] = FloatArray(3 * inW * inH)

                replySuccess(
                    result,
                    mapOf(
                        "sessionId" to id,
                        "provider" to activeProvider,
                    )
                )
            } catch (e: Exception) {
                replyError(result, "ORT_LOAD_FAILED", e.message)
            }
        }
    }

    /**
     * 双模型真正多核并行推理：Pose 与 Ball 在两个独立原生线程池并发执行，单次 MethodChannel 合并返回。
     */
    private fun handleRunParallelPoseAndBallOnCachedFrame(call: MethodCall, result: MethodChannel.Result) {
        val poseSessionId = call.argument<Int>("poseSessionId") ?: -1
        val ballSessionId = call.argument<Int>("ballSessionId") ?: -1
        val roiX1 = (call.argument<Number>("roiX1") ?: 0).toInt()
        val roiY1 = (call.argument<Number>("roiY1") ?: 0).toInt()
        val roiX2 = (call.argument<Number>("roiX2") ?: -1).toInt()
        val roiY2 = (call.argument<Number>("roiY2") ?: -1).toInt()
        val boxConfThresh = (call.argument<Number>("boxConf") ?: 0.25).toFloat()
        val kpConfThresh = (call.argument<Number>("kpConf") ?: 0.50).toFloat()
        val ballConfThresh = (call.argument<Number>("ballConf") ?: 0.18).toFloat()
        val ballSearchRoi = parseIntRect(call.argument<List<Number>>("ballSearchRoi"))

        onnxExecutor.execute {
            val frame = latestDecodedFrame
            if (frame == null || !sessions.containsKey(poseSessionId) || !sessions.containsKey(ballSessionId)) {
                replyError(result, "INVALID_STATE", "Session or cached frame missing")
                return@execute
            }

            try {
                val poseFuture = poseExecutor.submit<Map<String, Any>> {
                    executeYoloPose(poseSessionId, frame, roiX1, roiY1, roiX2, roiY2, boxConfThresh, kpConfThresh)
                }
                val ballFuture = ballExecutor.submit<List<Map<String, Any>>> {
                    executeYoloBall(ballSessionId, frame, ballConfThresh, ballSearchRoi)
                }
                val poseMap = poseFuture.get()
                val ballsList = ballFuture.get()
                replySuccess(
                    result,
                    mapOf(
                        "pose" to poseMap,
                        "balls" to ballsList,
                    )
                )
            } catch (e: Exception) {
                replyError(result, "PARALLEL_INFER_FAILED", e.message)
            }
        }
    }

    private fun handleRunYoloPoseOnCachedFrame(call: MethodCall, result: MethodChannel.Result) {
        val sessionId = call.argument<Int>("sessionId") ?: -1
        val roiX1 = (call.argument<Number>("roiX1") ?: 0).toInt()
        val roiY1 = (call.argument<Number>("roiY1") ?: 0).toInt()
        val roiX2 = (call.argument<Number>("roiX2") ?: -1).toInt()
        val roiY2 = (call.argument<Number>("roiY2") ?: -1).toInt()
        val boxConfThresh = (call.argument<Number>("boxConf") ?: 0.25).toFloat()
        val kpConfThresh = (call.argument<Number>("kpConf") ?: 0.50).toFloat()

        poseExecutor.execute {
            val frame = latestDecodedFrame
            if (frame == null || !sessions.containsKey(sessionId)) {
                replyError(result, "INVALID_STATE", "Session or cached frame missing")
                return@execute
            }
            try {
                replySuccess(
                    result,
                    executeYoloPose(sessionId, frame, roiX1, roiY1, roiX2, roiY2, boxConfThresh, kpConfThresh)
                )
            } catch (e: Exception) {
                replyError(result, "FAST_POSE_FAILED", e.message)
            }
        }
    }

    private fun handleRunYoloBallOnCachedFrame(call: MethodCall, result: MethodChannel.Result) {
        val sessionId = call.argument<Int>("sessionId") ?: -1
        val confThresh = (call.argument<Number>("conf") ?: 0.18).toFloat()
        val searchRoi = parseIntRect(call.argument<List<Number>>("searchRoi"))

        ballExecutor.execute {
            val frame = latestDecodedFrame
            if (frame == null || !sessions.containsKey(sessionId)) {
                replyError(result, "INVALID_STATE", "Session or cached frame missing")
                return@execute
            }
            try {
                replySuccess(result, executeYoloBall(sessionId, frame, confThresh, searchRoi))
            } catch (e: Exception) {
                replyError(result, "FAST_BALL_FAILED", e.message)
            }
        }
    }

    private fun parseIntRect(raw: List<Number>?): IntArray? {
        if (raw == null || raw.size != 4) return null
        return intArrayOf(raw[0].toInt(), raw[1].toInt(), raw[2].toInt(), raw[3].toInt())
    }

    private fun executeYoloPose(
        sessionId: Int,
        frame: SequentialVideoDecoder.DecodedFrame,
        roiX1: Int,
        roiY1: Int,
        roiX2: Int,
        roiY2: Int,
        boxConfThresh: Float,
        kpConfThresh: Float,
    ): Map<String, Any> {
        val session = sessions[sessionId]!!
        val (inW, inH) = sessionInputSizes[sessionId] ?: Pair(640, 640)
        val inputName = sessionInputNames[sessionId] ?: "images"
        val requiredSize = 3 * inW * inH
        val buf = sessionBuffers[sessionId]?.takeIf { it.size == requiredSize }
            ?: FloatArray(requiredSize).also { sessionBuffers[sessionId] = it }
        val t0 = System.nanoTime()

        val x1 = roiX1.coerceIn(0, frame.width - 1)
        val y1 = roiY1.coerceIn(0, frame.height - 1)
        val x2 = (if (roiX2 > 0) roiX2 else frame.width).coerceIn(x1 + 1, frame.width)
        val y2 = (if (roiY2 > 0) roiY2 else frame.height).coerceIn(y1 + 1, frame.height)
        val cropW = x2 - x1
        val cropH = y2 - y1

        val lb = fillYoloLetterbox(buf, frame.rgbBytes, frame.width, x1, y1, cropW, cropH, inW, inH)
        val tensor = OnnxTensor.createTensor(
            ortEnv,
            FloatBuffer.wrap(buf),
            longArrayOf(1L, 3L, inH.toLong(), inW.toLong())
        )

        val detections = ArrayList<Map<String, Any>>()
        tensor.use { inTensor ->
            session.run(mapOf(inputName to inTensor)).use { outputs ->
                val outTensor = (outputs["output0"].orElse(null) ?: outputs.first().value) as OnnxTensor
                val shape = outTensor.info.shape
                val fb = outTensor.floatBuffer

                if (shape.size >= 3 && shape[2] == 57L) {
                    // YOLO26 NMS-Free: [1, maxDets, 57] = [x1, y1, x2, y2, score, classId, 17*(kx, ky, ks)]
                    val maxDets = shape[1].toInt()
                    val data = FloatArray(maxDets * 57)
                    fb.get(data)
                    for (i in 0 until maxDets) {
                        val base = i * 57
                        val conf = data[base + 4]
                        if (conf < boxConfThresh) continue
                        if (data[base + 5].roundToInt() != 0) continue

                        val bx1 = ((data[base + 0] - lb.padX) / lb.scale).coerceIn(0f, cropW.toFloat()) + x1
                        val by1 = ((data[base + 1] - lb.padY) / lb.scale).coerceIn(0f, cropH.toFloat()) + y1
                        val bx2 = ((data[base + 2] - lb.padX) / lb.scale).coerceIn(0f, cropW.toFloat()) + x1
                        val by2 = ((data[base + 3] - lb.padY) / lb.scale).coerceIn(0f, cropH.toFloat()) + y1
                        detections.add(
                            buildPoseDetectionMap(
                                score = conf.toDouble(),
                                bx1 = bx1,
                                by1 = by1,
                                bx2 = bx2,
                                by2 = by2,
                                kpConfThresh = kpConfThresh,
                                lb = lb,
                                cropW = cropW,
                                cropH = cropH,
                                offsetX = x1,
                                offsetY = y1,
                            ) { k, comp -> data[base + 6 + k * 3 + comp] }
                        )
                    }
                    detections.sortByDescending { (it["score"] as Number).toDouble() }
                } else {
                    // Legacy YOLO11: [1, 56, anchors]
                    val channels = shape[1].toInt()
                    val anchors = shape[2].toInt()
                    val data = FloatArray(channels * anchors)
                    fb.get(data)

                    val rawList = ArrayList<FloatArray>()
                    for (i in 0 until anchors) {
                        val conf = data[4 * anchors + i]
                        if (conf < boxConfThresh) continue
                        val rec = FloatArray(56)
                        for (c in 0 until 56) {
                            rec[c] = data[c * anchors + i]
                        }
                        rawList.add(rec)
                    }

                    rawList.sortByDescending { it[4] }
                    val kept = ArrayList<FloatArray>()
                    for (cur in rawList) {
                        var suppressed = false
                        for (k in kept) {
                            if (boxIouCxCyWh(cur, k) > 0.45f) {
                                suppressed = true
                                break
                            }
                        }
                        if (!suppressed) kept.add(cur)
                    }

                    for (rec in kept) {
                        val cx = rec[0]
                        val cy = rec[1]
                        val bw = rec[2]
                        val bh = rec[3]
                        val bx1 = ((cx - bw / 2f - lb.padX) / lb.scale).coerceIn(0f, cropW.toFloat()) + x1
                        val by1 = ((cy - bh / 2f - lb.padY) / lb.scale).coerceIn(0f, cropH.toFloat()) + y1
                        val bx2 = ((cx + bw / 2f - lb.padX) / lb.scale).coerceIn(0f, cropW.toFloat()) + x1
                        val by2 = ((cy + bh / 2f - lb.padY) / lb.scale).coerceIn(0f, cropH.toFloat()) + y1
                        detections.add(
                            buildPoseDetectionMap(
                                score = rec[4].toDouble(),
                                bx1 = bx1,
                                by1 = by1,
                                bx2 = bx2,
                                by2 = by2,
                                kpConfThresh = kpConfThresh,
                                lb = lb,
                                cropW = cropW,
                                cropH = cropH,
                                offsetX = x1,
                                offsetY = y1,
                            ) { k, comp -> rec[5 + k * 3 + comp] }
                        )
                    }
                }
            }
        }
        val ms = (System.nanoTime() - t0) / 1_000_000.0
        return mapOf("poses" to detections, "ms" to ms)
    }

    private inline fun buildPoseDetectionMap(
        score: Double,
        bx1: Float,
        by1: Float,
        bx2: Float,
        by2: Float,
        kpConfThresh: Float,
        lb: LbParams,
        cropW: Int,
        cropH: Int,
        offsetX: Int,
        offsetY: Int,
        coordAt: (Int, Int) -> Float,
    ): Map<String, Any> {
        val kps = DoubleArray(17 * 3)
        for (k in 0 until 17) {
            val kx = coordAt(k, 0)
            val ky = coordAt(k, 1)
            val ks = coordAt(k, 2)
            if (ks < kpConfThresh) {
                kps[k * 3] = 0.0
                kps[k * 3 + 1] = 0.0
                kps[k * 3 + 2] = ks.toDouble()
            } else {
                kps[k * 3] = (((kx - lb.padX) / lb.scale).coerceIn(0f, cropW.toFloat()) + offsetX).toDouble()
                kps[k * 3 + 1] = (((ky - lb.padY) / lb.scale).coerceIn(0f, cropH.toFloat()) + offsetY).toDouble()
                kps[k * 3 + 2] = ks.toDouble()
            }
        }
        return mapOf(
            "score" to score,
            "bbox" to doubleArrayOf(bx1.toDouble(), by1.toDouble(), bx2.toDouble(), by2.toDouble()),
            "kps" to kps,
        )
    }

    /**
     * 动态局部 ROI 追球：若提供了预测局部搜索框 searchRoi，先在局部窗口推理（放大高速小球），
     * 若未找到候选球则自动无缝回退整帧搜索，保证召回率不下降。
     */
    private fun executeYoloBall(
        sessionId: Int,
        frame: SequentialVideoDecoder.DecodedFrame,
        confThresh: Float,
        searchRoi: IntArray?,
    ): List<Map<String, Any>> {
        if (searchRoi != null) {
            val rx1 = searchRoi[0].coerceIn(0, frame.width - 1)
            val ry1 = searchRoi[1].coerceIn(0, frame.height - 1)
            val rx2 = searchRoi[2].coerceIn(rx1 + 1, frame.width)
            val ry2 = searchRoi[3].coerceIn(ry1 + 1, frame.height)
            if (rx2 - rx1 >= 64 && ry2 - ry1 >= 64 && (rx2 - rx1 < frame.width - 16 || ry2 - ry1 < frame.height - 16)) {
                val localHits = runSingleYoloBallCrop(sessionId, frame, confThresh, rx1, ry1, rx2 - rx1, ry2 - ry1)
                if (localHits.isNotEmpty()) return localHits
            }
        }
        return runSingleYoloBallCrop(sessionId, frame, confThresh, 0, 0, frame.width, frame.height)
    }

    private fun runSingleYoloBallCrop(
        sessionId: Int,
        frame: SequentialVideoDecoder.DecodedFrame,
        confThresh: Float,
        cropX: Int,
        cropY: Int,
        cropW: Int,
        cropH: Int,
    ): List<Map<String, Any>> {
        val session = sessions[sessionId]!!
        val (inW, inH) = sessionInputSizes[sessionId] ?: Pair(640, 640)
        val inputName = sessionInputNames[sessionId] ?: "images"
        val requiredSize = 3 * inW * inH
        val buf = sessionBuffers[sessionId]?.takeIf { it.size == requiredSize }
            ?: FloatArray(requiredSize).also { sessionBuffers[sessionId] = it }
        val lb = fillYoloLetterbox(buf, frame.rgbBytes, frame.width, cropX, cropY, cropW, cropH, inW, inH)
        val tensor = OnnxTensor.createTensor(
            ortEnv,
            FloatBuffer.wrap(buf),
            longArrayOf(1L, 3L, inH.toLong(), inW.toLong())
        )

        val candidates = ArrayList<Map<String, Any>>()
        val frameArea = max(1.0, (frame.width * frame.height).toDouble())

        tensor.use { inTensor ->
            session.run(mapOf(inputName to inTensor)).use { outputs ->
                val outTensor = (outputs["output0"].orElse(null) ?: outputs.first().value) as OnnxTensor
                val shape = outTensor.info.shape
                val channels = shape[1].toInt()
                val anchors = shape[2].toInt()
                val fb = outTensor.floatBuffer
                val data = FloatArray(channels * anchors)
                fb.get(data)

                val rawList = ArrayList<FloatArray>()
                for (i in 0 until anchors) {
                    val conf = data[4 * anchors + i]
                    if (conf < confThresh) continue
                    rawList.add(
                        floatArrayOf(
                            data[0 * anchors + i],
                            data[1 * anchors + i],
                            data[2 * anchors + i],
                            data[3 * anchors + i],
                            conf
                        )
                    )
                }

                rawList.sortByDescending { it[4] }
                val kept = ArrayList<FloatArray>()
                for (cur in rawList) {
                    var suppressed = false
                    for (k in kept) {
                        if (boxIouCxCyWh(cur, k) > 0.45f) {
                            suppressed = true
                            break
                        }
                    }
                    if (!suppressed) kept.add(cur)
                }

                for (rec in kept) {
                    val bw = (rec[2] / lb.scale).toDouble()
                    val bh = (rec[3] / lb.scale).toDouble()
                    if (bw <= 0.0 || bh <= 0.0) continue
                    val ox = floor((((rec[0] - lb.padX) / lb.scale).coerceIn(0f, cropW.toFloat()) + cropX).toDouble())
                    val oy = floor((((rec[1] - lb.padY) / lb.scale).coerceIn(0f, cropH.toFloat()) + cropY).toDouble())
                    candidates.add(
                        mapOf(
                            "x" to ox,
                            "y" to oy,
                            "conf" to rec[4].toDouble(),
                            "w" to bw,
                            "h" to bh,
                            "areaRatio" to (bw * bh) / frameArea,
                            "aspectRatio" to max(bw / bh, bh / bw),
                        )
                    )
                }
            }
        }
        return candidates
    }

    private data class LbParams(val scale: Float, val padX: Float, val padY: Float)

    /**
     * 高性能整数查表 Letterbox 预处理（填充指定会话独立缓冲区 [1,3,targetH,targetW] RGB 0..1）。
     */
    private fun fillYoloLetterbox(
        buffer: FloatArray,
        rgb: ByteArray,
        strideW: Int,
        roiX: Int,
        roiY: Int,
        cropW: Int,
        cropH: Int,
        targetW: Int = 640,
        targetH: Int = 640
    ): LbParams {
        val plane = targetW * targetH
        val fillVal = 114f / 255f
        buffer.fill(fillVal)

        val scale = min(targetW.toFloat() / cropW.toFloat(), targetH.toFloat() / cropH.toFloat())
        val newW = (cropW * scale).roundToInt().coerceIn(1, targetW)
        val newH = (cropH * scale).roundToInt().coerceIn(1, targetH)
        val padX = ((targetW - newW) / 2)
        val padY = ((targetH - newH) / 2)
        val inv255 = 1f / 255f

        val xMap = IntArray(newW) { dx ->
            roiX + min(cropW - 1, (dx * cropW) / newW)
        }

        for (dy in 0 until newH) {
            val sy = roiY + min(cropH - 1, (dy * cropH) / newH)
            val srcRow = sy * strideW
            val dstRow = (dy + padY) * targetW + padX
            for (dx in 0 until newW) {
                val pIdx = (srcRow + xMap[dx]) * 3
                val dstIdx = dstRow + dx
                buffer[dstIdx] = (rgb[pIdx].toInt() and 0xFF) * inv255
                buffer[plane + dstIdx] = (rgb[pIdx + 1].toInt() and 0xFF) * inv255
                buffer[2 * plane + dstIdx] = (rgb[pIdx + 2].toInt() and 0xFF) * inv255
            }
        }

        return LbParams(scale, padX.toFloat(), padY.toFloat())
    }

    private fun boxIouCxCyWh(a: FloatArray, b: FloatArray): Float {
        val ax1 = a[0] - a[2] * 0.5f
        val ay1 = a[1] - a[3] * 0.5f
        val ax2 = a[0] + a[2] * 0.5f
        val ay2 = a[1] + a[3] * 0.5f

        val bx1 = b[0] - b[2] * 0.5f
        val by1 = b[1] - b[3] * 0.5f
        val bx2 = b[0] + b[2] * 0.5f
        val by2 = b[1] + b[3] * 0.5f

        val interW = max(0f, min(ax2, bx2) - max(ax1, bx1))
        val interH = max(0f, min(ay2, by2) - max(ay1, by1))
        val inter = interW * interH
        if (inter <= 0f) return 0f
        val union = a[2] * a[3] + b[2] * b[3] - inter
        return if (union > 0f) inter / union else 0f
    }

    @Suppress("UNCHECKED_CAST")
    private fun handleRunInference(call: MethodCall, result: MethodChannel.Result) {
        val sessionId = call.argument<Int>("sessionId") ?: -1
        val inputNames = call.argument<List<String>>("inputNames")
        val inputShapes = call.argument<List<List<Number>>>("inputShapes")
        val inputBuffers = call.argument<List<ByteArray>>("inputBuffers")

        if (sessionId <= 0 || inputNames == null || inputShapes == null || inputBuffers == null) {
            result.error("INVALID_ARGS", "Invalid inference arguments", null)
            return
        }

        onnxExecutor.execute {
            val session = sessions[sessionId]
            if (session == null) {
                replyError(result, "INVALID_SESSION", "Session $sessionId not found")
                return@execute
            }

            val tensors = HashMap<String, OnnxTensor>()
            try {
                for (i in inputNames.indices) {
                    val name = inputNames[i]
                    val shape = inputShapes[i].map { it.toLong() }.toLongArray()
                    val rawBytes = inputBuffers[i]
                    val floatBuf: FloatBuffer = ByteBuffer.wrap(rawBytes)
                        .order(ByteOrder.LITTLE_ENDIAN)
                        .asFloatBuffer()
                    tensors[name] = OnnxTensor.createTensor(ortEnv, floatBuf, shape)
                }

                session.run(tensors).use { outputs ->
                    val response = HashMap<String, Map<String, Any>>()
                    for (entry in outputs) {
                        val outName = entry.key
                        val tensor = entry.value as? OnnxTensor ?: continue
                        val shape = tensor.info.shape.map { it.toInt() }
                        val fb = tensor.floatBuffer
                        val count = fb.remaining()
                        val outBytes = ByteArray(count * 4)
                        val outBb = ByteBuffer.wrap(outBytes).order(ByteOrder.LITTLE_ENDIAN)
                        for (k in 0 until count) {
                            outBb.putFloat(fb.get())
                        }
                        response[outName] = mapOf(
                            "shape" to shape,
                            "bytes" to outBytes,
                        )
                    }
                    replySuccess(result, response)
                }
            } catch (e: Exception) {
                replyError(result, "ORT_RUN_FAILED", e.message)
            } finally {
                tensors.values.forEach { runCatching { it.close() } }
            }
        }
    }

    private fun handleReleaseModel(call: MethodCall, result: MethodChannel.Result) {
        val sessionId = call.argument<Int>("sessionId") ?: -1
        onnxExecutor.execute {
            sessions.remove(sessionId)?.let { runCatching { it.close() } }
            sessionProviders.remove(sessionId)
            sessionBuffers.remove(sessionId)
            sessionInputSizes.remove(sessionId)
            sessionInputNames.remove(sessionId)
            replySuccess(result, true)
        }
    }
}

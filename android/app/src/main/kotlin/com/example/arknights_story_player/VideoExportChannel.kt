package com.example.arknights_story_player

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLExt
import android.opengl.EGLSurface
import android.opengl.GLES20
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.view.Surface
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.max
import kotlin.math.min

/**
 * Android 原生视频导出通道：基于系统 MediaExtractor / MediaCodec / EGL14 / MediaMuxer
 * 实现零额外包体积的硬件 H.264 + AAC MP4 导出，并支持保存至系统相册或拉起分享面板。
 */
class VideoExportChannel(
    private val context: Context,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL_NAME = "story_editor/video_export"
        private const val TARGET_SAMPLE_RATE = 48000
        private const val TARGET_CHANNELS = 2
        private const val TIMEOUT_US = 10_000L
    }

    private val channel = MethodChannel(messenger, CHANNEL_NAME)
    private val executor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "arkarchive-video-export").apply { isDaemon = true }
    }
    private val mainHandler = Handler(Looper.getMainLooper())
    private val cancelled = AtomicBoolean(false)
    private var activeSession: Mp4ExportSession? = null

    init {
        channel.setMethodCallHandler(this)
    }

    fun dispose() {
        cancelled.set(true)
        channel.setMethodCallHandler(null)
        executor.execute {
            activeSession?.release(deleteOutput = true)
            activeSession = null
        }
        executor.shutdown()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "decodeAudioToPcm" -> {
                val inputPath = call.argument<String>("inputPath")
                val outputPath = call.argument<String>("outputPath")
                if (inputPath.isNullOrEmpty() || outputPath.isNullOrEmpty()) {
                    result.error("invalid_arguments", "缺少音频解码路径参数", null)
                    return
                }
                cancelled.set(false)
                executor.execute {
                    try {
                        decodeAudioToFloat32Pcm(File(inputPath), File(outputPath), cancelled)
                        postSuccess(result, true)
                    } catch (e: Exception) {
                        postError(result, "decode_failed", e.message ?: "音频解码失败")
                    }
                }
            }

            "startSession" -> {
                val outputPath = call.argument<String>("outputPath")
                val width = call.argument<Int>("width") ?: 0
                val height = call.argument<Int>("height") ?: 0
                val fps = call.argument<Int>("fps") ?: 30
                val bitrate = call.argument<Int>("bitrate") ?: 8_000_000
                val audioWavPath = call.argument<String>("audioWavPath")
                if (outputPath.isNullOrEmpty() || width <= 0 || height <= 0 || fps <= 0) {
                    result.error("invalid_arguments", "无效的视频编码参数", null)
                    return
                }
                cancelled.set(false)
                executor.execute {
                    try {
                        activeSession?.release(deleteOutput = true)
                        activeSession = null
                        val session = Mp4ExportSession(
                            outputFile = File(outputPath),
                            width = width,
                            height = height,
                            fps = fps,
                            videoBitrate = bitrate,
                            audioWavFile = audioWavPath?.takeIf { it.isNotEmpty() }?.let(::File),
                        )
                        session.start()
                        activeSession = session
                        postSuccess(result, true)
                    } catch (e: Exception) {
                        activeSession?.release(deleteOutput = true)
                        activeSession = null
                        postError(result, "start_failed", e.message ?: "无法初始化硬件视频编码器")
                    }
                }
            }

            "pushFrame" -> {
                val rgba = call.argument<ByteArray>("rgba")
                val ptsUs = (call.argument<Number>("ptsUs"))?.toLong() ?: -1L
                if (rgba == null || ptsUs < 0L) {
                    result.error("invalid_arguments", "无效的视频帧数据", null)
                    return
                }
                executor.execute {
                    try {
                        val session = activeSession
                            ?: throw IllegalStateException("视频编码会话未初始化")
                        if (cancelled.get()) {
                            postError(result, "cancelled", "导出已取消")
                            return@execute
                        }
                        session.pushFrame(rgba, ptsUs)
                        postSuccess(result, true)
                    } catch (e: Exception) {
                        postError(result, "frame_failed", e.message ?: "编码视频帧失败")
                    }
                }
            }

            "repeatLastFrame" -> {
                val ptsUs = (call.argument<Number>("ptsUs"))?.toLong() ?: -1L
                if (ptsUs < 0L) {
                    result.error("invalid_arguments", "无效的静止帧时间戳", null)
                    return
                }
                executor.execute {
                    try {
                        val session = activeSession
                            ?: throw IllegalStateException("视频编码会话未初始化")
                        if (cancelled.get()) {
                            postError(result, "cancelled", "导出已取消")
                            return@execute
                        }
                        session.repeatLastFrame(ptsUs)
                        postSuccess(result, true)
                    } catch (e: Exception) {
                        postError(result, "frame_failed", e.message ?: "复用静止帧失败")
                    }
                }
            }

            "finishSession" -> {
                executor.execute {
                    val session = activeSession
                    activeSession = null
                    if (session == null) {
                        postError(result, "no_session", "没有正在进行的编码会话")
                        return@execute
                    }
                    try {
                        session.finish(cancelled)
                        postSuccess(result, true)
                    } catch (e: Exception) {
                        session.release(deleteOutput = true)
                        postError(result, "finish_failed", e.message ?: "封装 MP4 失败")
                    }
                }
            }

            "cancelSession" -> {
                cancelled.set(true)
                executor.execute {
                    activeSession?.release(deleteOutput = true)
                    activeSession = null
                    postSuccess(result, true)
                }
            }

            "saveToGallery" -> {
                val path = call.argument<String>("path")
                val displayName = call.argument<String>("displayName") ?: "arkarchive_story.mp4"
                if (path.isNullOrEmpty()) {
                    result.error("invalid_arguments", "缺少视频文件路径", null)
                    return
                }
                executor.execute {
                    try {
                        val savedDesc = saveVideoToGallery(File(path), displayName)
                        postSuccess(result, savedDesc)
                    } catch (e: Exception) {
                        postError(result, "save_failed", e.message ?: "保存到相册失败")
                    }
                }
            }

            "shareVideo" -> {
                val path = call.argument<String>("path")
                val displayName = call.argument<String>("displayName") ?: "剧情视频.mp4"
                if (path.isNullOrEmpty()) {
                    result.error("invalid_arguments", "缺少视频文件路径", null)
                    return
                }
                try {
                    shareVideoFile(File(path), displayName)
                    result.success(true)
                } catch (e: Exception) {
                    result.error("share_failed", e.message ?: "拉起分享失败", null)
                }
            }

            else -> result.notImplemented()
        }
    }

    private fun postSuccess(result: MethodChannel.Result, value: Any?) {
        mainHandler.post { result.success(value) }
    }

    private fun postError(result: MethodChannel.Result, code: String, message: String) {
        mainHandler.post { result.error(code, message, null) }
    }

    private fun saveVideoToGallery(source: File, displayName: String): String {
        if (!source.exists()) {
            throw IllegalArgumentException("导出的视频文件不存在")
        }
        val safeName = if (displayName.lowercase().endsWith(".mp4")) {
            displayName
        } else {
            "$displayName.mp4"
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = context.contentResolver
            val values = ContentValues().apply {
                put(MediaStore.Video.Media.DISPLAY_NAME, safeName)
                put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
                put(
                    MediaStore.Video.Media.RELATIVE_PATH,
                    "${Environment.DIRECTORY_MOVIES}/方舟档案室",
                )
                put(MediaStore.Video.Media.IS_PENDING, 1)
            }
            val uri = resolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("无法在系统相册中创建视频条目")
            try {
                resolver.openOutputStream(uri)?.use { out ->
                    FileInputStream(source).use { input -> input.copyTo(out) }
                } ?: throw IllegalStateException("无法打开相册输出流")
                values.clear()
                values.put(MediaStore.Video.Media.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
            } catch (e: Exception) {
                resolver.delete(uri, null, null)
                throw e
            }
            return "Movies/方舟档案室/$safeName"
        }

        throw UnsupportedOperationException(
            "保存到系统相册需要 Android 10 及以上系统，请直接使用「分享视频」保存或发送",
        )
    }

    private fun shareVideoFile(file: File, displayName: String) {
        if (!file.exists()) {
            throw IllegalArgumentException("导出的视频文件不存在")
        }
        val uri = FileProvider.getUriForFile(
            context,
            "${context.packageName}.fileprovider",
            file,
        )
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "video/mp4"
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        val chooser = Intent.createChooser(intent, displayName).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        context.startActivity(chooser)
    }

    /**
     * 使用系统 MediaExtractor + MediaCodec 将音频解码并线性重采样为 48kHz 立体声 f32le 原始 PCM。
     */
    private fun decodeAudioToFloat32Pcm(
        inputFile: File,
        outputFile: File,
        cancelFlag: AtomicBoolean,
    ) {
        val extractor = MediaExtractor()
        var decoder: MediaCodec? = null
        try {
            extractor.setDataSource(inputFile.absolutePath)
            var audioTrack = -1
            var trackFormat: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val fmt = extractor.getTrackFormat(i)
                val mime = fmt.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) {
                    audioTrack = i
                    trackFormat = fmt
                    break
                }
            }
            if (audioTrack < 0 || trackFormat == null) {
                throw IllegalArgumentException("音频文件不包含有效音轨")
            }
            extractor.selectTrack(audioTrack)
            val mime = trackFormat.getString(MediaFormat.KEY_MIME)!!
            var srcRate = trackFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var srcChannels = trackFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            var pcmEncoding = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
                trackFormat.containsKey(MediaFormat.KEY_PCM_ENCODING)
            ) {
                trackFormat.getInteger(MediaFormat.KEY_PCM_ENCODING)
            } else {
                AudioFormat.ENCODING_PCM_16BIT
            }

            decoder = MediaCodec.createDecoderByType(mime)
            decoder.configure(trackFormat, null, null, 0)
            decoder.start()

            val bufferInfo = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false

            // 线性重采样跨块状态，避免分块边界产生咔哒声。
            var resamplePhase = 0.0
            var prevLeft = 0f
            var prevRight = 0f
            val floatOutBuf = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN)

            BufferedOutputStream(FileOutputStream(outputFile), 65536).use { out ->
                while (!outputDone) {
                    if (cancelFlag.get()) {
                        throw InterruptedException("音频解码已取消")
                    }
                    if (!inputDone) {
                        val inIdx = decoder.dequeueInputBuffer(TIMEOUT_US)
                        if (inIdx >= 0) {
                            val inBuf = decoder.getInputBuffer(inIdx)!!
                            val sampleSize = extractor.readSampleData(inBuf, 0)
                            if (sampleSize < 0) {
                                decoder.queueInputBuffer(
                                    inIdx,
                                    0,
                                    0,
                                    0L,
                                    MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                                )
                                inputDone = true
                            } else {
                                decoder.queueInputBuffer(
                                    inIdx,
                                    0,
                                    sampleSize,
                                    extractor.sampleTime,
                                    0,
                                )
                                extractor.advance()
                            }
                        }
                    }

                    val outIdx = decoder.dequeueOutputBuffer(bufferInfo, TIMEOUT_US)
                    when {
                        outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            val outFmt = decoder.outputFormat
                            if (outFmt.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                                srcRate = outFmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                            }
                            if (outFmt.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                                srcChannels = outFmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                            }
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
                                outFmt.containsKey(MediaFormat.KEY_PCM_ENCODING)
                            ) {
                                pcmEncoding = outFmt.getInteger(MediaFormat.KEY_PCM_ENCODING)
                            }
                        }

                        outIdx >= 0 -> {
                            val outBuf = decoder.getOutputBuffer(outIdx)
                            if (outBuf != null && bufferInfo.size > 0) {
                                outBuf.position(bufferInfo.offset)
                                outBuf.limit(bufferInfo.offset + bufferInfo.size)
                                val slice = outBuf.slice().order(ByteOrder.LITTLE_ENDIAN)
                                val stereo = extractStereoFloat(slice, srcChannels, pcmEncoding)
                                val frameCount = stereo.size / 2
                                if (frameCount > 0) {
                                    if (srcRate == TARGET_SAMPLE_RATE) {
                                        for (i in 0 until frameCount) {
                                            floatOutBuf.clear()
                                            floatOutBuf.putFloat(stereo[i * 2])
                                            floatOutBuf.putFloat(stereo[i * 2 + 1])
                                            out.write(floatOutBuf.array(), 0, 8)
                                        }
                                    } else {
                                        val step = srcRate.toDouble() / TARGET_SAMPLE_RATE.toDouble()
                                        var pos = resamplePhase
                                        while (pos < frameCount.toDouble()) {
                                            val idx = pos.toInt()
                                            val frac = (pos - idx).toFloat()
                                            val l0: Float
                                            val r0: Float
                                            val l1: Float
                                            val r1: Float
                                            if (idx == 0 && pos < 0.0) {
                                                l0 = prevLeft
                                                r0 = prevRight
                                                l1 = stereo[0]
                                                r1 = stereo[1]
                                            } else {
                                                val safe0 = max(0, min(frameCount - 1, idx))
                                                val safe1 = min(frameCount - 1, safe0 + 1)
                                                l0 = stereo[safe0 * 2]
                                                r0 = stereo[safe0 * 2 + 1]
                                                l1 = stereo[safe1 * 2]
                                                r1 = stereo[safe1 * 2 + 1]
                                            }
                                            val left = l0 + (l1 - l0) * frac
                                            val right = r0 + (r1 - r0) * frac
                                            floatOutBuf.clear()
                                            floatOutBuf.putFloat(left)
                                            floatOutBuf.putFloat(right)
                                            out.write(floatOutBuf.array(), 0, 8)
                                            pos += step
                                        }
                                        resamplePhase = pos - frameCount.toDouble()
                                        prevLeft = stereo[(frameCount - 1) * 2]
                                        prevRight = stereo[(frameCount - 1) * 2 + 1]
                                    }
                                }
                            }
                            decoder.releaseOutputBuffer(outIdx, false)
                            if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                                outputDone = true
                            }
                        }
                    }
                }
            }
        } finally {
            try {
                decoder?.stop()
            } catch (_: Exception) {
            }
            try {
                decoder?.release()
            } catch (_: Exception) {
            }
            try {
                extractor.release()
            } catch (_: Exception) {
            }
        }
    }

    private fun extractStereoFloat(
        buffer: ByteBuffer,
        channels: Int,
        pcmEncoding: Int,
    ): FloatArray {
        val ch = max(1, channels)
        if (pcmEncoding == AudioFormat.ENCODING_PCM_FLOAT) {
            val samples = buffer.remaining() / 4
            val frames = samples / ch
            val out = FloatArray(frames * 2)
            for (f in 0 until frames) {
                val left = buffer.float
                val right = if (ch >= 2) buffer.float else left
                for (skip in 2 until ch) buffer.float
                out[f * 2] = left
                out[f * 2 + 1] = right
            }
            return out
        }
        val samples = buffer.remaining() / 2
        val frames = samples / ch
        val out = FloatArray(frames * 2)
        for (f in 0 until frames) {
            val left = buffer.short / 32768f
            val right = if (ch >= 2) buffer.short / 32768f else left
            for (skip in 2 until ch) buffer.short
            out[f * 2] = left
            out[f * 2 + 1] = right
        }
        return out
    }

    /**
     * 单个 MP4 硬件编码会话：通过 EGL14 + GLES20 将 RGBA 纹理绘制到 MediaCodec Surface，
     * 使用 eglPresentationTimeANDROID 精确对齐每帧虚拟时间戳，并在结束时合流混音 WAV。
     */
    private class Mp4ExportSession(
        private val outputFile: File,
        width: Int,
        height: Int,
        private val fps: Int,
        private val videoBitrate: Int,
        private val audioWavFile: File?,
    ) {
        // H.264 YUV420 编码要求宽高均为偶数。
        private val encWidth = width and 1.inv()
        private val encHeight = height and 1.inv()

        private var videoEncoder: MediaCodec? = null
        private var audioEncoder: MediaCodec? = null
        private var inputSurface: Surface? = null
        private var muxer: MediaMuxer? = null

        private var eglDisplay: EGLDisplay = EGL14.EGL_NO_DISPLAY
        private var eglContext: EGLContext = EGL14.EGL_NO_CONTEXT
        private var eglSurface: EGLSurface = EGL14.EGL_NO_SURFACE
        private var glProgram = 0
        private var glTextureId = 0
        private var textureAllocated = false
        private var uploadBuffer: ByteBuffer? = null

        private var videoFormat: MediaFormat? = null
        private var audioFormat: MediaFormat? = null
        private var videoTrackIndex = -1
        private var audioTrackIndex = -1
        private var muxerStarted = false

        private val videoBufInfo = MediaCodec.BufferInfo()
        private val audioBufInfo = MediaCodec.BufferInfo()

        private val hasAudio: Boolean =
            audioWavFile != null && audioWavFile.exists() && audioWavFile.length() > 44
        private var wavStream: BufferedInputStream? = null
        private var audioSamplesFed = 0L
        private var audioInputEos = false
        private val pendingAudioPackets = ArrayList<Pair<ByteArray, MediaCodec.BufferInfo>>()
        private val pendingVideoPackets = ArrayList<Pair<ByteArray, MediaCodec.BufferInfo>>()

        fun start() {
            val vFmt = MediaFormat.createVideoFormat(
                MediaFormat.MIMETYPE_VIDEO_AVC,
                encWidth,
                encHeight,
            ).apply {
                setInteger(
                    MediaFormat.KEY_COLOR_FORMAT,
                    MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface,
                )
                setInteger(MediaFormat.KEY_BIT_RATE, videoBitrate)
                setInteger(MediaFormat.KEY_FRAME_RATE, fps)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 2)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT709)
                    setInteger(MediaFormat.KEY_COLOR_TRANSFER, MediaFormat.COLOR_TRANSFER_SDR_VIDEO)
                    setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_LIMITED)
                }
            }

            val vCodec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
            vCodec.configure(vFmt, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            inputSurface = vCodec.createInputSurface()
            vCodec.start()
            videoEncoder = vCodec

            initEglAndGl(inputSurface!!)

            if (hasAudio) {
                val aFmt = MediaFormat.createAudioFormat(
                    MediaFormat.MIMETYPE_AUDIO_AAC,
                    TARGET_SAMPLE_RATE,
                    TARGET_CHANNELS,
                ).apply {
                    setInteger(
                        MediaFormat.KEY_AAC_PROFILE,
                        MediaCodecInfo.CodecProfileLevel.AACObjectLC,
                    )
                    setInteger(MediaFormat.KEY_BIT_RATE, 192_000)
                    setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16384)
                }
                val aCodec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
                aCodec.configure(aFmt, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                aCodec.start()
                audioEncoder = aCodec

                val stream = BufferedInputStream(FileInputStream(audioWavFile!!), 65536)
                // 跳过 44 字节标准 RIFF/WAVE 头。
                var skipped = 0L
                while (skipped < 44L) {
                    val s = stream.skip(44L - skipped)
                    if (s <= 0) break
                    skipped += s
                }
                wavStream = stream
                // 预先喂入少量 PCM 使 AAC 编码器尽早产出含 csd-0 的真实 outputFormat。
                primeAudioFormat()
            }

            muxer = MediaMuxer(outputFile.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        }

        fun pushFrame(rgba: ByteArray, ptsUs: Long) {
            val expected = encWidth * encHeight * 4
            if (rgba.size < expected) {
                throw IllegalArgumentException("帧字节长度不足：期望 $expected，实际 ${rgba.size}")
            }
            val buf = uploadBuffer?.takeIf { it.capacity() >= expected }
                ?: ByteBuffer.allocateDirect(expected).also { uploadBuffer = it }
            buf.clear()
            buf.put(rgba, 0, expected)
            buf.position(0)

            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, glTextureId)
            if (!textureAllocated) {
                GLES20.glTexImage2D(
                    GLES20.GL_TEXTURE_2D,
                    0,
                    GLES20.GL_RGBA,
                    encWidth,
                    encHeight,
                    0,
                    GLES20.GL_RGBA,
                    GLES20.GL_UNSIGNED_BYTE,
                    buf,
                )
                textureAllocated = true
            } else {
                GLES20.glTexSubImage2D(
                    GLES20.GL_TEXTURE_2D,
                    0,
                    0,
                    0,
                    encWidth,
                    encHeight,
                    GLES20.GL_RGBA,
                    GLES20.GL_UNSIGNED_BYTE,
                    buf,
                )
            }
            drawCurrentTextureAndSwap(ptsUs)
            drainVideoEncoder(endOfStream = false)
        }

        fun repeatLastFrame(ptsUs: Long) {
            if (!textureAllocated) {
                throw IllegalStateException("尚未收到首帧，无法复用静止帧")
            }
            drawCurrentTextureAndSwap(ptsUs)
            drainVideoEncoder(endOfStream = false)
        }

        fun finish(cancelFlag: AtomicBoolean) {
            videoEncoder?.signalEndOfInputStream()
            drainVideoEncoder(endOfStream = true)

            if (hasAudio) {
                encodeRemainingAudio(cancelFlag)
            }

            if (muxerStarted) {
                muxer?.stop()
            }
            release(deleteOutput = false)
        }

        fun release(deleteOutput: Boolean) {
            try {
                wavStream?.close()
            } catch (_: Exception) {
            }
            wavStream = null

            try {
                videoEncoder?.stop()
            } catch (_: Exception) {
            }
            try {
                videoEncoder?.release()
            } catch (_: Exception) {
            }
            videoEncoder = null

            try {
                audioEncoder?.stop()
            } catch (_: Exception) {
            }
            try {
                audioEncoder?.release()
            } catch (_: Exception) {
            }
            audioEncoder = null

            releaseEgl()

            try {
                inputSurface?.release()
            } catch (_: Exception) {
            }
            inputSurface = null

            try {
                muxer?.release()
            } catch (_: Exception) {
            }
            muxer = null
            muxerStarted = false

            if (deleteOutput && outputFile.exists()) {
                outputFile.delete()
            }
        }

        private fun primeAudioFormat() {
            val aCodec = audioEncoder ?: return
            val chunk = ByteArray(4096)
            var rounds = 0
            while (audioFormat == null && rounds++ < 24) {
                if (!audioInputEos) {
                    val inIdx = aCodec.dequeueInputBuffer(TIMEOUT_US)
                    if (inIdx >= 0) {
                        feedOneAudioChunk(aCodec, inIdx, chunk)
                    }
                }
                drainAudioEncoder(endOfStream = false)
                if (audioInputEos && audioFormat == null) break
            }
        }

        private fun encodeRemainingAudio(cancelFlag: AtomicBoolean) {
            val aCodec = audioEncoder ?: return
            val chunk = ByteArray(8192)
            while (!audioInputEos) {
                if (cancelFlag.get()) {
                    throw InterruptedException("音频编码已取消")
                }
                val inIdx = aCodec.dequeueInputBuffer(TIMEOUT_US)
                if (inIdx >= 0) {
                    feedOneAudioChunk(aCodec, inIdx, chunk)
                }
                drainAudioEncoder(endOfStream = false)
            }
            drainAudioEncoder(endOfStream = true)
        }

        private fun feedOneAudioChunk(codec: MediaCodec, inIdx: Int, chunk: ByteArray) {
            val inBuf = codec.getInputBuffer(inIdx)!!
            inBuf.clear()
            val maxRead = min(chunk.size, inBuf.remaining())
            // 按立体声 16-bit 帧（4 字节/帧）对齐读取。
            val alignedMax = maxRead and 3.inv()
            val read = wavStream?.read(chunk, 0, alignedMax) ?: -1
            if (read <= 0) {
                val ptsUs = audioSamplesFed * 1_000_000L / TARGET_SAMPLE_RATE
                codec.queueInputBuffer(
                    inIdx,
                    0,
                    0,
                    ptsUs,
                    MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                )
                audioInputEos = true
            } else {
                val validBytes = read and 3.inv()
                val ptsUs = audioSamplesFed * 1_000_000L / TARGET_SAMPLE_RATE
                inBuf.put(chunk, 0, validBytes)
                codec.queueInputBuffer(inIdx, 0, validBytes, ptsUs, 0)
                audioSamplesFed += (validBytes / 4)
            }
        }

        private fun tryStartMuxer() {
            if (muxerStarted) return
            val m = muxer ?: return
            val vFmt = videoFormat ?: return
            if (hasAudio && audioFormat == null) return

            videoTrackIndex = m.addTrack(vFmt)
            if (hasAudio) {
                audioTrackIndex = m.addTrack(audioFormat!!)
            }
            m.start()
            muxerStarted = true

            for ((bytes, info) in pendingVideoPackets) {
                m.writeSampleData(videoTrackIndex, ByteBuffer.wrap(bytes), info)
            }
            pendingVideoPackets.clear()

            for ((bytes, info) in pendingAudioPackets) {
                m.writeSampleData(audioTrackIndex, ByteBuffer.wrap(bytes), info)
            }
            pendingAudioPackets.clear()
        }

        private fun drainVideoEncoder(endOfStream: Boolean) {
            val vCodec = videoEncoder ?: return
            while (true) {
                val status = vCodec.dequeueOutputBuffer(videoBufInfo, if (endOfStream) TIMEOUT_US else 0L)
                when {
                    status == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                        if (!endOfStream) return
                    }

                    status == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        videoFormat = vCodec.outputFormat
                        tryStartMuxer()
                    }

                    status >= 0 -> {
                        val encoded = vCodec.getOutputBuffer(status)
                        if (encoded != null &&
                            videoBufInfo.size > 0 &&
                            (videoBufInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0
                        ) {
                            encoded.position(videoBufInfo.offset)
                            encoded.limit(videoBufInfo.offset + videoBufInfo.size)
                            if (muxerStarted) {
                                muxer!!.writeSampleData(videoTrackIndex, encoded, videoBufInfo)
                            } else {
                                val copy = ByteArray(videoBufInfo.size)
                                encoded.get(copy)
                                val infoCopy = MediaCodec.BufferInfo().apply {
                                    set(0, copy.size, videoBufInfo.presentationTimeUs, videoBufInfo.flags)
                                }
                                pendingVideoPackets.add(copy to infoCopy)
                            }
                        }
                        vCodec.releaseOutputBuffer(status, false)
                        if ((videoBufInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                            return
                        }
                    }
                }
            }
        }

        private fun drainAudioEncoder(endOfStream: Boolean) {
            val aCodec = audioEncoder ?: return
            while (true) {
                val status = aCodec.dequeueOutputBuffer(audioBufInfo, if (endOfStream) TIMEOUT_US else 0L)
                when {
                    status == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                        if (!endOfStream) return
                    }

                    status == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        audioFormat = aCodec.outputFormat
                        tryStartMuxer()
                    }

                    status >= 0 -> {
                        val encoded = aCodec.getOutputBuffer(status)
                        if (encoded != null &&
                            audioBufInfo.size > 0 &&
                            (audioBufInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0
                        ) {
                            encoded.position(audioBufInfo.offset)
                            encoded.limit(audioBufInfo.offset + audioBufInfo.size)
                            if (muxerStarted) {
                                muxer!!.writeSampleData(audioTrackIndex, encoded, audioBufInfo)
                            } else {
                                val copy = ByteArray(audioBufInfo.size)
                                encoded.get(copy)
                                val infoCopy = MediaCodec.BufferInfo().apply {
                                    set(0, copy.size, audioBufInfo.presentationTimeUs, audioBufInfo.flags)
                                }
                                pendingAudioPackets.add(copy to infoCopy)
                            }
                        }
                        aCodec.releaseOutputBuffer(status, false)
                        if ((audioBufInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                            return
                        }
                    }
                }
            }
        }

        private fun initEglAndGl(surface: Surface) {
            eglDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
            if (eglDisplay == EGL14.EGL_NO_DISPLAY) {
                throw IllegalStateException("无法获取 EGLDisplay")
            }
            val version = IntArray(2)
            if (!EGL14.eglInitialize(eglDisplay, version, 0, version, 1)) {
                throw IllegalStateException("EGL 初始化失败")
            }
            val attribList = intArrayOf(
                EGL14.EGL_RED_SIZE, 8,
                EGL14.EGL_GREEN_SIZE, 8,
                EGL14.EGL_BLUE_SIZE, 8,
                EGL14.EGL_ALPHA_SIZE, 8,
                EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
                0x3142, 1, // EGL_RECORDABLE_ANDROID
                EGL14.EGL_NONE,
            )
            val configs = arrayOfNulls<EGLConfig>(1)
            val numConfigs = IntArray(1)
            if (!EGL14.eglChooseConfig(eglDisplay, attribList, 0, configs, 0, 1, numConfigs, 0) ||
                numConfigs[0] <= 0 ||
                configs[0] == null
            ) {
                throw IllegalStateException("未找到可用的 EGLConfig")
            }
            val contextAttribs = intArrayOf(
                EGL14.EGL_CONTEXT_CLIENT_VERSION, 2,
                EGL14.EGL_NONE,
            )
            eglContext = EGL14.eglCreateContext(
                eglDisplay,
                configs[0],
                EGL14.EGL_NO_CONTEXT,
                contextAttribs,
                0,
            )
            if (eglContext == EGL14.EGL_NO_CONTEXT) {
                throw IllegalStateException("创建 EGLContext 失败")
            }
            eglSurface = EGL14.eglCreateWindowSurface(
                eglDisplay,
                configs[0],
                surface,
                intArrayOf(EGL14.EGL_NONE),
                0,
            )
            if (eglSurface == EGL14.EGL_NO_SURFACE) {
                throw IllegalStateException("创建 EGLSurface 失败")
            }
            if (!EGL14.eglMakeCurrent(eglDisplay, eglSurface, eglSurface, eglContext)) {
                throw IllegalStateException("绑定 EGLContext 失败")
            }

            // Flutter rawRgba 原点位于左上角，OpenGL 纹理原点在左下角，因此在采样坐标中翻转 Y 轴。
            val vertexShaderSrc = """
                attribute vec2 aPos;
                attribute vec2 aTex;
                varying vec2 vTex;
                void main() {
                    gl_Position = vec4(aPos, 0.0, 1.0);
                    vTex = aTex;
                }
            """.trimIndent()
            val fragmentShaderSrc = """
                precision mediump float;
                uniform sampler2D uTex;
                varying vec2 vTex;
                void main() {
                    gl_FragColor = texture2D(uTex, vTex);
                }
            """.trimIndent()

            val vs = compileShader(GLES20.GL_VERTEX_SHADER, vertexShaderSrc)
            val fs = compileShader(GLES20.GL_FRAGMENT_SHADER, fragmentShaderSrc)
            glProgram = GLES20.glCreateProgram().also { prog ->
                GLES20.glAttachShader(prog, vs)
                GLES20.glAttachShader(prog, fs)
                GLES20.glLinkProgram(prog)
                val status = IntArray(1)
                GLES20.glGetProgramiv(prog, GLES20.GL_LINK_STATUS, status, 0)
                GLES20.glDeleteShader(vs)
                GLES20.glDeleteShader(fs)
                if (status[0] == 0) {
                    val log = GLES20.glGetProgramInfoLog(prog)
                    GLES20.glDeleteProgram(prog)
                    throw IllegalStateException("OpenGL 着色器链接失败：$log")
                }
            }

            val texIds = IntArray(1)
            GLES20.glGenTextures(1, texIds, 0)
            glTextureId = texIds[0]
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, glTextureId)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
            GLES20.glPixelStorei(GLES20.GL_UNPACK_ALIGNMENT, 1)
        }

        private fun compileShader(type: Int, source: String): Int {
            val shader = GLES20.glCreateShader(type)
            GLES20.glShaderSource(shader, source)
            GLES20.glCompileShader(shader)
            val compiled = IntArray(1)
            GLES20.glGetShaderiv(shader, GLES20.GL_COMPILE_STATUS, compiled, 0)
            if (compiled[0] == 0) {
                val log = GLES20.glGetShaderInfoLog(shader)
                GLES20.glDeleteShader(shader)
                throw IllegalStateException("OpenGL 着色器编译失败：$log")
            }
            return shader
        }

        private val quadVertices: FloatBuffer = ByteBuffer
            .allocateDirect(16 * 4)
            .order(ByteOrder.nativeOrder())
            .asFloatBuffer()
            .apply {
                // 每顶点 4 个 float：(posX, posY, texU, texV)，翻转 V 使图像正立。
                put(
                    floatArrayOf(
                        -1f, -1f, 0f, 1f,
                        1f, -1f, 1f, 1f,
                        -1f, 1f, 0f, 0f,
                        1f, 1f, 1f, 0f,
                    ),
                )
                position(0)
            }

        private fun drawCurrentTextureAndSwap(ptsUs: Long) {
            GLES20.glViewport(0, 0, encWidth, encHeight)
            GLES20.glUseProgram(glProgram)

            val posLoc = GLES20.glGetAttribLocation(glProgram, "aPos")
            val texLoc = GLES20.glGetAttribLocation(glProgram, "aTex")
            val samplerLoc = GLES20.glGetUniformLocation(glProgram, "uTex")

            quadVertices.position(0)
            GLES20.glEnableVertexAttribArray(posLoc)
            GLES20.glVertexAttribPointer(posLoc, 2, GLES20.GL_FLOAT, false, 16, quadVertices)

            quadVertices.position(2)
            GLES20.glEnableVertexAttribArray(texLoc)
            GLES20.glVertexAttribPointer(texLoc, 2, GLES20.GL_FLOAT, false, 16, quadVertices)

            GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, glTextureId)
            GLES20.glUniform1i(samplerLoc, 0)

            GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)

            GLES20.glDisableVertexAttribArray(posLoc)
            GLES20.glDisableVertexAttribArray(texLoc)

            EGLExt.eglPresentationTimeANDROID(eglDisplay, eglSurface, ptsUs * 1000L)
            EGL14.eglSwapBuffers(eglDisplay, eglSurface)
        }

        private fun releaseEgl() {
            if (eglDisplay != EGL14.EGL_NO_DISPLAY) {
                EGL14.eglMakeCurrent(
                    eglDisplay,
                    EGL14.EGL_NO_SURFACE,
                    EGL14.EGL_NO_SURFACE,
                    EGL14.EGL_NO_CONTEXT,
                )
                if (glTextureId != 0) {
                    GLES20.glDeleteTextures(1, intArrayOf(glTextureId), 0)
                    glTextureId = 0
                }
                if (glProgram != 0) {
                    GLES20.glDeleteProgram(glProgram)
                    glProgram = 0
                }
                if (eglSurface != EGL14.EGL_NO_SURFACE) {
                    EGL14.eglDestroySurface(eglDisplay, eglSurface)
                    eglSurface = EGL14.EGL_NO_SURFACE
                }
                if (eglContext != EGL14.EGL_NO_CONTEXT) {
                    EGL14.eglDestroyContext(eglDisplay, eglContext)
                    eglContext = EGL14.EGL_NO_CONTEXT
                }
                EGL14.eglTerminate(eglDisplay)
                eglDisplay = EGL14.EGL_NO_DISPLAY
            }
            textureAllocated = false
            uploadBuffer = null
        }
    }
}

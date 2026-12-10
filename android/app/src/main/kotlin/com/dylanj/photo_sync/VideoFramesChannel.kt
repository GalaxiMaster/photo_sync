package com.dylanj.photo_sync

import android.graphics.Bitmap
import android.graphics.ImageFormat
import android.media.Image
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors

class VideoFramesChannel(engine: FlutterEngine) : MethodChannel.MethodCallHandler {
    private val worker = Executors.newSingleThreadExecutor()
    private val previewWorker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    init {
        MethodChannel(engine.dartExecutor.binaryMessenger, "photo_sync/video_frames")
            .setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val executor = if (call.method == "previews") previewWorker else worker
        executor.execute {
            try {
                val out: Any? = when (call.method) {
                    "probe" -> probe(call.argument<String>("path")!!)
                    "frame" -> {
                        frame(
                            call.argument<String>("path")!!,
                            (call.argument<Number>("posMs")!!).toLong(),
                            call.argument<String>("out")!!,
                            call.argument<Number>("maxWidth")?.toInt(),
                        )
                        null
                    }
                    "previews" -> {
                        previews(
                            call.argument<String>("path")!!,
                            call.argument<String>("dir")!!,
                            call.argument<List<Any>>("times")!!.map { (it as Number).toLong() },
                            call.argument<Number>("width")!!.toInt(),
                        )
                        null
                    }
                    else -> {
                        main.post { result.notImplemented() }
                        return@execute
                    }
                }
                main.post { result.success(out) }
            } catch (e: Throwable) {
                main.post { result.error("video_frames", e.message, null) }
            }
        }
    }

    private fun probe(path: String): Map<String, Any> {
        val r = MediaMetadataRetriever()
        try {
            r.setDataSource(path)
            val durationMs =
                r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
            var fps = trackFps(path)
            if (fps <= 0) fps = 30.0
            return mapOf("durationMs" to durationMs, "fps" to fps)
        } finally {
            r.release()
        }
    }

    /** Average fps = sample count / track duration. Reads timestamps only, no decoding. */
    private fun trackFps(path: String): Double {
        val ex = MediaExtractor()
        try {
            ex.setDataSource(path)
            for (i in 0 until ex.trackCount) {
                val f = ex.getTrackFormat(i)
                if (f.getString(MediaFormat.KEY_MIME)?.startsWith("video/") != true) continue
                ex.selectTrack(i)
                var n = 0L
                do { n++ } while (ex.advance())
                if (f.containsKey(MediaFormat.KEY_DURATION)) {
                    val us = f.getLong(MediaFormat.KEY_DURATION)
                    if (us > 0 && n > 1) return n * 1_000_000.0 / us
                }
                if (f.containsKey(MediaFormat.KEY_FRAME_RATE)) {
                    return try {
                        f.getInteger(MediaFormat.KEY_FRAME_RATE).toDouble()
                    } catch (e: Exception) {
                        f.getFloat(MediaFormat.KEY_FRAME_RATE).toDouble()
                    }
                }
                break
            }
        } catch (e: Exception) {
            // fall through to 0.0
        } finally {
            ex.release()
        }
        return 0.0
    }

    private fun frame(path: String, posMs: Long, out: String, maxWidth: Int?) {
        val r = MediaMetadataRetriever()
        try {
            r.setDataSource(path)
            val bmp = grab(r, posMs, maxWidth, MediaMetadataRetriever.OPTION_CLOSEST)
            save(bmp, out, 95)
        } finally {
            r.release()
        }
    }

    private fun previews(path: String, dir: String, timesMs: List<Long>, width: Int) {
        try {
            sequentialPreviews(path, dir, timesMs, width)
        } catch (e: Exception) {
            Log.w("VideoFrames", "Sequential decode failed, using slow method", e)
            seekPreviews(path, dir, timesMs, width)
        }
    }

    /** Decodes the video once, saving a thumbnail each time a requested time is reached. */
    private fun sequentialPreviews(path: String, dir: String, timesMs: List<Long>, width: Int) {
        val start = System.currentTimeMillis()
        val meta = MediaMetadataRetriever()
        val rot = try {
            meta.setDataSource(path)
            meta.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
        } finally {
            meta.release()
        }

        val ex = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            ex.setDataSource(path)
            val track = (0 until ex.trackCount).first {
                ex.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true
            }
            ex.selectTrack(track)
            val format = ex.getTrackFormat(track)
            format.setInteger(
                MediaFormat.KEY_COLOR_FORMAT,
                MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible,
            )
            val mime = format.getString(MediaFormat.KEY_MIME)!!
            val dec = MediaCodec.createDecoderByType(mime)
            codec = dec
            dec.configure(format, null, null, 0)
            dec.start()
            Log.d(
                "VideoFrames",
                "$mime ${format.getInteger(MediaFormat.KEY_WIDTH)}x" +
                    "${format.getInteger(MediaFormat.KEY_HEIGHT)} via ${dec.name}",
            )

            fun fileFor(i: Int) = File(dir, "p_%04d.jpg".format(i + 1))
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            var next = 0
            var firstUs = -1L
            var last: File? = null
            var lastProgress = System.currentTimeMillis()

            while (!outputDone && next < timesMs.size) {
                if (!inputDone) {
                    val inIndex = dec.dequeueInputBuffer(5000)
                    if (inIndex >= 0) {
                        val size = ex.readSampleData(dec.getInputBuffer(inIndex)!!, 0)
                        if (size < 0) {
                            dec.queueInputBuffer(inIndex, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            dec.queueInputBuffer(inIndex, 0, size, ex.sampleTime, 0)
                            ex.advance()
                        }
                    }
                }

                val outIndex = dec.dequeueOutputBuffer(info, 5000)
                if (outIndex >= 0) {
                    lastProgress = System.currentTimeMillis()
                    outputDone = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                    if (info.size > 0) {
                        if (firstUs < 0) firstUs = info.presentationTimeUs
                        val us = info.presentationTimeUs - firstUs
                        // 1 ms tolerance for rounding in the requested times.
                        if (us + 1000 >= timesMs[next] * 1000) {
                            val file = fileFor(next)
                            dec.getOutputImage(outIndex)!!.use { save(thumbnail(it, width, rot), file.path, 80) }
                            next++
                            while (next < timesMs.size && us + 1000 >= timesMs[next] * 1000) {
                                file.copyTo(fileFor(next++), overwrite = true)
                            }
                            last = file
                        }
                    }
                    dec.releaseOutputBuffer(outIndex, false)
                } else {
                    check(System.currentTimeMillis() - lastProgress < 10_000) { "Decoder stalled" }
                }
            }

            // Times past the final frame reuse the last thumbnail.
            val tail = checkNotNull(last) { "No frames decoded" }
            while (next < timesMs.size) tail.copyTo(fileFor(next++), overwrite = true)
            Log.d("VideoFrames", "${timesMs.size} previews in ${System.currentTimeMillis() - start} ms")
        } finally {
            codec?.release()
            ex.release()
        }
    }

    /** Converts a decoded YUV frame to a small, upright bitmap. */
    private fun thumbnail(img: Image, width: Int, rot: Int): Bitmap {
        check(img.format == ImageFormat.YUV_420_888) { "Unsupported format ${img.format}" }
        val crop = img.cropRect
        val w = crop.width()
        val h = crop.height()
        val turned = rot == 90 || rot == 270
        val dw = if (turned) h else w
        val dh = if (turned) w else h
        val outW = minOf(width, dw)
        val outH = (dh * outW / dw).coerceAtLeast(1)
        val (yp, up, vp) = img.planes
        val yb = yp.buffer
        val ub = up.buffer
        val vb = vp.buffer
        val pixels = IntArray(outW * outH)

        for (y in 0 until outH) {
            val dy = y * dh / outH
            for (x in 0 until outW) {
                val dx = x * dw / outW
                val sx = crop.left + when (rot) { 90 -> dy; 180 -> w - 1 - dx; 270 -> w - 1 - dy; else -> dx }
                val sy = crop.top + when (rot) { 90 -> h - 1 - dx; 180 -> h - 1 - dy; 270 -> dx; else -> dy }
                val c = 298 * ((yb.get(sy * yp.rowStride + sx * yp.pixelStride).toInt() and 255) - 16)
                val u = (ub.get(sy / 2 * up.rowStride + sx / 2 * up.pixelStride).toInt() and 255) - 128
                val v = (vb.get(sy / 2 * vp.rowStride + sx / 2 * vp.pixelStride).toInt() and 255) - 128
                val r = ((c + 459 * v + 128) shr 8).coerceIn(0, 255)
                val g = ((c - 55 * u - 136 * v + 128) shr 8).coerceIn(0, 255)
                val b = ((c + 541 * u + 128) shr 8).coerceIn(0, 255)
                pixels[y * outW + x] = (255 shl 24) or (r shl 16) or (g shl 8) or b
            }
        }
        return Bitmap.createBitmap(pixels, outW, outH, Bitmap.Config.ARGB_8888)
    }

    private fun seekPreviews(path: String, dir: String, timesMs: List<Long>, width: Int) {
        val r = MediaMetadataRetriever()
        try {
            r.setDataSource(path)
            var last: File? = null
            val missing = mutableListOf<File>()
            var failed = 0
            val start = System.currentTimeMillis()
            timesMs.forEachIndexed { i, t ->
                val file = File(dir, "p_%04d.jpg".format(i + 1))
                val bmp = decode(r, t * 1000, width, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                if (bmp != null) {
                    save(bmp, file.path, 80)
                    missing.forEach { file.copyTo(it, overwrite = true) } // leading gaps
                    missing.clear()
                    last = file
                } else {
                    failed++
                    val prev = last
                    if (prev != null) prev.copyTo(file, overwrite = true) else missing.add(file)
                }
            }
            Log.d(
                "VideoFrames",
                "${timesMs.size} previews, $failed failed, ${System.currentTimeMillis() - start} ms",
            )
        } finally {
            r.release()
        }
    }

    /** Used for single frames: tries nearby positions before giving up. */
    private fun grab(r: MediaMetadataRetriever, posMs: Long, maxWidth: Int?, option: Int): Bitmap {
        val attempts = listOf(
            posMs to option,
            posMs - 100 to MediaMetadataRetriever.OPTION_CLOSEST,
            posMs - 500 to MediaMetadataRetriever.OPTION_CLOSEST,
            posMs to MediaMetadataRetriever.OPTION_PREVIOUS_SYNC,
        )
        for ((t, opt) in attempts) {
            decode(r, t.coerceAtLeast(0) * 1000, maxWidth, opt)?.let { return it }
        }
        throw IllegalStateException("No frame at $posMs ms")
    }

    private fun decode(r: MediaMetadataRetriever, us: Long, maxWidth: Int?, option: Int): Bitmap? {
        if (maxWidth != null && Build.VERSION.SDK_INT >= 27) {
            val w0 = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull()
            val h0 = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull()
            val rot = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
            if (w0 != null && h0 != null) {
                val w = if (rot == 90 || rot == 270) h0 else w0
                val h = if (rot == 90 || rot == 270) w0 else h0
                if (maxWidth < w) {
                    val dh = ((h.toLong() * maxWidth / w).toInt() and 1.inv()).coerceAtLeast(2)
                    // If this returns null, fall through to a full-size decode.
                    r.getScaledFrameAtTime(us, option, maxWidth, dh)?.let { return it }
                }
            }
        }
        val full = r.getFrameAtTime(us, option) ?: return null
        if (maxWidth == null || full.width <= maxWidth) return full
        val h = (full.height.toLong() * maxWidth / full.width).toInt().coerceAtLeast(1)
        return Bitmap.createScaledBitmap(full, maxWidth, h, true)
    }

    private fun save(bmp: Bitmap, out: String, jpegQuality: Int) {
        val jpg = out.endsWith(".jpg", true) || out.endsWith(".jpeg", true)
        FileOutputStream(out).use {
            bmp.compress(
                if (jpg) Bitmap.CompressFormat.JPEG else Bitmap.CompressFormat.PNG,
                if (jpg) jpegQuality else 100,
                it,
            )
        }
        bmp.recycle()
    }
}
package com.dylanj.photo_sync

import android.graphics.Bitmap
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors

class VideoFramesChannel(engine: FlutterEngine) : MethodChannel.MethodCallHandler {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    init {
        MethodChannel(engine.dartExecutor.binaryMessenger, "photo_sync/video_frames")
            .setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        worker.execute {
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
        val r = MediaMetadataRetriever()
        try {
            r.setDataSource(path)
            timesMs.forEachIndexed { i, t ->
                // CLOSEST_SYNC = nearest keyframe: fast, fine for scrub previews.
                val bmp = grab(r, t, width, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                save(bmp, File(dir, "p_%04d.jpg".format(i + 1)).path, 80)
            }
        } finally {
            r.release()
        }
    }

    private fun grab(r: MediaMetadataRetriever, posMs: Long, maxWidth: Int?, option: Int): Bitmap {
        val us = posMs * 1000
        val none = IllegalStateException("No frame at $posMs ms")
        if (maxWidth == null) return r.getFrameAtTime(us, option) ?: throw none

        if (Build.VERSION.SDK_INT >= 27) {
            val w0 = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull()
            val h0 = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull()
            val rot = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
            if (w0 != null && h0 != null) {
                val w = if (rot == 90 || rot == 270) h0 else w0
                val h = if (rot == 90 || rot == 270) w0 else h0
                if (maxWidth < w) {
                    val dh = ((h.toLong() * maxWidth / w).toInt() and 1.inv()).coerceAtLeast(2)
                    return r.getScaledFrameAtTime(us, option, maxWidth, dh) ?: throw none
                }
            }
        }
        val full = r.getFrameAtTime(us, option) ?: throw none
        if (full.width <= maxWidth) return full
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
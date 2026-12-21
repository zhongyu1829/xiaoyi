package com.zhongyu.xiaoyi

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
import org.tensorflow.lite.Interpreter
import java.io.Closeable
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.sqrt

/** Only called on the activity's serial worker. Neither pixels nor embeddings leave the device. */
class PhotoMatcher(context: Context) : Closeable {
    private val cacheDir = context.cacheDir.canonicalFile
    private val mediaDir = File(context.filesDir, "media").canonicalFile
    private val filename = Regex("[0-9a-f]{32}\\.jpg")
    private val vectors = LruCache<String, FloatArray>(1024)
    private val model = context.assets.open("mobilenet_v3_small.tflite").use {
        val data = it.readBytes()
        buffer(data.size).apply { put(data); rewind() }
    }
    private val interpreter = Interpreter(model, Interpreter.Options().setNumThreads(2))
    private val size = 224
    private val pixels = IntArray(size * size)
    private val input = buffer(pixels.size * 3 * 4)
    private val output = buffer(interpreter.getOutputTensor(0).numBytes())

    private fun buffer(length: Int) = ByteBuffer.allocateDirect(length).order(ByteOrder.nativeOrder())

    fun compare(path: String, names: List<String>): Map<String, Double> {
        val query = File(path).canonicalFile
        require(query.parentFile == cacheDir && query.name.startsWith("xy-photo-"))
        val target = vector(query)
        val scores = mutableMapOf<String, Double>()
        for (name in names) {
            if (!filename.matches(name)) continue
            val photo = File(mediaDir, name).canonicalFile
            if (photo.parentFile != mediaDir || !photo.isFile) continue
            // One unreadable image must not hide the remaining records.
            val saved = runCatching { vector(photo) }.getOrNull() ?: continue
            var similarity = 0.0
            for (i in target.indices) similarity += target[i] * saved[i]
            scores[name] = similarity.coerceIn(-1.0, 1.0)
        }
        return scores
    }

    private fun vector(file: File): FloatArray {
        require(file.isFile)
        val key = "${file.path}:${file.length()}:${file.lastModified()}"
        vectors.get(key)?.let { return it }

        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, options)
        require(options.outWidth > 0 && options.outHeight > 0)
        options.inJustDecodeBounds = false
        options.inSampleSize = 1
        while (maxOf(options.outWidth, options.outHeight) / options.inSampleSize > size * 2) {
            options.inSampleSize *= 2
        }
        val source = requireNotNull(BitmapFactory.decodeFile(file.path, options))
        val image = Bitmap.createScaledBitmap(source, size, size, true)
        if (image !== source) source.recycle()
        image.getPixels(pixels, 0, size, 0, 0, size, size)
        image.recycle()
        // MediaPipe MobileNet V3 Small metadata specifies float RGB in [0, 1].
        input.rewind()
        for (pixel in pixels) {
            input.putFloat((pixel shr 16 and 255) / 255f)
            input.putFloat((pixel shr 8 and 255) / 255f)
            input.putFloat((pixel and 255) / 255f)
        }
        input.rewind()
        output.rewind()
        interpreter.run(input, output)
        output.rewind()
        val values = FloatArray(output.capacity() / 4)
        output.asFloatBuffer().get(values)
        val norm = sqrt(values.sumOf { it.toDouble() * it }).toFloat()
        require(norm.isFinite() && norm > 0f)
        for (i in values.indices) values[i] /= norm
        vectors.put(key, values)
        return values
    }

    override fun close() {
        vectors.evictAll()
        interpreter.close()
    }
}

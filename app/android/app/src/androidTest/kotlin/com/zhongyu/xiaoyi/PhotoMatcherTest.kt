package com.zhongyu.xiaoyi

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.util.UUID

class PhotoMatcherTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext

    private fun example(file: File, offset: Float) {
        val image = Bitmap.createBitmap(450, 500, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(image)
        canvas.drawColor(Color.WHITE)
        val paint = Paint().apply { color = Color.BLUE }
        canvas.drawRoundRect(110f + offset, 90f, 330f + offset, 405f, 26f, 26f, paint)
        paint.color = Color.YELLOW
        canvas.drawCircle(215f + offset, 155f, 42f, paint)
        file.outputStream().use { image.compress(Bitmap.CompressFormat.JPEG, 88, it) }
        image.recycle()
    }

    @Test fun comparesCameraOutputWithStoredPhotos() {
        val dir = File(context.filesDir, "media").apply { mkdirs() }
        val query = File.createTempFile("xy-photo-", ".jpg", context.cacheDir)
        fun media() = File(dir, UUID.randomUUID().toString().replace("-", "") + ".jpg")
        val same = media()
        val similar = media()
        val damaged = media()
        try {
            example(query, 0f)
            query.copyTo(same)
            example(similar, 7f)
            damaged.writeText("corrupt")
            PhotoMatcher(context).use {
                val names = listOf(damaged.name, "../" + same.name, same.name, similar.name)
                val scores = it.compare(query.path, names)
                assertEquals(setOf(same.name, similar.name), scores.keys)
                assertEquals(1.0, scores.getValue(same.name), 0.0001)
                assertTrue(scores.toString(), scores.getValue(similar.name) > 0.65)
                assertEquals(scores, it.compare(query.path, names))
                assertTrue(runCatching { it.compare(same.path, names) }.isFailure)
            }
        } finally {
            for (file in listOf(query, same, similar, damaged)) file.delete()
        }
    }
}

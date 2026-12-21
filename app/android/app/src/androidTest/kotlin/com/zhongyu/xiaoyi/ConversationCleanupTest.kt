package com.zhongyu.xiaoyi

import android.database.sqlite.SQLiteDatabase
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File

class ConversationCleanupTest {
    @Test fun deletesOnlyExpiredExchangesWithoutOpeningTheLibrary() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val file = File.createTempFile("test-history-", ".db", context.cacheDir)
        try {
            SQLiteDatabase.openOrCreateDatabase(file, null).use { db ->
                db.execSQL("CREATE TABLE chat_turns (session TEXT, expires INTEGER)")
                db.execSQL("INSERT INTO chat_turns VALUES ('a',999), ('b',1000), ('a',1001)")
                assertEquals(2, ConversationCleanupJob.removeExpired(file, 1000))
                db.rawQuery("SELECT expires FROM chat_turns", null).use {
                    assertEquals(1, it.count)
                    it.moveToFirst()
                    assertEquals(1001L, it.getLong(0))
                }
                assertEquals(0, ConversationCleanupJob.removeExpired(file, 1000))
            }
        } finally {
            SQLiteDatabase.deleteDatabase(file)
        }
    }
}

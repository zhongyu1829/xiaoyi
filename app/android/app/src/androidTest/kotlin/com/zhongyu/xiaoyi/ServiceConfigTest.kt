package com.zhongyu.xiaoyi

import android.content.Context
import android.content.ContextWrapper
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test

class ServiceConfigTest {
    @Test fun keysAreEncryptedTogetherAndPartialChangesKeepTheOtherService() {
        // The test runs under the target uid. Never touch its actual service preferences.
        val ctx = object : ContextWrapper(InstrumentationRegistry.getInstrumentation().targetContext) {
            override fun getSharedPreferences(name: String, mode: Int) =
                super.getSharedPreferences("instrumentation-$name", mode)
        }
        val prefs = ctx.getSharedPreferences("device", Context.MODE_PRIVATE)
        val vault = Vault(ctx)
        val fixture = mapOf("api" to "test-value", "iat" to "synthetic-voice")
        vault.saveKeys(fixture)
        for ((name, value) in fixture) {
            assertNotEquals(value, prefs.getString(name, null))
            assertEquals(value, Vault(ctx).loadKey(name))
        }
        vault.saveKeys(mapOf("api" to "new-test-value"))
        assertEquals("new-test-value", vault.loadKey())
        assertEquals("synthetic-voice", vault.loadKey("iat"))
    }
}

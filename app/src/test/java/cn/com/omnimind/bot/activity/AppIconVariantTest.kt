package cn.com.omnimind.bot.activity

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class AppIconVariantTest {
    @Test
    fun `the six storage values are stable and Ink is the default`() {
        val variants = AppIconVariant.entries
        assertEquals(listOf("ink", "cobalt", "camellia", "paper", "mint", "orbit"), variants.map { it.storageValue })
        assertEquals(listOf(AppIconVariant.INK), variants.filter { it.defaultEnabledInManifest })
        variants.forEach { assertEquals(it, AppIconVariant.fromStorageValue(it.storageValue)) }
        assertEquals(AppIconVariant.PAPER, AppIconVariant.fromStorageValue(" PAPER "))
        assertEquals(AppIconVariant.INK, AppIconVariant.fromStorageValue(null))
        assertEquals(AppIconVariant.INK, AppIconVariant.fromStorageValue("unknown"))
        assertNull(AppIconVariant.parseStorageValue("unknown"))
    }
}

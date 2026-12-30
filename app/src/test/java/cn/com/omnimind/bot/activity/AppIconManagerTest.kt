package cn.com.omnimind.bot.activity

import android.app.Application
import android.content.ComponentName
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_DEFAULT
import android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_DISABLED
import android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_ENABLED
import android.content.pm.PackageManager.DONT_KILL_APP
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito.doThrow
import org.mockito.Mockito.inOrder
import org.mockito.Mockito.mock
import org.mockito.Mockito.times
import org.mockito.Mockito.verify
import org.mockito.Mockito.`when`
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [29, 34], application = Application::class)
class AppIconManagerTest {
    private val context: Context get() = RuntimeEnvironment.getApplication()
    private val prefs get() = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)

    @Test
    fun `only the selected launcher is exposed and widget intents follow it`() {
        assertLauncher(AppIconVariant.INK)
        for (variant in AppIconVariant.entries.drop(1) + AppIconVariant.INK) {
            assertEquals(variant, AppIconManager.applyVariant(context, variant))
            assertEquals(variant.storageValue, prefs.getString(AppIconManager.KEY_APP_ICON_VARIANT, null))
            assertLauncher(variant)
        }
    }

    @Test
    fun `the actual launcher takes precedence over a stale preference`() {
        AppIconManager.applyVariant(context, AppIconVariant.COBALT)
        prefs.edit().putString(AppIconManager.KEY_APP_ICON_VARIANT, "orbit").apply()

        assertLauncher(AppIconVariant.COBALT)
    }

    @Test
    @Config(sdk = [29])
    fun `Android 10 enables the new component first and reapplying it is idempotent`() {
        val pm = mock(PackageManager::class.java)
        val host = contextWith(pm)
        val ink = component(AppIconVariant.INK)
        val cobalt = component(AppIconVariant.COBALT)

        AppIconManager.applyVariant(host, AppIconVariant.COBALT)

        inOrder(pm).apply {
            verify(pm).setComponentEnabledSetting(cobalt, COMPONENT_ENABLED_STATE_ENABLED, DONT_KILL_APP)
            verify(pm).setComponentEnabledSetting(ink, COMPONENT_ENABLED_STATE_DISABLED, DONT_KILL_APP)
        }
        `when`(pm.getComponentEnabledSetting(cobalt)).thenReturn(COMPONENT_ENABLED_STATE_ENABLED)
        `when`(pm.getComponentEnabledSetting(ink)).thenReturn(COMPONENT_ENABLED_STATE_DISABLED)

        AppIconManager.applyVariant(host, AppIconVariant.COBALT)

        verify(pm, times(1)).setComponentEnabledSetting(cobalt, COMPONENT_ENABLED_STATE_ENABLED, DONT_KILL_APP)
        verify(pm, times(1)).setComponentEnabledSetting(ink, COMPONENT_ENABLED_STATE_DISABLED, DONT_KILL_APP)
    }

    @Test
    @Config(sdk = [29])
    fun `Android 10 restores the previous components on a failed switch`() {
        val pm = mock(PackageManager::class.java)
        val host = contextWith(pm)
        val ink = component(AppIconVariant.INK)
        val cobalt = component(AppIconVariant.COBALT)
        doThrow(IllegalArgumentException("Component unavailable")).`when`(pm)
            .setComponentEnabledSetting(ink, COMPONENT_ENABLED_STATE_DISABLED, DONT_KILL_APP)

        assertThrows(IllegalArgumentException::class.java) {
            AppIconManager.applyVariant(host, AppIconVariant.COBALT)
        }

        inOrder(pm).apply {
            verify(pm).setComponentEnabledSetting(cobalt, COMPONENT_ENABLED_STATE_ENABLED, DONT_KILL_APP)
            verify(pm).setComponentEnabledSetting(ink, COMPONENT_ENABLED_STATE_DISABLED, DONT_KILL_APP)
            verify(pm).setComponentEnabledSetting(cobalt, COMPONENT_ENABLED_STATE_DEFAULT, DONT_KILL_APP)
        }
        assertNull(prefs.getString(AppIconManager.KEY_APP_ICON_VARIANT, null))
    }

    private fun assertLauncher(variant: AppIconVariant) {
        val launcherIntent = Intent(Intent.ACTION_MAIN)
            .addCategory(Intent.CATEGORY_LAUNCHER)
            .setPackage(context.packageName)
        val launchers = context.packageManager.queryIntentActivities(launcherIntent, 0)
        assertEquals(listOf(variant.launcherActivity.name), launchers.map { it.activityInfo.name })
        assertEquals(variant, AppIconManager.getActiveVariant(context))
        assertEquals(component(variant), AppIconManager.createLauncherIntent(context).component)
    }

    private fun component(variant: AppIconVariant): ComponentName = ComponentName(context, variant.launcherActivity)

    private fun contextWith(pm: PackageManager): Context = object : ContextWrapper(context) {
        override fun getApplicationContext(): Context = this
        override fun getPackageManager(): PackageManager = pm
    }
}

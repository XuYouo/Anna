package cn.com.omnimind.bot.activity

import android.app.Application
import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.content.res.Resources
import android.graphics.drawable.AdaptiveIconDrawable
import android.graphics.drawable.InsetDrawable
import android.os.Build
import android.util.TypedValue
import cn.com.omnimind.bot.R
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import com.rk.terminal.TerminalGlass
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [29, 34], application = Application::class)
class StartupThemeResolverTest {
    @Test
    fun terminalGlassSharesFlutterDefaultsAndQuality() {
        val context = RuntimeEnvironment.getApplication()
        val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        assertEquals(TerminalGlass.ULTRA, StartupThemeResolver.readTerminalGlass(context))
        prefs.edit().putString("flutter.liquid_glass_quality", "standard").apply()
        assertEquals(TerminalGlass.STANDARD, StartupThemeResolver.readTerminalGlass(context))
        prefs.edit().putBoolean("flutter.liquid_glass_enabled", false).apply()
        assertEquals(TerminalGlass.OFF, StartupThemeResolver.readTerminalGlass(context))
        prefs.edit().putBoolean("flutter.liquid_glass_enabled", true)
            .putString("flutter.liquid_glass_quality", "ultra").apply()
        assertEquals(TerminalGlass.ULTRA, StartupThemeResolver.readTerminalGlass(context))
    }

    @Test
    fun `all supported locales present Anna in the launcher and app labels`() {
        val context = RuntimeEnvironment.getApplication()
        for (tag in listOf("zh-CN", "en-US", "pt-BR", "ar")) {
            val config = Configuration(context.resources.configuration)
            config.setLocale(Locale.forLanguageTag(tag))
            val localized = context.createConfigurationContext(config)
            for (name in listOf(R.string.omni_app_name, R.string.launcher_app_name, R.string.app_name)) {
                assertEquals(tag, "Anna", localized.getString(name))
            }
        }
    }

    @Test
    fun `manifest cold start and saved Flutter theme resolve all six splash assets`() {
        val context = RuntimeEnvironment.getApplication()
        val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val day = context.withNightMode(Configuration.UI_MODE_NIGHT_NO)
        val night = context.withNightMode(Configuration.UI_MODE_NIGHT_YES)

        for (variant in AppIconVariant.entries) {
            val component = ComponentName(context, variant.launcherActivity)
            val activity = context.packageManager.getActivityInfo(component, PackageManager.MATCH_DISABLED_COMPONENTS)
            assertTrue(activity.exported)
            assertEquals(variant.defaultEnabledInManifest, activity.enabled)
            assertEquals(variant.mipmapRes, activity.icon)
            val icon = context.getDrawable(activity.icon) as AdaptiveIconDrawable
            val portrait = (icon.foreground as InsetDrawable).drawable
            assertTrue(variant.storageValue, portrait != null && portrait.intrinsicWidth == 432)
            assertEquals(portrait?.intrinsicWidth, portrait?.intrinsicHeight)
            assertSplash(day.resources, activity.theme, variant, dark = false)
            assertSplash(night.resources, activity.theme, variant, dark = true)

            AppIconManager.applyVariant(context, variant)
            prefs.edit().putString("flutter.theme_option", "system").apply()
            assertSplash(day.resources, StartupThemeResolver.resolveSplashTheme(day), variant, dark = false)
            assertSplash(night.resources, StartupThemeResolver.resolveSplashTheme(night), variant, dark = true)
            prefs.edit().putString("flutter.theme_option", "light").apply()
            assertSplash(night.resources, StartupThemeResolver.resolveSplashTheme(night), variant, dark = false)
            prefs.edit().putString("flutter.theme_option", "dark").apply()
            assertSplash(day.resources, StartupThemeResolver.resolveSplashTheme(day), variant, dark = true)
        }
    }

    private fun Context.withNightMode(nightMode: Int): Context {
        val config = Configuration(resources.configuration)
        config.uiMode = (config.uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or nightMode
        return createConfigurationContext(config)
    }

    private fun assertSplash(resources: Resources, themeId: Int, variant: AppIconVariant, dark: Boolean) {
        val variantSuffix = if (variant == AppIconVariant.INK) "" else "_${variant.storageValue}"
        val themeSuffix = if (dark) "_dark" else ""
        val theme = resources.newTheme().apply { applyStyle(themeId, true) }
        val value = TypedValue()
        assertTrue(theme.resolveAttribute(android.R.attr.windowBackground, value, true))
        assertEquals("splash_background$variantSuffix$themeSuffix", resources.getResourceEntryName(value.resourceId))

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            assertTrue(theme.resolveAttribute(android.R.attr.windowSplashScreenAnimatedIcon, value, true))
            assertEquals("ic_launcher$variantSuffix", resources.getResourceEntryName(value.resourceId))
        }
    }
}

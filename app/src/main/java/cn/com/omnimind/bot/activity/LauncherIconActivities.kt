package cn.com.omnimind.bot.activity

/**
 * Concrete launcher activity subclasses for alternate app icon variants.
 *
 * Each subclass is declared in AndroidManifest.xml with its own adaptive icon
 * and Android 12+ splash screen theme so cold starts display the matching
 * portrait before application code runs.
 */
class LauncherCobaltActivity : LauncherActivity()

class LauncherCamelliaActivity : LauncherActivity()

class LauncherPaperActivity : LauncherActivity()

class LauncherMintActivity : LauncherActivity()

class LauncherOrbitActivity : LauncherActivity()

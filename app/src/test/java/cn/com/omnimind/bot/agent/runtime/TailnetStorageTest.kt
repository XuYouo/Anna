package cn.com.omnimind.bot.agent.runtime

import android.app.Application
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import java.io.File

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, manifest = Config.NONE)
class TailnetStorageTest {
    @Test
    fun `tailnet state dir lives under noBackupFilesDir`() {
        val app: Application = RuntimeEnvironment.getApplication()
        val stateDir = TailnetConnectionManager.tailnetStateDir(app)
        assertEquals(app.noBackupFilesDir, stateDir.parentFile)
        assertEquals(TAILNET_STATE_DIR_NAME, stateDir.name)
    }

    @Test
    fun `bridge prefs are excluded from every backup rule section`() {
        val backup = File("src/main/res/xml/backup_rules.xml").readText()
        assertTrue(backup.contains("""path="codex_remote_bridge_config.xml""""))
        val extraction = File("src/main/res/xml/data_extraction_rules.xml").readText()
        val cloud = extraction.substringAfter("<cloud-backup>").substringBefore("</cloud-backup>")
        val transfer = extraction.substringAfter("<device-transfer>").substringBefore("</device-transfer>")
        assertTrue(cloud.contains("""path="codex_remote_bridge_config.xml""""))
        assertTrue(transfer.contains("""path="codex_remote_bridge_config.xml""""))
    }
}

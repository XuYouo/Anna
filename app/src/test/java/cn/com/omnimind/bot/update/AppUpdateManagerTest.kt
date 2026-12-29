package cn.com.omnimind.bot.update

import android.app.Application
import org.robolectric.RuntimeEnvironment
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.json.JSONArray
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, manifest = Config.NONE)
class AppUpdateManagerTest {
    @Test
    fun normalizeVersionStripsLeadingV() {
        assertEquals("0.0.1", AppUpdateManager.normalizeVersion("v0.0.1"))
        assertEquals("1.2.3", AppUpdateManager.normalizeVersion("V1.2.3"))
        assertEquals("1.2.3", AppUpdateManager.normalizeVersion("v1.2.3+7"))
    }

    @Test
    fun compareVersionsUsesSemanticOrdering() {
        assertEquals(1, AppUpdateManager.compareVersions("0.0.2", "0.0.1"))
        assertEquals(0, AppUpdateManager.compareVersions("v1.2.0", "1.2"))
        assertEquals(-1, AppUpdateManager.compareVersions("1.9.9", "2.0.0"))
        assertEquals(1, AppUpdateManager.compareVersions("1.6.1.2", "1.6.1"))
        assertEquals(-1, AppUpdateManager.compareVersions("1.6.1-beta.1", "1.6.1"))
        assertEquals(1, AppUpdateManager.compareVersions("0.7.0.9.2", "0.7.0.9.1"))
    }

    @Test
    fun classifyReleaseTrackSeparatesStableAndBeta() {
        assertEquals(ReleaseTrack.STABLE, AppUpdateManager.classifyReleaseTrack("1.6.1"))
        assertEquals(ReleaseTrack.BETA, AppUpdateManager.classifyReleaseTrack("1.6.1.2"))
        assertEquals(ReleaseTrack.BETA, AppUpdateManager.classifyReleaseTrack("0.7.0.9.1"))
        assertEquals(ReleaseTrack.BETA, AppUpdateManager.classifyReleaseTrack("1.6.1-beta.1"))
        assertEquals(
            ReleaseTrack.BETA,
            AppUpdateManager.classifyReleaseTrack("1.6.1", prerelease = true)
        )
        assertEquals(ReleaseTrack.UNSUPPORTED, AppUpdateManager.classifyReleaseTrack("1"))
        assertEquals(
            ReleaseTrack.UNSUPPORTED,
            AppUpdateManager.classifyReleaseTrack("omniflow-gui-runtime-v2.1.8", prerelease = true)
        )
    }

    @Test
    fun selectLatestReleaseHonorsBetaOptIn() {
        val stable = ReleaseCandidate(
            version = "1.6.2",
            track = ReleaseTrack.STABLE,
            publishedAt = 1L,
            releaseUrl = "https://example.com/stable",
            releaseNotes = "",
            assets = emptyList()
        )
        val beta = ReleaseCandidate(
            version = "1.6.2.3",
            track = ReleaseTrack.BETA,
            publishedAt = 2L,
            releaseUrl = "https://example.com/beta",
            releaseNotes = "",
            assets = emptyList()
        )

        assertEquals(
            "1.6.2",
            AppUpdateManager.selectLatestRelease(listOf(stable, beta), includeBeta = false)?.version
        )
        assertEquals(
            "1.6.2.3",
            AppUpdateManager.selectLatestRelease(listOf(stable, beta), includeBeta = true)?.version
        )
    }

    @Test
    fun parseGithubReleasesSkipsDraftsAndParsesMetadata() {
        val json = JSONArray(
            """
            [
              {
                "tag_name": "v1.2.3",
                "draft": true,
                "prerelease": false,
                "html_url": "https://github.com/XuYouo/Anna/releases/tag/v1.2.3"
              },
              {
                "tag_name": "v1.2.2",
                "draft": false,
                "prerelease": false,
                "published_at": "2026-12-01T12:00:00Z",
                "html_url": "https://github.com/XuYouo/Anna/releases/tag/v1.2.2",
                "body": "stable notes",
                "assets": [
                  {"name": "Anna-v1.2.2-standard.apk", "browser_download_url": "https://github.com/XuYouo/Anna/releases/download/v1.2.2/Anna-v1.2.2-standard.apk"}
                ]
              },
              {
                "tag_name": "v1.2.1",
                "draft": false,
                "prerelease": false,
                "created_at": "2026-11-01T00:00:00Z",
                "assets": []
              }
            ]
            """.trimIndent()
        )
        val releases = AppUpdateManager.parseGithubReleases(json, "XuYouo/Anna")
        assertEquals(listOf("1.2.2", "1.2.1"), releases.map { it.version })
        assertEquals("stable notes", releases[0].releaseNotes)
        assertTrue(releases[0].publishedAt > 0L)
        assertTrue(releases[1].publishedAt > 0L)
        assertEquals(ReleaseTrack.STABLE, releases[0].track)
    }

    @Test
    fun parseGithubUpdateStateIgnoresNonVersionAndNoApkReleasesWhenApkReleaseExists() {
        val json = JSONArray(
            """
            [
              {
                "tag_name": "component-runtime-v9.9.9",
                "draft": false,
                "prerelease": true,
                "assets": [{"name": "runtime.zip", "browser_download_url": "https://github.com/XuYouo/Anna/releases/download/component-runtime-v9.9.9/runtime.zip"}]
              },
              {
                "tag_name": "v2.0.0",
                "draft": false,
                "prerelease": false,
                "assets": []
              },
              {
                "tag_name": "v1.5.0",
                "draft": false,
                "prerelease": false,
                "html_url": "https://github.com/XuYouo/Anna/releases/tag/v1.5.0",
                "assets": [{"name": "Anna-v1.5.0-standard.apk", "browser_download_url": "https://github.com/XuYouo/Anna/releases/download/v1.5.0/Anna-v1.5.0-standard.apk"}]
              }
            ]
            """.trimIndent()
        )
        val state = AppUpdateManager.parseGithubUpdateState(
            payload = json,
            githubRepo = "XuYouo/Anna",
            currentVersion = "1.0.0",
            includeBeta = true,
        )
        assertEquals("1.5.0", state.latestVersion)
        assertTrue(state.hasUpdate)
        assertEquals("Anna-v1.5.0-standard.apk", state.apkName)
    }

    @Test
    fun githubApkAssetFallbackUrlUsesTagAndAssetName() {
        val json = JSONArray(
            """
            [
              {
                "tag_name": "v1.2.3+7",
                "prerelease": true,
                "assets": [{"name": "Anna v1.2.3.apk"}]
              }
            ]
            """.trimIndent()
        )
        val state = AppUpdateManager.parseGithubUpdateState(
            payload = json,
            githubRepo = "XuYouo/Anna",
            currentVersion = "1.0.0",
            includeBeta = true,
        )
        assertEquals("1.2.3", state.latestVersion)
        assertTrue(state.hasUpdate)
        assertEquals(
            "https://github.com/XuYouo/Anna/releases/download/v1.2.3%2B7/Anna%20v1.2.3.apk",
            state.apkDownloadUrl
        )
    }

    @Test
    fun selectPreferredApkAssetPrefersEditionAndKnownPrefixes() {
        val assets = listOf(
            ReleaseAsset("other.apk", "https://example.com/other.apk"),
            ReleaseAsset("Anna-v0.4.0.apk", "https://example.com/Anna-v0.4.0.apk"),
        )
        assertEquals("Anna-v0.4.0.apk", AppUpdateManager.selectPreferredApkAsset(assets)?.name)

        val openOmni = listOf(
            ReleaseAsset("random.apk", "https://example.com/random.apk"),
            ReleaseAsset("OpenOmniBot-v0.4.0.apk", "https://example.com/OpenOmniBot-v0.4.0.apk"),
        )
        assertEquals("OpenOmniBot-v0.4.0.apk", AppUpdateManager.selectPreferredApkAsset(openOmni)?.name)

        val edition = listOf(
            ReleaseAsset("OpenOmniBot-v0.4.0-standard.apk", "https://example.com/std.apk"),
            ReleaseAsset("OpenOmniBot-v0.4.0-enterprise.apk", "https://example.com/ent.apk"),
        )
        assertEquals("OpenOmniBot-v0.4.0-standard.apk", AppUpdateManager.selectPreferredApkAsset(edition)?.name)
        assertNull(
            AppUpdateManager.selectPreferredApkAsset(
                listOf(ReleaseAsset("OpenOmniBot-v0.4.0-enterprise.apk", "https://example.com/ent.apk")),
                "standard"
            )
        )
        assertNull(AppUpdateManager.selectPreferredApkAsset(emptyList()))
        assertEquals("other.apk", AppUpdateManager.selectPreferredApkAsset(listOf(assets.first()))?.name)
    }

    @Test
    fun appUpdateStateMapExposesOnlyReleaseFields() {
        val state = AppUpdateState(
            currentVersion = "1.0.0",
            latestVersion = "1.0.1",
            hasUpdate = true,
            checkedAt = 10L,
            publishedAt = 5L,
            releaseUrl = "https://github.com/XuYouo/Anna/releases/tag/v1.0.1",
            releaseNotes = "notes",
            apkName = "Anna-v1.0.1.apk",
            apkDownloadUrl = "https://example.com/a.apk",
        )
        assertEquals(
            setOf(
                "currentVersion", "latestVersion", "hasUpdate", "checkedAt", "publishedAt",
                "releaseUrl", "releaseNotes", "apkName", "apkDownloadUrl",
            ),
            state.toMap().keys,
        )
    }

    @Test
    fun checkNowFetchesGithubReleasesWithoutTelemetryAndCachesResult() = runBlocking {
        MockWebServer().use { server ->
            val releaseJson = """
                [
                  {
                    "tag_name": "v99.1.0.1",
                    "draft": false,
                    "prerelease": true,
                    "published_at": "2026-12-20T00:00:00Z",
                    "html_url": "https://github.com/XuYouo/Anna/releases/tag/v99.1.0.1",
                    "body": "beta",
                    "assets": [{"name": "Anna-v99.1.0.1.apk", "browser_download_url": "https://github.com/XuYouo/Anna/releases/download/v99.1.0.1/Anna-v99.1.0.1.apk"}]
                  },
                  {
                    "tag_name": "v99.0.0",
                    "draft": false,
                    "prerelease": false,
                    "published_at": "2026-12-19T00:00:00Z",
                    "html_url": "https://github.com/XuYouo/Anna/releases/tag/v99.0.0",
                    "body": "stable",
                    "assets": [{"name": "Anna-v99.0.0-standard.apk", "browser_download_url": "https://github.com/XuYouo/Anna/releases/download/v99.0.0/Anna-v99.0.0-standard.apk"}]
                  },
                  {
                    "tag_name": "v99.2.0",
                    "draft": true,
                    "prerelease": false,
                    "html_url": "https://github.com/XuYouo/Anna/releases/tag/v99.2.0"
                  }
                ]
            """.trimIndent()
            server.enqueue(MockResponse().setResponseCode(200).setBody(releaseJson))
            server.start()
            val context = RuntimeEnvironment.getApplication()
            context.getSharedPreferences("app_update_state", 0).edit().clear().commit()
            AppUpdateManager.setBetaOptIn(context, false)

            val state = AppUpdateManager.checkNow(
                context = context,
                force = true,
                githubRepo = "XuYouo/Anna",
                apiBaseUrl = server.url("/").toString(),
            )
            assertEquals("99.0.0", state.latestVersion)
            assertEquals("Anna-v99.0.0-standard.apk", state.apkName)
            assertTrue(state.hasUpdate)

            val recorded = server.takeRequest()
            assertEquals("/repos/XuYouo/Anna/releases?per_page=30", recorded.path)
            assertEquals("/repos/XuYouo/Anna/releases", recorded.requestUrl?.encodedPath)
            assertEquals("30", recorded.requestUrl?.queryParameter("per_page"))
            assertEquals(1, recorded.requestUrl?.queryParameterNames?.size)
            assertEquals("application/vnd.github+json", recorded.getHeader("Accept"))
            assertEquals("2022-11-28", recorded.getHeader("X-GitHub-Api-Version"))
            assertEquals("OpenOmniBot-App", recorded.getHeader("User-Agent"))

            val cached = AppUpdateManager.checkNow(
                context = context,
                force = false,
                githubRepo = "XuYouo/Anna",
                apiBaseUrl = server.url("/").toString(),
            )
            assertEquals(state.latestVersion, cached.latestVersion)
            assertEquals(1, server.requestCount)
            assertFalse(AppUpdateManager.isBetaOptIn(context))
        }
    }
}

package cn.com.omnimind.bot.update

import android.content.Context
import androidx.annotation.VisibleForTesting
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import cn.com.omnimind.baselib.service.DeviceInfoService
import cn.com.omnimind.baselib.util.OmniLog
import cn.com.omnimind.bot.BuildConfig
import cn.com.omnimind.bot.manager.ExternalApkInstallResult
import cn.com.omnimind.bot.manager.ExternalApkInstaller
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.URLEncoder
import java.nio.charset.StandardCharsets
import java.time.Instant
import java.util.Locale
import java.util.concurrent.TimeUnit

data class AppUpdateState(
    val currentVersion: String,
    val latestVersion: String,
    val hasUpdate: Boolean,
    val checkedAt: Long,
    val publishedAt: Long,
    val releaseUrl: String,
    val releaseNotes: String,
    val apkName: String,
    val apkDownloadUrl: String,
) {
    fun toMap(): Map<String, Any> = mapOf(
        "currentVersion" to currentVersion,
        "latestVersion" to latestVersion,
        "hasUpdate" to hasUpdate,
        "checkedAt" to checkedAt,
        "publishedAt" to publishedAt,
        "releaseUrl" to releaseUrl,
        "releaseNotes" to releaseNotes,
        "apkName" to apkName,
        "apkDownloadUrl" to apkDownloadUrl,
    )
}

@VisibleForTesting
internal data class ReleaseAsset(
    val name: String,
    val downloadUrl: String
)

@VisibleForTesting
internal enum class ReleaseTrack {
    STABLE,
    BETA,
    UNSUPPORTED
}

@VisibleForTesting
internal data class ReleaseCandidate(
    val version: String,
    val track: ReleaseTrack,
    val publishedAt: Long,
    val releaseUrl: String,
    val releaseNotes: String,
    val assets: List<ReleaseAsset>,
    val tag: String = "",
)

object AppUpdateManager {
    private const val TAG = "AppUpdateManager"
    private const val PREFS_NAME = "app_update_state"
    private const val KEY_BETA_OPT_IN = "beta_opt_in"
    private const val KEY_LATEST_VERSION = "latest_version"
    private const val KEY_HAS_UPDATE = "has_update"
    private const val KEY_CHECKED_AT = "checked_at"
    private const val KEY_PUBLISHED_AT = "published_at"
    private const val KEY_RELEASE_URL = "release_url"
    private const val KEY_RELEASE_NOTES = "release_notes"
    private const val KEY_APK_NAME = "apk_name"
    private const val KEY_APK_DOWNLOAD_URL = "apk_download_url"

    private const val GITHUB_API_BASE_URL = "https://api.github.com"
    private const val WORK_NAME = "app_update_periodic_check"
    private const val PERIODIC_CHECK_HOURS = 12L
    private const val SILENT_CHECK_INTERVAL_MS = 6 * 60 * 60 * 1000L
    private const val USER_AGENT = "OpenOmniBot-App"
    private const val EDITION_STANDARD = "standard"
    private val editionApkNamePattern =
        Regex("^(openomnibot|anna)-.+-[a-z0-9_]+\\.apk$", RegexOption.IGNORE_CASE)

    private val client: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(20, TimeUnit.SECONDS)
            .readTimeout(20, TimeUnit.SECONDS)
            .writeTimeout(20, TimeUnit.SECONDS)
            .build()
    }

    fun schedulePeriodicChecks(context: Context) {
        val constraints = Constraints.Builder()
            .setRequiredNetworkType(NetworkType.CONNECTED)
            .build()

        val request = PeriodicWorkRequestBuilder<AppUpdateWorker>(
            PERIODIC_CHECK_HOURS,
            TimeUnit.HOURS
        )
            .setConstraints(constraints)
            .build()

        WorkManager.getInstance(context.applicationContext)
            .enqueueUniquePeriodicWork(
                WORK_NAME,
                ExistingPeriodicWorkPolicy.KEEP,
                request
            )
    }

    fun requestSilentCheckIfDue(context: Context) {
        schedulePeriodicChecks(context)
        CoroutineScope(Dispatchers.IO).launch {
            runCatching {
                checkNow(context.applicationContext, force = false)
            }.onFailure {
                OmniLog.w(TAG, "Silent app update check failed: ${it.message}")
            }
        }
    }

    fun getCachedStatus(context: Context): AppUpdateState {
        val appContext = context.applicationContext
        return readState(
            context = appContext,
            currentVersion = currentVersion(appContext),
            includeBeta = isBetaOptIn(appContext)
        )
    }

    fun isBetaOptIn(context: Context): Boolean {
        return context.applicationContext
            .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getBoolean(KEY_BETA_OPT_IN, false)
    }

    fun setBetaOptIn(context: Context, enabled: Boolean): Boolean {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val changed = prefs.getBoolean(KEY_BETA_OPT_IN, false) != enabled
        prefs.edit().apply {
            putBoolean(KEY_BETA_OPT_IN, enabled)
            if (changed) {
                putLong(KEY_CHECKED_AT, 0L)
            }
        }.apply()
        return enabled
    }

    suspend fun checkNow(context: Context, force: Boolean): AppUpdateState {
        return checkNow(
            context = context,
            force = force,
            githubRepo = BuildConfig.GITHUB_UPDATE_REPO,
            apiBaseUrl = GITHUB_API_BASE_URL,
        )
    }

    @VisibleForTesting
    internal suspend fun checkNow(
        context: Context,
        force: Boolean,
        githubRepo: String,
        apiBaseUrl: String,
    ): AppUpdateState {
        val appContext = context.applicationContext
        val now = System.currentTimeMillis()
        val currentVersion = currentVersion(appContext)
        val includeBeta = isBetaOptIn(appContext)
        val cached = readState(appContext, currentVersion, includeBeta)
        if (!force && now - cached.checkedAt < SILENT_CHECK_INTERVAL_MS) {
            return cached
        }

        val fetched = fetchLatestReleaseState(
            currentVersion = currentVersion,
            includeBeta = includeBeta,
            githubRepo = githubRepo,
            apiBaseUrl = apiBaseUrl,
        ).copy(checkedAt = now)
        saveState(appContext, fetched)
        return fetched
    }

    suspend fun installLatestApk(context: Context): ExternalApkInstallResult {
        val installState = resolveInstallState(context)
        if (!installState.hasUpdate || installState.apkDownloadUrl.isBlank()) {
            return ExternalApkInstallResult(
                success = false,
                status = ExternalApkInstaller.STATUS_INSTALL_FAILED,
                message = context.getString(cn.com.omnimind.bot.R.string.update_no_version_available)
            )
        }

        val safeFileName = installState.apkName.ifBlank {
            "OpenOmniBot-v${installState.latestVersion}.apk"
        }
        return ExternalApkInstaller.downloadAndInstall(
            context = context,
            downloadUrl = installState.apkDownloadUrl,
            apkFileName = safeFileName,
            displayName = "OpenOmniBot"
        )
    }

    @VisibleForTesting
    internal fun normalizeVersion(raw: String?): String {
        return raw
            ?.trim()
            ?.removePrefix("v")
            ?.removePrefix("V")
            ?.substringBefore('+')
            ?.trim()
            .orEmpty()
    }

    @VisibleForTesting
    internal fun compareVersions(leftRaw: String?, rightRaw: String?): Int {
        val left = normalizeVersion(leftRaw)
        val right = normalizeVersion(rightRaw)
        if (left == right) return 0

        val leftBase = left.substringBefore('-')
        val rightBase = right.substringBefore('-')
        val leftPre = left.substringAfter('-', missingDelimiterValue = "")
        val rightPre = right.substringAfter('-', missingDelimiterValue = "")

        val leftParts = parseNumericVersionParts(leftBase)
        val rightParts = parseNumericVersionParts(rightBase)
        if (leftParts != null && rightParts != null) {
            val maxLength = maxOf(leftParts.size, rightParts.size)
            for (index in 0 until maxLength) {
                val leftValue = leftParts.getOrElse(index) { 0 }
                val rightValue = rightParts.getOrElse(index) { 0 }
                if (leftValue != rightValue) {
                    return leftValue.compareTo(rightValue)
                }
            }
            return when {
                leftPre.isEmpty() && rightPre.isEmpty() -> 0
                leftPre.isEmpty() -> 1
                rightPre.isEmpty() -> -1
                else -> leftPre.compareTo(rightPre)
            }
        }

        return left.compareTo(right)
    }

    @VisibleForTesting
    internal fun versionSegmentCount(raw: String?): Int {
        val normalized = normalizeVersion(raw)
        if (normalized.isBlank()) return 0
        val parts = normalized.split('.')
        if (parts.any { part -> part.isBlank() || part.any { !it.isDigit() } }) {
            return 0
        }
        return parts.size
    }

    @VisibleForTesting
    internal fun classifyReleaseTrack(rawVersion: String?, prerelease: Boolean = false): ReleaseTrack {
        val normalized = normalizeVersion(rawVersion)
        val baseVersion = normalized.substringBefore('-')
        val segments = versionSegmentCount(baseVersion)
        if (segments < 3) {
            return ReleaseTrack.UNSUPPORTED
        }
        if (prerelease || normalized.contains('-')) {
            return ReleaseTrack.BETA
        }
        return when (segments) {
            3 -> ReleaseTrack.STABLE
            else -> ReleaseTrack.BETA
        }
    }

    @VisibleForTesting
    internal fun selectLatestRelease(
        candidates: List<ReleaseCandidate>,
        includeBeta: Boolean
    ): ReleaseCandidate? {
        var selected: ReleaseCandidate? = null
        for (candidate in candidates) {
            if (!shouldIncludeTrack(candidate.track, includeBeta)) continue
            val currentSelected = selected
            if (
                currentSelected == null ||
                compareVersions(candidate.version, currentSelected.version) > 0 ||
                (
                    compareVersions(candidate.version, currentSelected.version) == 0 &&
                        candidate.publishedAt > currentSelected.publishedAt
                    )
            ) {
                selected = candidate
            }
        }
        return selected
    }

    @VisibleForTesting
    internal fun selectPreferredApkAsset(
        assets: List<ReleaseAsset>,
        edition: String = BuildConfig.APP_EDITION,
    ): ReleaseAsset? {
        val apkAssets = assets.filter { it.name.lowercase(Locale.ROOT).endsWith(".apk") }
        if (apkAssets.isEmpty()) return null

        val normalizedEdition = normalizeEdition(edition)
        val editionAsset = apkAssets.firstOrNull {
            it.name.lowercase(Locale.ROOT).endsWith("-$normalizedEdition.apk")
        }
        if (editionAsset != null) return editionAsset

        if (apkAssets.any { isKnownEditionApkAsset(it.name) }) {
            return null
        }

        apkAssets.firstOrNull {
            it.name.startsWith("OpenOmniBot-v", ignoreCase = true)
        }?.let { return it }
        apkAssets.firstOrNull {
            it.name.startsWith("Anna-v", ignoreCase = true)
        }?.let { return it }
        return apkAssets.firstOrNull()
    }

    private suspend fun resolveInstallState(context: Context): AppUpdateState {
        val cached = getCachedStatus(context)
        if (cached.hasUpdate && cached.apkDownloadUrl.isNotBlank()) {
            return cached
        }
        return checkNow(context, force = true)
    }

    private fun readState(context: Context, currentVersion: String, includeBeta: Boolean): AppUpdateState {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val storedState = AppUpdateState(
            currentVersion = currentVersion,
            latestVersion = prefs.getString(KEY_LATEST_VERSION, currentVersion).orEmpty().ifBlank {
                currentVersion
            },
            hasUpdate = prefs.getBoolean(KEY_HAS_UPDATE, false),
            checkedAt = prefs.getLong(KEY_CHECKED_AT, 0L),
            publishedAt = prefs.getLong(KEY_PUBLISHED_AT, 0L),
            releaseUrl = prefs.getString(KEY_RELEASE_URL, "").orEmpty(),
            releaseNotes = prefs.getString(KEY_RELEASE_NOTES, "").orEmpty(),
            apkName = prefs.getString(KEY_APK_NAME, "").orEmpty(),
            apkDownloadUrl = prefs.getString(KEY_APK_DOWNLOAD_URL, "").orEmpty(),
        )
        if (!shouldIncludeTrack(classifyReleaseTrack(storedState.latestVersion), includeBeta)) {
            return clearReleaseState(storedState)
        }
        return storedState.copy(
            hasUpdate = storedState.hasUpdate &&
                compareVersions(storedState.latestVersion, currentVersion) > 0
        )
    }

    private fun saveState(context: Context, state: AppUpdateState) {
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_LATEST_VERSION, state.latestVersion)
            .putBoolean(KEY_HAS_UPDATE, state.hasUpdate)
            .putLong(KEY_CHECKED_AT, state.checkedAt)
            .putLong(KEY_PUBLISHED_AT, state.publishedAt)
            .putString(KEY_RELEASE_URL, state.releaseUrl)
            .putString(KEY_RELEASE_NOTES, state.releaseNotes)
            .putString(KEY_APK_NAME, state.apkName)
            .putString(KEY_APK_DOWNLOAD_URL, state.apkDownloadUrl)
            .apply()
    }

    private fun currentVersion(context: Context): String {
        return DeviceInfoService.getAppVersion(context)["versionName"]?.toString()
            ?.trim()
            ?.ifBlank { "0.0.0" }
            ?: "0.0.0"
    }

    @VisibleForTesting
    internal fun fetchLatestReleaseState(
        currentVersion: String,
        includeBeta: Boolean,
        githubRepo: String = BuildConfig.GITHUB_UPDATE_REPO,
        apiBaseUrl: String = GITHUB_API_BASE_URL,
        edition: String = BuildConfig.APP_EDITION,
        checkedAt: Long = System.currentTimeMillis(),
    ): AppUpdateState {
        val baseUrl = apiBaseUrl.trim().trimEnd('/').toHttpUrlOrNull()
            ?: throw IOException("Invalid GitHub API base URL")
        val repoSegments = githubRepo.trim().trim('/').split('/').filter { it.isNotBlank() }
        if (repoSegments.size != 2) {
            throw IOException("Invalid GitHub repository: $githubRepo")
        }
        val releasesUrl = baseUrl.newBuilder()
            .addPathSegment("repos")
            .addPathSegment(repoSegments[0])
            .addPathSegment(repoSegments[1])
            .addPathSegment("releases")
            .addQueryParameter("per_page", "30")
            .build()

        val request = Request.Builder()
            .url(releasesUrl)
            .addHeader("Accept", "application/vnd.github+json")
            .addHeader("X-GitHub-Api-Version", "2022-11-28")
            .addHeader("User-Agent", USER_AGENT)
            .get()
            .build()

        client.newCall(request).execute().use { response ->
            if (!response.isSuccessful) {
                throw IOException("GitHub releases request failed with code ${response.code}")
            }
            val body = response.body?.string().orEmpty()
            if (body.isBlank()) {
                throw IOException("GitHub releases response body is empty")
            }
            return parseGithubUpdateState(
                payload = JSONArray(body),
                githubRepo = githubRepo,
                currentVersion = currentVersion,
                includeBeta = includeBeta,
                edition = edition,
                checkedAt = checkedAt,
            )
        }
    }

    @VisibleForTesting
    internal fun parseGithubUpdateState(
        payload: JSONArray,
        githubRepo: String = BuildConfig.GITHUB_UPDATE_REPO,
        currentVersion: String,
        includeBeta: Boolean,
        edition: String = BuildConfig.APP_EDITION,
        checkedAt: Long = System.currentTimeMillis(),
    ): AppUpdateState {
        val candidates = parseGithubReleases(payload, githubRepo)
        val installableCandidates = candidates.filter {
            selectPreferredApkAsset(it.assets, edition) != null
        }
        val release = selectLatestRelease(
            installableCandidates.ifEmpty { candidates },
            includeBeta,
        ) ?: return emptyState(currentVersion, checkedAt = checkedAt)
        val preferredAsset = selectPreferredApkAsset(release.assets, edition)
        val version = release.version
        val downloadUrl = preferredAsset?.let { asset ->
            asset.downloadUrl.ifBlank {
                githubReleaseAssetUrl(githubRepo, release.tag, asset.name)
            }
        }.orEmpty()
        val hasInstallableUpdate = preferredAsset != null &&
            compareVersions(version, currentVersion) > 0

        return AppUpdateState(
            currentVersion = currentVersion,
            latestVersion = version,
            hasUpdate = hasInstallableUpdate,
            checkedAt = checkedAt,
            publishedAt = release.publishedAt,
            releaseUrl = release.releaseUrl,
            releaseNotes = release.releaseNotes,
            apkName = preferredAsset?.name.orEmpty(),
            apkDownloadUrl = downloadUrl,
        )
    }

    @VisibleForTesting
    internal fun parseGithubReleases(
        payload: JSONArray,
        githubRepo: String = BuildConfig.GITHUB_UPDATE_REPO,
    ): List<ReleaseCandidate> {
        val candidates = mutableListOf<ReleaseCandidate>()
        for (index in 0 until payload.length()) {
            val item = payload.optJSONObject(index) ?: continue
            if (item.optBoolean("draft", false)) continue
            val tag = firstString(item, "tag_name")
            val version = normalizeVersion(tag)
            if (version.isBlank()) continue
            val prerelease = item.optBoolean("prerelease", false)
            candidates += ReleaseCandidate(
                version = version,
                track = classifyReleaseTrack(version, prerelease = prerelease),
                publishedAt = parseTimestampToMillis(
                    firstValue(item, "published_at", "created_at")
                ),
                releaseUrl = firstString(item, "html_url"),
                releaseNotes = firstString(item, "body"),
                assets = parseGithubAssets(item.optJSONArray("assets"), githubRepo, tag),
                tag = tag,
            )
        }
        return candidates
    }

    private fun parseGithubAssets(
        array: JSONArray?,
        githubRepo: String,
        tag: String,
    ): List<ReleaseAsset> {
        if (array == null) return emptyList()
        val assets = mutableListOf<ReleaseAsset>()
        for (index in 0 until array.length()) {
            val raw = array.optJSONObject(index) ?: continue
            val name = firstString(raw, "name")
            if (name.isBlank()) continue
            val browserUrl = firstString(raw, "browser_download_url")
            val downloadUrl = browserUrl.ifBlank {
                githubReleaseAssetUrl(githubRepo, tag, name)
            }
            assets += ReleaseAsset(name = name, downloadUrl = downloadUrl)
        }
        return assets
    }

    @VisibleForTesting
    internal fun githubReleaseAssetUrl(
        githubRepo: String,
        tag: String,
        assetName: String,
    ): String {
        return "https://github.com/$githubRepo/releases/download/" +
            "${encodePathSegment(tag)}/${encodePathSegment(assetName)}"
    }

    private fun firstString(raw: JSONObject, vararg keys: String): String {
        return firstValue(raw, *keys)?.toString()?.trim().orEmpty().takeIf {
            it != "null"
        }.orEmpty()
    }

    private fun firstValue(raw: JSONObject, vararg keys: String): Any? {
        for (key in keys) {
            if (!raw.has(key)) continue
            val value = raw.opt(key)
            if (value == null || value == JSONObject.NULL) continue
            if (value is String && value.isBlank()) continue
            return value
        }
        return null
    }

    private fun parseTimestampToMillis(raw: Any?): Long {
        return when (raw) {
            is Number -> normalizeTimestampNumber(raw.toLong())
            is String -> {
                val trimmed = raw.trim()
                if (trimmed.isBlank()) {
                    0L
                } else {
                    trimmed.toLongOrNull()?.let { normalizeTimestampNumber(it) }
                        ?: runCatching { Instant.parse(trimmed).toEpochMilli() }.getOrDefault(0L)
                }
            }
            else -> 0L
        }
    }

    private fun normalizeTimestampNumber(value: Long): Long {
        if (value <= 0L) return 0L
        return if (value < 10_000_000_000L) value * 1000L else value
    }

    private fun normalizeEdition(raw: String?): String {
        return EDITION_STANDARD
    }

    private fun isKnownEditionApkAsset(name: String): Boolean {
        if (name.endsWith("-beta.apk", ignoreCase = true)) return false
        return editionApkNamePattern.matches(name)
    }

    private fun encodePathSegment(raw: String): String {
        return URLEncoder.encode(raw, StandardCharsets.UTF_8.toString())
            .replace("+", "%20")
    }

    private fun emptyState(currentVersion: String, checkedAt: Long = 0L): AppUpdateState {
        return AppUpdateState(
            currentVersion = currentVersion,
            latestVersion = currentVersion,
            hasUpdate = false,
            checkedAt = checkedAt,
            publishedAt = 0L,
            releaseUrl = "",
            releaseNotes = "",
            apkName = "",
            apkDownloadUrl = ""
        )
    }

    private fun clearReleaseState(state: AppUpdateState): AppUpdateState = state.copy(
        latestVersion = state.currentVersion,
        hasUpdate = false,
        publishedAt = 0L,
        releaseUrl = "",
        releaseNotes = "",
        apkName = "",
        apkDownloadUrl = "",
    )

    private fun parseNumericVersionParts(raw: String): List<Int>? {
        if (raw.isBlank()) return null
        val parts = raw.split('.')
        if (parts.any { part -> part.isBlank() || part.any { !it.isDigit() } }) {
            return null
        }
        return parts.map { it.toInt() }
    }

    @VisibleForTesting
    internal fun shouldIncludeTrack(track: ReleaseTrack, includeBeta: Boolean): Boolean {
        return when (track) {
            ReleaseTrack.STABLE -> true
            ReleaseTrack.BETA -> includeBeta
            ReleaseTrack.UNSUPPORTED -> false
        }
    }
}

class AppUpdateWorker(
    appContext: Context,
    workerParams: androidx.work.WorkerParameters
) : CoroutineWorker(appContext, workerParams) {
    override suspend fun doWork(): androidx.work.ListenableWorker.Result {
        return runCatching {
            AppUpdateManager.checkNow(applicationContext, force = false)
            androidx.work.ListenableWorker.Result.success()
        }.getOrElse {
            OmniLog.w("AppUpdateWorker", "Periodic app update check failed: ${it.message}")
            androidx.work.ListenableWorker.Result.retry()
        }
    }
}

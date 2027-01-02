import groovy.json.JsonOutput
import groovy.json.JsonSlurper

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

fun prop(name: String): String = (project.findProperty(name) as String?)?.trim()
    ?: System.getenv(name)?.trim()
    ?: ""

fun buildConfigString(value: String): String {
    val escaped = value
        .replace("\\", "\\\\")
        .replace("\"", "\\\"")
    return "\"$escaped\""
}

val githubUpdateRepo = prop("OMNIBOT_GITHUB_REPO").ifBlank { "XuYouo/Anna" }
val llmThuApiBase = prop("LLMTHU_API_BASE")
    .ifBlank { "https://llmapi.paratera.com" }
val llmThuApiKey = prop("LLMTHU_API_KEY")
val llmThuModel = prop("LLMTHU_MODEL")
    .ifBlank { "GLM-5.1" }
val bundleLlmThuProvider = prop("OOB_BUNDLE_LLMTHU_PROVIDER") == "1"
val omnibotProfile = prop("OMNIBOT_PROFILE").ifBlank { "main" }
require(omnibotProfile in setOf("main", "investor")) {
    "OMNIBOT_PROFILE must be main or investor: $omnibotProfile"
}
val isInvestorProfile = omnibotProfile == "investor"
val preferPackagedOmniFlowRuntime =
    prop("OOB_PREFER_PACKAGED_OMNIFLOW_RUNTIME") == "1"

val webChatSourceDir = rootProject.file("webchat")
val webChatDescriptor = File(webChatSourceDir, "bundle/webchat-bundle.json")
val webChatArchive = File(webChatSourceDir, "bundle/webchat.zip")
val webChatPrebuilt = prop("OOB_WEBCHAT_PREBUILT").toBoolean()
val webChatAssetsRootDir = layout.buildDirectory.dir("generated/webchat_descriptor").get().asFile
val pluginSourceDir = rootProject.file("plugins")
val pluginCatalogFile = File(pluginSourceDir, "catalog.v1.json")
val omniTailnetSourceDir = rootProject.file("tools/omni-tailnet")
val omniTailnetBuildScript = File(omniTailnetSourceDir, "build.sh")
val omniTailnetRawJniLibsDir =
    layout.buildDirectory.dir("generated/omniTailnet/rawJniLibs").get().asFile
val omniTailnetJniLibsDir =
    layout.buildDirectory.dir("generated/omniTailnet/jniLibs").get().asFile
@Suppress("UNCHECKED_CAST")
val pluginCatalog = JsonSlurper().parse(pluginCatalogFile) as Map<String, Any?>
@Suppress("UNCHECKED_CAST")
val pluginCatalogEntries = pluginCatalog.getValue("plugins") as List<Map<String, Any?>>
val omniFlowCatalogEntry = pluginCatalogEntries.first {
    it["id"] == "com.omnimind.omni-vlm-lite"
}
@Suppress("UNCHECKED_CAST")
val omniFlowRuntimeSkill = omniFlowCatalogEntry.getValue("runtimeSkill") as Map<String, Any?>
val omniFlowPackagedArchivePath = omniFlowRuntimeSkill.getValue("packagedArchivePath").toString()
require(omniFlowPackagedArchivePath.startsWith("runtime-components/")) {
    "OmniFlow packagedArchivePath must be under runtime-components: $omniFlowPackagedArchivePath"
}
val omniFlowBaselineArchive = rootProject.file(
    "artifacts/${File(omniFlowPackagedArchivePath).name}",
)
val pluginAssetsRootDir = layout.buildDirectory.dir("generated/plugin_assets/$omnibotProfile")
    .get().asFile
val hostOs = System.getProperty("os.name").lowercase()

fun webChatPnpmCommand(arguments: String): List<String> = when {
    hostOs.contains("windows") -> listOf("cmd", "/c", "pnpm $arguments")
    hostOs.contains("mac") -> listOf("zsh", "-lc", "pnpm $arguments")
    else -> listOf("pnpm") + arguments.split(" ")
}

// Release builds stage a matching ZIP and descriptor before invoking Gradle.
// A clean, direct Gradle build prepares the same pair for self-hosting.
val prepareWebChatBundle = tasks.register<Exec>("prepareWebChatBundle") {
    group = "web chat"
    workingDir(webChatSourceDir)
    commandLine(webChatPnpmCommand("run build"))
    inputs.files(rootProject.fileTree("ui") {
        include("lib/**", "web/**", "assets/**", "shaders/**", "pubspec.*", "l10n.yaml")
    })
    inputs.files(fileTree(webChatSourceDir) {
        include("scripts/*.mjs", "package.json", "pnpm-lock.yaml")
    }, project.buildFile)
    for (key in listOf("WEBCHAT_RELEASE_TAG", "GITHUB_REPOSITORY")) {
        inputs.property(key, System.getenv(key).orEmpty())
    }
    outputs.files(webChatDescriptor, webChatArchive)
    onlyIf {
        if (webChatPrebuilt) {
            check(webChatDescriptor.isFile && webChatArchive.isFile) {
                "Missing staged WebUI. Run pnpm --dir webchat run build before using OOB_WEBCHAT_PREBUILT."
            }
        }
        !webChatPrebuilt
    }
}

val syncWebChatBundle = tasks.register<Sync>("syncWebChatBundle") {
    group = "web chat"
    description = "Include only WebUI download metadata in the APK."
    dependsOn(prepareWebChatBundle)
    from(webChatDescriptor)
    into(webChatAssetsRootDir)
}

val piAcpSourceDir = rootProject.file("tools/pi-acp")
fun piAcpNpmCommand(arguments: String): List<String> = when {
    hostOs.contains("windows") -> listOf("cmd", "/c", "npm $arguments")
    hostOs.contains("mac") -> listOf("zsh", "-lc", "npm $arguments")
    else -> listOf("npm") + arguments.split(" ")
}
val installPiAcpDependencies = tasks.register<Exec>("installPiAcpDependencies") {
    group = "agent runtime"
    description = "Install locked Pi adapter build dependencies without lifecycle scripts."
    workingDir(piAcpSourceDir)
    commandLine(piAcpNpmCommand("ci --ignore-scripts --no-audit --no-fund"))
    inputs.files(File(piAcpSourceDir, "package.json"), File(piAcpSourceDir, "package-lock.json"))
    outputs.file(File(piAcpSourceDir, "node_modules/.package-lock.json"))
}
val verifyPiAcpBundle = tasks.register<Exec>("verifyPiAcpBundle") {
    group = "agent runtime"
    description = "Reject an APK whose bundled Pi adapter differs from its source or lockfile."
    dependsOn(installPiAcpDependencies)
    workingDir(piAcpSourceDir)
    commandLine(piAcpNpmCommand("run package:check"))
    inputs.dir(File(piAcpSourceDir, "src"))
    inputs.dir(File(piAcpSourceDir, "scripts"))
    inputs.files(
        File(piAcpSourceDir, "package.json"), File(piAcpSourceDir, "package-lock.json"),
        File(piAcpSourceDir, "LICENSE"),
        rootProject.file("docs/third-party/t3code-context-LICENSE.txt"),
        File(piAcpSourceDir, "tsconfig.json"),
        file("src/main/assets/acp/install/pi.sh"), file("src/main/assets/acp/agents.json"),
    )
    val marker = layout.buildDirectory.file("pi-acp/verified").get().asFile
    outputs.file(marker)
    doLast { marker.parentFile.mkdirs(); marker.writeText("verified\n") }
}

val buildOmniTailnet = tasks.register<Exec>("buildOmniTailnet") {
    group = "agent runtime"
    description = "Build bundled Tailscale dialer for Android arm64-v8a/armeabi-v7a."
    workingDir(rootProject.projectDir)
    commandLine(
        "bash",
        omniTailnetBuildScript.absolutePath,
        "android",
        omniTailnetRawJniLibsDir.absolutePath,
    )
    inputs.files(rootProject.fileTree(omniTailnetSourceDir) {
        include("build.sh", "go.mod", "go.sum", "**/*.go")
        exclude("**/*_test.go")
    })
    outputs.dir(omniTailnetRawJniLibsDir)
    doFirst {
        omniTailnetRawJniLibsDir.deleteRecursively()
        omniTailnetRawJniLibsDir.mkdirs()
    }
}
val syncOmniTailnetJniLibs = tasks.register<Sync>("syncOmniTailnetJniLibs") {
    group = "agent runtime"
    description = "Stage only arm64-v8a/armeabi-v7a libomni_tailnet.so executables."
    dependsOn(buildOmniTailnet)
    from(omniTailnetRawJniLibsDir) {
        include("arm64-v8a/libomni_tailnet.so", "armeabi-v7a/libomni_tailnet.so")
    }
    into(omniTailnetJniLibsDir)
}
tasks.matching { task ->
    task.name.startsWith("merge") &&
        (task.name.endsWith("JniLibFolders") || task.name.endsWith("NativeLibs"))
}.configureEach {
    dependsOn(syncOmniTailnetJniLibs)
}

val syncPluginAssets = tasks.register<Sync>("syncPluginAssets") {
    group = "plugin packaging"
    description = "Generate the packaged plugin catalog for the selected build profile."
    inputs.file(pluginCatalogFile)
    inputs.file(omniFlowBaselineArchive)
    inputs.property("omnibotProfile", omnibotProfile)
    from(pluginSourceDir)
    from(omniFlowBaselineArchive) {
        into("runtime-components")
    }
    into(pluginAssetsRootDir)
    exclude("catalog.v1.json")
    if (!isInvestorProfile) {
        exclude("omni-vlm-lite/**", "vibe-project/**", "omnilink-agent/**")
    }
    doFirst {
        delete(pluginAssetsRootDir)
    }
    doLast {
        @Suppress("UNCHECKED_CAST")
        val source = JsonSlurper().parse(pluginCatalogFile)
            as Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val plugins = source.getValue("plugins") as List<Map<String, Any?>>
        val filteredPlugins = plugins.filter { plugin ->
            @Suppress("UNCHECKED_CAST")
            val profiles = plugin["profiles"] as? List<String>
                ?: listOf("main", "investor")
            omnibotProfile in profiles
        }
        val profileCatalog = LinkedHashMap(source).apply {
            this["plugins"] = filteredPlugins
        }
        File(pluginAssetsRootDir, "catalog.v1.json").writeText(
            JsonOutput.prettyPrint(JsonOutput.toJson(profileCatalog)) + "\n"
        )
    }
}

android {
    namespace = "cn.com.omnimind.bot"
    compileSdk = 37

    defaultConfig {
        applicationId = "com.xuyouo.anna"
        minSdk = 29
        targetSdk = 37
        // Keep the Android version code monotonic for installable updates.
        versionCode = 1
        versionName = "0.0.0.1"
        buildConfigField("String", "GITHUB_UPDATE_REPO", buildConfigString(githubUpdateRepo))
        buildConfigField("String", "DEBUG_LLMTHU_API_BASE", buildConfigString(""))
        buildConfigField("String", "DEBUG_LLMTHU_API_KEY", buildConfigString(""))
        buildConfigField("String", "DEBUG_LLMTHU_MODEL", buildConfigString(""))
        buildConfigField("boolean", "ENABLE_LLMTHU_BOOTSTRAP", "false")
        buildConfigField("String", "OMNIBOT_PROFILE", buildConfigString(omnibotProfile))
        buildConfigField("boolean", "ALLOW_PACKAGED_PLUGIN_FALLBACK", "true")
        buildConfigField(
            "boolean",
            "PREFER_PACKAGED_OMNIFLOW_RUNTIME",
            preferPackagedOmniFlowRuntime.toString(),
        )
        ndk {
            abiFilters.add("arm64-v8a")
        }

    }
    // 添加 flavor 维度
    flavorDimensions += listOf("version", "edition")

    productFlavors {
        create("develop") {
            dimension = "version"
        }

        create("production") {
            dimension = "version"
        }

        create("standard") {
            dimension = "edition"
            buildConfigField("String", "APP_EDITION", "\"standard\"")
        }
    }
    signingConfigs {
        create("release") {
            // 引用全局gradle.properties或环境变量中的签名配置
            storeFile = prop("ANNA_RELEASE_STORE_FILE").takeIf { it.isNotBlank() }?.let { file(it) }
            storePassword = prop("ANNA_RELEASE_STORE_PWD").takeIf { it.isNotBlank() }
            keyAlias = prop("ANNA_RELEASE_KEY_ALIAS").takeIf { it.isNotBlank() }
            keyPassword = prop("ANNA_RELEASE_KEY_PWD").takeIf { it.isNotBlank() }

            // V2/V3签名配置（minSdk=30）
            enableV1Signing = false
            enableV2Signing = true
            enableV3Signing = true
        }
    }
    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
            buildConfigField(
                "boolean",
                "ENABLE_LLMTHU_BOOTSTRAP",
                bundleLlmThuProvider.toString(),
            )
            if (bundleLlmThuProvider) {
                buildConfigField(
                    "String",
                    "DEBUG_LLMTHU_API_BASE",
                    buildConfigString(llmThuApiBase),
                )
                buildConfigField(
                    "String",
                    "DEBUG_LLMTHU_API_KEY",
                    buildConfigString(llmThuApiKey),
                )
                buildConfigField(
                    "String",
                    "DEBUG_LLMTHU_MODEL",
                    buildConfigString(llmThuModel),
                )
            }
            // Keep size/performance optimizations. Project rules disable only
            // identifier obfuscation; persisted JSON schemas remain explicit.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
        debug {
            signingConfig = signingConfigs.getByName("debug")
            // There is one installable debug app for device validation.  A
            // suffix here creates a second launcher entry beside the normal
            // package, which makes users switch between two identical APKs.
            applicationIdSuffix = ""
            isMinifyEnabled = false
            buildConfigField("boolean", "ENABLE_LLMTHU_BOOTSTRAP", "true")
            buildConfigField(
                "String",
                "DEBUG_LLMTHU_API_BASE",
                buildConfigString(llmThuApiBase)
            )
            buildConfigField(
                "String",
                "DEBUG_LLMTHU_API_KEY",
                buildConfigString(llmThuApiKey)
            )
            buildConfigField(
                "String",
                "DEBUG_LLMTHU_MODEL",
                buildConfigString(llmThuModel)
            )
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures {
        compose = true
        buildConfig = true
    }
    testOptions {
        unitTests.isReturnDefaultValues = true
        unitTests.isIncludeAndroidResources = true
    }

    packaging {
        dex {
            // Favor a small APK after Release R8 shrinking. Opt out for a
            // directly mappable DEX comparison with -POMNIBOT_COMPRESS_DEX=false.
            useLegacyPackaging = providers.gradleProperty("OMNIBOT_COMPRESS_DEX")
                .map { it.toBooleanStrict() }
                .getOrElse(true)
        }
        jniLibs {
            useLegacyPackaging = true
            pickFirsts += setOf(
                "**/libc++_shared.so"
            )
        }
        resources {
            excludes += setOf(
                "META-INF/INDEX.LIST",
                "META-INF/io.netty.versions.properties",
                "META-INF/MANIFEST.MF",
                "META-INF/DEPENDENCIES",
                "META-INF/LICENSE",
                "META-INF/LICENSE.txt",
                "META-INF/NOTICE",
                "META-INF/NOTICE.txt",
                "DebugProbesKt.bin"
            )
        }
    }

    sourceSets {
        getByName("main") {
            assets.directories.addAll(
                listOf("../skills", pluginAssetsRootDir.path, webChatAssetsRootDir.path)
            )
            // libomni_tailnet.so is a PIE executable extracted to nativeLibraryDir.
            jniLibs.directories.add(omniTailnetJniLibsDir.path)
        }
    }

    lint {
        // 使用项目根目录的 lint.xml 配置
        lintConfig = file("../lint.xml")
        // 将错误视为警告继续构建
        abortOnError = false
    }
}

tasks.named("preBuild").configure {
    dependsOn(syncWebChatBundle, syncPluginAssets, verifyPiAcpBundle)
}
dependencies {
    implementation(libs.agent.client.protocol)
    implementation(project(":flutter"))
    implementation(project(":uikit"))
    implementation(project(":baselib"))
    implementation(project(":androidgui"))
    implementation(project(":omniflow-android"))
    implementation(project(":core:main"))
    implementation(fileTree(mapOf("dir" to "libs", "include" to listOf("*.aar","*.jar"))))
    implementation(project(":assists"))
//    implementation(project(":lib"))

    implementation(libs.androidx.core.ktx)
    implementation(libs.androidsvg)
    implementation(libs.androidx.documentfile)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.livedata.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.ui)
    implementation(libs.androidx.ui.graphics)
    implementation(libs.androidx.ui.tooling.preview)
    implementation(libs.androidx.material3)
    implementation(libs.kotlin.stdlib)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.androidx.appcompat)
    implementation(libs.androidx.lifecycle.service)
    implementation(libs.work.runtime)
    implementation(libs.androidx.security.crypto)
    implementation(libs.androidx.core.splashscreen)
    implementation(libs.shizuku.provider)
    implementation(libs.ktor.server.core)
    implementation(libs.ktor.server.cio)
    implementation(libs.ktor.server.auth)
    implementation(libs.ktor.server.content.negotiation)
    implementation(libs.ktor.serialization.gson)
    implementation(libs.ktor.serialization.kotlinx.json)
    implementation(libs.ktor.server.call.logging)
    implementation(libs.mcp.kotlin.sdk.server)
    testImplementation(libs.junit)
    testImplementation("org.mockito:mockito-core:5.20.0")
    testImplementation("org.robolectric:robolectric:4.17")
    testImplementation(libs.okhttp.mockwebserver)
    debugImplementation(libs.androidx.ui.tooling)
    debugImplementation(libs.androidx.ui.test.manifest )
}

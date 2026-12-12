import groovy.json.JsonSlurper
import java.io.File

pluginManagement {
    repositories {
        google {
            content {
                includeGroupByRegex("com\\.android.*")
                includeGroupByRegex("com\\.google.*")
                includeGroupByRegex("androidx.*")
            }
        }
        mavenCentral()
        gradlePluginPortal()
    }
}

fun resolveRustlsPlatformVerifierMavenDir(androidRoot: File): File? {
    val envOverride = System.getenv("RUSTLS_PLATFORM_VERIFIER_MAVEN_DIR")
        ?.takeIf { it.isNotBlank() }
        ?.let { File(it) }
    if (envOverride != null && envOverride.isDirectory) {
        return envOverride
    }

    val cargoManifest = androidRoot.resolve("../src-tauri/Cargo.toml").canonicalFile
    if (cargoManifest.isFile) {
        val cargoCandidates = buildList {
            System.getenv("CARGO")?.takeIf { it.isNotBlank() }?.let { add(it) }
            add("cargo")
            val homeCargo = File(System.getProperty("user.home"), ".cargo/bin/cargo")
            if (homeCargo.canExecute()) add(homeCargo.absolutePath)
        }
        for (cargoBin in cargoCandidates) {
            try {
                val process = ProcessBuilder(
                    cargoBin,
                    "metadata",
                    "--manifest-path",
                    cargoManifest.absolutePath,
                    "--format-version",
                    "1",
                ).redirectErrorStream(false).start()
                val stdout = process.inputStream.bufferedReader().use { it.readText() }
                val exitCode = process.waitFor()
                if (exitCode == 0 && stdout.isNotBlank()) {
                    @Suppress("UNCHECKED_CAST")
                    val metadata = JsonSlurper().parseText(stdout) as? Map<String, Any?>
                    @Suppress("UNCHECKED_CAST")
                    val packages = metadata?.get("packages") as? List<Map<String, Any?>>
                    val verifierPkg = packages?.firstOrNull {
                        it["name"] == "rustls-platform-verifier-android"
                    }
                    val manifestPath = verifierPkg?.get("manifest_path") as? String
                    if (manifestPath != null) {
                        val mavenDir = File(manifestPath).parentFile?.resolve("maven")
                        if (mavenDir != null && mavenDir.isDirectory) {
                            return mavenDir
                        }
                    }
                }
            } catch (_: Exception) {
                // Try next cargo binary candidate or registry fallback.
            }
        }
    }

    val cargoHome = System.getenv("CARGO_HOME")
        ?.takeIf { it.isNotBlank() }
        ?.let { File(it) }
        ?: File(System.getProperty("user.home"), ".cargo")
    val registrySrc = File(cargoHome, "registry/src")
    if (registrySrc.isDirectory) {
        registrySrc.listFiles()?.forEach { indexDir ->
            indexDir.listFiles()
                ?.filter { it.isDirectory && it.name.startsWith("rustls-platform-verifier-android-") }
                ?.sortedByDescending { it.name }
                ?.forEach { pkgDir ->
                    val mavenDir = File(pkgDir, "maven")
                    if (mavenDir.isDirectory) return mavenDir
                }
        }
    }

    return null
}

val rustlsPlatformVerifierMavenDir = resolveRustlsPlatformVerifierMavenDir(settingsDir)

dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
        if (rustlsPlatformVerifierMavenDir != null) {
            maven {
                name = "RustlsPlatformVerifierLocal"
                url = uri(rustlsPlatformVerifierMavenDir)
            }
        }
    }
}

rootProject.name = "rem-android"
include(":core-ffi")
include(":app")

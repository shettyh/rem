plugins {
    alias(libs.plugins.android.library)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.serialization)
}

android {
    namespace = "com.shettyh.rem.ffi"
    compileSdk = 35

    defaultConfig {
        minSdk = 34
        consumerProguardFiles("consumer-rules.pro")
    }

    sourceSets {
        getByName("main") {
            java.srcDir("src/main/generated")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }

    testOptions {
        unitTests.isReturnDefaultValues = true
    }
}

val generatedUniFfiFile = layout.projectDirectory.file("src/main/generated/uniffi/rem_ffi/rem_ffi.kt").asFile

val ensureUniFfiBindings by tasks.registering(Exec::class) {
    description = "Generates UniFFI Kotlin bindings if not already present"
    workingDir = rootProject.projectDir.parentFile.resolve("src-tauri")
    commandLine(
        "bash",
        "-c",
        """
        cargo build -p rem-ffi --lib &&
        LIB="" &&
        for f in target/debug/librem_ffi.dylib target/debug/librem_ffi.so target/debug/rem_ffi.dll; do
            if [ -f "${'$'}f" ]; then LIB="${'$'}f"; break; fi
        done &&
        cargo run --release -p uniffi-bindgen --bin uniffi-bindgen -- \
            generate --no-format \
            --config ../android/core-ffi/uniffi-kotlin.toml \
            --library "${'$'}LIB" \
            --language kotlin \
            --out-dir ../android/core-ffi/src/main/generated
        """.trimIndent(),
    )
    onlyIf {
        !generatedUniFfiFile.isFile ||
            generatedUniFfiFile.readText().contains("val `message`: kotlin.String")
    }
}

tasks.configureEach {
    if (name.startsWith("compile") && name.endsWith("Kotlin")) {
        dependsOn(ensureUniFfiBindings)
    }
}

dependencies {
    // Pin JNA >= 5.17.0@aar for 16 KB ELF page-aligned libjnidispatch.so on Android 15+
    implementation("net.java.dev.jna:jna:${libs.versions.jna.get()}@aar")
    testImplementation(libs.jna.jvm)

    // Bundled via Cargo-resolved local Maven repository registered in settings.gradle.kts
    implementation(libs.rustls.platform.verifier)

    implementation(libs.kotlinx.coroutines.core)
    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.androidx.datastore.preferences)

    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.robolectric)
    testImplementation(libs.androidx.test.core)
}

package com.shettyh.rem.ffi

import android.content.Context
import java.util.concurrent.atomic.AtomicBoolean

/**
 * One-shot JNI bootstrap for `librem_ffi.so` and `rustls-platform-verifier`.
 *
 * Invoked lazily on [kotlinx.coroutines.Dispatchers.IO] by [NativeRemEngine] — never
 * unconditionally inside `Application.onCreate()`, so host-JVM Robolectric tests using
 * `TestRemApplication` never attempt to load Android Bionic `.so` libraries.
 */
object AndroidTlsInit {
    private val initialized = AtomicBoolean(false)

    @JvmStatic
    private external fun nativeInitTls(context: Context): Boolean

    val isInitialized: Boolean
        get() = initialized.get()

    /**
     * Loads `librem_ffi.so` and initializes `rustls-platform-verifier` with the Android
     * application [Context] exactly once in a thread-safe manner.
     */
    fun init(context: Context) {
        if (initialized.get()) return
        synchronized(this) {
            if (initialized.get()) return
            System.loadLibrary("rem_ffi")
            val ok = nativeInitTls(context.applicationContext ?: context)
            check(ok) { "Failed to initialize rustls-platform-verifier with Android Context" }
            initialized.set(true)
        }
    }
}

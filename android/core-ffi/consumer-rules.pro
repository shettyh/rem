# Keep JNA classes, native callbacks, and Structure subclasses used by UniFFI
-keep class com.sun.jna.** { *; }
-keep class * implements com.sun.jna.** { *; }
-keep class * extends com.sun.jna.Structure { *; }
-keepclassmembers class * extends com.sun.jna.Structure {
    public <fields>;
    public <init>(...);
}
-keepclassmembers class * implements com.sun.jna.Callback {
    *;
}
-dontwarn com.sun.jna.**

# Keep UniFFI generated Kotlin bindings and FfiCredentialStore callback bridges
-keep class uniffi.rem_ffi.** { *; }
-keep class * implements uniffi.rem_ffi.FfiCredentialStore { *; }

# Keep JNI TLS bootstrap entry point
-keep class com.shettyh.rem.ffi.AndroidTlsInit {
    private static native boolean nativeInitTls(android.content.Context);
    public void init(android.content.Context);
}

# Keep rustls-platform-verifier Android certificate verification bridge called from JNI
-keep class org.rustls.platformverifier.** { *; }

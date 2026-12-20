# App-level R8 / ProGuard rules (mirrors :core-ffi consumer-rules.pro for release verification)

# JNA & UniFFI native bindings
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

-keep class uniffi.rem_ffi.** { *; }
-keep class * implements uniffi.rem_ffi.FfiCredentialStore { *; }

# Android TLS verifier JNI bridge
-keep class com.shettyh.rem.ffi.AndroidTlsInit {
    private static native boolean nativeInitTls(android.content.Context);
    public void init(android.content.Context);
}
-keep class org.rustls.platformverifier.** { *; }

# kotlinx.serialization
-keepattributes *Annotation*, InnerClasses
-dontnote kotlinx.serialization.AnnotationsKt
-keepclassmembers class kotlinx.serialization.json.** {
    *** Companion;
}
-keepclasseswithmembers class kotlinx.serialization.json.** {
    kotlinx.serialization.KSerializer serializer(...);
}
-keep,includedescriptorclasses class com.shettyh.rem.**$$serializer { *; }
-keepclassmembers class com.shettyh.rem.** {
    *** Companion;
}
-keepclasseswithmembers class com.shettyh.rem.** {
    kotlinx.serialization.KSerializer serializer(...);
}

# Google Play Billing
-keep class com.android.billingclient.api.** { *; }
-dontwarn com.android.billingclient.api.**

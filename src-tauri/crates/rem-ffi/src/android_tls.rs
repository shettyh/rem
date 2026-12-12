#![cfg(target_os = "android")]

use jni::errors::LogErrorAndDefault;
use jni::objects::{JClass, JObject};
use jni::sys::{jboolean, JNI_TRUE};
use jni::EnvUnowned;

/// Initialize `rustls-platform-verifier` with the Android application `Context` so `reqwest`
/// validates TLS certificates via Android's `TrustManager` and Network Security Config.
///
/// Invoked from `com.shettyh.rem.ffi.AndroidTlsInit.nativeInitTls(context: Context): Boolean`
/// inside a lazy one-shot bootstrap on a background thread.
#[no_mangle]
pub extern "system" fn Java_com_shettyh_rem_ffi_AndroidTlsInit_nativeInitTls<'local>(
    mut unowned_env: EnvUnowned<'local>,
    _class: JClass<'local>,
    context: JObject<'local>,
) -> jboolean {
    let outcome = unowned_env.with_env(|env| -> Result<jboolean, jni::errors::Error> {
        rustls_platform_verifier::android::init_with_env(env, context)?;
        Ok(JNI_TRUE)
    });
    outcome.resolve::<LogErrorAndDefault>()
}

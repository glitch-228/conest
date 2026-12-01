//! Android's process context, installed before activity or headless Dart.
//!
//! Dart's DynamicLibrary.open does not run JNI_OnLoad. Iroh's system DNS
//! reader needs a JVM and a live application Context even on Tokio threads.

use std::sync::OnceLock;

use jni::{
    EnvUnowned,
    errors::ThrowRuntimeExAndDefault,
    objects::JObject,
    refs::{Global, Reference},
    sys::{JNI_FALSE, JNI_TRUE, jboolean},
};

// A JNI global reference, not a local reference or an Activity: it remains
// valid on native threads and across activity destruction/recreation. The
// ndk-context contract requires both pointers until process exit.
static APPLICATION: OnceLock<Global<JObject<'static>>> = OnceLock::new();

#[unsafe(no_mangle)]
pub extern "system" fn Java_dev_conest_conest_ConestApplication_nativeInitialize(
    mut unowned_env: EnvUnowned<'_>,
    _this: JObject<'_>,
    context: JObject<'_>,
) -> jboolean {
    let outcome = unowned_env.with_env(|env| -> jni::errors::Result<jboolean> {
        if context.is_null() {
            return Ok(JNI_FALSE);
        }
        let vm = env.get_java_vm()?;
        let application = env.new_global_ref(&context)?;
        APPLICATION.get_or_init(|| {
            // SAFETY: the JavaVM belongs to this process. APPLICATION keeps
            // the global application Context alive for the process lifetime.
            // OnceLock serializes publication and invokes this exactly once.
            unsafe {
                iroh::dns::install_android_jni_context(
                    vm.get_raw().cast(),
                    application.as_raw().cast(),
                );
            }
            application
        });
        Ok(JNI_TRUE)
    });
    outcome.resolve::<ThrowRuntimeExAndDefault>()
}

#ifdef __ANDROID__
// Device calls the kits make without depending on the renderer (SwiftUIPortability's AndroidDevice looks them up).
#include "jni_support.h"

static jclass keepAwakeClass;
static jmethodID keepAwakeSet;

void sui_device_load(JNIEnv *e) {
    jclass found = (*e)->FindClass(e, "dev/v57/swiftui/KeepAwake");
    if (!found) { (*e)->ExceptionClear(e); return; }
    keepAwakeClass = (*e)->NewGlobalRef(e, found);
    (*e)->DeleteLocalRef(e, found);
    keepAwakeSet = (*e)->GetStaticMethodID(e, keepAwakeClass, "set", "(Z)V");
}

__attribute__((visibility("default")))
int v57_android_keep_screen_on(int on) {
    JNIEnv *e = keepAwakeClass ? sui_jni_env() : NULL;
    if (!e) return 0;
    (*e)->CallStaticVoidMethod(e, keepAwakeClass, keepAwakeSet, on ? JNI_TRUE : JNI_FALSE);
    return 1;
}
#endif

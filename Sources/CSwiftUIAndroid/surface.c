#ifdef __ANDROID__
// Swift's calls to dev.v57.swiftui.SurfaceSession, a view something else draws into, and its raw input coming back
// (AndroidSurface.swift).
#include "CSwiftUIAndroid.h"
#include "jni_support.h"
#include <android/native_window_jni.h>
#include <stdlib.h>

static jclass sessionClass;
static jmethodID createMethod, placeMethod, keyboardMethod, releaseMethod;

/// Logs and drops a Java exception, so the next call doesn't abort the process.
static void check(JNIEnv *e) {
    if (!(*e)->ExceptionCheck(e)) return;
    (*e)->ExceptionDescribe(e);
    (*e)->ExceptionClear(e);
}

// MARK: Kotlin → Swift

static void changed(JNIEnv *e, jclass cls, jint session, jobject surface) {
    // Swift takes its own reference if it keeps the window past this call.
    ANativeWindow *window = surface ? ANativeWindow_fromSurface(e, surface) : NULL;
    swiftui_surface_changed(session, window);
    if (window) ANativeWindow_release(window);
}

static void touches(JNIEnv *e, jclass cls, jint session, jfloatArray values, jdouble time, jboolean cancelled) {
    jsize length = (*e)->GetArrayLength(e, values);
    float copy[96];
    if (length > 96) length = 96;
    (*e)->GetFloatArrayRegion(e, values, 0, length, copy);
    swiftui_surface_touches(session, copy, length / 3, time, cancelled);
}

static void pointer(JNIEnv *e, jclass cls, jint session, jint kind, jint button, jfloat x, jfloat y, jfloat dx, jfloat dy, jdouble time) {
    swiftui_surface_pointer(session, kind, button, x, y, dx, dy, time);
}

static void key(JNIEnv *e, jclass cls, jint session, jint code, jboolean down, jint modifiers, jstring text) {
    char *chars = sui_jni_utf8(e, text);
    swiftui_surface_key(session, code, down, modifiers, chars);
    free(chars);
}

static void typed(JNIEnv *e, jclass cls, jint session, jint kind, jstring text) {
    char *chars = sui_jni_utf8(e, text);
    swiftui_surface_text(session, kind, chars);
    free(chars);
}

void sui_surface_load(JNIEnv *e, jclass native) {
    jclass found = (*e)->FindClass(e, "dev/v57/swiftui/SurfaceSession");
    if (!found) { (*e)->ExceptionClear(e); return; }
    static const JNINativeMethod methods[] = {
        {"surfaceChanged", "(ILandroid/view/Surface;)V", (void *)changed},
        {"surfaceTouches", "(I[FDZ)V", (void *)touches},
        {"surfacePointer", "(IIIFFFFD)V", (void *)pointer},
        {"surfaceKey", "(IIZILjava/lang/String;)V", (void *)key},
        {"surfaceText", "(IILjava/lang/String;)V", (void *)typed},
    };
    (*e)->RegisterNatives(e, native, methods, sizeof methods / sizeof methods[0]);
    check(e);
    sessionClass = (*e)->NewGlobalRef(e, found);
    (*e)->DeleteLocalRef(e, found);
    createMethod = (*e)->GetStaticMethodID(e, sessionClass, "create", "(Z)I");
    placeMethod = (*e)->GetStaticMethodID(e, sessionClass, "place", "(IFFFF)V");
    keyboardMethod = (*e)->GetStaticMethodID(e, sessionClass, "showKeyboard", "(IZ)V");
    releaseMethod = (*e)->GetStaticMethodID(e, sessionClass, "release", "(I)V");
}

// MARK: Swift → Kotlin

int32_t sui_surface_create(bool takesInput) {
    JNIEnv *e = sessionClass ? sui_jni_env() : NULL;
    if (!e) return -1;
    jint id = (*e)->CallStaticIntMethod(e, sessionClass, createMethod, (jboolean)takesInput);
    if ((*e)->ExceptionCheck(e)) id = -1;
    check(e);
    return id;
}

void sui_surface_place(int32_t id, float x, float y, float width, float height) {
    JNIEnv *e = sessionClass ? sui_jni_env() : NULL;
    if (!e) return;
    (*e)->CallStaticVoidMethod(e, sessionClass, placeMethod, id, (jfloat)x, (jfloat)y, (jfloat)width, (jfloat)height);
    check(e);
}

void sui_surface_keyboard(int32_t id, bool shown) {
    JNIEnv *e = sessionClass ? sui_jni_env() : NULL;
    if (!e) return;
    (*e)->CallStaticVoidMethod(e, sessionClass, keyboardMethod, id, shown ? JNI_TRUE : JNI_FALSE);
    check(e);
}

void sui_surface_release(int32_t id) {
    JNIEnv *e = sessionClass ? sui_jni_env() : NULL;
    if (!e) return;
    (*e)->CallStaticVoidMethod(e, sessionClass, releaseMethod, id);
    check(e);
}
#endif

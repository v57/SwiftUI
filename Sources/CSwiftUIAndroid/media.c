#ifdef __ANDROID__
// Swift's calls to dev.v57.swiftui.MediaSession, the system's media player and its view (AndroidMediaPlayer.swift).
#include "CSwiftUIAndroid.h"
#include "jni_support.h"

static jclass sessionClass;
static jmethodID createMethod, openMethod, commandMethod, positionMethod;

void sui_media_load(JNIEnv *e) {
    jclass found = (*e)->FindClass(e, "dev/v57/swiftui/MediaSession");
    if (!found) { (*e)->ExceptionClear(e); return; }
    sessionClass = (*e)->NewGlobalRef(e, found);
    (*e)->DeleteLocalRef(e, found);
    createMethod = (*e)->GetStaticMethodID(e, sessionClass, "create", "()I");
    openMethod = (*e)->GetStaticMethodID(e, sessionClass, "open", "(ILjava/lang/String;)V");
    commandMethod = (*e)->GetStaticMethodID(e, sessionClass, "command", "(IID)V");
    positionMethod = (*e)->GetStaticMethodID(e, sessionClass, "position", "(I)D");
}

/// Logs and drops a Java exception, so the next call doesn't abort the process.
static void check(JNIEnv *e) {
    if (!(*e)->ExceptionCheck(e)) return;
    (*e)->ExceptionDescribe(e);
    (*e)->ExceptionClear(e);
}

int32_t sui_media_create(void) {
    JNIEnv *e = sessionClass ? sui_jni_env() : NULL;
    if (!e) return -1;
    jint id = (*e)->CallStaticIntMethod(e, sessionClass, createMethod);
    if ((*e)->ExceptionCheck(e)) id = -1;
    check(e);
    return id;
}

void sui_media_open(int32_t id, const char *address) {
    JNIEnv *e = sessionClass ? sui_jni_env() : NULL;
    if (!e) return;
    jstring text = sui_jni_string(e, address);
    (*e)->CallStaticVoidMethod(e, sessionClass, openMethod, id, text);
    check(e);
    (*e)->DeleteLocalRef(e, text);
}

void sui_media_command(int32_t id, int32_t command, double value) {
    JNIEnv *e = sessionClass ? sui_jni_env() : NULL;
    if (!e) return;
    (*e)->CallStaticVoidMethod(e, sessionClass, commandMethod, id, command, value);
    check(e);
}

double sui_media_position(int32_t id) {
    JNIEnv *e = sessionClass ? sui_jni_env() : NULL;
    if (!e) return 0;
    double position = (*e)->CallStaticDoubleMethod(e, sessionClass, positionMethod, id);
    check(e);
    return position;
}
#endif

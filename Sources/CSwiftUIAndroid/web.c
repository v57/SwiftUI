#ifdef __ANDROID__
// Swift's calls to dev.v57.swiftui.WebSession, the system's web view (AndroidWebPage.swift).
#include "CSwiftUIAndroid.h"
#include "jni_support.h"

static jclass sessionClass;
static jmethodID createMethod, loadMethod, commandMethod, evaluateMethod;

void sui_web_load(JNIEnv *e) {
    jclass found = (*e)->FindClass(e, "dev/v57/swiftui/WebSession");
    if (!found) { (*e)->ExceptionClear(e); return; }
    sessionClass = (*e)->NewGlobalRef(e, found);
    (*e)->DeleteLocalRef(e, found);
    createMethod = (*e)->GetStaticMethodID(e, sessionClass, "create", "()I");
    loadMethod = (*e)->GetStaticMethodID(e, sessionClass, "load", "(ILjava/lang/String;Ljava/lang/String;)V");
    commandMethod = (*e)->GetStaticMethodID(e, sessionClass, "command", "(II)V");
    evaluateMethod = (*e)->GetStaticMethodID(e, sessionClass, "evaluate", "(IILjava/lang/String;)V");
}

/// Logs and drops a Java exception, so the next call doesn't abort the process.
static void check(JNIEnv *e) {
    if (!(*e)->ExceptionCheck(e)) return;
    (*e)->ExceptionDescribe(e);
    (*e)->ExceptionClear(e);
}

int32_t sui_web_create(void) {
    JNIEnv *e = sessionClass ? sui_jni_env() : NULL;
    if (!e) return -1;
    jint id = (*e)->CallStaticIntMethod(e, sessionClass, createMethod);
    // A device without a web view (it can be disabled) throws.
    if ((*e)->ExceptionCheck(e)) id = -1;
    check(e);
    return id;
}

void sui_web_open(int32_t id, const char *address, const char *html) {
    JNIEnv *e = sessionClass ? sui_jni_env() : NULL;
    if (!e) return;
    jstring place = sui_jni_string(e, address), content = html ? sui_jni_string(e, html) : NULL;
    (*e)->CallStaticVoidMethod(e, sessionClass, loadMethod, id, place, content);
    check(e);
    (*e)->DeleteLocalRef(e, place);
    if (content) (*e)->DeleteLocalRef(e, content);
}

void sui_web_command(int32_t id, int32_t command) {
    JNIEnv *e = sessionClass ? sui_jni_env() : NULL;
    if (!e) return;
    (*e)->CallStaticVoidMethod(e, sessionClass, commandMethod, id, command);
    check(e);
}

void sui_web_evaluate(int32_t id, int32_t request, const char *script) {
    JNIEnv *e = sessionClass ? sui_jni_env() : NULL;
    if (!e) return;
    jstring text = sui_jni_string(e, script);
    (*e)->CallStaticVoidMethod(e, sessionClass, evaluateMethod, id, request, text);
    check(e);
    (*e)->DeleteLocalRef(e, text);
}
#endif

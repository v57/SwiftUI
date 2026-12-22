#ifdef __ANDROID__
// DNS-SD browsing through dev.v57.swiftui.ServiceDiscovery, for the kits (SwiftUIPortability's AndroidDevice looks these
// up, as device.c's).
#include "jni_support.h"
#include <pthread.h>
#include <stdlib.h>

typedef void (*Callback)(void *context, const char *services);

static jclass discoveryClass;
static jmethodID startMethod, stopMethod;

/// The browsers started, by number less one; a stopped one has no callback any more.
#define MAX_BROWSERS 256
static struct { Callback callback; void *context; } browsers[MAX_BROWSERS];
static int count;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

static void servicesChanged(JNIEnv *e, jclass cls, jint id, jstring services) {
    pthread_mutex_lock(&lock);
    Callback callback = id > 0 && id <= count ? browsers[id - 1].callback : NULL;
    void *context = callback ? browsers[id - 1].context : NULL;
    pthread_mutex_unlock(&lock);
    if (!callback) return;
    char *text = sui_jni_utf8(e, services);
    if (text) callback(context, text);
    free(text);
}

void sui_discovery_load(JNIEnv *e, jclass native) {
    jclass found = (*e)->FindClass(e, "dev/v57/swiftui/ServiceDiscovery");
    if (!found) { (*e)->ExceptionClear(e); return; }
    static const JNINativeMethod methods[] = {
        {"servicesChanged", "(ILjava/lang/String;)V", (void *)servicesChanged},
    };
    (*e)->RegisterNatives(e, native, methods, 1);
    discoveryClass = (*e)->NewGlobalRef(e, found);
    (*e)->DeleteLocalRef(e, found);
    startMethod = (*e)->GetStaticMethodID(e, discoveryClass, "start", "(ILjava/lang/String;)V");
    stopMethod = (*e)->GetStaticMethodID(e, discoveryClass, "stop", "(I)V");
}

/// Returns the browser's number, or -1.
__attribute__((visibility("default")))
int v57_android_browse_start(const char *type, Callback callback, void *context) {
    JNIEnv *e = discoveryClass ? sui_jni_env() : NULL;
    if (!e) return -1;
    pthread_mutex_lock(&lock);
    // A stopped browser's number may be used again once they run out.
    int index = count < MAX_BROWSERS ? count++ : -1;
    for (int i = 0; index < 0 && i < MAX_BROWSERS; i++) if (!browsers[i].callback) index = i;
    if (index >= 0) { browsers[index].callback = callback; browsers[index].context = context; }
    pthread_mutex_unlock(&lock);
    if (index < 0) return -1;
    jstring name = sui_jni_string(e, type);
    (*e)->CallStaticVoidMethod(e, discoveryClass, startMethod, index + 1, name);
    if ((*e)->ExceptionCheck(e)) { (*e)->ExceptionDescribe(e); (*e)->ExceptionClear(e); }
    (*e)->DeleteLocalRef(e, name);
    return index + 1;
}

__attribute__((visibility("default")))
void v57_android_browse_stop(int id) {
    JNIEnv *e = discoveryClass ? sui_jni_env() : NULL;
    if (!e || id <= 0 || id > MAX_BROWSERS) return;
    pthread_mutex_lock(&lock);
    browsers[id - 1].callback = NULL;
    pthread_mutex_unlock(&lock);
    (*e)->CallStaticVoidMethod(e, discoveryClass, stopMethod, id);
    if ((*e)->ExceptionCheck(e)) { (*e)->ExceptionDescribe(e); (*e)->ExceptionClear(e); }
}
#endif

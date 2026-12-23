#ifdef __ANDROID__
// Android's system services for the kits: dev.v57.swiftui.SystemServices' calls and events (SwiftUIPortability's
// AndroidServices looks these up, as device.c's). A call has a name, text fields and bytes, and is answered the same way.
#include "jni_support.h"
#include <pthread.h>
#include <stdlib.h>

typedef void (*Receiver)(void *context, int id, const char *const *fields, int count, const void *bytes, int64_t length);

static jclass servicesClass, stringClass, bufferClass;
static jmethodID callMethod;
static Receiver eventReceiver;

/// Hands the fields and bytes (byte[] or a direct ByteBuffer) of an answer or an event to Swift; false when Java ran out
/// of memory.
static bool deliver(JNIEnv *e, Receiver receiver, void *context, int id, jobjectArray fields, jobject bytes) {
    jsize count = fields ? (*e)->GetArrayLength(e, fields) : 0;
    char **texts = calloc((size_t)count + 1, sizeof(char *));
    if (!texts) return false;
    for (jsize i = 0; i < count; i++) {
        jstring field = (*e)->GetObjectArrayElement(e, fields, i);
        texts[i] = sui_jni_utf8(e, field);
        (*e)->DeleteLocalRef(e, field);
    }
    if (bytes && (*e)->IsInstanceOf(e, bytes, bufferClass)) {
        receiver(context, id, (const char *const *)texts, count, (*e)->GetDirectBufferAddress(e, bytes), (*e)->GetDirectBufferCapacity(e, bytes));
    } else if (bytes) {
        jbyte *data = (*e)->GetByteArrayElements(e, bytes, NULL);
        receiver(context, id, (const char *const *)texts, count, data, data ? (*e)->GetArrayLength(e, bytes) : 0);
        if (data) (*e)->ReleaseByteArrayElements(e, bytes, data, JNI_ABORT);
    } else {
        receiver(context, id, (const char *const *)texts, count, NULL, 0);
    }
    for (jsize i = 0; i < count; i++) free(texts[i]);
    free(texts);
    return true;
}

static void serviceEvent(JNIEnv *e, jclass cls, jint id, jobjectArray fields, jobject bytes) {
    if (eventReceiver) deliver(e, eventReceiver, NULL, id, fields, bytes);
}

static jclass global(JNIEnv *e, const char *name) {
    jclass found = (*e)->FindClass(e, name);
    if (!found) { (*e)->ExceptionClear(e); return NULL; }
    jclass kept = (*e)->NewGlobalRef(e, found);
    (*e)->DeleteLocalRef(e, found);
    return kept;
}

void sui_services_load(JNIEnv *e, jclass native) {
    stringClass = global(e, "java/lang/String");
    bufferClass = global(e, "java/nio/ByteBuffer");
    jclass found = global(e, "dev/v57/swiftui/SystemServices");
    if (!found) return;
    static const JNINativeMethod methods[] = {
        {"serviceEvent", "(I[Ljava/lang/String;Ljava/lang/Object;)V", (void *)serviceEvent},
    };
    (*e)->RegisterNatives(e, native, methods, 1);
    callMethod = (*e)->GetStaticMethodID(e, found, "call", "(Ljava/lang/String;[Ljava/lang/String;Ljava/nio/ByteBuffer;)[Ljava/lang/Object;");
    servicesClass = found;
}

__attribute__((visibility("default")))
void v57_android_receive_events(Receiver receiver) { eventReceiver = receiver; }

/// Calls `name` and hands its answer to `receiver` before returning. 0 when there is no answer (no host activity, an
/// unknown service, one that failed). `bytes` are read during the call only.
__attribute__((visibility("default")))
int v57_android_call(const char *name, const char *const *fields, int count, const void *bytes, int64_t length,
                     Receiver receiver, void *context) {
    JNIEnv *e = servicesClass ? sui_jni_env() : NULL;
    if (!e || (*e)->PushLocalFrame(e, 16) != 0) return 0;
    jstring service = sui_jni_string(e, name);
    jobjectArray arguments = (*e)->NewObjectArray(e, count, stringClass, NULL);
    for (int i = 0; arguments && i < count; i++) {
        jstring field = sui_jni_string(e, fields[i]);
        (*e)->SetObjectArrayElement(e, arguments, i, field);
        (*e)->DeleteLocalRef(e, field);
    }
    jobject buffer = bytes ? (*e)->NewDirectByteBuffer(e, (void *)bytes, length) : NULL;
    // The fields, then the bytes when there are any.
    jobjectArray answer = (*e)->CallStaticObjectMethod(e, servicesClass, callMethod, service, arguments, buffer);
    int answered = 0;
    if ((*e)->ExceptionCheck(e)) {
        (*e)->ExceptionDescribe(e);
        (*e)->ExceptionClear(e);
    } else if (answer) {
        jobjectArray texts = (*e)->GetObjectArrayElement(e, answer, 0);
        jobject data = (*e)->GetObjectArrayElement(e, answer, 1);
        answered = deliver(e, receiver, context, 0, texts, data);
    }
    (*e)->PopLocalFrame(e, NULL);
    return answered;
}
#endif

#ifdef __ANDROID__
// CNetworkSupport's TLS client (CNetworkSupport.h) on Android: dev.v57.swiftui.TlsClient runs the system's SSLEngine,
// so servers are checked against the device's certificates. The caller serializes the calls on one session.
#include "jni_support.h"
#include <stdlib.h>
#include <string.h>

typedef struct cns_tls {
    jobject client;
    uint8_t *output;
    size_t start, end;
    char *alpn;
} cns_tls;

enum { failedStatus = -1 };

static jclass clientClass, stringClass;
static jmethodID createMethod, handshakeMethod, feedMethod, takeOutputMethod, writeMethod, readMethod, protocolMethod;

void sui_tls_load(JNIEnv *e) {
    jclass found = (*e)->FindClass(e, "dev/v57/swiftui/TlsClient");
    if (!found) { (*e)->ExceptionClear(e); return; }
    clientClass = (*e)->NewGlobalRef(e, found);
    stringClass = (*e)->NewGlobalRef(e, (*e)->FindClass(e, "java/lang/String"));
    createMethod = (*e)->GetMethodID(e, clientClass, "<init>", "(Ljava/lang/String;[Ljava/lang/String;Z)V");
    handshakeMethod = (*e)->GetMethodID(e, clientClass, "handshake", "()I");
    feedMethod = (*e)->GetMethodID(e, clientClass, "feed", "([B)V");
    takeOutputMethod = (*e)->GetMethodID(e, clientClass, "takeOutput", "()[B");
    writeMethod = (*e)->GetMethodID(e, clientClass, "write", "([B)I");
    readMethod = (*e)->GetMethodID(e, clientClass, "read", "([B)I");
    protocolMethod = (*e)->GetMethodID(e, clientClass, "negotiatedProtocol", "()Ljava/lang/String;");
}

static JNIEnv *begin(void) {
    JNIEnv *e = clientClass ? sui_jni_env() : NULL;
    return e && (*e)->PushLocalFrame(e, 16) == 0 ? e : NULL;
}

/// Ends the call; a Java exception makes it fail.
static int finish(JNIEnv *e, int result) {
    if ((*e)->ExceptionCheck(e)) {
        (*e)->ExceptionDescribe(e);
        (*e)->ExceptionClear(e);
        result = failedStatus;
    }
    (*e)->PopLocalFrame(e, NULL);
    return result;
}

static jbyteArray array(JNIEnv *e, const void *bytes, size_t count) {
    jbyteArray result = (*e)->NewByteArray(e, (jsize)count);
    if (result && count) (*e)->SetByteArrayRegion(e, result, 0, (jsize)count, bytes);
    return result;
}

cns_tls *cns_tls_new(const char *server_name, const unsigned char *alpn, unsigned alpn_length, int verify) {
    JNIEnv *e = begin();
    if (!e) return NULL;
    // The wire format: a length byte before each name.
    jsize count = 0;
    for (unsigned at = 0; at < alpn_length; at += alpn[at] + 1u) count++;
    jobjectArray names = (*e)->NewObjectArray(e, count, stringClass, NULL);
    unsigned at = 0;
    for (jsize i = 0; names && i < count; i++) {
        char name[256];
        unsigned length = alpn[at];
        if (at + 1 + length > alpn_length) length = alpn_length - at - 1;
        memcpy(name, alpn + at + 1, length);
        name[length] = 0;
        jstring text = sui_jni_string(e, name);
        (*e)->SetObjectArrayElement(e, names, i, text);
        (*e)->DeleteLocalRef(e, text);
        at += alpn[at] + 1u;
    }
    jobject client = names ? (*e)->NewObject(e, clientClass, createMethod, sui_jni_string(e, server_name ? server_name : ""),
                                             names, verify ? JNI_TRUE : JNI_FALSE) : NULL;
    cns_tls *tls = !(*e)->ExceptionCheck(e) && client ? calloc(1, sizeof(cns_tls)) : NULL;
    if (tls) tls->client = (*e)->NewGlobalRef(e, client);
    finish(e, 0);
    return tls;
}

void cns_tls_free(cns_tls *tls) {
    if (!tls) return;
    JNIEnv *e = sui_jni_env();
    if (e) (*e)->DeleteGlobalRef(e, tls->client);
    free(tls->output);
    free(tls->alpn);
    free(tls);
}

int cns_tls_handshake(cns_tls *tls) {
    JNIEnv *e = begin();
    return e ? finish(e, (*e)->CallIntMethod(e, tls->client, handshakeMethod)) : failedStatus;
}

int cns_tls_feed(cns_tls *tls, const void *bytes, size_t count) {
    JNIEnv *e = begin();
    if (!e) return failedStatus;
    jbyteArray data = array(e, bytes, count);
    if (data) (*e)->CallVoidMethod(e, tls->client, feedMethod, data);
    return finish(e, (int)count);
}

size_t cns_tls_output_count(cns_tls *tls) {
    if (tls->start < tls->end) return tls->end - tls->start;
    JNIEnv *e = begin();
    if (!e) return 0;
    jbyteArray data = (jbyteArray)(*e)->CallObjectMethod(e, tls->client, takeOutputMethod);
    if (!(*e)->ExceptionCheck(e) && data) {
        jsize count = (*e)->GetArrayLength(e, data);
        free(tls->output);
        tls->output = count > 0 ? malloc((size_t)count) : NULL;
        tls->start = 0;
        tls->end = tls->output ? (size_t)count : 0;
        if (tls->output) (*e)->GetByteArrayRegion(e, data, 0, count, (jbyte *)tls->output);
    }
    finish(e, 0);
    return tls->end;
}

size_t cns_tls_output(cns_tls *tls, void *buffer, size_t capacity) {
    size_t count = cns_tls_output_count(tls);
    if (count > capacity) count = capacity;
    if (count) memcpy(buffer, tls->output + tls->start, count);
    tls->start += count;
    return count;
}

int cns_tls_write(cns_tls *tls, const void *bytes, int count) {
    if (count == 0) return 0;
    JNIEnv *e = begin();
    if (!e) return failedStatus;
    jbyteArray data = array(e, bytes, (size_t)count);
    return finish(e, data ? (*e)->CallIntMethod(e, tls->client, writeMethod, data) : failedStatus);
}

int cns_tls_read(cns_tls *tls, void *buffer, int capacity) {
    JNIEnv *e = begin();
    if (!e) return failedStatus;
    jbyteArray data = (*e)->NewByteArray(e, capacity);
    int count = data ? (*e)->CallIntMethod(e, tls->client, readMethod, data) : failedStatus;
    if (count > 0 && !(*e)->ExceptionCheck(e)) (*e)->GetByteArrayRegion(e, data, 0, count, buffer);
    return finish(e, count);
}

const unsigned char *cns_tls_alpn(cns_tls *tls, unsigned *length) {
    if (!tls->alpn) {
        JNIEnv *e = begin();
        if (e) {
            jstring name = (jstring)(*e)->CallObjectMethod(e, tls->client, protocolMethod);
            if (!(*e)->ExceptionCheck(e) && name) tls->alpn = sui_jni_utf8(e, name);
            finish(e, 0);
        }
    }
    *length = tls->alpn ? (unsigned)strlen(tls->alpn) : 0;
    return (const unsigned char *)tls->alpn;
}

/// What went wrong is in the log (TlsClient writes it).
unsigned long cns_tls_last_error(char *message, size_t capacity) {
    if (message && capacity) message[0] = 0;
    return 0;
}
#endif

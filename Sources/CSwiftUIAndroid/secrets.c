#ifdef __ANDROID__
// SecretService's calls (see Sources/SecretService) on Android: dev.v57.swiftui.SecretStore keeps the items encrypted
// under a key in the Android Keystore. Same functions and results as CSecretService's on Linux: 0 done, 1 no such
// item, -1 failed (`*error` holds a message to free with v57_secret_free).
#include "jni_support.h"
#include <stdlib.h>
#include <string.h>

static jclass storeClass;
static jmethodID storeMethod, lookupMethod, clearMethod, allMethod;

void sui_secrets_load(JNIEnv *e) {
    jclass found = (*e)->FindClass(e, "dev/v57/swiftui/SecretStore");
    if (!found) { (*e)->ExceptionClear(e); return; }
    storeClass = (*e)->NewGlobalRef(e, found);
    (*e)->DeleteLocalRef(e, found);
    storeMethod = (*e)->GetStaticMethodID(e, storeClass, "store", "(Ljava/lang/String;Ljava/lang/String;[B)V");
    lookupMethod = (*e)->GetStaticMethodID(e, storeClass, "lookup", "(Ljava/lang/String;Ljava/lang/String;)[B");
    clearMethod = (*e)->GetStaticMethodID(e, storeClass, "clear", "(Ljava/lang/String;Ljava/lang/String;)Z");
    allMethod = (*e)->GetStaticMethodID(e, storeClass, "all", "(Ljava/lang/String;)[Ljava/lang/Object;");
}

/// Takes the pending Java exception as the error message; false when there is none.
static bool failed(JNIEnv *e, char **error) {
    jthrowable thrown = (*e)->ExceptionOccurred(e);
    if (!thrown) return false;
    (*e)->ExceptionClear(e);
    jclass type = (*e)->GetObjectClass(e, thrown);
    jmethodID describe = (*e)->GetMethodID(e, type, "toString", "()Ljava/lang/String;");
    jstring text = (jstring)(*e)->CallObjectMethod(e, thrown, describe);
    if ((*e)->ExceptionCheck(e)) { (*e)->ExceptionClear(e); text = NULL; }
    if (error) *error = text ? sui_jni_utf8(e, text) : strdup("Keystore error");
    return true;
}

static JNIEnv *begin(char **error) {
    JNIEnv *e = storeClass ? sui_jni_env() : NULL;
    if (!e || (*e)->PushLocalFrame(e, 16) != 0) {
        if (error) *error = strdup("the app isn't running in SwiftUIActivity");
        return NULL;
    }
    return e;
}

static int finish(JNIEnv *e, int result) {
    (*e)->PopLocalFrame(e, NULL);
    return result;
}

static uint8_t *copy(JNIEnv *e, jbyteArray array, size_t *length) {
    jsize count = (*e)->GetArrayLength(e, array);
    uint8_t *bytes = malloc(count > 0 ? (size_t)count : 1);
    if (bytes) (*e)->GetByteArrayRegion(e, array, 0, count, (jbyte *)bytes);
    *length = bytes ? (size_t)count : 0;
    return bytes;
}

int v57_secret_store(const char *service, const char *account, const char *label, const uint8_t *data, size_t length,
                     char **error) {
    JNIEnv *e = begin(error);
    if (!e) return -1;
    jbyteArray bytes = (*e)->NewByteArray(e, (jsize)length);
    if (bytes && length) (*e)->SetByteArrayRegion(e, bytes, 0, (jsize)length, (const jbyte *)data);
    if (bytes) {
        (*e)->CallStaticVoidMethod(e, storeClass, storeMethod, sui_jni_string(e, service), sui_jni_string(e, account), bytes);
    }
    return finish(e, failed(e, error) ? -1 : 0);
}

int v57_secret_lookup(const char *service, const char *account, uint8_t **data, size_t *length, char **error) {
    JNIEnv *e = begin(error);
    if (!e) return -1;
    jbyteArray bytes = (jbyteArray)(*e)->CallStaticObjectMethod(
        e, storeClass, lookupMethod, sui_jni_string(e, service), sui_jni_string(e, account));
    if (failed(e, error)) return finish(e, -1);
    if (!bytes) return finish(e, 1);
    *data = copy(e, bytes, length);
    return finish(e, 0);
}

int v57_secret_clear(const char *service, const char *account, char **error) {
    JNIEnv *e = begin(error);
    if (!e) return -1;
    jboolean found = (*e)->CallStaticBooleanMethod(
        e, storeClass, clearMethod, sui_jni_string(e, service), sui_jni_string(e, account));
    if (failed(e, error)) return finish(e, -1);
    return finish(e, found ? 0 : 1);
}

int v57_secret_search(const char *service, void *context,
                      void (*callback)(void *, const char *, const uint8_t *, size_t), char **error) {
    JNIEnv *e = begin(error);
    if (!e) return -1;
    // account, bytes, account, bytes, …
    jobjectArray items = (jobjectArray)(*e)->CallStaticObjectMethod(e, storeClass, allMethod, sui_jni_string(e, service));
    if (failed(e, error)) return finish(e, -1);
    jsize count = items ? (*e)->GetArrayLength(e, items) : 0;
    for (jsize i = 0; i + 1 < count; i += 2) {
        jstring name = (jstring)(*e)->GetObjectArrayElement(e, items, i);
        jbyteArray bytes = (jbyteArray)(*e)->GetObjectArrayElement(e, items, i + 1);
        char *account = sui_jni_utf8(e, name);
        size_t length = 0;
        uint8_t *data = copy(e, bytes, &length);
        callback(context, account, data, length);
        free(account);
        free(data);
        (*e)->DeleteLocalRef(e, name);
        (*e)->DeleteLocalRef(e, bytes);
    }
    return finish(e, 0);
}

void v57_secret_free(void *pointer) { free(pointer); }
#endif

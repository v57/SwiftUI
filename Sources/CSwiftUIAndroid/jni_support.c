#ifdef __ANDROID__
#include "jni_support.h"
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

extern JavaVM *sui_java_vm;

static pthread_key_t attachedKey;
static pthread_once_t attachedOnce = PTHREAD_ONCE_INIT;

static void detach(void *unused) { (*sui_java_vm)->DetachCurrentThread(sui_java_vm); }
static void makeKey(void) { pthread_key_create(&attachedKey, detach); }

JNIEnv *sui_jni_env(void) {
    JNIEnv *e = NULL;
    if (!sui_java_vm) return NULL;
    if ((*sui_java_vm)->GetEnv(sui_java_vm, (void **)&e, JNI_VERSION_1_6) != JNI_OK) {
        if ((*sui_java_vm)->AttachCurrentThread(sui_java_vm, &e, NULL) != JNI_OK) return NULL;
        pthread_once(&attachedOnce, makeKey);
        pthread_setspecific(attachedKey, e);
    }
    return e;
}

jstring sui_jni_string(JNIEnv *e, const char *utf8) {
    if (!utf8) return NULL;
    size_t length = strlen(utf8);
    jchar *units = malloc((length + 1) * sizeof(jchar));
    if (!units) return NULL;
    jsize count = 0;
    const unsigned char *p = (const unsigned char *)utf8, *end = p + length;
    while (p < end) {
        uint32_t c = *p;
        int more = c < 0x80 ? 0 : (c & 0xE0) == 0xC0 ? 1 : (c & 0xF0) == 0xE0 ? 2 : (c & 0xF8) == 0xF0 ? 3 : -1;
        bool valid = more >= 0 && p + more < end;
        if (valid && more > 0) {
            c &= 0x3F >> more;
            for (int i = 1; i <= more; i++) {
                if ((p[i] & 0xC0) != 0x80) { valid = false; break; }
                c = (c << 6) | (p[i] & 0x3F);
            }
        }
        if (!valid) { units[count++] = 0xFFFD; p++; continue; }
        p += more + 1;
        if (c >= 0x10000) {
            c -= 0x10000;
            units[count++] = (jchar)(0xD800 + (c >> 10));
            units[count++] = (jchar)(0xDC00 + (c & 0x3FF));
        } else {
            units[count++] = (jchar)c;
        }
    }
    jstring result = (*e)->NewString(e, units, count);
    free(units);
    return result;
}

char *sui_jni_utf8(JNIEnv *e, jstring string) {
    if (!string) return NULL;
    jsize length = (*e)->GetStringLength(e, string);
    const jchar *units = (*e)->GetStringChars(e, string, NULL);
    char *bytes = units ? malloc((size_t)length * 3 + 1) : NULL;
    size_t count = 0;
    for (jsize i = 0; bytes && i < length; i++) {
        uint32_t c = units[i];
        if (c >= 0xD800 && c < 0xDC00 && i + 1 < length && units[i + 1] >= 0xDC00 && units[i + 1] < 0xE000) {
            c = 0x10000 + ((c - 0xD800) << 10) + (units[++i] - 0xDC00);
        } else if (c >= 0xD800 && c < 0xE000) {
            c = 0xFFFD;
        }
        if (c < 0x80) {
            bytes[count++] = (char)c;
        } else if (c < 0x800) {
            bytes[count++] = (char)(0xC0 | (c >> 6));
            bytes[count++] = (char)(0x80 | (c & 0x3F));
        } else if (c < 0x10000) {
            bytes[count++] = (char)(0xE0 | (c >> 12));
            bytes[count++] = (char)(0x80 | ((c >> 6) & 0x3F));
            bytes[count++] = (char)(0x80 | (c & 0x3F));
        } else {
            bytes[count++] = (char)(0xF0 | (c >> 18));
            bytes[count++] = (char)(0x80 | ((c >> 12) & 0x3F));
            bytes[count++] = (char)(0x80 | ((c >> 6) & 0x3F));
            bytes[count++] = (char)(0x80 | (c & 0x3F));
        }
    }
    if (bytes) bytes[count] = 0;
    if (units) (*e)->ReleaseStringChars(e, string, units);
    return bytes;
}
#endif

#ifdef __ANDROID__
#include "CSwiftUIAndroid.h"
#include <android/log.h>
#include <android/looper.h>
#include <dlfcn.h>
#include <malloc.h>
#include <sys/system_properties.h>
#include "jni_support.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/timerfd.h>
#include <pthread.h>
#include <time.h>
#include <unistd.h>

JavaVM *sui_java_vm;
static jclass hostViewClass, textMeasureClass, pathsClass, imagesClass;
static jmethodID applyMethod, requestFrameMethod, platformMethod, measureMethod, pathOpMethod, decodeMethod, pixelsMethod, releaseImageMethod;
static jintArray imageSizeOut;
static jfloatArray measureOut;

static JNIEnv *env(void) { return sui_jni_env(); }

static void check(JNIEnv *e) {
    if ((*e)->ExceptionCheck(e)) {
        (*e)->ExceptionDescribe(e);
        (*e)->ExceptionClear(e);
    }
}

void sui_log(int priority, const char *message) { __android_log_write(priority, "SwiftUI", message); }

void sui_host_apply(sui_ref host, const void *bytes, int32_t length) {
    JNIEnv *e = env();
    jobject buffer = (*e)->NewDirectByteBuffer(e, (void *)bytes, length);
    (*e)->CallVoidMethod(e, (jobject)host, applyMethod, buffer);
    check(e);
    (*e)->DeleteLocalRef(e, buffer);
}

void sui_host_request_frame(sui_ref host) {
    JNIEnv *e = env();
    (*e)->CallVoidMethod(e, (jobject)host, requestFrameMethod);
    check(e);
}

char *sui_host_platform(sui_ref host, int32_t op, const char *argument) {
    JNIEnv *e = env();
    jstring arg = sui_jni_string(e, argument);
    jstring result = (jstring)(*e)->CallObjectMethod(e, (jobject)host, platformMethod, op, arg);
    check(e);
    if (arg) (*e)->DeleteLocalRef(e, arg);
    if (!result) return NULL;
    char *copy = sui_jni_utf8(e, result);
    (*e)->DeleteLocalRef(e, result);
    return copy;
}

void sui_measure_text(const void *spec, int32_t length, float maxWidth, float *out) {
    JNIEnv *e = env();
    jobject buffer = (*e)->NewDirectByteBuffer(e, (void *)spec, length);
    (*e)->CallStaticVoidMethod(e, textMeasureClass, measureMethod, buffer, maxWidth, measureOut);
    check(e);
    (*e)->GetFloatArrayRegion(e, measureOut, 0, 4, out);
    (*e)->DeleteLocalRef(e, buffer);
}

void *sui_path_op(const void *paths, int32_t length, int32_t op, bool evenOdd, int32_t *resultLength) {
    JNIEnv *e = env();
    jobject buffer = (*e)->NewDirectByteBuffer(e, (void *)paths, length);
    jbyteArray result = (jbyteArray)(*e)->CallStaticObjectMethod(e, pathsClass, pathOpMethod, buffer, op, (jboolean)evenOdd);
    check(e);
    (*e)->DeleteLocalRef(e, buffer);
    *resultLength = 0;
    if (!result) return NULL;
    jsize count = (*e)->GetArrayLength(e, result);
    void *bytes = malloc(count > 0 ? count : 1);
    (*e)->GetByteArrayRegion(e, result, 0, count, bytes);
    (*e)->DeleteLocalRef(e, result);
    *resultLength = count;
    return bytes;
}

int32_t sui_decode_image(const void *bytes, int32_t length, int32_t *size) {
    JNIEnv *e = env();
    jobject buffer = (*e)->NewDirectByteBuffer(e, (void *)bytes, length);
    jint id = (*e)->CallStaticIntMethod(e, imagesClass, decodeMethod, buffer, imageSizeOut);
    check(e);
    (*e)->DeleteLocalRef(e, buffer);
    (*e)->GetIntArrayRegion(e, imageSizeOut, 0, 2, size);
    return id;
}

int32_t sui_pixel_image(const void *bytes, int32_t width, int32_t height, int32_t bytesPerRow, bool opaque) {
    if (!bytes || width <= 0 || height <= 0) return -1;
    JNIEnv *e = env();
    jobject buffer = (*e)->NewDirectByteBuffer(e, (void *)bytes, (jlong)bytesPerRow * height);
    jint id = (*e)->CallStaticIntMethod(e, imagesClass, pixelsMethod, buffer, width, height, bytesPerRow, (jboolean)opaque);
    if ((*e)->ExceptionCheck(e)) { check(e); id = -1; }
    (*e)->DeleteLocalRef(e, buffer);
    return id;
}

void sui_release_image(int32_t id) {
    JNIEnv *e = env();
    (*e)->CallStaticVoidMethod(e, imagesClass, releaseImageMethod, id);
    check(e);
}

void sui_delete_global_ref(sui_ref ref) {
    if (ref) (*env())->DeleteGlobalRef(env(), (jobject)ref);
}

// MARK: Main loop

int _dispatch_get_main_queue_handle_4CF(void);
void _dispatch_main_queue_callback_4CF(void *msg);

static int timerFd = -1;

static int onMainQueue(int fd, int events, void *data) {
    uint64_t value;
    read(fd, &value, sizeof value); // eventfd: reset the counter
    _dispatch_main_queue_callback_4CF(NULL);
    swiftui_timer_fired(); // work on the main queue may have scheduled run loop timers
    return 1;
}

static int onTimer(int fd, int events, void *data) {
    uint64_t expirations;
    read(fd, &expirations, sizeof expirations);
    swiftui_timer_fired();
    return 1;
}

void sui_main_loop_install(void) {
    static bool installed = false;
    if (installed) return;
    installed = true;
    ALooper *looper = ALooper_forThread();
    if (!looper) return;
    int fd = _dispatch_get_main_queue_handle_4CF();
    ALooper_addFd(looper, fd, ALOOPER_POLL_CALLBACK, ALOOPER_EVENT_INPUT, onMainQueue, NULL);
    timerFd = timerfd_create(CLOCK_MONOTONIC, TFD_NONBLOCK | TFD_CLOEXEC);
    ALooper_addFd(looper, timerFd, ALOOPER_POLL_CALLBACK, ALOOPER_EVENT_INPUT, onTimer, NULL);
    // Work queued before installation.
    _dispatch_main_queue_callback_4CF(NULL);
}

void sui_main_loop_arm_timer(double seconds) {
    if (timerFd < 0) return;
    struct itimerspec spec = {0};
    if (seconds >= 0) {
        if (seconds < 0.000001) seconds = 0.000001; // zero would disarm
        spec.it_value.tv_sec = (time_t)seconds;
        spec.it_value.tv_nsec = (long)((seconds - (double)spec.it_value.tv_sec) * 1e9);
    }
    timerfd_settime(timerFd, 0, &spec, NULL);
}

// MARK: Kotlin → Swift

/// The runtime's `CommandLine.arguments` (it would read the process's command line).
void _swift_stdlib_overrideUnsafeArgvArgc(char **argv, int argc);

/// Foundation finds the main bundle beside the process's executable, which on Android is the system's app_process64,
/// and only macOS's build reads CFProcessPath. CoreFoundation's accessors for the path and the name return where it
/// keeps them: the path AppBundle.kt chose goes there, before anything asks for Bundle.main.
extern char **_CFGetProcessPath(void), **_CFGetProgname(void);

static void use_process_path(void) {
    const char *path = getenv("CFProcessPath");
    if (!path) return;
    char **stored_path = _CFGetProcessPath(), **stored_name = _CFGetProgname();
    const char *slash = strrchr(path, '/');
    *stored_path = strdup(path);
    *stored_name = strdup(slash ? slash + 1 : path);
}

/// Runs the app library's `main` (the `@main App`'s entry point). On Android `App.main()` only
/// registers the app's scenes with the backend and returns; Kotlin then creates hosts.
static jboolean runMain(JNIEnv *e, jclass cls, jstring library) {
    sui_main_loop_install();
    const char *name = (*e)->GetStringUTFChars(e, library, NULL);
    char path[512];
    snprintf(path, sizeof path, "lib%s.so", name);
    (*e)->ReleaseStringUTFChars(e, library, name);
    void *handle = dlopen(path, RTLD_NOW | RTLD_NOLOAD);
    if (!handle) handle = dlopen(path, RTLD_NOW);
    int (*entry)(int, char **) = handle ? (int (*)(int, char **))dlsym(handle, "main") : NULL;
    if (!entry) {
        __android_log_print(ANDROID_LOG_ERROR, "SwiftUI", "No main entry point in %s: %s", path, dlerror());
        return JNI_FALSE;
    }
    use_process_path();
    // Android gives an app no arguments. Debugging: `am start -e env.SWIFTUI_ARGUMENTS "'--page buttons'"`.
    static char *argv[32] = {"swiftui", NULL};
    int argc = 1;
    const char *arguments = getenv("SWIFTUI_ARGUMENTS");
    if (arguments) {
        char *rest = strdup(arguments), *next;
        while (argc < 31 && (next = strsep(&rest, " "))) if (*next) argv[argc++] = next;
    }
    _swift_stdlib_overrideUnsafeArgvArgc(argv, argc);
    entry(argc, argv);
    return JNI_TRUE;
}

static jlong createHost(JNIEnv *e, jclass cls, jobject view, jfloat density, jint scene) {
    return swiftui_create_host((*e)->NewGlobalRef(e, view), density, scene);
}

static void destroyHost(JNIEnv *e, jclass cls, jlong host) { swiftui_destroy_host(host); }
static void setSize(JNIEnv *e, jclass cls, jlong host, jfloat w, jfloat h) { swiftui_set_size(host, w, h); }
static void setInsets(JNIEnv *e, jclass cls, jlong host, jfloat t, jfloat l, jfloat b, jfloat r) { swiftui_set_insets(host, t, l, b, r); }
static void setEnvironment(JNIEnv *e, jclass cls, jlong host, jint key, jint value) { swiftui_set_environment(host, key, value); }

static void event(JNIEnv *e, jclass cls, jlong host, jint node, jint type, jdouble a, jdouble b, jdouble c, jstring text) {
    char *chars = sui_jni_utf8(e, text);
    swiftui_event(host, node, type, a, b, c, chars);
    free(chars);
}

static void frame(JNIEnv *e, jclass cls, jlong host, jlong nanos) { swiftui_frame(host, (double)nanos / 1e9); }
static void releaseFreedMemory(JNIEnv *e, jclass cls) {
    // M_PURGE_ALL (Android 14) also takes what the threads keep; older systems refuse it and take M_PURGE.
    if (!mallopt(-104, 0)) mallopt(-101, 0);
}
static jboolean back(JNIEnv *e, jclass cls, jlong host) { return swiftui_back(host); }
static jboolean key(JNIEnv *e, jclass cls, jlong host, jint code, jstring characters, jint modifiers, jint phase) {
    char *chars = sui_jni_utf8(e, characters);
    bool handled = swiftui_key(host, code, chars, modifiers, phase);
    free(chars);
    return handled;
}
static void mediaEvent(JNIEnv *e, jclass cls, jint session, jint kind, jdouble a, jdouble b, jstring text) {
    char *chars = sui_jni_utf8(e, text);
    swiftui_media_event(session, kind, a, b, chars);
    free(chars);
}

static jint mediaRead(JNIEnv *e, jclass cls, jlong source, jlong position, jbyteArray buffer, jint offset, jint size) {
    void *bytes = malloc(size);
    if (!bytes) return -1;
    jint count = swiftui_media_read(source, position, bytes, size);
    if (count > 0) (*e)->SetByteArrayRegion(e, buffer, offset, count, bytes);
    free(bytes);
    return count;
}
static jlong mediaSize(JNIEnv *e, jclass cls, jlong source) { return swiftui_media_size(source); }

static void webEvent(JNIEnv *e, jclass cls, jint session, jint kind, jint value, jstring text) {
    char *chars = sui_jni_utf8(e, text);
    swiftui_web_event(session, kind, value, chars);
    free(chars);
}

static jboolean webDecide(JNIEnv *e, jclass cls, jint session, jstring url, jboolean isMainFrame, jboolean isLink) {
    char *chars = sui_jni_utf8(e, url);
    bool goes = swiftui_web_decide(session, chars, isMainFrame, isLink);
    free(chars);
    return goes;
}

// MARK: stdout/stderr → logcat (print() output, e.g. geometry probes)

static int outputPipe[2];

static void *forwardOutput(void *unused) {
    char buffer[2048];
    size_t used = 0;
    for (;;) {
        ssize_t count = read(outputPipe[0], buffer + used, sizeof buffer - 1 - used);
        if (count <= 0) break;
        used += (size_t)count;
        buffer[used] = 0;
        char *start = buffer, *newline;
        while ((newline = strchr(start, '\n'))) {
            *newline = 0;
            __android_log_write(ANDROID_LOG_INFO, "SwiftUI.stdout", start);
            start = newline + 1;
        }
        used = strlen(start);
        memmove(buffer, start, used);
        if (used == sizeof buffer - 1) { __android_log_write(ANDROID_LOG_INFO, "SwiftUI.stdout", buffer); used = 0; }
    }
    return NULL;
}

static void redirectOutput(void) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    setvbuf(stderr, NULL, _IONBF, 0);
    if (pipe(outputPipe) != 0) return;
    dup2(outputPipe[1], STDOUT_FILENO);
    dup2(outputPipe[1], STDERR_FILENO);
    pthread_t thread;
    if (pthread_create(&thread, NULL, forwardOutput, NULL) == 0) pthread_detach(thread);
}

JNIEXPORT jint JNI_OnLoad(JavaVM *javaVM, void *reserved) {
    sui_java_vm = javaVM;
    redirectOutput();
    JNIEnv *e = env();
    jclass native = (*e)->FindClass(e, "dev/v57/swiftui/Native");
    if (!native) { check(e); return JNI_VERSION_1_6; }
    static const JNINativeMethod methods[] = {
        {"runMain", "(Ljava/lang/String;)Z", (void *)runMain},
        {"createHost", "(Ldev/v57/swiftui/HostView;FI)J", (void *)createHost},
        {"destroyHost", "(J)V", (void *)destroyHost},
        {"setSize", "(JFF)V", (void *)setSize},
        {"setInsets", "(JFFFF)V", (void *)setInsets},
        {"setEnvironment", "(JII)V", (void *)setEnvironment},
        {"event", "(JIIDDDLjava/lang/String;)V", (void *)event},
        {"frame", "(JJ)V", (void *)frame},
        {"back", "(J)Z", (void *)back},
        {"releaseFreedMemory", "()V", (void *)releaseFreedMemory},
        {"key", "(JILjava/lang/String;II)Z", (void *)key},
        {"mediaEvent", "(IIDDLjava/lang/String;)V", (void *)mediaEvent},
        {"mediaRead", "(JJ[BII)I", (void *)mediaRead},
        {"mediaSize", "(J)J", (void *)mediaSize},
        {"webEvent", "(IIILjava/lang/String;)V", (void *)webEvent},
        {"webDecide", "(ILjava/lang/String;ZZ)Z", (void *)webDecide},
    };
    (*e)->RegisterNatives(e, native, methods, sizeof methods / sizeof methods[0]);
    check(e);
    hostViewClass = (*e)->NewGlobalRef(e, (*e)->FindClass(e, "dev/v57/swiftui/HostView"));
    applyMethod = (*e)->GetMethodID(e, hostViewClass, "apply", "(Ljava/nio/ByteBuffer;)V");
    requestFrameMethod = (*e)->GetMethodID(e, hostViewClass, "requestFrame", "()V");
    platformMethod = (*e)->GetMethodID(e, hostViewClass, "platform", "(ILjava/lang/String;)Ljava/lang/String;");
    textMeasureClass = (*e)->NewGlobalRef(e, (*e)->FindClass(e, "dev/v57/swiftui/TextMeasure"));
    measureMethod = (*e)->GetStaticMethodID(e, textMeasureClass, "measure", "(Ljava/nio/ByteBuffer;F[F)V");
    measureOut = (*e)->NewGlobalRef(e, (*e)->NewFloatArray(e, 4));
    pathsClass = (*e)->NewGlobalRef(e, (*e)->FindClass(e, "dev/v57/swiftui/Paths"));
    pathOpMethod = (*e)->GetStaticMethodID(e, pathsClass, "op", "(Ljava/nio/ByteBuffer;IZ)[B");
    imagesClass = (*e)->NewGlobalRef(e, (*e)->FindClass(e, "dev/v57/swiftui/Images"));
    decodeMethod = (*e)->GetStaticMethodID(e, imagesClass, "decode", "(Ljava/nio/ByteBuffer;[I)I");
    pixelsMethod = (*e)->GetStaticMethodID(e, imagesClass, "pixels", "(Ljava/nio/ByteBuffer;IIIZ)I");
    releaseImageMethod = (*e)->GetStaticMethodID(e, imagesClass, "release", "(I)V");
    imageSizeOut = (*e)->NewGlobalRef(e, (*e)->NewIntArray(e, 2));
    sui_secrets_load(e);
    sui_device_load(e);
    sui_tls_load(e);
    sui_media_load(e);
    sui_web_load(e);
    sui_surface_load(e, native);
    sui_discovery_load(e, native);
    sui_services_load(e, native);
    sui_stalls_load(e, native);
    check(e);
    return JNI_VERSION_1_6;
}
#endif

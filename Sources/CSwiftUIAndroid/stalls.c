#ifdef __ANDROID__
// What the main thread is doing when it stopped answering: debug builds' watchdog (Stalls.kt) asks. Android writes such
// a trace only when the app isn't responding for good, and only root may read it.
#include "jni_support.h"
#include <android/log.h>
#include <dlfcn.h>
#include <signal.h>
#include <stdatomic.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <unwind.h>

#define FRAMES 48
static void *frames[FRAMES];
static int count;
static atomic_int done;

static _Unwind_Reason_Code add(struct _Unwind_Context *context, void *unused) {
    uintptr_t pc = _Unwind_GetIP(context);
    if (pc) frames[count++] = (void *)pc;
    return count < FRAMES ? _URC_NO_REASON : _URC_END_OF_STACK;
}

static void interrupted(int signal) {
    count = 0;
    _Unwind_Backtrace(add, NULL);
    atomic_store(&done, 1);
}

static void mainStack(JNIEnv *e, jclass c) {
    struct sigaction action = {.sa_handler = interrupted, .sa_flags = SA_RESTART | SA_ONSTACK}, before;
    sigaction(SIGPROF, &action, &before);
    atomic_store(&done, 0);
    tgkill(getpid(), getpid(), SIGPROF);
    for (int i = 0; i < 200 && !atomic_load(&done); i++) nanosleep(&(struct timespec){.tv_nsec = 5000000}, NULL);
    sigaction(SIGPROF, &before, NULL);
    if (!atomic_load(&done)) return;
    for (int i = 0; i < count; i++) {
        Dl_info info = {0};
        dladdr(frames[i], &info);
        const char *file = info.dli_fname ? strrchr(info.dli_fname, '/') : NULL;
        __android_log_print(ANDROID_LOG_INFO, "SwiftUIStall", "#%02d %s %s+%ld", i, file ? file + 1 : "?", info.dli_sname ? info.dli_sname : "?",
                            (long)((char *)frames[i] - (char *)(info.dli_saddr ? info.dli_saddr : info.dli_fbase)));
    }
}

void sui_stalls_load(JNIEnv *e, jclass native) {
    static const JNINativeMethod method = {"mainStack", "()V", (void *)mainStack};
    if ((*e)->RegisterNatives(e, native, &method, 1) != 0) (*e)->ExceptionClear(e);
}
#endif

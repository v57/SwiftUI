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
#include <stdio.h>
#include <ucontext.h>
#include <unistd.h>

#define FRAMES 48
static void *frames[FRAMES];
static int count;
static atomic_int done;

/// Where the main thread's stack ends.
static uintptr_t top;

/// Follows the frame pointers: an unwinder reads through whatever register it takes for the frame, and one interrupted at
/// a function's start (`malloc`) took the app down.
static void interrupted(int signal, siginfo_t *info, void *context) {
    count = 0;
#ifdef __aarch64__
    mcontext_t *at = &((ucontext_t *)context)->uc_mcontext;
    frames[count++] = (void *)at->pc;
    frames[count++] = (void *)at->regs[30];
    uintptr_t frame = at->regs[29], below = at->sp;
    while (count < FRAMES && frame >= below && frame % 8 == 0 && frame + 16 <= top) {
        uintptr_t caller = ((uintptr_t *)frame)[1];
        if (caller && (void *)caller != frames[count - 1]) frames[count++] = (void *)caller;
        below = frame + 16;
        frame = *(uintptr_t *)frame;
    }
#endif
    atomic_store(&done, 1);
}

static void findTop(void) {
    FILE *maps = fopen("/proc/self/maps", "r");
    if (!maps) return;
    char line[512];
    while (fgets(line, sizeof(line), maps)) {
        unsigned long start, end;
        if (strstr(line, "[stack]") && sscanf(line, "%lx-%lx", &start, &end) == 2) top = end;
    }
    fclose(maps);
}

static void mainStack(JNIEnv *e, jclass c) {
    struct sigaction action = {.sa_sigaction = interrupted, .sa_flags = SA_RESTART | SA_ONSTACK | SA_SIGINFO}, before;
    if (!top) findTop();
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

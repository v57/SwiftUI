#ifdef __ANDROID__
// URLSession on swift-corelibs-foundation keeps watching a socket for writing after libcurl stopped asking for it: a
// connected socket can always be written, so the watch fired without a pause and every open connection that waits for its
// answer (a stream of events, a slow download) kept two or three cores busy. libcurl says what it wants of a socket
// through one callback, which Foundation hands over in one call; this puts a callback of our own in between that takes
// the socket off the watch before it's watched for less. How the call gets here: preferences.c.
#include <dlfcn.h>
#include <stdatomic.h>

typedef int (*socket_function)(void *easy, int socket, int what, void *user, void *assigned);

// libcurl's CURL_POLL_*: IN 1, OUT 2, INOUT 3.
enum { poll_both = 3, poll_remove = 4 };

static _Atomic(socket_function) foundation;
/// What each socket is watched for.
static _Atomic unsigned char watched[32768];

static int watch(void *easy, int socket, int what, void *user, void *assigned) {
    socket_function original = atomic_load(&foundation);
    if (socket < 0 || socket >= (int)sizeof watched) return original(easy, socket, what, user, assigned);
    int wants = what & poll_both;
    int had = atomic_exchange(&watched[socket], (unsigned char)wants);
    if (wants && (had & ~wants) && assigned) {
        original(easy, socket, poll_remove, user, assigned);
        assigned = 0;
    }
    return original(easy, socket, what, user, assigned);
}

#ifdef SWIFTUI_STATIC_RUNTIME
#define set_function __wrap_CFURLSession_multi_setopt_sf
extern int __real_CFURLSession_multi_setopt_sf(void *multi, int option, socket_function function);
#else
#define set_function CFURLSession_multi_setopt_sf
#endif

__attribute__((visibility("default")))
int set_function(void *multi, int option, socket_function function) {
#ifdef SWIFTUI_STATIC_RUNTIME
#define original_set __real_CFURLSession_multi_setopt_sf
#else
    static int (*original_set)(void *, int, socket_function);
    if (!original_set) original_set = (int (*)(void *, int, socket_function))dlsym(RTLD_NEXT, "CFURLSession_multi_setopt_sf");
#endif
    if (!function) return original_set(multi, option, function);
    atomic_store(&foundation, function);
    return original_set(multi, option, watch);
}
#endif

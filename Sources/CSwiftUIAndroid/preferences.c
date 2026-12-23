#ifdef __ANDROID__
// UserDefaults on Android. swift-corelibs-foundation builds the preferences folder there from an absolute path,
// "/Apple/Library/Preferences", which no app can write: every default was lost when the app quit. The path goes
// through one exported CoreFoundation call, and the dynamic linker looks in the app's library before Foundation's, so
// this definition gets Foundation's own calls too. It moves that one folder into the app's private storage ($HOME) and
// passes everything else on.
// In a release Foundation is in the app's library itself: the linker turns Foundation's calls into ones to
// __wrap_CFURL… (--wrap, Android/scripts/build-app).
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <sys/stat.h>

typedef const void *CFTypeRef;
extern signed long CFStringGetLength(CFTypeRef string);
extern unsigned char CFStringGetCString(CFTypeRef string, char *buffer, signed long size, unsigned int encoding);
extern CFTypeRef CFStringCreateWithCString(CFTypeRef allocator, const char *string, unsigned int encoding);
extern void CFRelease(CFTypeRef value);

static const unsigned int utf8 = 0x08000100;
static const char broken[] = "/Apple/Library/Preferences";

#ifdef SWIFTUI_STATIC_RUNTIME
extern CFTypeRef __real_CFURLCreateWithFileSystemPathRelativeToBase(CFTypeRef, CFTypeRef, signed long, unsigned char, CFTypeRef);
#define create_url_function __wrap_CFURLCreateWithFileSystemPathRelativeToBase
#else
typedef CFTypeRef (*create_url)(CFTypeRef, CFTypeRef, signed long, unsigned char, CFTypeRef);
#define create_url_function CFURLCreateWithFileSystemPathRelativeToBase
#endif

static void make_folders(char *path) {
    for (char *slash = strchr(path + 1, '/'); slash; slash = strchr(slash + 1, '/')) {
        *slash = 0;
        mkdir(path, 0700);
        *slash = '/';
    }
    mkdir(path, 0700);
}

__attribute__((visibility("default")))
CFTypeRef create_url_function(CFTypeRef allocator, CFTypeRef path, signed long style, unsigned char directory, CFTypeRef base) {
#ifdef SWIFTUI_STATIC_RUNTIME
#define original __real_CFURLCreateWithFileSystemPathRelativeToBase
#else
    static create_url original;
    if (!original) original = (create_url)dlsym(RTLD_NEXT, "CFURLCreateWithFileSystemPathRelativeToBase");
#endif
    char buffer[1024];
    const char *home = getenv("HOME");
    signed long length = path ? CFStringGetLength(path) : 0;
    if (!home || length < (signed long)sizeof broken - 1 || length > 200 || !CFStringGetCString(path, buffer, sizeof buffer, utf8)
        || strncmp(buffer, broken, sizeof broken - 1) != 0)
        return original(allocator, path, style, directory, base);
    char moved[2048];
    snprintf(moved, sizeof moved, "%s/%s", home, buffer + sizeof "/Apple/" - 1);
    make_folders(moved);
    CFTypeRef string = CFStringCreateWithCString(allocator, moved, utf8);
    CFTypeRef url = original(allocator, string, style, directory, NULL);
    CFRelease(string);
    return url;
}
#endif

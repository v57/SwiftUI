// JNI glue between the Swift backend (SwiftUIAndroid) and the Kotlin host (dev.v57.swiftui).
// Swift calls the sui_* functions; Kotlin's `dev.v57.swiftui.Native` methods call the swiftui_*
// functions that Swift exports with @_cdecl. Everything runs on the Android main thread.
#pragma once
#ifdef __ANDROID__
#include <stdbool.h>
#include <stdint.h>
#include <sys/system_properties.h>

/// A JNI global reference (jobject).
typedef void *sui_ref;

// MARK: Swift → Kotlin
void sui_log(int priority, const char *message);
/// HostView.apply(ByteBuffer): applies a batch of render commands.
void sui_host_apply(sui_ref host, const void *bytes, int32_t length);
/// HostView.requestFrame(): one Choreographer frame callback (→ swiftui_frame).
void sui_host_request_frame(sui_ref host);
/// HostView.platform(op, argument): platform services (open URL, haptics, share, ...).
/// Returns a string result (malloc'd, caller frees) or NULL.
char *sui_host_platform(sui_ref host, int32_t op, const char *argument);
/// TextMeasure.measure(spec, maxWidth, out): out = width, height, first baseline, line height.
void sui_measure_text(const void *spec, int32_t length, float maxWidth, float *out);
void sui_delete_global_ref(sui_ref ref);
/// Images.decode(ByteBuffer, out): decodes PNG/JPEG/WebP/... into a bitmap the host keeps
/// (Images.decoded[id]); out = width, height (px). Returns the id, or -1.
int32_t sui_decode_image(const void *bytes, int32_t length, int32_t *size);
/// Images.pixels(ByteBuffer, width, height, bytesPerRow, opaque): a bitmap of premultiplied BGRA pixels the host
/// keeps. Returns the id, or -1.
int32_t sui_pixel_image(const void *bytes, int32_t width, int32_t height, int32_t bytesPerRow, bool opaque);
/// Images.release(id): drops a decoded bitmap.
void sui_release_image(int32_t id);
/// Paths.op(ByteBuffer, op, evenOdd): boolean operation of two encoded paths (path a, path b).
/// Returns the encoded result (malloc'd; caller frees) and its length.
void *sui_path_op(const void *paths, int32_t length, int32_t op, bool evenOdd, int32_t *resultLength);

/// MediaSession's calls: a media player with its view (AndroidMediaPlayer.swift). `create` returns its id, or -1.
int32_t sui_media_create(void);
void sui_media_open(int32_t id, const char *address);
void sui_media_command(int32_t id, int32_t command, double value);
double sui_media_position(int32_t id);

/// WebSession's calls: a web page with its view (AndroidWebPage.swift). `create` returns its id, or -1; `open` takes an
/// address, or HTML with the address its links are relative to.
int32_t sui_web_create(void);
void sui_web_open(int32_t id, const char *address, const char *html);
void sui_web_command(int32_t id, int32_t command);
void sui_web_evaluate(int32_t id, int32_t request, const char *script);

/// SurfaceSession's calls: a view something else draws into, with raw input (AndroidSurface.swift). `create` returns its
/// id, or -1; `place` puts the picture in a part of the view (dp).
/// `takesInput`: every finger, mouse button and key over it, and the keyboard's focus.
int32_t sui_surface_create(bool takesInput);
void sui_surface_place(int32_t id, float x, float y, float width, float height);
void sui_surface_keyboard(int32_t id, bool shown);
void sui_surface_release(int32_t id);

// MARK: Main loop
/// Drains libdispatch's main queue and fires Foundation run loop timers on the main ALooper.
/// Call on the main thread.
void sui_main_loop_install(void);
/// Wakes the main looper after `seconds` (timers); negative disarms.
void sui_main_loop_arm_timer(double seconds);

// MARK: Kotlin → Swift (implemented in Swift with @_cdecl)
int64_t swiftui_create_host(sui_ref hostView, float density, int32_t scene);
void swiftui_destroy_host(int64_t host);
void swiftui_set_size(int64_t host, float width, float height);
void swiftui_set_insets(int64_t host, float top, float left, float bottom, float right);
void swiftui_set_environment(int64_t host, int32_t key, int32_t value);
void swiftui_event(int64_t host, int32_t node, int32_t type, double a, double b, double c, const char *text);
void swiftui_frame(int64_t host, double seconds);
bool swiftui_back(int64_t host);
/// A key no text field took (AndroidKeys.swift). `phase`: 0 down, 1 repeat, 2 up. Returns whether it was handled.
bool swiftui_key(int64_t host, int32_t code, const char *characters, int32_t modifiers, int32_t phase);
void swiftui_timer_fired(void);
void swiftui_media_event(int32_t session, int32_t kind, double a, double b, const char *text);
/// A source's bytes, on any thread (AndroidMediaPlayer.swift): how many there were, 0 at the end, -1 when they can't be read.
int32_t swiftui_media_read(int64_t source, int64_t position, void *buffer, int32_t count);
int64_t swiftui_media_size(int64_t source);
void swiftui_web_event(int32_t session, int32_t kind, int32_t value, const char *text);
bool swiftui_web_decide(int32_t session, const char *url, bool isMainFrame, bool isLink);
/// `window` is an ANativeWindow, valid until the call with NULL returns.
void swiftui_surface_changed(int32_t session, void *window);
/// `touches`: the fingers down now, `count` times id, x and y.
void swiftui_surface_touches(int32_t session, const float *touches, int32_t count, double time, bool cancelled);
void swiftui_surface_pointer(int32_t session, int32_t kind, int32_t button, float x, float y, float dx, float dy, double time);
void swiftui_surface_key(int32_t session, int32_t code, bool down, int32_t modifiers, const char *text);
void swiftui_surface_text(int32_t session, int32_t kind, const char *text);
#endif

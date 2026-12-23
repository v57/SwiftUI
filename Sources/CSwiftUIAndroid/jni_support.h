// JNI helpers shared by the bridge's files.
#pragma once
#ifdef __ANDROID__
#include <jni.h>
#include <stdbool.h>
#include <stdint.h>

/// The calling thread's JNI environment. A native thread is attached on first use and detaches when it exits
/// (ART aborts the process when an attached thread exits).
JNIEnv *sui_jni_env(void);
/// Java strings from and to real UTF-8. JNI's own UTF functions use "modified UTF-8", which has no 4-byte
/// sequences: emoji would arrive broken.
jstring sui_jni_string(JNIEnv *e, const char *utf8);
/// malloc'd; the caller frees it. NULL for null.
char *sui_jni_utf8(JNIEnv *e, jstring string);
/// Finds the secret store's class and methods (JNI_OnLoad: other threads can't find the app's classes).
void sui_secrets_load(JNIEnv *e);
/// The same for the device calls (device.c).
void sui_device_load(JNIEnv *e);
/// The same for the TLS client (tls.c).
void sui_tls_load(JNIEnv *e);
/// The same for the media player (media.c).
void sui_media_load(JNIEnv *e);
/// The same for web pages (web.c).
void sui_web_load(JNIEnv *e);
/// The same for drawing surfaces (surface.c) and DNS-SD (discovery.c), which also register their own callbacks.
void sui_surface_load(JNIEnv *e, jclass native);
void sui_discovery_load(JNIEnv *e, jclass native);
/// The system services (services.c).
void sui_services_load(JNIEnv *e, jclass native);
/// The main thread's stack, for debug builds' watchdog (stalls.c).
void sui_stalls_load(JNIEnv *e, jclass native);
#endif

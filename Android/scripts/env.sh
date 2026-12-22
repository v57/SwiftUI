# Environment for cross-compiling SwiftUI to Android. Source it: `. Android/scripts/env.sh`.
# The host compiler must be the open-source toolchain of the Swift Android SDK's own version (Xcode's Swift can't read
# the SDK's modules). Where this machine keeps the tools goes into Android/local.env (not in git), which may set any of
# the variables below; SWIFT_ANDROID_VERSION alone is enough when everything is in the usual places.
ANDROID_LOCAL_ENV="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)/local.env"
[ -f "$ANDROID_LOCAL_ENV" ] && . "$ANDROID_LOCAL_ENV"
export SWIFT_ANDROID_VERSION="${SWIFT_ANDROID_VERSION:-6.4.4}"
export SWIFT_ANDROID_TOOLCHAIN="${SWIFT_ANDROID_TOOLCHAIN:-$HOME/Library/Developer/Toolchains/swift-$SWIFT_ANDROID_VERSION-RELEASE.xctoolchain}"
# The folder holding the Swift SDK's artifact bundle.
export SWIFT_ANDROID_SDKS="${SWIFT_ANDROID_SDKS:-$HOME/Library/org.swift.swiftpm/swift-sdks}"
export SWIFT_ANDROID_SDK_BUNDLE="${SWIFT_ANDROID_SDK_BUNDLE:-$SWIFT_ANDROID_SDKS/swift-$SWIFT_ANDROID_VERSION-RELEASE_android.artifactbundle}"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
export ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-$ANDROID_HOME/ndk-bundle}"
export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@21}"
export GRADLE="${GRADLE:-gradle}"
# The macOS SDK for manifests and macros, which run on the host.
export SDKROOT="${SWIFT_ANDROID_HOST_SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
export SWIFT_ANDROID_TRIPLE="${SWIFT_ANDROID_TRIPLE:-aarch64-unknown-linux-android28}"
export ADB="$ANDROID_HOME/platform-tools/adb"
# Swift runtime libraries to ship next to the app's .so.
export SWIFT_ANDROID_RUNTIME_LIBS="$SWIFT_ANDROID_SDK_BUNDLE/swift-android/swift-resources/usr/lib/swift-aarch64/android"

#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

java_is_supported() {
    local java_home="$1" version major
    [[ -x "$java_home/bin/java" ]] || return 1
    version=$("$java_home/bin/java" -version 2>&1) || return 1
    version=$(sed -nE 's/.*version "([0-9]+)(\.[0-9]+)?.*/\1\2/p' <<< "$version" | head -n 1)
    major=${version%%.*}
    [[ "$major" =~ ^[0-9]+$ ]] && (( major >= 17 ))
}

jdk="${JAVA_HOME:-}"
if ! java_is_supported "$jdk"; then
    jdk=""
    if [[ -x /usr/libexec/java_home ]]; then
        jdk=$(/usr/libexec/java_home -v 17 2>/dev/null || true)
    fi
    if ! java_is_supported "$jdk" && command -v brew >/dev/null 2>&1; then
        brew_jdk=$(brew --prefix openjdk@17 2>/dev/null || true)
        jdk="$brew_jdk/libexec/openjdk.jdk/Contents/Home"
    fi
fi
if ! java_is_supported "$jdk"; then
    echo "ERROR: JDK 17 or newer is required. Install it with: brew install openjdk@17" >&2
    exit 1
fi
export JAVA_HOME="$jdk"
export PATH="$JAVA_HOME/bin:$PATH"

sdk=""
for candidate in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do
    if [[ -n "$candidate" && -d "$candidate/platforms" && -d "$candidate/build-tools" ]]; then
        sdk=$(cd "$candidate" && pwd)
        break
    fi
done
if [[ -z "$sdk" ]]; then
    echo "ERROR: Android SDK not found. Set ANDROID_HOME or ANDROID_SDK_ROOT to an installed SDK." >&2
    exit 1
fi
export ANDROID_HOME="$sdk"
export ANDROID_SDK_ROOT="$sdk"
if [[ ! -f local.properties ]]; then
    escaped_sdk=${sdk//\\/\\\\}
    escaped_sdk=${escaped_sdk//:/\\:}
    escaped_sdk=${escaped_sdk// /\\ }
    printf 'sdk.dir=%s\n' "$escaped_sdk" > local.properties
fi

./gradlew --no-daemon assembleRelease
apk="$PWD/app/build/outputs/apk/release/antenna-release.apk"
cp app/build/outputs/apk/release/app-release.apk "$apk"
printf 'APK: %s\n' "$apk"
printf 'Size: %s bytes\n' "$(wc -c < "$apk" | tr -d '[:space:]')"

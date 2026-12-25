#!/bin/bash
# Shared build-environment helpers. Source this file from the scripts in this
# directory; it only writes caches below the repository's .build/ directory.

relayshelf_root() {
    cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd
}

relayshelf_prepare_environment() {
    local root
    root="$(relayshelf_root)"
    mkdir -p \
        "$root/.build/cache/tmp" \
        "$root/.build/cache/clang" \
        "$root/.build/cache/swiftpm" \
        "$root/.build/cache/xdg"
    export TMPDIR="$root/.build/cache/tmp/"
    export CLANG_MODULE_CACHE_PATH="$root/.build/cache/clang"
    export SWIFTPM_MODULECACHE_OVERRIDE="$root/.build/cache/swiftpm"
    export XDG_CACHE_HOME="$root/.build/cache/xdg"
}

relayshelf_probe_sdk() {
    local sdk="$1"
    local root
    root="$(relayshelf_root)"
    local probe="$root/.build/sdk_probe.swift"
    mkdir -p "$root/.build"
    printf 'import AppKit\n' > "$probe"
    /usr/bin/xcrun swiftc -sdk "$sdk" -typecheck "$probe" >/dev/null 2>&1
}

# The user-facing build command should be repeatable across machines. Probe the
# default SDK and any SDKs installed under CommandLineTools, then pick the first
# one that can typecheck against the active Swift compiler. With a complete
# Xcode installation the default SDK normally passes this probe.
relayshelf_select_sdk() {
    local root
    root="$(relayshelf_root)"
    if [[ -n "${RELAYSHELF_SDK:-}" ]]; then
        if ! relayshelf_probe_sdk "$RELAYSHELF_SDK"; then
            echo "RELAYSHELF_SDK is not compatible with the active Swift compiler: $RELAYSHELF_SDK" >&2
            return 1
        fi
        printf '%s\n' "$RELAYSHELF_SDK"
        return 0
    fi

    local -a candidates=()
    local default_sdk
    default_sdk="$(/usr/bin/xcrun --show-sdk-path 2>/dev/null || true)"
    if [[ -n "$default_sdk" ]]; then
        candidates+=("$default_sdk")
    fi
    local candidate
    for candidate in /Library/Developer/CommandLineTools/SDKs/MacOSX*.sdk; do
        [[ -d "$candidate" ]] && candidates+=("$candidate")
    done

    for candidate in "${candidates[@]}"; do
        if relayshelf_probe_sdk "$candidate"; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done

    echo "No macOS SDK is compatible with $(/usr/bin/swift --version 2>&1 | head -1)." >&2
    echo "Set RELAYSHELF_SDK to a compatible SDK if one is installed elsewhere." >&2
    return 1
}

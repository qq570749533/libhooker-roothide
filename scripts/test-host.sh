#!/bin/bash
# 用宿主接口桩检查事务边界，不连接设备或改写宿主代码页。
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p worker/host-tests
common=(-O1 -g -fsanitize=address,undefined -fno-sanitize-recover=all
    -DLH_ROOTHIDE -Ilibhooker/include/apple -Ilibhooker/include)
xcrun clang "${common[@]}" tests/jump-encoding.c libhooker/func/entry-window.c -o worker/host-tests/jump-encoding
worker/host-tests/jump-encoding
xcrun clang "${common[@]}" -c libhooker/mem/shadowMem.c -o worker/host-tests/shadow-memory-c.o
xcrun clang++ -std=c++11 "${common[@]}" tests/shadow-memory.cpp libhooker/mem/shadowMem.cpp \
    worker/host-tests/shadow-memory-c.o -o worker/host-tests/shadow-memory
worker/host-tests/shadow-memory
HOST_ARCH="$(uname -m)"
if [ "$HOST_ARCH" = "arm64" ]; then
    xcrun clang "${common[@]}" tests/thread-safety.c libhooker/mem/threadSafety.c \
        -o worker/host-tests/thread-safety
    worker/host-tests/thread-safety
else
    printf 'SKIP thread-safety host test on non-arm64 host (%s): ARM_THREAD_STATE64 types are unavailable in this SDK\n' "$HOST_ARCH"
fi
xcrun clang "${common[@]}" tests/memory-backend.c -o worker/host-tests/memory-backend
worker/host-tests/memory-backend
for mode in legacy partial-patch partial-protect unavailable legacy-retry legacy-unavailable legacy-pinned; do
    worker/host-tests/memory-backend "$mode"
done
xcrun clang "${common[@]}" tests/legacy-memory.c -o worker/host-tests/legacy-memory
for mode in ready allocation-failure protection-failure overlapping-prepare; do
    worker/host-tests/legacy-memory "$mode"
done
xcrun clang -target arm64-apple-ios15.0 -c libhooker/mem/legacy-syscalls.S \
    -o worker/host-tests/legacy-syscalls-arm64.o
if python3 -c 'import unicorn' >/dev/null 2>&1; then
    python3 tests/legacy-writer.py worker/host-tests/legacy-syscalls-arm64.o
else
    printf 'SKIP optional ARM64 writer emulation: install Unicorn 2.1.2 to run tests/legacy-writer.py\n'
fi
if [ "$HOST_ARCH" = "arm64" ]; then
    xcrun clang "${common[@]}" tests/hook-resources.c -o worker/host-tests/hook-resources
    worker/host-tests/hook-resources
else
    printf 'SKIP hook-resources host test on non-arm64 host (%s): hook-transaction.c uses ARM_THREAD_STATE64 types unavailable in this SDK\n' "$HOST_ARCH"
fi
xcrun clang "${common[@]}" tests/header-relay-mask.c -o worker/host-tests/header-relay-mask
worker/host-tests/header-relay-mask
xcrun clang "${common[@]}" tests/symbol-cache.c libhooker/dyld/macho-symbols.c \
    -o worker/host-tests/symbol-cache
worker/host-tests/symbol-cache
for width in narrow wide; do
    worker/host-tests/symbol-cache "$width" ordered
    worker/host-tests/symbol-cache "$width" shuffled
done
worker/host-tests/symbol-cache wide shuffled --no-index-memory
xcrun clang "${common[@]}" tests/image-lookup.c libhooker/dyld/macho-symbols.c \
    -o worker/host-tests/image-lookup
worker/host-tests/image-lookup
# Configurator policy contract and the real loader selection (inert fixtures, recorded dlopen).
xcrun clang -std=c11 -Wall -Wextra -Werror "${common[@]}" -fno-omit-frame-pointer -Iinjector \
    tests/config-policy.c injector/config-policy.c -framework CoreFoundation -o worker/host-tests/config-policy
worker/host-tests/config-policy
xcrun clang -std=gnu11 "${common[@]}" -Wno-deprecated-declarations -Iinjector \
    tests/injector-config.c injector/config-policy.c -framework CoreFoundation -lobjc -o worker/host-tests/injector-config
worker/host-tests/injector-config

#!/bin/bash
# Policy-only regression (tests/config-policy.c) on macOS or Linux.
# Linux uses swift-corelibs CoreFoundation from a Swift toolchain: set SWIFT_TOOLCHAIN
# to the toolchain's usr directory (default: the one containing `swiftc` on PATH).
set -euo pipefail
cd "$(dirname "$0")/.."
out="${TMPDIR:-/tmp}/lh-config-policy-test"
if [[ "$(uname)" == Darwin ]]; then
    xcrun clang -std=c11 -Wall -Wextra -Werror -O1 -g -fsanitize=address,undefined -fno-omit-frame-pointer \
        -Iinjector tests/config-policy.c injector/config-policy.c -framework CoreFoundation -o "$out"
else
    usr="${SWIFT_TOOLCHAIN:-$(cd "$(dirname "$(command -v swiftc)")/.." && pwd)}"
    lib="$usr/lib/swift"
    "$usr/bin/clang" -std=gnu11 -Wall -Wextra -Wno-unused-parameter -O1 -g -fblocks \
        -include tests/linux-cf-shim.h -I"$lib" -I"$lib/CoreFoundation" -Iinjector \
        tests/config-policy.c injector/config-policy.c -fuse-ld=lld -L"$lib/linux" -lFoundation -lswiftCore \
        -Wl,-rpath,"$lib/linux" -o "$out"
fi
"$out"

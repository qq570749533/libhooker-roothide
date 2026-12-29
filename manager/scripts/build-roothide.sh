#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
: "${THEOS:?Set THEOS to the pinned RootHide Theos checkout}"
THEOS="$(cd "$THEOS" && pwd)"
derived="${LHC_BUILD_DIR:-$root/.build/roothide}"
output="${LHC_OUTPUT_DIR:-$root/packages}"
version="${LHC_PACKAGE_VERSION:-1.6.0}"
package=org.coolstar.libhooker-configurator
# 二进制：arm64 单片（独立配置 App，不编 arm64e 单片、不做 fat）。
# control 架构标注沿用 arm64e，与 Dopamine2 RootHide 固件匹配；标 arm64 会被 Sileo 拒装。
# 切片与 control 标注是两件事：切片 arm64，标注 arm64e。
deb_arch=iphoneos-arm64e

# 固定编译 SDK 为 16.5；可用 LHC_SDK 覆盖。不跟随 CI 机最新 SDK，避免新 SDK 引入 16.5 不存在的符号。
resolve_sdk() {
	if [[ -n "${LHC_SDK:-}" && -d "$LHC_SDK" ]]; then
		echo "$LHC_SDK"; return
	fi
	local pinned
	pinned="$(xcrun --sdk iphoneos16.5 --show-sdk-path 2>/dev/null || true)"
	if [[ -n "$pinned" && -d "$pinned" ]]; then
		echo "$pinned"; return
	fi
	local latest
	latest="$(xcrun --sdk iphoneos --show-sdk-path)"
	printf 'warning: iPhoneOS 16.5 SDK not found, falling back to %s\n' "$latest" >&2
	echo "$latest"
}
sdk="$(resolve_sdk)"

for tool in xcodebuild xcrun codesign python3; do
	command -v "$tool" >/dev/null || { printf 'Required build tool missing: %s\n' "$tool" >&2; exit 1; }
done
[[ -d "$sdk" ]] || { printf 'SDK not found: %s (set LHC_SDK)\n' "$sdk" >&2; exit 1; }
[[ -f "$THEOS/vendor/include/roothide/roothide.h" || -f "$THEOS/include/roothide/roothide.h" ]] || {
	printf 'RootHide headers missing from THEOS\n' >&2; exit 1;
}
[[ -f "$THEOS/vendor/lib/iphone/roothide/libroothide.tbd" ]] || {
	printf 'RootHide libroothide.tbd missing from THEOS/vendor/lib/iphone/roothide\n' >&2; exit 1;
}
# Reject malformed control-file values before writing the package metadata.
[[ "$version" =~ ^[0-9][A-Za-z0-9.+:~\-]*$ ]] || { printf 'Invalid package version\n' >&2; exit 1; }

xcodebuild -project "$root/libhooker configurator.xcodeproj" \
	-scheme 'libhooker configurator' -configuration Release \
	-sdk "$sdk" -destination 'generic/platform=iOS' -derivedDataPath "$derived" \
	CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
	IPHONEOS_DEPLOYMENT_TARGET=15.0 ARCHS=arm64 VALID_ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
	PRODUCT_BUNDLE_IDENTIFIER=org.coolstar.libhooker-configurator \
	ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES=NO \
	'COPY_PHASE_STRIP=YES' \
	'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) LHC_ROOTHIDE' \
	'GCC_PREPROCESSOR_DEFINITIONS=$(inherited) LHC_ROOTHIDE=1' \
	"HEADER_SEARCH_PATHS=\$(inherited) \"$root/apple_include\" \"$THEOS/vendor/include\" \"$THEOS/include\"" \
	"LIBRARY_SEARCH_PATHS=\$(inherited) \"$THEOS/vendor/lib/iphone/roothide\"" \
	'OTHER_LDFLAGS=$(inherited) -lroothide'

app="$derived/Build/Products/Release-iphoneos/libhooker.app"
[[ -d "$app" ]] || { printf 'Built app missing: %s\n' "$app" >&2; exit 1; }
# Stage in a fresh, known temporary directory; never remove caller-provided paths.
temp_root="${TMPDIR:-/tmp}"
temp_root="$(cd "$temp_root" && pwd)"
stage="$(mktemp -d "$temp_root/lhc-roothide.XXXXXX")"
cleanup() {
	case "$stage" in "$temp_root"/lhc-roothide.*) rm -rf -- "$stage" ;; esac
}
trap cleanup EXIT
mkdir -p "$stage/Applications" "$stage/DEBIAN" "$stage/usr/share/doc/$package" "$output"
cp -R "$app" "$stage/Applications/libhooker.app"
staged_app="$stage/Applications/libhooker.app"
[[ ! -e "$staged_app/giveMeRoot" ]] || { printf 'Unexpected legacy root helper in app\n' >&2; exit 1; }
/usr/libexec/PlistBuddy -c 'Add :IsTweakManager bool true' "$staged_app/Info.plist"
executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$staged_app/Info.plist")"
[[ "$executable" == libhooker ]] || { printf 'Unexpected app executable\n' >&2; exit 1; }
chmod -R u=rwX,go=rX "$stage"
chmod 0755 "$staged_app/$executable"

# 去掉调试/全局符号，保留 Swift 反射与 ObjC 运行时所需 section；strip 后再重签。
xcrun strip -x "$staged_app/$executable"
codesign -f -s - --entitlements "$root/Entitlements-roothide.plist" "$staged_app/$executable"

# 运行时文档只保留版权 LICENSE；README 是开发说明，不进 deb。
cp "$root/LICENSE" "$stage/usr/share/doc/$package/copyright"

# 生成 DEBIAN/md5sums（dpkg 完整性校验用；不含 DEBIAN 自身）。
( cd "$stage" && python3 - <<'PY_MD5'
import hashlib
from pathlib import Path
lines = []
for path in sorted(p for p in Path('.').rglob('*')
                   if p.is_file() and not p.is_symlink()
                   and p.parts[0] != 'DEBIAN'):
    lines.append(f"{hashlib.md5(path.read_bytes()).hexdigest()}  {path.as_posix()}")
Path('DEBIAN/md5sums').write_text('\n'.join(lines) + '\n')
PY_MD5
)
chmod 0644 "$stage/DEBIAN/md5sums"

cat > "$stage/DEBIAN/control" <<CONTROL
Package: $package
Name: libhooker Configurator
Version: $version
Architecture: $deb_arch
Priority: optional
Section: Tweaks
Maintainer: Doimty
Author: CoolStar (libhooker Configurator), Doimty (roothide port)
Depends: firmware (>= 15.0), firmware (<< 18.0), roothide, org.coolstar.libhooker (>= 1.6.9-37)
Description: libhooker 在 RootHide Procursus 下的可选进程与插件配置工具。本产品包含 CoolStar 开发的软件，仅限 Procursus 引导环境授权使用。
CONTROL
chmod 0644 "$stage/DEBIAN/control"
xcrun lipo -archs "$staged_app/$executable"
xcrun otool -L "$staged_app/$executable"
deb="$output/${package}_${version}_${deb_arch}.deb"
sh "$root/../scripts/pack-deb.sh" "$stage" "$deb"
printf 'Built %s\n' "$deb"

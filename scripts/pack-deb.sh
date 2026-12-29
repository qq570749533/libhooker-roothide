#!/bin/sh
# 免 brew / 免 dpkg-deb：从 staging 目录用 tar + 手写 ar 组装 deb。
# 供 macos-15-intel 入口使用（那边 brew 装 ldid/dpkg 要编译依赖链，太慢）。
# 签名在构建期由 codesign 完成，这里只组装，不重签。
#
# Usage:
#   pack-deb.sh <stage-dir> <output.deb> [control-file] [debian-extra-dir]
# - 给 control-file 时：DEBIAN/control 由它生成（架构/Installed-Size 统一），
#   debian-extra-dir 里的维护脚本（preinst/postinst 等）一并补入 DEBIAN。
#   主包用这个模式（theos stage 不带 layout/DEBIAN）。
# - 不给时：staging 必须已含 DEBIAN/control（Configurator 模式）。
set -eu

STAGE=$1
OUT=$2
CONTROL_FILE=${3:-}
DEBIAN_EXTRA=${4:-}
[ -d "$STAGE" ] || { echo "staging 不存在: $STAGE"; exit 1; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/root" "$WORK/pkg"
# tar 管道复制：保留符号链接与权限（cp -R 在不同平台对链接处理不一致）。
(cd "$STAGE" && tar cf - .) | (cd "$WORK/root" && tar xf -)

mkdir -p "$WORK/root/DEBIAN"
if [ -n "$CONTROL_FILE" ]; then
    if [ -n "$DEBIAN_EXTRA" ] && [ -d "$DEBIAN_EXTRA" ]; then
        for f in "$DEBIAN_EXTRA"/*; do
            [ -f "$f" ] || continue
            case "$(basename "$f")" in control) continue ;; esac
            cp "$f" "$WORK/root/DEBIAN/"
        done
    fi
    ARCH=$(awk '/^Architecture:/{print $2; exit}' "$CONTROL_FILE")
    ARCH=${ARCH:-iphoneos-arm64e}
    sed -e '/^Architecture:/d' -e '/^Installed-Size:/d' "$CONTROL_FILE" > "$WORK/root/DEBIAN/control"
    printf 'Architecture: %s\n' "$ARCH" >> "$WORK/root/DEBIAN/control"
    printf 'Installed-Size: %s\n' "$(du -sk "$WORK/root" | cut -f1)" >> "$WORK/root/DEBIAN/control"
fi
[ -f "$WORK/root/DEBIAN/control" ] || { echo "缺少 DEBIAN/control"; exit 1; }
chmod 0755 "$WORK/root/DEBIAN"
chmod 0644 "$WORK/root/DEBIAN/control"
for script in postinst postrm preinst prerm; do
    if [ -f "$WORK/root/DEBIAN/$script" ]; then chmod 0755 "$WORK/root/DEBIAN/$script"; fi
done
if [ -f "$WORK/root/DEBIAN/md5sums" ]; then chmod 0644 "$WORK/root/DEBIAN/md5sums"; fi

if tar --version 2>/dev/null | grep -q 'GNU tar'; then
    TAR_OWN="--owner=0 --group=0"
else
    TAR_OWN="--uid 0 --gid 0"
fi
printf '2.0\n' > "$WORK/pkg/debian-binary"
(cd "$WORK/root/DEBIAN" && COPYFILE_DISABLE=1 tar $TAR_OWN --format=ustar -cJf "$WORK/pkg/control.tar.xz" .)
ENTRIES=$(cd "$WORK/root" && ls -A | grep -v '^DEBIAN$')
[ -n "$ENTRIES" ] || { echo "staging 无载荷条目"; exit 1; }
# shellcheck disable=SC2086
(cd "$WORK/root" && COPYFILE_DISABLE=1 tar $TAR_OWN --format=ustar -cJf "$WORK/pkg/data.tar.xz" $ENTRIES)

mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
# 手写 ar 归档：macOS 的 ar 会写 BSD 扩展名，dpkg 不认
python3 - "$OUT" "$WORK/pkg/debian-binary" "$WORK/pkg/control.tar.xz" "$WORK/pkg/data.tar.xz" <<'PY_AR'
import sys, os
out, members = sys.argv[1], sys.argv[2:]
with open(out, 'wb') as fp:
    fp.write(b'!<arch>\n')
    for path in members:
        data = open(path, 'rb').read()
        name = os.path.basename(path)
        header = ('%-16s%-12d%-6d%-6d%-8s%-10d`\n' % (name, 0, 0, 0, '100644', len(data))).encode()
        assert len(header) == 60, header
        fp.write(header)
        fp.write(data)
        if len(data) % 2:
            fp.write(b'\n')
PY_AR
echo "已生成 $OUT"

"""免 dpkg-deb 的 deb 读取：ar 容器 + control/data tar 解析与解包。

供 verify-package.py / verify-configurator-package.py 在 macos-15-intel
免 brew 入口使用。只读解析，不执行包内任何脚本。
"""
import io
import os
import tarfile
from pathlib import Path


def _read_ar(path):
    data = Path(path).read_bytes()
    if data[:8] != b"!<arch>\n":
        raise ValueError(f"not a deb (bad ar magic): {path}")
    members = {}
    offset = 8
    while offset + 60 <= len(data):
        header = data[offset:offset + 60]
        name = header[:16].decode("ascii", "replace").strip().rstrip("/")
        size = int(header[48:58].decode("ascii").strip())
        members[name] = data[offset + 60:offset + 60 + size]
        offset += 60 + size + (size % 2)
    return members


def _open_tar(members, prefix):
    for name, blob in members.items():
        if name.startswith(prefix):
            return tarfile.open(fileobj=io.BytesIO(blob), mode="r:*")
    raise ValueError(f"deb missing {prefix}* member: {sorted(members)}")


def read_deb(path):
    """Return (control_fields, control_tar, data_tar). Caller closes tars."""
    members = _read_ar(path)
    if members.get("debian-binary", b"").strip() != b"2.0":
        raise ValueError("unsupported debian-binary version")
    control_tar = _open_tar(members, "control.tar")
    data_tar = _open_tar(members, "data.tar")
    control_member = next(
        m for m in control_tar.getmembers()
        if Path(m.name).name == "control" and m.isfile())
    text = control_tar.extractfile(control_member).read().decode()
    fields = dict(line.split(": ", 1) for line in text.splitlines()
                  if ": " in line and not line.startswith(" "))
    return fields, control_tar, data_tar


def extract_tar(tar, root):
    """Extract preserving symlinks and modes; reject absolute/escaping paths."""
    root = Path(root).resolve()
    for member in tar.getmembers():
        name = member.name.removeprefix("./")
        if not name or name == ".":
            continue
        if name.startswith("/") or ".." in Path(name).parts:
            raise ValueError(f"unsafe path in deb: {member.name}")
        target = root / name
        if member.isdir():
            target.mkdir(parents=True, exist_ok=True)
            os.chmod(target, member.mode & 0o7777)
        elif member.issym():
            target.parent.mkdir(parents=True, exist_ok=True)
            if target.exists() or target.is_symlink():
                target.unlink()
            target.symlink_to(member.linkname)
        elif member.isfile() or member.islnk():
            target.parent.mkdir(parents=True, exist_ok=True)
            source = tar.extractfile(member)
            target.write_bytes(source.read() if source else b"")
            os.chmod(target, member.mode & 0o7777)

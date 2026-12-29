#!/usr/bin/env python3
"""Verify the optional GUI package, independently from the engine package."""
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from _deb import extract_tar, read_deb

if len(sys.argv)!=2:
    raise SystemExit('Usage: verify-configurator-package.py package.deb')
package=Path(sys.argv[1]).resolve()
fields,control_tar,data_tar=read_deb(package)
assert fields['Package']=='org.coolstar.libhooker-configurator'
assert fields['Architecture']=='iphoneos-arm64e'
assert 'org.coolstar.libhooker (>= 1.6.9-38)' in fields['Depends']
assert 'roothide' in fields['Depends'].split(', ')
assert 'firmware (>= 15.0)' in fields['Depends']
assert 'firmware (<< 18.0)' in fields['Depends']
assert not fields.get('Conflicts') and not fields.get('Replaces') and not fields.get('Provides')

if True:
    for member in data_tar.getmembers():
        name=Path(member.name).as_posix().removeprefix('./')
        assert not name.startswith('/') and '..' not in Path(name).parts, name
        assert not member.mode & 0o6000, ('privileged mode',name)
        assert 'giveMeRoot' not in name, name
        assert not name.startswith(('var/','Library/LaunchDaemons/','usr/lib/')),name
        assert '.jbroot-' not in name,name

Path('worker').mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(prefix='verify-configurator-',dir='worker') as temp:
    root=Path(temp).resolve()
    extract_tar(data_tar,root)
    extract_tar(control_tar,root/'DEBIAN')
    app=root/'Applications/libhooker.app'
    assert app.is_dir()
    with (app/'Info.plist').open('rb') as file:
        info=plistlib.load(file)
    assert info['CFBundleExecutable']=='libhooker'
    assert info['CFBundleIdentifier']=='org.coolstar.libhooker-configurator'
    assert info['MinimumOSVersion']=='15.0'
    assert info['UIRequiredDeviceCapabilities']==['arm64']
    assert (app/'zh-Hans.lproj/Localizable.strings').is_file()
    binary=app/info['CFBundleExecutable']
    architectures=subprocess.check_output(['xcrun','lipo','-archs',str(binary)],text=True).split()
    assert architectures==['arm64'],architectures
    commands=subprocess.check_output(['xcrun','dyld_info','-load_commands',str(binary)],text=True)
    assert re.findall(r'min-OS:\s+(\S+)',commands)==['15.0']
    dependencies=subprocess.check_output(['xcrun','dyld_info','-linked_dylibs',str(binary)],text=True)
    assert '@loader_path/.jbroot/usr/lib/libroothide.dylib' in dependencies
    assert 'libdoimty.dylib' not in dependencies and 'libellekit.dylib' not in dependencies
    assert not (app/'giveMeRoot').exists()
    entitlements=subprocess.check_output(['codesign','-d','--entitlements','-','--xml',str(binary)],
                                         stderr=subprocess.DEVNULL)
    entitlement_data=plistlib.loads(entitlements)
    assert entitlement_data.get('com.apple.private.security.no-container') is True
    assert not entitlement_data.get('com.apple.private.reboot')
    license_file=root/'usr/share/doc/org.coolstar.libhooker-configurator/copyright'
    assert license_file.read_bytes()==Path('manager/LICENSE').read_bytes()
    doc_dir=root/'usr/share/doc/org.coolstar.libhooker-configurator'
    assert {p.name for p in doc_dir.iterdir()}=={'copyright'}
    assert (root/'DEBIAN/md5sums').is_file()
    assert not any(p.name=='README.md' for p in root.rglob('*') if p.is_file())
    assert not any((root/'DEBIAN'/name).exists() for name in ('postinst','preinst','postrm','prerm'))
    assert not (root/'var/mobile/Library/Preferences').exists()
print('PASS optional Configurator package: metadata, iOS15 app, dependency, localization, license and no privileged helper')

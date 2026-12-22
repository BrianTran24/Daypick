#!/usr/bin/env python3
"""Adds the entitlements the macOS runner needs: outgoing network, Keychain access and the
open/save dialogs used for encrypted backups.

Run once after `flutter create`, from the flutter/ folder. It is safe to run again.
"""
import pathlib
import re
import sys

KEYS = {
    'com.apple.security.network.client': '<true/>',
    'com.apple.security.files.user-selected.read-write': '<true/>',
    'keychain-access-groups': '<array>\n\t\t<string>$(AppIdentifierPrefix)app.daypick.flutter</string>\n\t</array>',
}

files = [pathlib.Path('macos/Runner/DebugProfile.entitlements'), pathlib.Path('macos/Runner/Release.entitlements')]
if not all(f.exists() for f in files):
    sys.exit('Run `flutter create --platforms=windows,macos --project-name daypick .` first.')

for f in files:
    text = f.read_text(encoding='utf8')
    for key, value in KEYS.items():
        if key in text:
            continue
        text = re.sub(r'</dict>\s*</plist>', f'\t<key>{key}</key>\n\t{value}\n</dict>\n</plist>', text)
    f.write_text(text, encoding='utf8')
    print('patched', f)

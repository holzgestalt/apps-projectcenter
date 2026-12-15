"""actool for Xcode's own build system, with a GNUstep cross toolchain.

make-toolchain.sh installs it as <toolchain>/xcode/bin/actool (Xcode reads its
version under the name actool), and the toolchain's Xcode settings
(GNUstep.xcconfig) make it Xcode's ASSETCATALOG_EXEC for a Linux platform.

GNUstep can't read Assets.car. As ProjectCenter's builds do, it copies the
catalogs' raster images into the bundle by their file names, and the largest
image of the app icon set (--app-icon) as <name>.png, which the partial
Info.plist names as the icon. Anything else (the version Xcode asks for) goes to
Apple's actool.
"""
import os
from pathlib import Path
import plistlib
import shutil
import struct
import sys

RASTER = ('.png', '.jpg', '.jpeg')


def options(argv):
    values = {}
    catalogs = []
    i = 0
    while i < len(argv):
        a = argv[i]
        if a.startswith('--'):
            if i + 1 < len(argv) and not argv[i + 1].startswith('--'):
                values[a] = argv[i + 1]
                i += 2
                continue
            values[a] = True
        elif a.endswith('.xcassets'):
            catalogs.append(Path(a))
        i += 1
    return values, catalogs


def pixels(image):
    # A PNG's width from its header; other images count as small.
    try:
        with open(image, 'rb') as file:
            header = file.read(24)
        if len(header) == 24 and header[:8] == b'\x89PNG\r\n\x1a\n':
            return struct.unpack('>I', header[16:20])[0]
    except OSError:
        pass
    return 0


def write_dependency_info(path, inputs, outputs):
    # The format of ld64's and actool's dependency info, which Xcode reads.
    data = bytearray(b'\x00xcode-actool\x00')
    for item in inputs:
        data += b'\x10' + os.fsencode(str(item)) + b'\x00'
    for item in outputs:
        data += b'\x40' + os.fsencode(str(item)) + b'\x00'
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(bytes(data))


def main(argv):
    values, catalogs = options(argv)
    output = values.get('--compile')
    if not output or not catalogs:
        os.execv('/usr/bin/xcrun', ['xcrun', 'actool', *argv])
    output = Path(output)
    output.mkdir(parents=True, exist_ok=True)
    icon_name = values.get('--app-icon')
    inputs, outputs = [], []
    icon = None
    for catalog in catalogs:
        for image in sorted(catalog.rglob('*')):
            if image.suffix.lower() not in RASTER or not image.is_file():
                continue
            inputs.append(image)
            if image.parent.suffix == '.appiconset':
                if image.parent.stem == icon_name and (icon is None or pixels(image) > pixels(icon)):
                    icon = image
                continue
            target = output / image.name
            shutil.copy2(image, target)
            outputs.append(target)
    info = {}
    if icon is not None:
        target = output / f'{icon_name}{icon.suffix.lower()}'
        shutil.copy2(icon, target)
        outputs.append(target)
        info['CFBundleIconFile'] = target.name
    partial = values.get('--output-partial-info-plist')
    if partial:
        Path(partial).parent.mkdir(parents=True, exist_ok=True)
        Path(partial).write_bytes(plistlib.dumps(info))
    dependencies = values.get('--export-dependency-info')
    if dependencies:
        write_dependency_info(dependencies, inputs, outputs)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))

#!/usr/bin/env python3
"""Resize Support/AppIcon.png into the macOS AppIcon asset catalog."""
import json
import subprocess
from pathlib import Path

root = Path(__file__).resolve().parents[1]
support = root / 'Support'
catalog = support / 'Assets.xcassets'
appicon = catalog / 'AppIcon.appiconset'
appicon.mkdir(parents=True, exist_ok=True)
metadata = dict(info=dict(author='xcode', version=1))
(catalog / 'Contents.json').write_text(json.dumps(metadata, indent=2) + '\n')
images = []
for size in (16, 32, 128, 256, 512):
    for scale in (1, 2):
        pixels = size * scale
        filename = f'icon_{size}x{size}' + ('@2x' if scale == 2 else '') + '.png'
        destination = appicon / filename
        subprocess.run(['/usr/bin/sips', '-z', str(pixels), str(pixels),
                        str(support / 'AppIcon.png'), '--out', str(destination)],
                       check=True, stdout=subprocess.DEVNULL)
        images.append(dict(filename=filename, idiom='mac', scale=f'{scale}x', size=f'{size}x{size}'))
(appicon / 'Contents.json').write_text(json.dumps(dict(images=images, **metadata), indent=2) + '\n')

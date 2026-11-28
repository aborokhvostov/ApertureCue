#!/usr/bin/env python3
"""Assemble the optional key plugin with reproducible original PNG icons."""

import argparse
from pathlib import Path
import shutil
import struct
import zlib


def chunk(kind, data):
    return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))


def icon(size, monochrome):
    rows = bytearray()
    for y in range(size):
        rows.append(0)
        for x in range(size):
            center_x = (x + 0.5) / size
            center_y = (y + 0.5) / size
            outer = 0.23 < center_x < 0.77 and 0.26 < center_y < 0.74
            inner = 0.29 < center_x < 0.71 and 0.32 < center_y < 0.68
            dot = (center_x - 0.5) ** 2 + (center_y - 0.5) ** 2 < 0.075 ** 2
            if (outer and not inner) or dot:
                rows.extend((255, 255, 255, 255) if monochrome else (87, 231, 208, 255))
            else:
                rows.extend((0, 0, 0, 0) if monochrome else (20, 33, 42, 255))
    header = struct.pack('>IIBBBBB', size, size, 8, 6, 0, 0, 0)
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', header) +
            chunk(b'IDAT', zlib.compress(rows, level=9)) + chunk(b'IEND', b''))


def build(output):
    root = Path(__file__).resolve().parent
    source = root / 'org.aperturecue.osc.sdPlugin'
    target = output / source.name
    target.mkdir(parents=True)
    for filename in ('manifest.json', 'plugin.mjs', 'settings.mjs', 'inspector.html'):
        shutil.copyfile(source / filename, target / filename)
    shutil.copyfile(root.parent.parent / 'LICENSE', target / 'LICENSE')
    settings = (source / 'settings.mjs').read_text(encoding='utf-8').replace('export ', '')
    ui = (source / 'inspector.mjs').read_text(encoding='utf-8').split('\n', 1)[1]
    (target / 'inspector.js').write_text("'use strict'\n" + settings + ui, encoding='utf-8')
    images = target / 'images'
    images.mkdir()
    for name, size, monochrome in (('action', 20, True), ('key', 72, False), ('plugin', 256, False)):
        for scale, suffix in ((1, ''), (2, '@2x')):
            (images / (name + suffix + '.png')).write_bytes(icon(size * scale, monochrome))
    return target


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    print(build(parser.parse_args().output).resolve())

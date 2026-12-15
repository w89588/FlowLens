"""Prepare immutable fnOS web assets. Run from the project root."""
import gzip
import sys
from pathlib import Path

from fontTools import subset
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont


def prepare_font(target):
    # Include standard Simplified Chinese and all UI, validation and engine text.
    chars = set(chr(i) for i in range(32, 127))
    for lead in range(0xA1, 0xF8):
        for tail in range(0xA1, 0xFF):
            chars.update(bytes((lead, tail)).decode('gb2312', errors='ignore'))
    for folder, pattern in [('client/lib', '*.dart'), ('engine', '*.go')]:
        for source in Path(folder).rglob(pattern):
            chars.update(source.read_text(encoding='utf-8'))
    font = TTFont(target, recalcTimestamp=False)
    selected = subset.Subsetter()
    selected.populate(text=''.join(sorted(chars)))
    selected.subset(font)
    instantiateVariableFont(font, {'wght': 400}, inplace=True)
    font.save(target)


def prepare_web(web, version):
    prepare_font(web / 'assets/NotoSansSC.ttf')
    index = web / 'index.html'
    html = index.read_text(encoding='utf-8')
    base = '/app/flowlens/'
    if html.count(f'<base href="{base}">') != 1:
        raise ValueError('Missing fnOS base path')
    index.write_text(html.replace(base, f'{base}v{version}/'), encoding='utf-8')
    for asset in web.rglob('*'):
        if asset.suffix not in {'.js', '.wasm', '.ttf', '.otf', '.json'}:
            continue
        data = asset.read_bytes()
        if len(data) > 2048:
            packed = gzip.compress(data, compresslevel=9, mtime=0)
            if len(packed) < len(data):
                asset.with_name(asset.name + '.gz').write_bytes(packed)


if __name__ == '__main__':
    prepare_web(Path(sys.argv[1]), sys.argv[2])

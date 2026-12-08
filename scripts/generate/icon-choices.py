#!/usr/bin/env python3
"""Generate MCP icon metadata from the actual native picker and catalogs."""
import json, re, sys
from pathlib import Path
root = Path(__file__).resolve().parents[2]
native = root / 'macOS/NestSaldo'
swift = (native / 'DirectoryIcons.swift').read_text()
picker = (native / 'DirectoryIconPicker.swift').read_text()
symbol_block = swift.split('static let symbols = [', 1)[1].split('\n    ]', 1)[0]
symbols = re.findall(r'"([\w-]+)":\s*"[^"]+"', symbol_block)
instrument = (native / 'InstrumentManagement.swift').read_text().split('DirectoryIconPicker(available: [', 1)[1].split(']', 1)[0]
instrument_keys = set(re.findall(r'"([\w:-]+)"', instrument))
locales = {}
for lang in ['en', 'zh-Hans', 'zh-Hant', 'ja']:
    text = (native / f'{lang}.lproj/Localizable.strings').read_text()
    locales[lang] = dict(re.findall(r'^"catalog\.directory\.icon\.([^" ]+)"\s*=\s*"([^"]*)";', text, re.M))
# Fail closed if the picker's entity/category boundaries change.
for fragment in [
    'if case .directory(.member, _) = self',
    'if case .directory(.institution, _) = self',
    '(1...24).map',
]:
    assert fragment in swift, f"catalog filtering changed: {fragment}"
for fragment in [
    'if allowBanks { return [.symbols, .banks] }',
    '$0.kind == "symbol" && allowed.contains($0.key)',
    'DirectoryIcons.symbols[$0] != nil || DirectoryIcons.hasCryptoArtwork($0)',
]:
    assert fragment in picker, f"picker filtering changed: {fragment}"
bridge = (root/'backend/cmd/nestsaldo-bridge/directory.go').read_text()
assert 'if kind != directoryInstitution' in bridge and 'strings.HasPrefix(key, "bank-logo:")' in bridge
account = (native/'AccountEditor.swift').read_text()
assert 'DirectoryIconPicker(available: options.icons, allowBanks: true' in account
crypto = re.findall(r'"([^" ]+)"', swift.split('for name in [',1)[1].split(']',1)[0])
choices = []
for key in symbols + ['crypto-logo:'+name for name in crypto]:
    names = [locales[lang].get(key, key) for lang in locales]
    choices.append(dict(iconKey=key, label=names[0], category='generic', aliases=names[1:], kinds=['member','institution','group','account'] + (['instrument'] if key in instrument_keys else [])))
for i in range(1,25):
    choices.append(dict(iconKey=f'member-avatar-{i:02}', label=f'Avatar {i:02}', category='avatar', aliases=[f'头像 {i:02}',f'頭像 {i:02}'], kinds=['member']))
for item in json.loads((native/'DirectoryArtwork/bank-catalog.json').read_text())['presentations']:
    if item['kind']=='symbol':
        choices.append(dict(iconKey=item['key'], label=item['name'], category='bank', aliases=item['aliases']+item['legacyKeys'], kinds=['institution','account']))
for item in json.loads((native/'DirectoryArtwork/institution-catalog.json').read_text())['icons']:
    choices.append(dict(iconKey=item['key'], label=item['englishName'], category='institution_brand', aliases=[item['name'], item.get('traditionalName','')]+item['aliases'], kinds=['institution']))
choices.sort(key=lambda x:x['iconKey'])
assert len({x['iconKey'] for x in choices}) == len(choices)
data=(json.dumps(choices,ensure_ascii=False,indent=2)+'\n').encode()
out=root/'backend/internal/mcpserver/icon_choices_generated.json'
if '--check' in sys.argv:
    if not out.exists() or out.read_bytes()!=data: sys.exit('generated icon choices are stale')
else: out.write_bytes(data)

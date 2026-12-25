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
MEMBER_AVATAR_DESCRIPTIONS = {
    1: ("Baby with curl", ["婴儿", "宝宝", "嬰兒", "寶寶"]),
    2: ("Young boy smiling", ["男童", "小男孩"]),
    3: ("Girl with pink headband", ["戴发箍女孩", "小女孩", "戴髮箍女孩"]),
    4: ("Boy with straight bangs", ["齐刘海男孩", "男童", "齊瀏海男孩"]),
    5: ("Girl with twin buns", ["双丸子头女孩", "小女孩", "雙丸子頭女孩"]),
    6: ("Boy with round glasses", ["戴圆眼镜男孩", "眼镜男孩", "戴圓眼鏡男孩"]),
    7: ("Man with short buzz hair", ["短发男士", "短髮男士"]),
    8: ("Woman with bob hair and earring", ["短发耳环女士", "短髮耳環女士"]),
    9: ("Woman with shoulder-length hair", ["中长发女士", "中長髮女士"]),
    10: ("Woman with high ponytail", ["高马尾女士", "高馬尾女士"]),
    11: ("Young man in hoodie", ["卫衣青年男士", "青年男士", "衛衣青年男士"]),
    12: ("Young man in baseball cap", ["棒球帽青年男士", "戴帽男士"]),
    13: ("Woman with long hair and glasses", ["长发眼镜女士", "戴眼镜女士", "長髮眼鏡女士"]),
    14: ("Man with rectangular glasses", ["眼镜男士", "戴眼镜男士", "眼鏡男士"]),
    15: ("Middle-aged man with graying temples", ["中年男士", "中年男性"]),
    16: ("Man with beard", ["胡须男士", "大胡子男士", "鬍鬚男士"]),
    17: ("Woman with wavy hair and pearl earring", ["卷发女士", "捲髮女士"]),
    18: ("Woman with low bun", ["低丸子头女士", "盘发女士", "低丸子頭女士"]),
    19: ("Senior woman with white curly hair and round glasses", ["银发卷发眼镜奶奶", "奶奶", "銀髮捲髮眼鏡奶奶"]),
    20: ("Senior man with white hair and rectangular glasses", ["银发眼镜爷爷", "爷爷", "銀髮眼鏡爺爺", "爺爺"]),
    21: ("Senior woman with gray bob and hair clip", ["灰发发夹女士", "奶奶", "灰髮髮夾女士"]),
    22: ("Senior man with gray hair", ["灰发爷爷", "爷爷", "灰髮爺爺", "爺爺"]),
    23: ("Senior woman with gray bun and round glasses", ["灰发发髻眼镜奶奶", "奶奶", "灰髮髮髻眼鏡奶奶"]),
    24: ("Senior man with white hair and round glasses", ["银发圆眼镜爷爷", "爷爷", "銀髮圓眼鏡爺爺", "爺爺"]),
}
for i in range(1,25):
    desc, extra_aliases = MEMBER_AVATAR_DESCRIPTIONS[i]
    choices.append(dict(iconKey=f'member-avatar-{i:02}', label=f'Avatar {i:02} ({desc})', category='avatar', aliases=[f'头像 {i:02}', f'頭像 {i:02}', *extra_aliases], kinds=['member']))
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

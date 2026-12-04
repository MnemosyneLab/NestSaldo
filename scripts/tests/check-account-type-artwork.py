from pathlib import Path
import json
import re
import xml.etree.ElementTree as ET


root = Path(__file__).resolve().parents[2]
source = (root / "backend/internal/domain/account_type.go").read_text()
codes_by_constant = dict(re.findall(r'^\s*(Type\w+)\s+AccountType\s*=\s*"([^"]+)"', source, re.M))
enum = re.search(r"func AllAccountTypes\(\) \[\]AccountType \{\s*return \[\]AccountType\{([^}]+)\}", source)
codes = {codes_by_constant[name] for name in re.findall(r"\bType\w+\b", enum[1])}

catalog = root / "macOS/Nestworth/Assets.xcassets"
assets = {path.stem.removeprefix("AccountType-"): path for path in catalog.glob("AccountType-*.imageset")}
assert codes == assets.keys(), f"Missing artwork: {sorted(codes - assets.keys())}; extra artwork: {sorted(assets.keys() - codes)}"
for code, folder in sorted(assets.items()):
    contents = json.loads((folder / "Contents.json").read_text())
    expected = {
        "light.svg": [],
        "dark.svg": [{"appearance": "luminosity", "value": "dark"}],
    }
    assert contents["properties"]["preserves-vector-representation"], code
    images = contents["images"]
    assert len(images) == len(expected), code
    assert {image["filename"]: image.get("appearances", []) for image in images} == expected, code
    for filename in expected:
        svg = ET.parse(folder / filename).getroot()
        assert svg.get("viewBox") == "0 0 64 64", f"{code}/{filename}"

print(f"{len(codes)} Go account types have matching 64×64 light/dark SVG artwork.")

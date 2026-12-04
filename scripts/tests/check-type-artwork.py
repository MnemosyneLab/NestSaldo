from pathlib import Path
import json
import re
import xml.etree.ElementTree as ET


def enum_codes(source, type_name, prefix):
    declarations = dict(re.findall(rf'^\s*({prefix}\w+)\s+{type_name}\s*=\s*"([^"]+)"', source, re.M))
    values = re.search(rf"func All{type_name}s\(\) \[\]{type_name} \{{\s*return \[\]{type_name}\{{([^}}]+)\}}", source)
    assert values, f"Cannot find All{type_name}s in the Go catalog"
    return {declarations[name] for name in re.findall(rf"\b{prefix}\w+\b", values[1])}


def swift_artwork_map(source, name):
    mapping = re.search(rf"static let {name} = \[([^\]]+)\]", source)
    assert mapping, f"Cannot find {name} in DirectoryIcons"
    entries = re.findall(r'"([^"]+)":\s*"([^"]+)"', mapping[1])
    assert len(dict(entries)) == len(entries), f"Duplicate key in {name}"
    return dict(entries)


def check_codes(expected, actual, name):
    assert expected == actual, f"{name}: missing {sorted(expected - actual)}, extra {sorted(actual - expected)}"


def check_appearances(folder):
    contents = json.loads((folder / "Contents.json").read_text())
    expected = {
        "light.svg": [],
        "dark.svg": [{"appearance": "luminosity", "value": "dark"}],
    }
    assert contents["properties"]["preserves-vector-representation"], folder.name
    images = contents["images"]
    assert len(images) == len(expected), folder.name
    assert {image["filename"]: image.get("appearances", []) for image in images} == expected, folder.name
    for filename in expected:
        svg = ET.parse(folder / filename).getroot()
        assert svg.get("viewBox") == "0 0 64 64", f"{folder.name}/{filename}"


root = Path(__file__).resolve().parents[2]
domain = root / "backend/internal/domain"
accounts = (domain / "account_type.go").read_text()
instruments = (domain / "portfolio.go").read_text()
account_types = enum_codes(accounts, "AccountType", "Type")
instrument_types = enum_codes(instruments, "InstrumentType", "Instrument")
asset_classes = set(re.findall(r'^\s*Bucket\w+\s*=\s*"([^"]+)"', accounts, re.M))

native = root / "macOS/Nestworth"
directory_icons = (native / "DirectoryIcons.swift").read_text()
asset_artwork = swift_artwork_map(directory_icons, "assetClassAssets")
instrument_artwork = swift_artwork_map(directory_icons, "instrumentTypeAssets")
check_codes(asset_classes, asset_artwork.keys(), "Asset classes")
check_codes(instrument_types, instrument_artwork.keys(), "Instrument types")
for code in asset_classes & instrument_types:
    assert asset_artwork[code] == instrument_artwork[code], f"{code} must share one asset"

catalog = native / "Assets.xcassets"
account_sets = {p.stem.removeprefix("AccountType-") for p in catalog.glob("AccountType-*.imageset")}
check_codes(account_types, account_sets, "Account types")
used_artwork = set(asset_artwork.values()) | set(instrument_artwork.values())
check_codes(
    {name for name in used_artwork if name.startswith("AssetType-")},
    {p.stem for p in catalog.glob("AssetType-*.imageset")},
    "New type artwork",
)
for name in sorted(used_artwork | {"AccountType-" + code for code in account_types}):
    check_appearances(catalog / f"{name}.imageset")

print(f"Light/dark SVGs match {len(account_types)} account types, {len(asset_classes)} asset classes, "
      f"and {len(instrument_types)} instrument types with {len(used_artwork)} asset/instrument artworks.")

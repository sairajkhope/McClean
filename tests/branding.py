"""Offline identity contracts: native/SVG geometry, readable palette, bundle metadata."""
from pathlib import Path
import plistlib
import re
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
brand = (ROOT / "ui/Brand.swift").read_text()
points = [(float(x) * 100, float(y) * 100) for x, y in re.findall(
    r"\.init\(x: ([\d.]+), y: ([\d.]+)\)", brand)]
assert len(points) == 7
for file in ("symbol.svg", "app-icon.svg", "identity-board.svg"):
    svg = ET.parse(ROOT / "assets/brand" / file)
    polygon = svg.find(".//{http://www.w3.org/2000/svg}polygon")
    assert polygon is not None
    exported = [tuple(map(float, point.split(","))) for point in polygon.attrib["points"].split()]
    assert len(exported) == len(points)
    assert all(abs(a - b) < 0.001 for pair, other in zip(points, exported) for a, b in zip(pair, other))

info = plistlib.loads((ROOT / "ui/Info.plist").read_bytes())
assert info["CFBundleName"] == info["CFBundleDisplayName"] == "Lightning McClean"
assert info["CFBundleExecutable"] == "LightningMcClean"
assert info["CFBundleIdentifier"] == "org.mcclean.desktop"


def luminance(color):
    rgb = [int(color[i:i + 2], 16) / 255 for i in (0, 2, 4)]
    rgb = [v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4 for v in rgb]
    return sum(v * weight for v, weight in zip(rgb, (0.2126, 0.7152, 0.0722)))


for foreground, background in (
    ("262820", "ddeb63"), ("686d60", "f7f8f2"),
    ("686d60", "eff1e9"), ("596326", "f0f4d9"), ("666d50", "eff2da"),
):
    low, high = sorted((luminance(foreground), luminance(background)))
    assert (high + 0.05) / (low + 0.05) >= 4.5

app = ROOT / "build/Lightning McClean.app"
if app.exists():
    built = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    assert built == info
    assert (app / "Contents/MacOS" / info["CFBundleExecutable"]).is_file()
    assert (app / "Contents/Resources/AppIcon.icns").is_file()
    menu = app / "Contents/Helpers/LightningMenu.app/Contents"
    status = plistlib.loads((menu / "Info.plist").read_bytes())
    assert status["LSUIElement"] is True
    assert status["CFBundleIdentifier"] == info["CFBundleIdentifier"] + ".menu"
    for key in ("CFBundleShortVersionString", "CFBundleVersion"):
        assert status[key] == info[key]
    assert (menu / "MacOS" / status["CFBundleExecutable"]).is_file()
print("Brand checks passed: SVG parity, readable palette, stable identity and app bundle.")

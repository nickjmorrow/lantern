"""Colours for the screen: what a light is showing, as a hex the apps can draw."""

import math

DIM_ONLY_HEX = "#FFD7A1"  # a bulb with no colour control glows warm white
KELVIN_MIN, KELVIN_MAX = 2000, 6500


def _hex(r: float, g: float, b: float) -> str:
    return "#" + "".join(f"{round(min(1.0, max(0.0, c)) * 255):02X}" for c in (r, g, b))


def xy_to_hex(x: float, y: float) -> str:
    """CIE xy at full brightness → sRGB hex (the hue and saturation; brightness is shown separately)."""
    if y <= 0:
        return DIM_ONLY_HEX
    big_x, big_z = x / y, (1 - x - y) / y
    r = big_x * 3.2406 - 1.5372 - big_z * 0.4986
    g = -big_x * 0.9689 + 1.8758 + big_z * 0.0415
    b = big_x * 0.0557 - 0.2040 + big_z * 1.0570
    r, g, b = (max(0.0, c) for c in (r, g, b))
    top = max(r, g, b) or 1.0

    def gamma(c: float) -> float:
        c /= top
        return 12.92 * c if c <= 0.0031308 else 1.055 * c ** (1 / 2.4) - 0.055

    return _hex(gamma(r), gamma(g), gamma(b))


def kelvin_to_hex(kelvin: float) -> str:
    """A white temperature as a screen colour (Tanner Helland's fit to the black-body curve)."""
    t = min(40000.0, max(1000.0, kelvin)) / 100
    if t <= 66:
        r = 255.0
        g = 99.4708025861 * math.log(t) - 161.1195681661
        b = 0.0 if t <= 19 else 138.5177312231 * math.log(t - 10) - 305.0447927307
    else:
        r = 329.698727446 * (t - 60) ** -0.1332047592
        g = 288.1221695283 * (t - 60) ** -0.0755148492
        b = 255.0
    return _hex(r / 255, g / 255, b / 255)


def mirek_to_kelvin(mirek: float) -> int:
    return round(1_000_000 / mirek / 50) * 50


def showing(resource: dict) -> tuple[str, int | None]:
    """(hex, kelvin or None) for a light, or for a scene action, from its CLIP colour fields."""
    ct = resource.get("color_temperature") or {}
    if ct.get("mirek") and ct.get("mirek_valid", True):
        kelvin = mirek_to_kelvin(ct["mirek"])
        return kelvin_to_hex(kelvin), kelvin
    points = (resource.get("gradient") or {}).get("points") or []
    xy = (resource.get("color") or {}).get("xy") or (points[0]["color"]["xy"] if points else None)
    if xy:
        return xy_to_hex(xy["x"], xy["y"]), None
    return DIM_ONLY_HEX, None

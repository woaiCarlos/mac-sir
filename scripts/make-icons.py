#!/usr/bin/env python3
"""Draws the button icons of the mapping page.

The icons are rendered, not cropped: the photo in Assets/RemoteIcons/source is
the user's own picture of their A1962 and is only the reference for the shapes
and the glyphs (black body, MENU button with the white ring, microphone on the
front face, volume rocker with round ends, plain glass touch surface).

    python3 scripts/make-icons.py            # writes Assets/RemoteIcons/*.png
                                              # and Sources/RemoteCore/RemoteButtonIcon.swift
    python3 scripts/make-icons.py --sheet    # also writes a contact sheet for review

Everything is drawn in a 512 point design space at four times the size and
scaled down, so the edges are antialiased.
"""

from __future__ import annotations

import base64
import sys
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "Assets" / "RemoteIcons"
SWIFT = ROOT / "Sources" / "RemoteCore" / "RemoteButtonIcon.swift"

DESIGN = 512          # the design space every coordinate below is written in
SUPERSAMPLE = 4       # draw at 2048 and scale down
PIXEL = 128           # the size of the finished icon
N = DESIGN * SUPERSAMPLE

FACE_TOP = (60, 64, 72)
FACE_BOTTOM = (30, 32, 37)
RIM = (116, 122, 134)
GLYPH = (244, 245, 247)
RIM_WIDTH = 8
CENTRE = DESIGN / 2
BUTTON_RADIUS = 236


def S(value: float) -> float:
    """Design units to canvas pixels."""
    return value * SUPERSAMPLE


def box(left: float, top: float, right: float, bottom: float) -> list[float]:
    return [S(left), S(top), S(right), S(bottom)]


def face(mask: callable) -> Image.Image:
    """A button surface: a soft vertical gradient cut to the given shape."""
    gradient = Image.new("RGB", (1, N))
    for y in range(N):
        t = y / (N - 1)
        gradient.putpixel((0, y), tuple(round(a + (b - a) * t) for a, b in zip(FACE_TOP, FACE_BOTTOM)))
    surface = gradient.resize((N, N)).convert("RGBA")
    shape = Image.new("L", (N, N), 0)
    mask(ImageDraw.Draw(shape))
    surface.putalpha(shape)
    return surface


def circle_face() -> Image.Image:
    radius = BUTTON_RADIUS
    return face(lambda d: d.ellipse(box(CENTRE - radius, CENTRE - radius, CENTRE + radius, CENTRE + radius), fill=255))


def panel_face(frame: tuple[float, float, float, float], radius: float) -> Image.Image:
    return face(lambda d: d.rounded_rectangle(box(*frame), radius=S(radius), fill=255))


def rim(draw: ImageDraw.ImageDraw, frame: tuple[float, float, float, float], radius: float) -> None:
    """The lighter edge of a surface, drawn just inside its outline."""
    inset = RIM_WIDTH / 2
    draw.rounded_rectangle(box(frame[0] + inset, frame[1] + inset, frame[2] - inset, frame[3] - inset),
                           radius=S(max(radius - inset, 0)), outline=RIM, width=S(RIM_WIDTH))


def stroke(draw: ImageDraw.ImageDraw, points: list[tuple[float, float]], width: float, caps: bool = True) -> None:
    """A round ended line through the given points."""
    draw.line([(S(x), S(y)) for x, y in points], fill=GLYPH, width=int(S(width)), joint="curve")
    if caps:
        r = S(width) / 2
        for x, y in (points[0], points[-1]):
            draw.ellipse([S(x) - r, S(y) - r, S(x) + r, S(y) + r], fill=GLYPH)


def arc(draw: ImageDraw.ImageDraw, frame: tuple[float, float, float, float], start: int, end: int,
        width: float) -> None:
    draw.arc(box(*frame), start=start, end=end, fill=GLYPH, width=int(S(width)))
    # Round the two ends of the arc.
    cx = (frame[0] + frame[2]) / 2
    cy = (frame[1] + frame[3]) / 2
    rx = (frame[2] - frame[0]) / 2
    ry = (frame[3] - frame[1]) / 2
    import math
    r = S(width) / 2
    for angle in (start, end):
        x = cx + rx * math.cos(math.radians(angle))
        y = cy + ry * math.sin(math.radians(angle))
        draw.ellipse([S(x) - r, S(y) - r, S(x) + r, S(y) + r], fill=GLYPH)


def icon_select() -> Image.Image:
    """The touch surface: a plain glass panel, taller than wide."""
    frame = (50, 20, 462, 492)
    icon = panel_face(frame, radius=54)
    rim(ImageDraw.Draw(icon), frame, radius=54)
    return icon


def icon_menu() -> Image.Image:
    """The MENU button: a white ring with the word inside."""
    icon = circle_face()
    draw = ImageDraw.Draw(icon)
    ring = BUTTON_RADIUS - 15
    draw.ellipse(box(CENTRE - ring, CENTRE - ring, CENTRE + ring, CENTRE + ring),
                 outline=GLYPH, width=int(S(30)))

    weight = 14
    cap = 35            # half the height of the letters
    top, bottom = CENTRE - cap, CENTRE + cap
    gap = 18
    widths = {"M": 66, "E": 48, "N": 60, "U": 56}
    x = CENTRE - (sum(widths.values()) + gap * 3) / 2

    # M
    stroke(draw, [(x, bottom), (x, top), (x + widths["M"] / 2, bottom - 10),
                  (x + widths["M"], top), (x + widths["M"], bottom)], weight)
    x += widths["M"] + gap
    # E
    stroke(draw, [(x + widths["E"], top), (x, top), (x, bottom), (x + widths["E"], bottom)], weight)
    stroke(draw, [(x, CENTRE), (x + widths["E"] - 6, CENTRE)], weight)
    x += widths["E"] + gap
    # N
    stroke(draw, [(x, bottom), (x, top), (x + widths["N"], bottom), (x + widths["N"], top)], weight)
    x += widths["N"] + gap
    # U
    radius = widths["U"] / 2
    stroke(draw, [(x, top), (x, bottom - radius)], weight, caps=False)
    stroke(draw, [(x + widths["U"], top), (x + widths["U"], bottom - radius)], weight, caps=False)
    arc(draw, (x, bottom - 2 * radius, x + widths["U"], bottom), 0, 180, weight)
    return icon


def icon_home() -> Image.Image:
    """The TV / Control Centre button: a screen with a stand."""
    icon = circle_face()
    draw = ImageDraw.Draw(icon)
    draw.rounded_rectangle(box(CENTRE - 78, CENTRE - 68, CENTRE + 78, CENTRE + 42),
                           radius=S(12), outline=GLYPH, width=int(S(11)))
    stroke(draw, [(CENTRE - 31, CENTRE + 64), (CENTRE + 31, CENTRE + 64)], 11)
    return icon


def icon_siri() -> Image.Image:
    """The microphone button."""
    icon = circle_face()
    draw = ImageDraw.Draw(icon)
    # the head of the microphone
    draw.rounded_rectangle(box(CENTRE - 28, CENTRE - 81, CENTRE + 28, CENTRE + 23),
                           radius=S(28), fill=GLYPH)
    # the cradle under it
    arc(draw, (CENTRE - 54, CENTRE - 3, CENTRE + 54, CENTRE + 105), 0, 180, 11)
    # the stem and the foot
    stroke(draw, [(CENTRE, CENTRE + 51), (CENTRE, CENTRE + 75)], 11, caps=False)
    stroke(draw, [(CENTRE - 24, CENTRE + 75), (CENTRE + 24, CENTRE + 75)], 11)
    return icon


def icon_play_pause() -> Image.Image:
    """The play / pause button: a triangle and two bars."""
    icon = circle_face()
    draw = ImageDraw.Draw(icon)
    top, bottom = CENTRE - 34, CENTRE + 34
    left = CENTRE - 63
    draw.polygon([(S(left), S(top)), (S(left), S(bottom)), (S(left + 79), S(CENTRE))], fill=GLYPH)
    for offset in (95, 127):
        draw.rounded_rectangle(box(left + offset, top, left + offset + 16, bottom),
                               radius=S(4), fill=GLYPH)
    return icon


def volume_icon(glyph: str) -> Image.Image:
    """One end of the volume rocker: a capsule with a plus or a minus."""
    frame = (70, 20, 442, 492)
    radius = (frame[2] - frame[0]) / 2
    icon = panel_face(frame, radius=radius)
    draw = ImageDraw.Draw(icon)
    rim(draw, frame, radius=radius)
    reach = 52
    stroke(draw, [(CENTRE - reach, CENTRE), (CENTRE + reach, CENTRE)], 14)
    if glyph == "plus":
        stroke(draw, [(CENTRE, CENTRE - reach), (CENTRE, CENTRE + reach)], 14)
    return icon


ICONS = {
    "select": icon_select,
    "menu": icon_menu,
    "home": icon_home,
    "siri": icon_siri,
    "playPause": icon_play_pause,
    "volumeUp": lambda: volume_icon("plus"),
    "volumeDown": lambda: volume_icon("minus"),
}


def finish(icon: Image.Image) -> Image.Image:
    return icon.resize((PIXEL, PIXEL), Image.LANCZOS)


def swift_source(pngs: dict[str, bytes]) -> str:
    lines = [
        "// Generated by scripts/make-icons.py - do not edit by hand.",
        "//",
        "// The icons are drawn after the buttons of the remote in the photo in",
        "// Assets/RemoteIcons/source/user-remote.jpg.",
        "import Foundation",
        "",
        "/// The picture of one button of the remote.",
        "public enum RemoteButtonIcon {",
        "",
        "    /// The edge length of every icon, in pixels.",
        "    public static let pixelSize = %d" % PIXEL,
        "",
        "    /// The buttons that have an icon: the seven inputs the A1962 has.",
        "    public static let buttons: [RemoteButton] = RemoteButton.a1962Inputs",
        "",
        "    /// The PNG bytes of the icon of a button, or nil for a button without one.",
        "    public static func pngData(for button: RemoteButton) -> Data? {",
        "        switch button {",
    ]
    for name in ICONS:
        body = base64.b64encode(pngs[name]).decode("ascii")
        lines.append("        case .%s:" % name)
        lines.append('            return Data(base64Encoded: """')
        for start in range(0, len(body), 96):
            # Swift wants the lines of a multi-line literal indented at least
            # as far as its closing delimiter.
            lines.append("            " + body[start:start + 96])
        lines.append('            """, options: .ignoreUnknownCharacters)')
    lines += [
        "        default:",
        "            return nil",
        "        }",
        "    }",
        "}",
        "",
    ]
    return "\n".join(lines)


def contact_sheet(icons: dict[str, Image.Image]) -> Image.Image:
    names = list(icons)
    cell = PIXEL * 3 + 40
    sheet = Image.new("RGB", (cell * len(names), cell + 40), (24, 26, 32))
    draw = ImageDraw.Draw(sheet)
    for index, name in enumerate(names):
        big = icons[name].resize((PIXEL * 3, PIXEL * 3), Image.LANCZOS)
        sheet.paste(big, (index * cell + 20, 20), big)
        small = icons[name].resize((30, 30), Image.LANCZOS)
        sheet.paste(small, (index * cell + 20, cell - 6), small)
        draw.text((index * cell + 20, cell + 14), name, fill=(230, 230, 235))
    return sheet


def main() -> int:
    icons = {name: finish(draw()) for name, draw in ICONS.items()}
    pngs: dict[str, bytes] = {}
    for name, icon in icons.items():
        path = OUT / f"{name}.png"
        icon.save(path, optimize=True)
        pngs[name] = path.read_bytes()
        print(f"{name:12s} {len(pngs[name]):6d} B  {path}")
    SWIFT.write_text(swift_source(pngs), encoding="utf-8")
    print(f"{SWIFT} {SWIFT.stat().st_size} B")
    if "--sheet" in sys.argv:
        sheet = contact_sheet(icons)
        path = OUT / "work" / "sheet.png"
        path.parent.mkdir(exist_ok=True)
        sheet.save(path)
        print(f"{path} {sheet.size}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

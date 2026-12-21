#!/usr/bin/env python3
"""The kit's own symbols, drawn from one basis. Writes one SVG per glyph beside this file.

    python3 design/glyphs/gen.py
    appshot symbols build --from design/glyphs

The box, 0 to 100, is the cap-height square with its bottom on the baseline. The glyphs
overhang it as stock symbols do, so that they stand as tall beside them. `outline` is the
drawing, `touch` what the accent takes.
"""
from pathlib import Path

OUT = Path(__file__).parent


def sparkle(cx, cy, r, fat=0.16):
    """A four-point star, its sides drawn in towards the centre."""
    k = r * fat
    pts = [(cx, cy - r), (cx + r, cy), (cx, cy + r), (cx - r, cy)]
    ctl = [(cx + k, cy - k), (cx + k, cy + k), (cx - k, cy + k), (cx - k, cy - k)]
    d = f"M{pts[0][0]:.1f},{pts[0][1]:.1f}"
    for i in range(4):
        p = pts[(i + 1) % 4]
        d += f" Q{ctl[i][0]:.1f},{ctl[i][1]:.1f} {p[0]:.1f},{p[1]:.1f}"
    return f'<path d="{d} Z"/>'


def svg(outline, touch=""):
    t = f'\n  <g id="touch">{touch}</g>' if touch else ""
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">\n'
        '  <g id="outline" fill="none" stroke="currentColor" stroke-linecap="round" '
        f'stroke-linejoin="round">{outline}</g>{t}\n</svg>\n'
    )


def agents_sparkle():
    """Three open nodes and dotted edges with a sparkle on the upper edge."""
    left, right, bottom = (-19, 0), (119, 0), (50, 112)
    outline = "".join(f'<circle cx="{x}" cy="{y}" r="16"/>' for x, y in (left, right, bottom))
    for (x, y), (u, v) in ((left, right), (left, bottom), (right, bottom)):
        for t in ((0.25, 0.75) if y == v else (0.30, 0.50, 0.70)):
            outline += (f'<circle cx="{x+(u-x)*t:.1f}" cy="{y+(v-y)*t:.1f}" '
                        'r="7" fill="currentColor" stroke="none"/>')
    return svg(outline, sparkle(50, 0, 23, 0.25))


GLYPHS = {"agents.sparkle": agents_sparkle()}

if __name__ == "__main__":
    for name, body in GLYPHS.items():
        (OUT / f"{name}.svg").write_text(body)

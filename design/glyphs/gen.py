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


def dots(a, b, start, end, n):
    """n even dots from a to b, the outer two `start` from a and `end` from b."""
    length = ((b[0] - a[0]) ** 2 + (b[1] - a[1]) ** 2) ** 0.5
    out = ""
    for i in range(n):
        t = (start + (length - start - end) * i / (n - 1)) / length
        out += (f'<circle cx="{a[0]+(b[0]-a[0])*t:.1f}" cy="{a[1]+(b[1]-a[1])*t:.1f}" '
                'r="7" fill="currentColor" stroke="none"/>')
    return out


def agents_sparkle():
    """The MCP triangle stood on its base: two open nodes, dotted edges, a sparkle for the apex."""
    left, right, top = (-19, 108), (119, 108), (50, 0)
    outline = "".join(f'<circle cx="{x}" cy="{y}" r="16"/>' for x, y in (left, right))
    outline += dots(left, top, 39, 58, 2) + dots(right, top, 39, 58, 2)
    outline += dots(left, right, 39, 39, 3)
    return svg(outline, sparkle(*top, 48, 0.18))


GLYPHS = {"agents.sparkle": agents_sparkle()}

if __name__ == "__main__":
    for name, body in GLYPHS.items():
        (OUT / f"{name}.svg").write_text(body)

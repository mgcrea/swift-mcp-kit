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


def seg(a, b, cut_a, cut_b):
    """The line from a to b, shortened by cut_a and cut_b at its ends."""
    dx, dy = b[0] - a[0], b[1] - a[1]
    n = (dx * dx + dy * dy) ** 0.5
    ux, uy = dx / n, dy / n
    return (
        f'<line x1="{a[0] + ux * cut_a:.1f}" y1="{a[1] + uy * cut_a:.1f}" '
        f'x2="{b[0] - ux * cut_b:.1f}" y2="{b[1] - uy * cut_b:.1f}"/>'
    )


def node(p, r=14):
    return f'<circle cx="{p[0]}" cy="{p[1]}" r="{r}" fill="currentColor" stroke="none"/>'


def agents_sparkle():
    """The MCP server's triangle of nodes, its head a sparkle: agents of the person's own,
    and the assistant in the app."""
    left, right, top = (-10, 98), (110, 98), (50, -6)
    outline = node(left) + node(right) + seg(left, right, 30, 30)
    outline += seg(left, top, 30, 52) + seg(right, top, 30, 52)
    return svg(outline, sparkle(top[0], top[1] + 8, 42))


GLYPHS = {"agents.sparkle": agents_sparkle()}

if __name__ == "__main__":
    for name, body in GLYPHS.items():
        (OUT / f"{name}.svg").write_text(body)

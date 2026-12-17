#!/usr/bin/env python3
"""Draw Brookcam's app icon layers as SVG into Brookcam/AppIcon.icon/Assets.

The court is drawn as the camera sees it: a real-size tennis court (feet)
projected in perspective from a camera high behind the near baseline.
The dome camera sits small in the top-right corner.

    python3 make-icon.py
"""

from pathlib import Path

OUT = Path(__file__).parent / "Brookcam/AppIcon.icon/Assets"
SIZE = 1024

# Perspective: depth z = D + v (feet from the camera), screen = f * (x / z).
D, F, H, HORIZON, CX = 60.0, 1266.7, 52.8, -234.6, 512.0


def p(u, v, h=0.0):
    """Court point (u across from the centre line, v from the near baseline,
    h above the ground; all in feet) to icon pixels."""
    z = D + v
    return (CX + F * u / z, HORIZON + F * (H - h) / z)


def poly(points, **attrs):
    pts = " ".join(f"{x:.1f},{y:.1f}" for x, y in points)
    extra = " ".join(f'{k.replace("_", "-")}="{v}"' for k, v in attrs.items())
    return f'<polygon points="{pts}" {extra}/>'


def quad(u0, u1, v0, v1, **attrs):
    return poly([p(u0, v0), p(u1, v0), p(u1, v1), p(u0, v1)], **attrs)


def line(u0, v0, u1, v1, width):
    """A painted court line `width` feet wide, as a filled shape so it
    narrows with distance like the real thing."""
    w = width / 2
    if u0 == u1:  # runs along the court
        return quad(u0 - w, u0 + w, v0, v1, fill="#ffffff")
    return quad(u0, u1, v0 - w, v0 + w, fill="#ffffff")


def court():
    L, W, S = 78.0, 18.0, 13.5  # length, half doubles width, half singles width
    net, service = L / 2, 18.0   # service lines 21 ft from the net
    lw = 0.55                    # exaggerated so the lines read at small sizes
    parts = [
        '<defs>',
        '<linearGradient id="grass" x1="0" y1="0" x2="0" y2="1">',
        '<stop offset="0" stop-color="#1d5c3a"/><stop offset="1" stop-color="#2f8a52"/>',
        '</linearGradient>',
        '<linearGradient id="hard" x1="0" y1="0" x2="0" y2="1">',
        '<stop offset="0" stop-color="#2a5d9c"/><stop offset="1" stop-color="#3d7cc9"/>',
        '</linearGradient>',
        '</defs>',
        f'<rect width="{SIZE}" height="{SIZE}" fill="url(#grass)"/>',
        # Playing surface with run-off around the lines.
        quad(-W - 7, W + 7, -12, L + 12, fill="url(#hard)"),
    ]
    for u in (-W, W, -S, S):
        parts.append(line(u, -lw / 2, u, L + lw / 2, lw))
    for v in (0, L):
        parts.append(line(-W - lw / 2, v, W + lw / 2, v, lw))
    for v in (service, L - service):
        parts.append(line(-S, v, S, v, lw))
    parts.append(line(0, service, 0, L - service, lw))
    # Centre marks on the baselines.
    parts.append(line(0, 0, 0, 1.2, lw))
    parts.append(line(0, L - 1.2, 0, L, lw))

    # The net: dark mesh, white tape on top, posts just outside the doubles lines.
    post = W + 3
    tape = [p(-post, net, 3.5), p(0, net, 3.0), p(post, net, 3.5)]
    ground = [p(post, net), p(-post, net)]
    parts.append(f'<polygon points="{" ".join(f"{x:.1f},{y:.1f}" for x, y in tape + ground)}" '
                 'fill="#0e1a24" fill-opacity="0.72"/>')
    (x0, y0), (x1, y1), (x2, y2) = tape
    parts.append(f'<polyline points="{x0:.1f},{y0:.1f} {x1:.1f},{y1:.1f} {x2:.1f},{y2:.1f}" '
                 'fill="none" stroke="#ffffff" stroke-width="9" stroke-linejoin="round"/>')
    for u in (-post, post):
        (bx, by), (tx, ty) = p(u, net), p(u, net, 3.5)
        parts.append(f'<line x1="{bx:.1f}" y1="{by:.1f}" x2="{tx:.1f}" y2="{ty:.1f}" '
                     'stroke="#d9dee3" stroke-width="12" stroke-linecap="round"/>')
    return svg(parts)


def camera():
    """A white dome camera standing on its mount: a sphere on a short neck
    and round base, with a dark face window, the lens and IR LEDs."""
    cx, cy, r = 838, 176, 78
    fx, fy = cx - 18, cy + 12          # face window, turned toward the court
    parts = [
        '<defs>',
        '<radialGradient id="shell" cx="0.36" cy="0.30" r="0.80">',
        '<stop offset="0" stop-color="#ffffff"/><stop offset="0.6" stop-color="#e8ecef"/>',
        '<stop offset="1" stop-color="#a9b2ba"/>',
        '</radialGradient>',
        '<linearGradient id="base" x1="0" y1="0" x2="1" y2="0">',
        '<stop offset="0" stop-color="#f4f6f8"/><stop offset="1" stop-color="#b8c0c7"/>',
        '</linearGradient>',
        '<radialGradient id="glass" cx="0.40" cy="0.35" r="0.75">',
        '<stop offset="0" stop-color="#3a4550"/><stop offset="1" stop-color="#0b0f14"/>',
        '</radialGradient>',
        '<radialGradient id="lens" cx="0.38" cy="0.34" r="0.7">',
        '<stop offset="0" stop-color="#5d7fa8"/><stop offset="0.45" stop-color="#1b2a3c"/>',
        '<stop offset="1" stop-color="#05080c"/>',
        '</radialGradient>',
        '</defs>',
        f'<rect x="{cx - 22}" y="{cy + r - 14}" width="44" height="36" fill="url(#base)"/>',
        f'<ellipse cx="{cx}" cy="{cy + r + 26}" rx="58" ry="16" fill="url(#base)"/>',
        f'<circle cx="{cx}" cy="{cy}" r="{r}" fill="url(#shell)"/>',
        f'<ellipse cx="{fx}" cy="{fy}" rx="50" ry="47" fill="url(#glass)"/>',
        f'<circle cx="{fx}" cy="{fy}" r="23" fill="url(#lens)"/>',
        f'<circle cx="{fx - 8}" cy="{fy - 9}" r="6" fill="#ffffff" fill-opacity="0.55"/>',
    ]
    for dx, dy in ((-31, -20), (31, -20), (-31, 24), (31, 24)):
        parts.append(f'<circle cx="{fx + dx}" cy="{fy + dy}" r="4" fill="#5a1d24"/>')
    return svg(parts)


def svg(parts):
    body = "\n".join(parts)
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{SIZE}" height="{SIZE}" '
            f'viewBox="0 0 {SIZE} {SIZE}">\n{body}\n</svg>\n')


if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "court.svg").write_text(court())
    (OUT / "camera.svg").write_text(camera())
    print(f"Wrote {OUT}/court.svg and camera.svg")

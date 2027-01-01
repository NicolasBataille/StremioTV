#!/usr/bin/env python3
"""Génère Assets.xcassets avec les Brand Assets tvOS (App Icon + Top Shelf).

Dessine une vraie icône (dégradé violet + triangle « play » blanc), sans
dépendance externe : PNG fabriqué via zlib. Arborescence Contents.json complète.
"""
import os
import json
import math
import struct
import zlib

ROOT = os.path.join(os.path.dirname(__file__), "..", "Sources", "tvOS", "Assets.xcassets")
BRAND = os.path.join(ROOT, "App Icon & Top Shelf Image.brandassets")

# Palette « Stremio » : violet clair -> violet profond (dégradé vertical).
TOP = (138, 92, 246)     # #8a5cf6
BOTTOM = (43, 18, 59)     # #2b123b


def write_png(path, w, h, row_func, opaque):
    """row_func(y) -> bytes d'une ligne, RVB si `opaque`, sinon RVBA."""
    def chunk(typ, data):
        return (struct.pack(">I", len(data)) + typ + data
                + struct.pack(">I", zlib.crc32(typ + data) & 0xffffffff))
    ihdr = struct.pack(">IIBBBBB", w, h, 8, 2 if opaque else 6, 0, 0, 0)
    raw = bytearray()
    for y in range(h):
        raw.append(0)            # filtre "none"
        raw += row_func(y)
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr)
                + chunk(b"IDAT", zlib.compress(bytes(raw), 9)) + chunk(b"IEND", b""))


def gradient(y, h):
    t = y / max(1, h - 1)
    return tuple(round(a * (1 - t) + b * t) for a, b in zip(TOP, BOTTOM))


class Play:
    """Triangle « play » aux coins arrondis et aux bords lissés, centré à l'œil."""

    def __init__(self, w, h):
        side = min(w, h)
        self.radius = side * 0.045
        half, depth = side * 0.205, side * 0.35
        x0, cy = w / 2 - depth * 0.40, h / 2
        self.points = [(x0, cy - half), (x0 + depth, cy), (x0, cy + half)]
        margin = self.radius + 2
        self.columns = range(int(x0 - margin), int(x0 + depth + margin))
        self.rows = range(int(cy - half - margin), int(cy + half + margin))

    def coverage(self, x, y):
        """Part du pixel couverte, 0…1, d'après sa distance au triangle."""
        px, py = x + 0.5, y + 0.5
        nearest, inside = float("inf"), True
        for (ax, ay), (bx, by) in zip(self.points, self.points[1:] + self.points[:1]):
            ex, ey, vx, vy = bx - ax, by - ay, px - ax, py - ay
            t = max(0.0, min(1.0, (vx * ex + vy * ey) / (ex * ex + ey * ey)))
            nearest = min(nearest, math.hypot(vx - ex * t, vy - ey * t))
            inside = inside and ex * vy - ey * vx >= 0
        distance = (-nearest if inside else nearest) - self.radius
        return max(0.0, min(1.0, 0.5 - distance))


def background_row(y, w, h):
    return bytes(gradient(y, h)) * w


def play_row(y, w, h, play, opaque):
    """Le triangle, sur le dégradé si `opaque`, sinon sur du vide."""
    row = bytearray(background_row(y, w, h) if opaque else b"\xff\xff\xff\x00" * w)
    if y in play.rows:
        base = gradient(y, h)
        for x in play.columns:
            alpha = play.coverage(x, y)
            if opaque:
                row[x * 3:x * 3 + 3] = bytes(round(c + (255 - c) * alpha) for c in base)
            else:
                row[x * 4 + 3] = round(255 * alpha)
    return bytes(row)


def write_json(path, obj):
    with open(path, "w") as f:
        json.dump(obj, f, indent=2)


def imageset(dir_path, name, w, h, scales, has_play, opaque):
    """Une image par densité d'écran : l'App Store exige @2x pour l'icône."""
    os.makedirs(dir_path, exist_ok=True)
    images = []
    for scale in scales:
        sw, sh = w * scale, h * scale
        filename = name + ("" if scale == 1 else "@%dx" % scale) + ".png"
        play = Play(sw, sh)
        write_png(os.path.join(dir_path, filename), sw, sh,
                  (lambda y: play_row(y, sw, sh, play, opaque)) if has_play else (lambda y: background_row(y, sw, sh)),
                  opaque)
        images.append({"idiom": "tv", "filename": filename, "scale": "%dx" % scale})
    write_json(os.path.join(dir_path, "Contents.json"), {
        "images": images, "info": {"author": "xcode", "version": 1},
    })


def imagestack(stack_path, w, h, scales):
    """imagestack à 2 couches : fond dégradé (Back) + triangle blanc (Front)."""
    for layer, name, has_play, opaque in (("Back", "back", False, True), ("Front", "front", True, False)):
        path = os.path.join(stack_path, layer + ".imagestacklayer")
        imageset(os.path.join(path, "Content.imageset"), name, w, h, scales, has_play, opaque)
        write_json(os.path.join(path, "Contents.json"), {"info": {"author": "xcode", "version": 1}})
    write_json(os.path.join(stack_path, "Contents.json"), {
        "info": {"author": "xcode", "version": 1},
        "layers": [{"filename": "Front.imagestacklayer"}, {"filename": "Back.imagestacklayer"}],
    })


def main():
    os.makedirs(BRAND, exist_ok=True)
    write_json(os.path.join(ROOT, "Contents.json"), {"info": {"author": "xcode", "version": 1}})

    imagestack(os.path.join(BRAND, "App Icon.imagestack"), 400, 240, (1, 2))
    imagestack(os.path.join(BRAND, "App Icon - App Store.imagestack"), 1280, 768, (1,))
    imageset(os.path.join(BRAND, "Top Shelf Image.imageset"), "top_shelf", 1920, 720, (1, 2), True, True)
    imageset(os.path.join(BRAND, "Top Shelf Image Wide.imageset"), "top_shelf_wide", 2320, 720, (1, 2), True, True)

    write_json(os.path.join(BRAND, "Contents.json"), {
        "assets": [
            {"filename": "App Icon.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"},
            {"filename": "App Icon - App Store.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"},
            {"filename": "Top Shelf Image.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"},
            {"filename": "Top Shelf Image Wide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"},
        ],
        "info": {"author": "xcode", "version": 1},
    })
    print("Assets.xcassets généré :", os.path.normpath(ROOT))


if __name__ == "__main__":
    main()

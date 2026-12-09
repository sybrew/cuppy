# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

"""Encode the renderer's PNGs for GitHub. Invoked by New-CuppyIcon.ps1 -Readme."""

import sys
from pathlib import Path

from PIL import Image, ImageChops


def build(source, destination):
    size = 256

    def render(name, side=size):
        with Image.open(source / name) as original:
            return original.convert("RGBA").resize((side, side), Image.Resampling.LANCZOS)

    phases = [f"steam-{phase}.png" for phase in range(8)]
    steam = [render(name) for name in phases]

    for name, image in [("cold", render("cold.png")), ("warm", render("warm.png")), ("steaming", steam[0])]:
        image.resize((80, 80), Image.Resampling.LANCZOS).save(destination / f"cup-{name}.png", optimize=True)

    save_animation(steam, destination / "cup-steaming.gif")

    # Keep the 42 px drawing in its 48 px square. The title gap is outside
    # that square, so changing the gap never rescales the cup.
    scale = size / 48
    side = round(42 * scale)
    gutter = round(6 * scale)
    shift = round(2 * scale)
    drop = round(3 * scale)
    position = (shift, (size - side) // 2 - shift + drop)
    header = []

    for name in phases:
        frame = Image.new("RGBA", (size + gutter, size))
        frame.paste(render(name, side), position)
        header.append(frame)

    save_animation(header, destination / "cuppy.gif")


def save_animation(steam, output):
    width, height = steam[0].size

    # Share one palette across the loop so the porcelain and enamel stay still.
    atlas = Image.new("RGB", (width, height * len(steam)))

    for i, frame in enumerate(steam):
        atlas.paste(frame, (0, i * height))

    palette = atlas.quantize(colors=255, method=Image.Quantize.MEDIANCUT)
    rgb = palette.getpalette()[:765]
    palette.putpalette(rgb + [0] * (768 - len(rgb)))
    indexed = []

    for frame in steam:
        # GIF has one transparent index. Keep the translucent outline of each
        # wisp and drop the faint antialiasing pixels outside the silhouette.
        outside = frame.getchannel("A").point(lambda alpha: 255 if alpha < 80 else 0)
        image = frame.convert("RGB").quantize(palette=palette, dither=Image.Dither.NONE)
        image.paste(255, mask=outside)
        indexed.append(image)

    # Clear the preceding frame so moving steam always reveals the page behind it.
    indexed[0].save(
        output, save_all=True, append_images=indexed[1:], duration=160,
        loop=0, disposal=2, transparency=255, background=255, optimize=False,
    )

    with Image.open(output) as gif:
        if gif.n_frames != 8 or gif.info.get("loop") != 0:
            raise ValueError("The README must loop the eight distinct steaming frames.")

        for i, frame in enumerate(indexed):
            gif.seek(i)
            frame.info["transparency"] = 255
            actual, expected = gif.convert("RGBA"), frame.convert("RGBA")
            delta = ImageChops.difference(actual, expected)

            if gif.info["duration"] != 160 or any(channel.getbbox() for channel in delta.split()):
                raise ValueError(f"Incorrect GIF frame or timing at phase {i}.")


if __name__ == "__main__":
    build(Path(sys.argv[1]), Path(sys.argv[2]))

#!/usr/bin/env python3
"""Draws the public app's icons: Foorsa's mark in pearl on its navy night.

  pip install pillow
  python3 public-app/make_icons.py

The mark is the silhouette of Foorsa Student's own icon (assets/icons/app_icon_foreground.png), so it
is the real one to the pixel. There it is navy glass on white; here it is the other way round, so the
two apps are told apart on one phone. What this writes under icons/ and store/ is committed: apply.py
only copies it, so a build needs no drawing tool.
"""
import json
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter

HERE = Path(__file__).resolve().parent
OUT = HERE / 'icons'
WORK = 2048  # everything is drawn once at this size and scaled down
_source = Image.open(HERE.parent / 'assets/icons/app_icon_foreground.png').convert('RGBA').getchannel('A')
# The artwork's faint halo is not the mark.
MARK = _source.point(lambda a: 0 if a < 128 else 255 if a > 200 else round((a - 128) * 255 / 72))
MARK = MARK.crop(MARK.getbbox())


def ramp(size, stops, slant=0.0):
    """A gradient from top to bottom, leaning right by `slant` of the width."""
    small = Image.new('RGB', (64, 64))
    pixels = small.load()
    for y in range(64):
        for x in range(64):
            t = min(1, max(0, (y + slant * x) / (63 * (1 + slant))))
            for (a, one), (b, two) in zip(stops, stops[1:]):
                if t <= b:
                    k = (t - a) / (b - a)
                    pixels[x, y] = tuple(round(p + (q - p) * k) for p, q in zip(one, two))
                    break
    return small.resize(size, Image.BICUBIC)


def night(size=WORK):
    ground = ramp((size, size), [(0, (30, 66, 102)), (.5, (17, 41, 69)), (1, (8, 21, 37))])
    # One soft light behind the arrow, as on the app's own night.
    glow = Image.new('L', (size // 8, size // 8), 0)
    ImageDraw.Draw(glow).ellipse([round(size / 8 * v) for v in (.2, .02, 1.0, .72)], fill=92)
    glow = glow.filter(ImageFilter.GaussianBlur(size / 8 * .13)).resize((size, size), Image.BICUBIC)
    ground.paste((150, 192, 232), mask=glow)
    return ground.convert('RGBA')


def mark(share, colour='pearl', size=WORK):
    """The mark at `share` of the square's width, centred, on nothing."""
    width = round(size * share)
    shape = MARK.resize((width, round(width * MARK.height / MARK.width)), Image.LANCZOS)
    at = ((size - shape.width) // 2, (size - shape.height) // 2)
    mask = Image.new('L', (size, size), 0)
    mask.paste(shape, at)
    out = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    if colour == 'white':
        out.paste((255, 255, 255, 255), mask=mask)
        return out
    face = Image.new('RGB', (size, size), 'white')
    face.paste(ramp(shape.size, [(0, (255, 255, 255)), (.5, (238, 244, 250)), (1, (190, 208, 227))], .35), at)
    # A lit upper edge and a shaded lower one: the mark is a piece of glass, not a sticker.
    step = max(1, round(size * .006))
    soft = ImageFilter.GaussianBlur(step * .7)
    lit = ImageChops.subtract(mask, ImageChops.offset(mask, step, step)).filter(soft)
    shade = ImageChops.subtract(mask, ImageChops.offset(mask, -step, -step)).filter(soft)
    face.paste((255, 255, 255), mask=lit)
    face.paste((133, 160, 190), mask=shade.point(lambda v: round(v * .75)))
    out.paste(face, mask=mask)
    return out


def icon(share=.66):
    ground = night()
    glass = mark(share)
    shadow = Image.new('RGBA', ground.size, (3, 10, 20, 0))
    shadow.putalpha(ImageChops.offset(glass.getchannel('A'), 0, round(WORK * .012)).filter(ImageFilter.GaussianBlur(WORK * .016)).point(lambda v: round(v * .5)))
    ground.alpha_composite(shadow)
    ground.alpha_composite(glass)
    return ground


def save(image, size, path, opaque=False):
    path.parent.mkdir(parents=True, exist_ok=True)
    image = image.resize((size, size), Image.LANCZOS)
    (image.convert('RGB') if opaque else image).save(path)


def ios(full):
    folder = OUT / 'AppIcon.appiconset'
    # Apple refuses an icon with transparency; the tinted one is a grey picture iOS colours itself.
    save(full, 1024, folder / 'icon.png', opaque=True)
    tinted = Image.new('RGBA', (WORK, WORK), (0, 0, 0, 255))
    tinted.alpha_composite(mark(.66, 'white'))
    save(tinted, 1024, folder / 'icon-tinted.png', opaque=True)

    def entry(name, appearance=None):
        image = {'filename': name, 'idiom': 'universal', 'platform': 'ios', 'size': '1024x1024'}
        if appearance:
            image['appearances'] = [{'appearance': 'luminosity', 'value': appearance}]
        return image
    # Already a night picture: the same one in light and in dark.
    (folder / 'Contents.json').write_text(json.dumps({
        'images': [entry('icon.png'), entry('icon.png', 'dark'), entry('icon-tinted.png', 'tinted')],
        'info': {'author': 'xcode', 'version': 1}}, indent=2) + '\n')


def android(full):
    # The launcher icon before Android 8, and the adaptive icon's mark: ic_launcher.xml insets it by 16%
    # on each side, and the launcher shows the middle two thirds of what that leaves.
    adaptive = mark(.6)
    for density, scale in {'mdpi': 1, 'hdpi': 1.5, 'xhdpi': 2, 'xxhdpi': 3, 'xxxhdpi': 4}.items():
        save(full, round(48 * scale), OUT / 'android' / f'mipmap-{density}' / 'ic_launcher.png', opaque=True)
        save(adaptive, round(108 * scale), OUT / 'android' / f'drawable-{density}' / 'ic_launcher_foreground.png')


if __name__ == '__main__':
    full = icon()
    ios(full)
    android(full)
    save(full, 1024, HERE / 'store' / 'app-icon-1024.png', opaque=True)
    save(full, 512, HERE / 'store' / 'app-icon-512.png', opaque=True)
    print('icons drawn')

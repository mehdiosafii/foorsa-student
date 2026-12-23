#!/usr/bin/env python3
"""The Google Play pictures of the public app, made from the App Store's.

    python3 public-app/store/google-play/make_pictures.py      (Chrome, Inter, Noto Sans Arabic, Pillow)

Google Play takes a phone's picture at 9:16 and shows it to people with an Android phone, so each screen is
cut out of the App Store picture (the real app, `screenshots/<language>/6.9`), without the iPhone's own
status bar, and set in an Android phone. Nothing of the screen itself is drawn again. The banner
("feature graphic", 1024 x 500) is the icon, the name and the Home screen.
"""
import base64
import io
import pathlib
import shutil
import subprocess
import tempfile

from PIL import Image

HERE = pathlib.Path(__file__).resolve().parent
STORE = HERE.parent
CHROME = next(filter(None, map(shutil.which, ("google-chrome", "chromium", "chromium-browser"))))
# Where compose() in foorsa-reward's scripts/app-store/public-app-screenshots.mjs puts the page on 1320 x 2868.
PAGE = (93, 673, 1227, 2868)
TEXT = {
    "en-US": {
        "01-home": ("Your tools for China", "Free, in one app"),
        "02-translate": ("Translate offline", "More than 50 languages"),
        "03-conversion": ("Yuan at today’s rate", "With its history"),
        "04-weather": ("Weather in 16 cities", "Hour by hour"),
        "05-explore": ("Explore China in 3D", "16 cities to visit"),
        "06-hsk": ("Learn Chinese", "HSK 1 is free"),
        "07-csca": ("Prepare for the CSCA", "The first topics are free"),
        "08-prayer": ("Prayer times and adhan", "Wherever you are"),
        "banner": (None, "Tools, Chinese lessons and<br>CSCA preparation in one app"),
    },
    "fr-FR": {
        "01-home": ("Vos outils pour la Chine", "Gratuits, dans une seule app"),
        "02-translate": ("Traduisez hors connexion", "Plus de 50 langues"),
        "03-conversion": ("Le yuan au taux du jour", "Avec son historique"),
        "04-weather": ("La météo de 16 villes", "Heure par heure"),
        "05-explore": ("Explorez la Chine en 3D", "16 villes à découvrir"),
        "06-hsk": ("Apprenez le chinois", "Le HSK 1 est gratuit"),
        "07-csca": ("Préparez le CSCA", "Les premiers thèmes sont gratuits"),
        "08-prayer": ("Horaires de prière et adhan", "Où que vous soyez"),
        "banner": (None, "Outils, cours de chinois et<br>préparation au CSCA dans une app"),
    },
    "ar": {
        "01-home": ("أدواتك في الصين", "مجانًا وفي تطبيق واحد"),
        "02-translate": ("ترجم دون اتصال", "أكثر من 50 لغة"),
        "03-conversion": ("اليوان بسعر اليوم", "مع تاريخ السعر"),
        "04-weather": ("طقس 16 مدينة", "ساعة بساعة"),
        "05-explore": ("استكشف الصين ثلاثية الأبعاد", "16 مدينة تنتظرك"),
        "06-hsk": ("تعلّم الصينية", "المستوى HSK 1 مجاني"),
        "07-csca": ("استعد لامتحان CSCA", "المحاور الأولى مجانية"),
        "08-prayer": ("مواقيت الصلاة والأذان", "أينما كنت"),
        "banner": (None, "أدوات ودروس الصينية<br>والاستعداد لامتحان CSCA في تطبيق واحد"),
    },
}
SOURCE = {"en-US": "en-US", "fr-FR": "fr-FR", "ar": "ar-SA"}


def data(image, kind="PNG"):
    out = io.BytesIO()
    image.save(out, kind)
    return f"data:image/{kind.lower()};base64,{base64.b64encode(out.getvalue()).decode()}"


def screen(language, name):
    page = Image.open(STORE / "app-store/screenshots" / SOURCE[language] / "6.9" / f"{name}.jpg").convert("RGB").crop(PAGE)
    # The page's own top edge, read on the side the weather's moon is not on.
    r, g, b = min((page.getpixel((x, 3)) for x in (90, page.width - 90)), key=sum)
    return page, f"rgb({r},{g},{b})", (r * 299 + g * 587 + b * 114) / 1000 < 140


def phone(language, name, width):
    """An Android phone `width` wide: its status bar in the app's own colour, then the screen."""
    page, colour, dark = screen(language, name)
    ink = "#fff" if dark else "#0b1626"
    unit = width / 412
    return f"""<div class="phone" style="width:{width}px;border-radius:{34 * unit}px;box-shadow:0 0 0 {5 * unit}px #0b1626,0 {18 * unit}px {50 * unit}px rgba(4,18,41,.22)">
      <div dir="ltr" style="position:relative;height:{44 * unit}px;background:{colour};color:{ink};font:500 {15 * unit}px Inter">
        <span style="position:absolute;left:{26 * unit}px;top:{14 * unit}px">9:41</span>
        <i style="position:absolute;left:50%;top:{12 * unit}px;width:{20 * unit}px;height:{20 * unit}px;margin-left:{-10 * unit}px;border-radius:50%;background:#000"></i>
        <svg style="position:absolute;right:{24 * unit}px;top:{15 * unit}px" width="{58 * unit}" height="{16 * unit}" viewBox="0 0 58 16" fill="{ink}">
          <path d="M11 14 .8 3.300a15 15 0 0 1 20.400 0Z"/><path d="M27 14h13V1Z"/><path d="M48.500 2.500h2V1h3v1.500h2a1 1 0 0 1 1 1V14a1 1 0 0 1-1 1h-7a1 1 0 0 1-1-1V3.500a1 1 0 0 1 1-1Z"/>
        </svg>
      </div><img src="{data(page)}" style="display:block;width:100%"></div>"""


def draw(html, size, language, target):
    width, height = size
    sheet = f"""<!doctype html><html lang="{language[:2]}" dir="{'rtl' if language == 'ar' else 'ltr'}"><meta charset="utf-8"><style>
      *{{box-sizing:border-box;margin:0}} body{{width:{width}px;height:{height}px;overflow:hidden;position:relative;font-family:Inter,"Noto Sans Arabic",sans-serif}}
      .phone{{overflow:hidden;background:#fff}}</style>{html}</html>"""
    with tempfile.TemporaryDirectory() as folder:
        page, shot = pathlib.Path(folder, "page.html"), pathlib.Path(folder, "shot.png")
        page.write_text(sheet, encoding="utf-8")
        subprocess.run([CHROME, "--headless=new", "--no-sandbox", "--hide-scrollbars", f"--window-size={width},{height}",
                        "--force-device-scale-factor=1", f"--screenshot={shot}", page.as_uri()], check=True, capture_output=True)
        picture = Image.open(shot).convert("RGB")
        assert picture.size == size, picture.size
        target.parent.mkdir(parents=True, exist_ok=True)
        picture.save(target, quality=90)


for language, words in TEXT.items():
    folder = HERE / "screenshots" / language
    tight = "0" if language == "ar" else "-.03em"
    for name, (title, line) in words.items():
        if name == "banner":
            continue
        draw(f"""<body style="background:#eef1f5;color:#041229;text-align:center"><h1 style="padding-top:84px;font-size:{66 if language != 'fr-FR' else 60}px;font-weight:700;letter-spacing:{tight};line-height:1.2">{title}</h1>
          <p style="margin-top:14px;font-size:38px;color:#5a6472">{line}</p>
          <div style="position:absolute;left:150px;top:296px">{phone(language, name, 780)}</div>""", (1080, 1920), language, folder / f"{name}.jpg")
    title, line = (HERE / language / "title.txt").read_text(encoding="utf-8").strip(), words["banner"][1]
    icon = data(Image.open(STORE / "app-icon-512.png").convert("RGB"))
    start, end = ("right", "left") if language == "ar" else ("left", "right")
    draw(f"""<body style="background:#041229;color:#fff">
      <div style="position:absolute;{start}:72px;top:0;height:500px;width:580px;display:flex;flex-direction:column;justify-content:center">
        <img src="{icon}" style="width:84px;height:84px;border-radius:19px"><h1 style="margin-top:28px;font-size:44px;font-weight:700;letter-spacing:{tight};line-height:1.2;white-space:nowrap">{title}</h1>
        <p style="margin-top:16px;font-size:26px;line-height:1.45;color:#b9c3d1">{line}</p></div>
      <div style="position:absolute;{end}:80px;top:56px">{phone(language, '01-home', 284)}</div>""", (1024, 500), language, folder / "banner.jpg")
    print(language, "ok")

"""Make the App Store screenshots from real app screens.

    python3 store/screenshots.py          (needs Pillow; run from ios-native/)

Screens: store/screens/ (iPhone simulator, local test people) and docs/screenshots/ (CarPlay simulator).
Output: fastlane/screenshots/en-US/, 1320 x 2868, the 6.9-inch iPhone size. Apple scales it down for smaller
iPhones and has no separate place for CarPlay, so CarPlay is one of the iPhone pictures.
"""
import pathlib
from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "fastlane/screenshots/en-US"
FONT = next((ROOT / "Convoy").rglob("PlusJakartaSans.ttf"))
W, H = 1320, 2868
LIGHT = ("#E8F0FE", "#1B1F24", "#3C4043")  # background, title, line under it (design/tokens.json)
BLUE = ("#1A73E8", "#FFFFFF", "#FFFFFF")
DARK = ("#121417", "#E8EAED", "#BDC1C6")

SHOTS = [
    ("1-map", BLUE, "Your people,\non the road", "See them when they choose to share", "sharing"),
    ("2-share", LIGHT, "Share and pause\nwith one tap", "Nobody sees you while you're paused", "request"),
    ("3-people", LIGHT, "You pick\nwho sees you", "One switch for each person", "people"),
    ("4-approve", LIGHT, "Nobody connects\nwithout a yes", "Approve, or say no thanks", "approve"),
    ("5-carplay", DARK, "In your car\nwith CarPlay", "See who's close, share or stop", None),
    ("6-person", LIGHT, "Know how far\naway they are", "Directions open in Apple Maps", "person"),
]


def font(size, weight):
    f = ImageFont.truetype(str(FONT), size)
    f.set_variation_by_axes([weight])
    return f


def rounded(size, radius):
    m = Image.new("L", (size[0] * 2, size[1] * 2), 0)
    ImageDraw.Draw(m).rounded_rectangle((0, 0, size[0] * 2 - 1, size[1] * 2 - 1), radius * 2, fill=255)
    return m.resize(size, Image.LANCZOS)


def place(page, screen, width, y, radius, bezel):
    """Puts a screen on the page, centred, in a plain dark frame with a soft shadow."""
    screen = screen.resize((width, round(screen.height * width / screen.width)), Image.LANCZOS)
    fw, fh = screen.width + 2 * bezel, screen.height + 2 * bezel
    x = (W - fw) // 2
    frame = rounded((fw, fh), radius + bezel)
    shadow = Image.new("L", page.size, 0)
    shadow.paste(frame.point(lambda v: v * 60 // 255), (x, y + 24))
    page.paste("#000000", (0, 0), shadow.filter(ImageFilter.GaussianBlur(40)))
    page.paste("#0B0D0F", (x, y), frame)
    page.paste(screen, (x + bezel, y + bezel), rounded(screen.size, radius))
    return y + fh


def make(name, colors, title, line, screen):
    back, ink, muted = colors
    page = Image.new("RGB", (W, H), back)
    draw = ImageDraw.Draw(page)
    draw.multiline_text((W // 2, 150), title, font=font(128, 800), fill=ink, anchor="ma", align="center", spacing=16)
    draw.text((W // 2, 500), line, font=font(52, 500), fill=muted, anchor="ma")
    if screen:
        place(page, Image.open(ROOT / f"store/screens/{screen}.png").convert("RGB"), 984, 660, 130, 20)
    else:
        y = 800
        for shot in ("carplay-map", "carplay-person"):
            image = Image.open(ROOT / f"docs/screenshots/{shot}.png").convert("RGB")
            y = place(page, image, 1180, y, 36, 18) + 140
    page.save(OUT / f"{name}.png", optimize=True)


if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    for shot in SHOTS:
        make(*shot)
        print(shot[0])

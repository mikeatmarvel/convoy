"""Render Convoy store assets to PNG with Chromium (Playwright).

Pages are plain HTML built here; lib.js draws the generic map and design-system pins.
Usage: python3 render.py [car|phone|feature|all]
Needs: pip install playwright && playwright install chromium; fonts/PJS.woff2 = Plus Jakarta Sans
(npm @fontsource-variable/plus-jakarta-sans, files/plus-jakarta-sans-latin-wght-normal.woff2); ImageMagick to strip alpha for Play.
"""
import base64
import pathlib
import sys

from playwright.sync_api import sync_playwright

ROOT = pathlib.Path(__file__).parent
OUT = ROOT / "out"
LIB = (ROOT / "lib.js").read_text()
FONT = (ROOT / "fonts" / "PJS.woff2").as_uri()  # Plus Jakarta Sans (npm @fontsource-variable/plus-jakarta-sans)

HEAD = f"""<!doctype html><html><head><meta charset="utf-8"><style>
@font-face {{ font-family: 'Jakarta'; src: url('{FONT}'); font-weight: 200 800; }}
:root {{ --ui: 'Jakarta', 'Inter', system-ui, sans-serif; --car: 'Roboto', system-ui, sans-serif; }}
* {{ box-sizing: border-box; margin: 0; padding: 0; }}
body {{ overflow: hidden; }}
</style><script>{LIB}</script></head><body>"""

ICON = (ROOT / "icon.svg").read_text().replace('width="1024" height="1024"', 'width="100%" height="100%"')

# ---------------------------------------------------------------- car (dark, Roboto, AAOS template look)
CAR_INK, CAR_MUTED, CAR_SURFACE, CAR_BG = "#E8EAED", "#9AA0A6", "#1E2125", "#121417"
CAR_ICON = {
    "people": '<path fill="#8AB4F8" d="M16 11c1.7 0 3-1.3 3-3s-1.3-3-3-3-3 1.3-3 3 1.3 3 3 3zm-8 0c1.7 0 3-1.3 3-3S9.7 5 8 5 5 6.3 5 8s1.3 3 3 3zm0 2c-2.3 0-7 1.2-7 3.5V19h14v-2.5C15 14.2 10.3 13 8 13zm8 0h-1c1.2.8 2 2 2 3.5V19h6v-2.5c0-2.3-4.7-3.5-7-3.5z"/>',
    "plus": '<path fill="#8AB4F8" d="M19 13h-6v6h-2v-6H5v-2h6V5h2v6h6v2z"/>',
    "info": '<path fill="#9AA0A6" d="M12 2C6.5 2 2 6.5 2 12s4.5 10 10 10 10-4.5 10-10S17.5 2 12 2zm1 15h-2v-6h2v6zm0-8h-2V7h2v2z"/>',
    "chev": '<path fill="#9AA0A6" d="M10 6 8.6 7.4 13.2 12l-4.6 4.6L10 18l6-6z"/>',
    "back": '<path fill="#E8EAED" d="M20 11H7.8l5.6-5.6L12 4l-8 8 8 8 1.4-1.4L7.8 13H20v-2z"/>',
}


def svg_icon(name, size):
    return f'<svg width="{size}" height="{size}" viewBox="0 0 24 24">{CAR_ICON[name]}</svg>'


def car_row(lead, title, sub, chevron=False, scale=1.0):
    h = int(84 * scale)
    return f"""<div style="display:flex;align-items:center;gap:{18*scale}px;min-height:{h}px;padding:0 {20*scale}px;border-bottom:1px solid #2A2E33">
      {lead}<div style="flex:1;min-width:0"><div style="font:500 {22*scale}px/1.25 var(--car);color:{CAR_INK}">{title}</div>
      <div style="font:400 {17*scale}px/1.3 var(--car);color:{CAR_MUTED};margin-top:2px">{sub}</div></div>
      {svg_icon('chev', int(28*scale)) if chevron else ''}</div>"""


def lead_pin(kind, initial="", scale=1.0):
    color = {"me": "#7B1FA2", "person": "#1A73E8", "moving": "#188038", "parked": "#F29900"}[kind]
    size = int(44 * scale)
    if kind in ("moving", "parked"):
        ink = "#1B1F24" if kind == "parked" else "#FFFFFF"
        inner = f'<svg width="{size*0.56}" height="{size*0.56}" viewBox="0 0 24 24"><path fill="{ink}" d="M18.9 6c-.2-.6-.7-1-1.4-1h-11c-.7 0-1.2.4-1.4 1L3 12v8c0 .6.4 1 1 1h1c.6 0 1-.4 1-1v-1h12v1c0 .6.4 1 1 1h1c.6 0 1-.4 1-1v-8l-2.1-6zM6.5 16a1.5 1.5 0 1 1 0-3 1.5 1.5 0 0 1 0 3zm11 0a1.5 1.5 0 1 1 0-3 1.5 1.5 0 0 1 0 3zM5 11l1.5-4.5h11L19 11H5z"/></svg>'
        radius = f"{size*0.3}px"
    else:
        inner = f'<span style="font:700 {size*0.42}px/1 var(--car);color:#fff">{initial}</span>'
        radius = "50%"
    return f'<div style="flex:none;width:{size}px;height:{size}px;border-radius:{radius};background:{color};display:flex;align-items:center;justify-content:center">{inner}</div>'



def car_header(title, back=False, scale=1.0):
    lead = (f'<div style="width:{56*scale}px;height:{56*scale}px;border-radius:50%;background:#2A2E33;display:flex;align-items:center;justify-content:center">{svg_icon("back", int(30*scale))}</div>'
            if back else f'<div style="width:{40*scale}px;height:{40*scale}px;border-radius:{10*scale}px;overflow:hidden">{ICON}</div>')
    return f'<div style="display:flex;align-items:center;gap:{16*scale}px;padding:{20*scale}px {20*scale}px {14*scale}px"> {lead}<div style="font:500 {28*scale}px/1 var(--car);color:{CAR_INK}">{title}</div></div>'


# ---------------------------------------------------------------- the new Convoy (2026-12): @names, follows, explicit sharing
def toggle(on, s=1.0):
    bg = "#8AB4F8" if on else "#5F6368"
    x = "right" if on else "left"
    return (f'<div style="flex:none;position:relative;width:{64*s}px;height:{36*s}px;border-radius:{18*s}px;background:{bg}">'
            f'<div style="position:absolute;top:{4*s}px;{x}:{4*s}px;width:{28*s}px;height:{28*s}px;border-radius:50%;background:#fff"></div></div>')


def icon_lead(svg, s=1.0):
    return f'<div style="flex:none;width:{44*s}px;display:flex;justify-content:center">{svg}</div>'


CAR_SVG = '<svg width="{0}" height="{0}" viewBox="0 0 24 24"><path fill="#8AB4F8" d="M18.9 6c-.2-.6-.7-1-1.4-1h-11c-.7 0-1.2.4-1.4 1L3 12v8c0 .6.4 1 1 1h1c.6 0 1-.4 1-1v-1h12v1c0 .6.4 1 1 1h1c.6 0 1-.4 1-1v-8l-2.1-6zM6.5 16a1.5 1.5 0 1 1 0-3 1.5 1.5 0 0 1 0 3zm11 0a1.5 1.5 0 1 1 0-3 1.5 1.5 0 0 1 0 3zM5 11l1.5-4.5h11L19 11H5z"/></svg>'
PERSON_SVG = '<svg width="{0}" height="{0}" viewBox="0 0 24 24"><path fill="#8AB4F8" d="M12 12a4 4 0 1 0 0-8 4 4 0 0 0 0 8zm0 2c-2.7 0-8 1.3-8 4v2h16v-2c0-2.7-5.3-4-8-4z"/></svg>'


def home_rows(s=1.0):
    return "".join([
        car_row(icon_lead(CAR_SVG.format(int(34*s)), s), "@mantaran · Michael", "24 followers · Sharing with 3", chevron=True, scale=s),
        car_row(icon_lead('<div style="width:%dpx;height:%dpx;border-radius:50%%;background:#34A853;box-shadow:0 0 0 %dpx rgba(52,168,83,.25)"></div>' % (14*s, 14*s, 6*s), s),
                "This drive · 18 min", "Tap to stop sharing", scale=s),
        car_row(lead_pin("moving", scale=s), "@bobsride · Bob", "Live · from the car", scale=s),
        car_row(lead_pin("person", "C", scale=s), "@carol.car · Carol", "Updated 3 min ago · from a phone", scale=s),
        car_row(lead_pin("parked", scale=s), "@dadstruck · Dad", "Live · from the car", scale=s),
    ])


HOME_PINS = """[
  {x:575,y:300,kind:'moving',label:'@bobsride',labelSize:15,size:46},
  {x:870,y:470,kind:'person',initial:'C',label:'@carol.car',labelSize:15,size:42},
  {x:700,y:560,kind:'parked',label:'@dadstruck',labelSize:15,size:46},
  {x:640,y:660,kind:'me',initial:'M',size:42}]"""


def action_strip(s=1.0, right=24, top=24):
    """The car's action strip: list, find, settings, Stop."""
    def chip(inner, w=None):
        width = f"width:{w*s}px;" if w else f"padding:0 {22*s}px;"
        return (f'<div style="{width}height:{60*s}px;border-radius:{30*s}px;background:{CAR_SURFACE};display:flex;align-items:center;justify-content:center;'
                f'box-shadow:0 2px 8px rgba(0,0,0,.4);font:500 {22*s}px/1 var(--car);color:{CAR_INK}">{inner}</div>')
    ico = lambda d: f'<svg width="{30*s}" height="{30*s}" viewBox="0 0 24 24"><path fill="#E8EAED" d="{d}"/></svg>'
    full = "M3 5v14h18V5H3zm16 12H5V7h14v10z"
    find = "M15.5 14h-.8l-.3-.3A6.5 6.5 0 1 0 9.5 16a6.5 6.5 0 0 0 4.2-1.6l.3.3v.8l5 5 1.5-1.5-5-5zm-6 0A4.5 4.5 0 1 1 14 9.5 4.5 4.5 0 0 1 9.5 14z"
    gear = "M19.1 12.9a7 7 0 0 0 0-1.9l2-1.6-2-3.4-2.4 1a7 7 0 0 0-1.6-1L14.8 3H9.2L8.8 6a7 7 0 0 0-1.6 1l-2.4-1-2 3.4 2 1.6a7 7 0 0 0 0 1.9l-2 1.6 2 3.4 2.4-1a7 7 0 0 0 1.6 1l.4 2.6h5.6l.4-2.6a7 7 0 0 0 1.6-1l2.4 1 2-3.4-2-1.6zM12 15.5a3.5 3.5 0 1 1 0-7 3.5 3.5 0 0 1 0 7z"
    return (f'<div style="position:absolute;right:{right}px;top:{top}px;display:flex;gap:{12*s}px">'
            f'{chip(ico(full), 60)}{chip(ico(find), 60)}{chip(ico(gear), 60)}{chip("Stop")}</div>')


def zoom_buttons(s=1.0, right=24, bottom=24):
    b = lambda inner: (f'<div style="width:{60*s}px;height:{60*s}px;border-radius:50%;background:{CAR_SURFACE};display:flex;align-items:center;justify-content:center;'
                       f'box-shadow:0 2px 8px rgba(0,0,0,.4);font:400 {30*s}px/1 var(--car);color:{CAR_INK}">{inner}</div>')
    return f'<div style="position:absolute;right:{right}px;bottom:{bottom}px;display:flex;flex-direction:column;gap:{12*s}px">{b("+")}{b("−")}</div>'


def car_home(w, h):
    portrait = h > w
    if portrait:
        return f"""<div style="position:relative;width:{w}px;height:{h}px;background:{CAR_BG}">
          <div id="map" style="position:absolute;left:0;top:0;width:{w}px;height:720px"></div>
          {action_strip(top=24)}{zoom_buttons(bottom=h-700)}
          <div style="position:absolute;left:20px;right:20px;bottom:20px;height:{h-740}px;background:{CAR_SURFACE};border-radius:24px;overflow:hidden;box-shadow:0 -2px 16px rgba(0,0,0,.5)">
            {car_header('Convoy')}{home_rows()}</div></div>
          <script>document.getElementById('map').innerHTML = mapSVG({w}, 720, {{dark:true, pins:{HOME_PINS}, ox:420, oy:180, zoom:1.05}});</script>"""
    return f"""<div style="position:relative;width:{w}px;height:{h}px;background:{CAR_BG}">
      <div id="map" style="position:absolute;inset:0"></div>
      <div style="position:absolute;left:20px;top:20px;bottom:20px;width:440px;background:{CAR_SURFACE};border-radius:24px;overflow:hidden;box-shadow:0 4px 16px rgba(0,0,0,.5)">
        {car_header('Convoy')}{home_rows()}</div>
      {action_strip()}{zoom_buttons()}</div>
      <script>document.getElementById('map').innerHTML = mapSVG({w}, {h}, {{dark:true, pins:{HOME_PINS}, ox:-40, oy:-10, zoom:0.98}});</script>"""


def car_full_map(w, h):
    """List folded away: one row, the whole map."""
    portrait = h > w
    row = car_row(icon_lead('<svg width="34" height="34" viewBox="0 0 24 24"><path fill="#8AB4F8" d="M3 13h2v-2H3v2zm0 4h2v-2H3v2zm0-8h2V7H3v2zm4 4h14v-2H7v2zm0 4h14v-2H7v2zM7 7v2h14V7H7z"/></svg>'),
                  "Show list", "Sharing with 3 · 3 sharing with you")
    panel = (f'<div style="position:absolute;left:20px;{"right:20px;bottom:20px" if portrait else "top:20px;width:440px"};background:{CAR_SURFACE};border-radius:24px;overflow:hidden;box-shadow:0 4px 16px rgba(0,0,0,.5)">'
             f'{car_header("Convoy")}{row}</div>')
    return f"""<div style="position:relative;width:{w}px;height:{h}px;background:{CAR_BG}">
      <div id="map" style="position:absolute;inset:0"></div>{panel}
      {action_strip()}{zoom_buttons(bottom=200 if portrait else 24)}</div>
      <script>document.getElementById('map').innerHTML = mapSVG({w}, {h}, {{dark:true, pins:{HOME_PINS}, ox:{-120 if not portrait else 300}, oy:{-40 if not portrait else 60}, zoom:{1.1 if not portrait else 1.25}}});</script>"""


def section(title):
    return f'<div style="font:500 19px/1 var(--car);color:#8AB4F8;padding:22px 28px 10px">{title}</div>'


def list_row(title, sub, trail="", lead="", tall=96):
    return f"""<div style="display:flex;align-items:center;gap:24px;min-height:{tall}px;padding:8px 28px;border-bottom:1px solid #2A2E33">
        {f'<div style="width:44px;display:flex;justify-content:center">{lead}</div>' if lead else ''}
        <div style="flex:1"><div style="font:500 26px/1.25 var(--car);color:{CAR_INK}">{title}</div>{f'<div style="font:400 20px/1.35 var(--car);color:{CAR_MUTED};margin-top:4px">{sub}</div>' if sub else ''}</div>
        {trail}</div>"""


def screen(w, h, title, body, strip=""):
    return f"""<div style="position:relative;width:{w}px;height:{h}px;background:{CAR_BG};padding:12px 28px">
      {car_header(title, back=True)}{strip}<div style="display:flex;flex-direction:column">{body}</div></div>"""


def pill(text, primary=False):
    bg, ink = ("#8AB4F8", "#0E1013") if primary else ("#3C4043", CAR_INK)
    return f'<div style="height:72px;padding:0 44px;border-radius:36px;background:{bg};display:flex;align-items:center;justify-content:center;font:500 24px var(--car);color:{ink}">{text}</div>'


def car_share(w, h):
    tall = 92 if h < 1000 else 112
    body = (section("For")
            + list_row("This drive", "Stops when this drive ends", toggle(True), tall=tall)
            + list_row("1 hour", "Stops after 1 hour", toggle(False), tall=tall)
            + section("With")
            + list_row("@bobsride", "Bob", toggle(True), tall=tall)
            + list_row("@carol.car", "Carol", toggle(True), tall=tall)
            + list_row("@dadstruck", "Dad", toggle(False), tall=tall))
    strip = f'<div style="position:absolute;right:28px;top:22px">{pill("Share", True)}</div>'
    return screen(w, h, "Share location", body, strip)


def car_sharing_with(w, h):
    tall = 96 if h < 1000 else 120
    body = (list_row("@bobsride · Bob", "This drive", toggle(True), tall=tall)
            + list_row("@carol.car · Carol", "Until 4:45 PM", toggle(True), tall=tall)
            + list_row("@dadstruck · Dad", "This drive", toggle(True), tall=tall)
            + list_row("@ava.rides", "Invited · waiting for an answer", toggle(True), tall=tall)
            + list_row('<span style="color:#F28B82">Stop all sharing</span>', "", tall=tall))
    return screen(w, h, "Sharing with 3", body)


def car_find(w, h):
    tall = 100 if h < 1000 else 124
    search = (f'<div style="margin:6px 0 10px;height:72px;border-radius:36px;background:#2A2E33;display:flex;align-items:center;gap:16px;padding:0 26px">'
              f'<svg width="30" height="30" viewBox="0 0 24 24"><path fill="#9AA0A6" d="M15.5 14h-.8l-.3-.3A6.5 6.5 0 1 0 9.5 16a6.5 6.5 0 0 0 4.2-1.6l.3.3v.8l5 5 1.5-1.5-5-5zm-6 0A4.5 4.5 0 1 1 14 9.5 4.5 4.5 0 0 1 9.5 14z"/></svg>'
              f'<span style="font:400 26px var(--car);color:{CAR_INK}">@bo</span><span style="width:2px;height:32px;background:#8AB4F8"></span></div>')
    body = (search
            + list_row("@bobsride", "Bob · 41 followers · You follow each other", svg_icon("chev", 32), tall=tall)
            + list_row("@bo.and.kids", "Bonnie · 12 followers · Follows you", svg_icon("chev", 32), tall=tall)
            + list_row("@boulder.van", "Tom · 3 followers", svg_icon("chev", 32), tall=tall)
            + f'<div style="font:400 20px/1.4 var(--car);color:{CAR_MUTED};padding:22px 6px">Following never shares anyone\'s location. Sharing is always its own choice.</div>')
    return screen(w, h, "Find", body)


def car_invite(w, h):
    portrait = h > w
    return f"""<div style="width:{w}px;height:{h}px;background:{CAR_BG};padding:12px 28px;display:flex;flex-direction:column">
      {car_header('@carol.car wants to share their location', back=True)}
      <div style="flex:1;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:34px;text-align:center;padding:0 {40 if not portrait else 20}px 40px">
        {lead_pin("person", "C", scale=2.2)}
        <div style="font:400 26px/1.45 var(--car);color:{CAR_INK};max-width:640px">See where they are for this drive. You don't share yours unless you choose.</div>
        <div style="display:flex;gap:20px">{pill("Decline")}{pill("Accept", True)}</div></div></div>"""


CAR_SHOTS = [
    ("1-map", car_home), ("2-share", car_share), ("3-sharing-with", car_sharing_with),
    ("4-find", car_find), ("5-invite", car_invite), ("6-full-map", car_full_map),
]

# Phone-sized store screenshots: the car screens, captioned, inside a car-display frame.
# (Convoy is a car app; these show the car, not a phone app.)
PHONE_SHOTS = [
    ("1-map", "See your people on the road", car_home),
    ("2-share", "You pick who can see you", car_share),
    ("3-sharing-with", "Always know who sees you", car_sharing_with),
    ("4-find", "Find people by @name", car_find),
    ("5-invite", "Nobody sees you unless you share", car_invite),
]
# Real car screens from tools/car-screenshots.js, used instead of the drawn ones when present.
CAPTURED = ROOT.parent / "car-screenshots"
CAPTURED_NAME = {"1-map": "1-map", "2-share": "3-share", "3-sharing-with": "2-sharing-with", "4-find": "4-find", "5-invite": "5-invite"}


def car_screen(name, screen_fn, w, h):
    shot = CAPTURED / f"car-landscape-{CAPTURED_NAME.get(name, name)}.png"
    if shot.exists():
        data = base64.b64encode(shot.read_bytes()).decode()  # inline: set_content pages can't load file:// images
        return f'<img src="data:image/png;base64,{data}" style="display:block;width:{w}px;height:{h}px">'
    return screen_fn(w, h)


def phone_marketing(caption, screen_html, w, h):
    """A captioned store screenshot: brand background, caption, the car screen in a car-display bezel."""
    sw, sh = 1024, 768
    frame_w = w * 0.9
    scale = (frame_w - 16) / sw
    return f"""<div style="width:{w}px;height:{h}px;background:linear-gradient(160deg,#2B83F0,#1557B0);position:relative;overflow:hidden">
      <div style="position:absolute;left:{w*0.08}px;right:{w*0.08}px;top:{h*0.08}px;font:800 {w*0.075}px/1.18 var(--ui);color:#fff;text-align:center;letter-spacing:-.01em">{caption}</div>
      <div style="position:absolute;left:{(w-frame_w)/2}px;top:{h*0.27}px;width:{frame_w}px;height:{sh*scale+16}px;border-radius:{w*0.04}px;background:#0E1013;padding:8px;box-shadow:0 20px 60px rgba(0,0,0,.35)">
        <div style="width:{sw*scale}px;height:{sh*scale}px;border-radius:{w*0.03}px;overflow:hidden">
          <div style="width:{sw}px;height:{sh}px;transform-origin:0 0;transform:scale({scale})">{screen_html}</div></div></div>
      <div style="position:absolute;left:0;right:0;bottom:{h*0.07}px;text-align:center;font:600 {w*0.04}px/1.3 var(--ui);color:rgba(255,255,255,.85)">For cars with Google built-in</div></div>"""


# ---------------------------------------------------------------- feature graphic
def feature():
    sw, sh = 1024, 768
    scale = 0.46
    return f"""<div style="width:1024px;height:500px;background:linear-gradient(135deg,#2B83F0,#1557B0);position:relative;overflow:hidden">
      <div style="position:absolute;left:60px;top:104px;width:390px">
        <div style="display:flex;align-items:center;gap:20px"><div style="width:84px;height:84px;border-radius:22px;overflow:hidden;box-shadow:0 6px 18px rgba(0,0,0,.25)">{ICON}</div>
          <div style="font:800 64px/1 var(--ui);color:#fff;letter-spacing:-.02em">Convoy</div></div>
        <div style="font:700 32px/1.2 var(--ui);color:#fff;margin-top:28px">Your people, on the road.</div>
        <div style="font:500 19px/1.4 var(--ui);color:rgba(255,255,255,.85);margin-top:14px">On your car's screen. Shared only with people you pick.</div></div>
      <div style="position:absolute;right:44px;top:{(500 - sh*scale - 16)/2}px;width:{sw*scale+16}px;height:{sh*scale+16}px;border-radius:22px;background:#0E1013;padding:8px;box-shadow:0 18px 50px rgba(0,0,0,.4)">
        <div style="width:{sw*scale}px;height:{sh*scale}px;border-radius:14px;overflow:hidden">
          <div style="width:{sw}px;height:{sh}px;transform-origin:0 0;transform:scale({scale})">{car_screen('1-map', car_home, sw, sh)}</div></div></div></div>"""


# ---------------------------------------------------------------- render
def shoot(page, html, path, w, h, scale=1):
    page.set_viewport_size({"width": w, "height": h})
    page.set_content(HEAD + html + "</body></html>")
    page.wait_for_timeout(150)
    path.parent.mkdir(parents=True, exist_ok=True)
    page.screenshot(path=str(path), clip={"x": 0, "y": 0, "width": w, "height": h}, omit_background=False)


def main(which):
    with sync_playwright() as p:
        b = p.chromium.launch(executable_path="/usr/bin/google-chrome") if pathlib.Path("/usr/bin/google-chrome").exists() else p.chromium.launch()
        if which in ("car", "all"):
            pg = b.new_page(device_scale_factor=1)
            for d, (w, h) in [(OUT / "car-landscape-1024x768", (1024, 768)), (OUT / "car-portrait-800x1280", (800, 1280))]:
                tag = d.name.split("-")[1]
                for old in d.glob("*.png"):
                    old.unlink()
                for name, fn in CAR_SHOTS:
                    shoot(pg, fn(w, h), d / f"car-{tag}-{name}.png", w, h)
        if which in ("phone", "all"):
            for folder, (w, h), dsf in [("phone-1080x1920", (360, 640), 3), ("iphone-6.9in-1290x2796", (430, 932), 3)]:
                pg = b.new_page(device_scale_factor=dsf)
                for old in (OUT / folder).glob("*.png"):
                    old.unlink()
                for name, cap, fn in PHONE_SHOTS:
                    shoot(pg, phone_marketing(cap, car_screen(name, fn, 1024, 768), w, h), OUT / folder / f"{folder.split('-')[0]}-{name}.png", w, h)
        if which in ("feature", "all"):
            pg = b.new_page(device_scale_factor=2)
            shoot(pg, feature(), OUT / "feature-graphic" / "feature-graphic-2048x1000.png", 1024, 500)
        b.close()


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "all")

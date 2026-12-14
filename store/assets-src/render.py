"""Render Convoy store assets to PNG with Chromium (Playwright).

Pages are plain HTML built here; lib.js draws the generic map and design-system pins.
Usage: python3 render.py [car|phone|feature|all]
Needs: pip install playwright && playwright install chromium; fonts/PJS.ttf = Plus Jakarta Sans
(github.com/google/fonts, ofl/plusjakartasans); ImageMagick to strip alpha for Play.
"""
import pathlib
import sys

from playwright.sync_api import sync_playwright

ROOT = pathlib.Path(__file__).parent
OUT = ROOT / "out"
LIB = (ROOT / "lib.js").read_text()
FONT = (ROOT / "fonts" / "PJS.ttf").as_uri()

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


CAR_ROWS = lambda s=1.0: "".join([
    car_row(f'<div style="flex:none;width:{44*s}px;display:flex;justify-content:center">{svg_icon("people", int(34*s))}</div>',
            "Showing: Family", "3 people · 2 cars", chevron=True, scale=s),
    car_row(lead_pin("parked", scale=s), "Family SUV", "This car · Parked at Home", scale=s),
    car_row(lead_pin("moving", scale=s), "Sarah's Sedan", "Moving · 34 mph", scale=s),
    car_row(lead_pin("me", "M", scale=s), "Michael (you)", "At Home · 82% battery", scale=s),
    car_row(lead_pin("person", "S", scale=s), "Sarah", "Driving Sedan · 64% battery", scale=s),
    car_row(lead_pin("person", "A", scale=s), "Ava", "At School · 91% battery", scale=s),
])

CAR_PINS = """[
  {x:700,y:560,kind:'parked',label:'Family SUV',labelSize:15,size:46},
  {x:575,y:300,kind:'moving',label:"Sarah's Sedan",labelSize:15,size:46},
  {x:640,y:640,kind:'me',initial:'M',size:42},
  {x:870,y:470,kind:'person',initial:'A',label:'Ava',labelSize:15,size:42}]"""
CAR_PLACES = "[{x:700,y:590,r:95,name:'',size:15},{x:870,y:470,r:52,name:'',size:15}]"


def map_buttons(scale=1.0, right=24, top=24, bottom=24):
    b = lambda inner, size=64: f'<div style="width:{size*scale}px;height:{size*scale}px;border-radius:50%;background:{CAR_SURFACE};display:flex;align-items:center;justify-content:center;box-shadow:0 2px 8px rgba(0,0,0,.4);font:400 {32*scale}px/1 var(--car);color:{CAR_INK}">{inner}</div>'
    plus = f'<div style="width:{76*scale}px;height:{76*scale}px;border-radius:50%;background:#8AB4F8;display:flex;align-items:center;justify-content:center;box-shadow:0 2px 10px rgba(0,0,0,.45)"><svg width="{40*scale}" height="{40*scale}" viewBox="0 0 24 24"><path fill="#0B1F3A" d="M19.14,12.94c0.04,-0.3 0.06,-0.61 0.06,-0.94c0,-0.32 -0.02,-0.64 -0.07,-0.94l2.03,-1.58c0.18,-0.14 0.23,-0.41 0.12,-0.61l-1.92,-3.32c-0.12,-0.22 -0.37,-0.29 -0.59,-0.22l-2.39,0.96c-0.5,-0.38 -1.03,-0.7 -1.62,-0.94L14.4,2.81c-0.04,-0.24 -0.24,-0.41 -0.48,-0.41h-3.84c-0.24,0 -0.43,0.17 -0.47,0.41L9.25,5.35C8.66,5.59 8.12,5.92 7.63,6.29L5.24,5.33c-0.22,-0.08 -0.47,0 -0.59,0.22L2.74,8.87C2.62,9.08 2.66,9.34 2.86,9.48l2.03,1.58C4.84,11.36 4.8,11.69 4.8,12s0.02,0.64 0.07,0.94l-2.03,1.58c-0.18,0.14 -0.23,0.41 -0.12,0.61l1.92,3.32c0.12,0.22 0.37,0.29 0.59,0.22l2.39,-0.96c0.5,0.38 1.03,0.7 1.62,0.94l0.36,2.54c0.05,0.24 0.24,0.41 0.48,0.41h3.84c0.24,0 0.44,-0.17 0.47,-0.41l0.36,-2.54c0.59,-0.24 1.13,-0.56 1.62,-0.94l2.39,0.96c0.22,0.08 0.47,0 0.59,-0.22l1.92,-3.32c0.12,-0.22 0.07,-0.47 -0.12,-0.61L19.14,12.94zM12,15.6c-1.98,0 -3.6,-1.62 -3.6,-3.6s1.62,-3.6 3.6,-3.6s3.6,1.62 3.6,3.6S13.98,15.6 12,15.6z"/></svg></div>'
    return f"""<div style="position:absolute;right:{right}px;top:{top}px">{plus}</div>
      <div style="position:absolute;right:{right+6*scale}px;bottom:{bottom}px;display:flex;flex-direction:column;gap:{12*scale}px">{b('+')}{b('−')}{b('<svg width="%d" height="%d" viewBox="0 0 24 24"><path fill="#E8EAED" d="M12 8a4 4 0 1 0 0 8 4 4 0 0 0 0-8zm9 3h-2.1A7 7 0 0 0 13 5.1V3h-2v2.1A7 7 0 0 0 5.1 11H3v2h2.1A7 7 0 0 0 11 18.9V21h2v-2.1a7 7 0 0 0 5.9-5.9H21v-2z"/></svg>' % (30*scale, 30*scale))}</div>"""


def car_header(title, back=False, scale=1.0):
    lead = (f'<div style="width:{56*scale}px;height:{56*scale}px;border-radius:50%;background:#2A2E33;display:flex;align-items:center;justify-content:center">{svg_icon("back", int(30*scale))}</div>'
            if back else f'<div style="width:{40*scale}px;height:{40*scale}px;border-radius:{10*scale}px;overflow:hidden">{ICON}</div>')
    return f'<div style="display:flex;align-items:center;gap:{16*scale}px;padding:{20*scale}px {20*scale}px {14*scale}px"> {lead}<div style="font:500 {28*scale}px/1 var(--car);color:{CAR_INK}">{title}</div></div>'


def car_map_landscape():
    return f"""<div style="position:relative;width:1024px;height:768px;background:{CAR_BG}">
      <div id="map" style="position:absolute;inset:0"></div>
      <div style="position:absolute;left:20px;top:20px;bottom:20px;width:420px;background:{CAR_SURFACE};border-radius:24px;overflow:hidden;box-shadow:0 4px 16px rgba(0,0,0,.5)">
        {car_header('Convoy')}{CAR_ROWS()}</div>
      {map_buttons()}</div>
      <script>document.getElementById('map').innerHTML = mapSVG(1024, 768, {{dark:true, pins:{CAR_PINS}, places:{CAR_PLACES}, ox:-20, oy:-10, zoom:0.98}});</script>"""


def car_map_portrait():
    return f"""<div style="position:relative;width:800px;height:1280px;background:{CAR_BG}">
      <div id="map" style="position:absolute;left:0;top:0;width:800px;height:720px"></div>
      {map_buttons(scale=1.0, top=24, bottom=648)}
      <div style="position:absolute;left:20px;right:20px;bottom:20px;height:608px;background:{CAR_SURFACE};border-radius:24px;overflow:hidden;box-shadow:0 -2px 16px rgba(0,0,0,.5)">
        {car_header('Convoy')}{CAR_ROWS()}</div></div>
      <script>document.getElementById('map').innerHTML = mapSVG(800, 720, {{dark:true, pins:{CAR_PINS}, places:{CAR_PLACES}, ox:420, oy:160, zoom:1.05}});</script>"""


def car_menu(w, h):
    """This car's settings (the gear)."""
    def toggle(on):
        bg = "#8AB4F8" if on else "#5F6368"
        x = "right:4px" if on else "left:4px"
        return f'<div style="position:relative;width:64px;height:36px;border-radius:18px;background:{bg}"><div style="position:absolute;top:4px;{x};width:28px;height:28px;border-radius:50%;background:#fff"></div></div>'
    rows = [
        (svg_icon("people", 44), "Who can see this car", "Family, Hockey carpool", svg_icon('chev', 32)),
        (lead_pin("moving"), "Car color", "Green · everyone sees it", svg_icon('chev', 32)),
        ("", "Auto colors", "A different color for everyone, on this screen only", toggle(False)),
        ("", "Hide list", "More room for the map", toggle(False)),
        ("", "Remove car", "Selling it? Takes it off every map", svg_icon('chev', 32)),
    ]
    items = "".join(f"""<div style="display:flex;align-items:center;gap:24px;min-height:{96 if h < 1000 else 120}px;padding:8px 28px;border-bottom:1px solid #2A2E33">
        <div style="width:44px;display:flex;justify-content:center">{lead}</div><div style="flex:1"><div style="font:500 26px/1.25 var(--car);color:{CAR_INK}">{t}</div><div style="font:400 20px/1.35 var(--car);color:{CAR_MUTED};margin-top:4px">{sub}</div></div>
        {trail}</div>""" for lead, t, sub, trail in rows)
    return f"""<div style="width:{w}px;height:{h}px;background:{CAR_BG};padding:12px 28px">
      {car_header('This car', back=True)}
      <div style="display:flex;flex-direction:column">{items}</div></div>"""


def car_card(w, h):
    """Tap someone: the map stays, a card offers Directions and Message."""
    portrait = h > w
    card_w = (w - 40) if portrait else 440
    pos = f"left:20px;right:20px;bottom:20px" if portrait else "left:20px;top:20px"
    return f"""<div style="position:relative;width:{w}px;height:{h}px;background:{CAR_BG}">
      <div id="map" style="position:absolute;inset:0"></div>
      <div style="position:absolute;{pos};width:{card_w}px;background:{CAR_SURFACE};border-radius:24px;overflow:hidden;box-shadow:0 4px 16px rgba(0,0,0,.5);padding-bottom:20px">
        {car_header("Sarah's Sedan", back=True)}
        <div style="display:flex;align-items:center;gap:20px;padding:12px 28px 20px">{lead_pin("moving")}<div style="font:500 26px/1.25 var(--car);color:{CAR_INK}">Moving · 34 mph</div></div>
        <div style="margin:0 20px 14px;height:72px;border-radius:36px;background:#8AB4F8;display:flex;align-items:center;justify-content:center;font:500 24px var(--car);color:#0E1013">Directions</div>
        <div style="margin:0 20px;height:72px;border-radius:36px;background:#3C4043;display:flex;align-items:center;justify-content:center;font:500 24px var(--car);color:{CAR_INK}">Message</div>
      </div>
      {map_buttons(bottom=460 if portrait else 24)}</div>
      <script>document.getElementById('map').innerHTML = mapSVG({w}, {h}, {{dark:true, pins:{CAR_PINS}, places:{CAR_PLACES}, ox:{-140 if not portrait else 420}, oy:{40 if not portrait else 160}, zoom:{0.9 if not portrait else 1.05}}});</script>"""


def car_messages(w, h):
    """One-tap preset messages."""
    rows = [("To: Everyone in Family", "Tap to change")] + [(t, "") for t in [
        "Need a rest stop soon", "Need gas soon", "Let's stop for food", "Slow down, I'm falling behind", "All good here"]]
    items = "".join(f"""<div style="display:flex;flex-direction:column;justify-content:center;min-height:{88 if h < 1000 else 112}px;padding:4px 28px;border-bottom:1px solid #2A2E33">
        <div style="font:500 26px/1.25 var(--car);color:{CAR_INK}">{t}</div>{f'<div style="font:400 20px/1.35 var(--car);color:{CAR_MUTED};margin-top:4px">{sub}</div>' if sub else ''}</div>""" for t, sub in rows)
    return f"""<div style="width:{w}px;height:{h}px;background:{CAR_BG};padding:12px 28px">
      {car_header('Message', back=True)}
      <div style="display:flex;flex-direction:column">{items}</div></div>"""


def qr_svg(size):
    import random
    rnd = random.Random(7)
    n, cell = 25, size / 25
    rects = []
    def finder(x, y):
        return [(x, y, 7, '#1B1F24'), (x + 1, y + 1, 5, '#FFFFFF'), (x + 2, y + 2, 3, '#1B1F24')]
    for i in range(n):
        for j in range(n):
            if (i < 8 and j < 8) or (i < 8 and j >= n - 8) or (i >= n - 8 and j < 8):
                continue
            if rnd.random() < 0.48:
                rects.append((i, j, 1, '#1B1F24'))
    for f in [(0, 0), (0, n - 7), (n - 7, 0)]:
        rects += finder(*f)
    body = "".join(f'<rect x="{x*cell:.2f}" y="{y*cell:.2f}" width="{w*cell+0.3:.2f}" height="{w*cell+0.3:.2f}" fill="{c}"/>' for x, y, w, c in rects)
    return f'<svg width="{size}" height="{size}" viewBox="0 0 {size} {size}">{body}</svg>'


def car_qr(w, h):
    portrait = h > w
    qr = f'<div style="background:#fff;border-radius:24px;padding:24px;flex:none">{qr_svg(300 if not portrait else 380)}</div>'
    text = f"""<div style="display:flex;flex-direction:column;gap:26px;{'' if portrait else 'max-width:470px'}">
        <div><div style="font:500 28px/1.25 var(--car);color:{CAR_INK}">Scan with your phone camera</div><div style="font:400 21px/1.4 var(--car);color:{CAR_MUTED};margin-top:8px">Then check the convoys that should see Family SUV. Nothing changes until you save on your phone.</div></div>
        <div><div style="font:500 28px/1.25 var(--car);color:{CAR_INK}">Or open Convoy on your phone</div><div style="font:400 21px/1.4 var(--car);color:{CAR_MUTED};margin-top:8px">Tap Family SUV, then Who can see this car</div></div>
        <div style="font:400 20px/1.3 var(--car);color:{CAR_MUTED}">Code K7PQ-4XRM · works for 10 minutes</div></div>"""
    layout = "flex-direction:column;align-items:center;justify-content:center;gap:40px;text-align:left" if portrait else "align-items:center;gap:44px;justify-content:center"
    return f"""<div style="width:{w}px;height:{h}px;background:{CAR_BG};padding:12px 28px;display:flex;flex-direction:column">
      {car_header('Choose who can see this car', back=True)}<div style="flex:1;display:flex;{layout};padding:0 24px 24px">{qr}{text}</div></div>"""


# ---------------------------------------------------------------- phone (light, Plus Jakarta Sans)
INK, MUTED, LINE, BRAND = "#1B1F24", "#5F6368", "#DADCE0", "#1A73E8"


def status_bar(dark=False):
    c = "#fff" if dark else INK
    return f"""<div style="height:44px;display:flex;align-items:center;justify-content:space-between;padding:0 22px;font:600 15px/1 var(--ui);color:{c}">
      <span>9:41</span><span style="display:flex;gap:6px;align-items:center">
      <svg width="18" height="12" viewBox="0 0 18 12"><rect x="0" y="8" width="3" height="4" rx="1" fill="{c}"/><rect x="5" y="5" width="3" height="7" rx="1" fill="{c}"/><rect x="10" y="2" width="3" height="10" rx="1" fill="{c}"/><rect x="15" y="0" width="3" height="12" rx="1" fill="{c}"/></svg>
      <svg width="26" height="12" viewBox="0 0 26 12"><rect x=".5" y=".5" width="22" height="11" rx="3" fill="none" stroke="{c}"/><rect x="2" y="2" width="16" height="8" rx="2" fill="{c}"/><rect x="23.5" y="4" width="2" height="4" rx="1" fill="{c}"/></svg></span></div>"""


def p_avatar(kind, initial="", size=40):
    color = {"me": "#7B1FA2", "person": "#1A73E8", "moving": "#188038", "parked": "#F29900"}[kind]
    if kind in ("moving", "parked"):
        ink = INK if kind == "parked" else "#fff"
        inner = f'<svg width="{size*.56}" height="{size*.56}" viewBox="0 0 24 24"><path fill="{ink}" d="M18.9 6c-.2-.6-.7-1-1.4-1h-11c-.7 0-1.2.4-1.4 1L3 12v8c0 .6.4 1 1 1h1c.6 0 1-.4 1-1v-1h12v1c0 .6.4 1 1 1h1c.6 0 1-.4 1-1v-8l-2.1-6zM6.5 16a1.5 1.5 0 1 1 0-3 1.5 1.5 0 0 1 0 3zm11 0a1.5 1.5 0 1 1 0-3 1.5 1.5 0 0 1 0 3zM5 11l1.5-4.5h11L19 11H5z"/></svg>'
        r = f"{size*.3}px"
    else:
        inner = f'<span style="font:700 {size*.42}px/1 var(--ui);color:#fff">{initial}</span>'
        r = "50%"
    return f'<div style="flex:none;width:{size}px;height:{size}px;border-radius:{r};background:{color};display:flex;align-items:center;justify-content:center">{inner}</div>'


def p_row(av, title, sub, trailing=""):
    return f"""<div style="display:flex;align-items:center;gap:14px;padding:10px 20px">{av}
      <div style="flex:1;min-width:0"><div style="font:600 16px/1.3 var(--ui);color:{INK}">{title}</div><div style="font:400 13px/1.35 var(--ui);color:{MUTED}">{sub}</div></div>{trailing}</div>"""


PHONE_PINS = """[
  {x:560,y:380,kind:'parked',label:'Family SUV',size:36,labelSize:12},
  {x:430,y:250,kind:'moving',label:"Sarah's Sedan",size:36,labelSize:12},
  {x:505,y:430,kind:'me',initial:'M',size:34},
  {x:615,y:300,kind:'person',initial:'A',label:'Ava',size:34,labelSize:12}]"""
PHONE_PLACES = "[{x:545,y:400,r:70,name:''},{x:615,y:300,r:46,name:''}]"


def phone_map(h):
    return f"""<div style="position:relative;height:{h}px;background:#fff">
      <div id="map" style="position:absolute;inset:0"></div>
      <div style="position:absolute;left:0;right:0;top:0">{status_bar()}</div>
      <div style="position:absolute;left:16px;top:52px;display:flex;align-items:center;gap:6px;padding:10px 16px;border-radius:999px;background:#fff;box-shadow:0 2px 8px rgba(0,0,0,.15);font:700 16px/1 var(--ui);color:{INK}">Family <span style="color:{MUTED};font-size:12px">▼</span></div>
      <div style="position:absolute;right:16px;top:52px;width:44px;height:44px;border-radius:50%;background:#fff;box-shadow:0 2px 8px rgba(0,0,0,.15);display:flex;align-items:center;justify-content:center"><svg width="22" height="22" viewBox="0 0 24 24"><path fill="{INK}" d="M12 8a4 4 0 1 0 0 8 4 4 0 0 0 0-8zm9 3h-2.1A7 7 0 0 0 13 5.1V3h-2v2.1A7 7 0 0 0 5.1 11H3v2h2.1A7 7 0 0 0 11 18.9V21h2v-2.1a7 7 0 0 0 5.9-5.9H21v-2z"/></svg></div>
      <div style="position:absolute;left:0;right:0;bottom:0;height:{int(h*0.43)}px;background:#fff;border-radius:22px 22px 0 0;box-shadow:0 -4px 16px rgba(0,0,0,.12);padding-top:8px">
        <div style="width:40px;height:4px;border-radius:2px;background:{LINE};margin:0 auto 10px"></div>
        <div style="font:700 13px/1 var(--ui);color:{MUTED};padding:4px 20px 6px;letter-spacing:.02em">FAMILY · 3 PEOPLE · 2 CARS</div>
        {p_row(p_avatar('parked'), 'Family SUV', 'Parked at Home · 2 min ago')}
        {p_row(p_avatar('moving'), "Sarah's Sedan", 'Moving · 34 mph')}
        {p_row(p_avatar('person','A'), 'Ava', 'At School · 91% battery')}
        {p_row(p_avatar('me','M'), 'You', 'Sharing with Family')}
      </div>
      <div style="position:absolute;right:18px;bottom:{int(h*0.43)+16}px;width:58px;height:58px;border-radius:18px;background:{BRAND};display:flex;align-items:center;justify-content:center;box-shadow:0 4px 12px rgba(26,115,232,.45)"><svg width="30" height="30" viewBox="0 0 24 24"><path fill="#fff" d="M19 13h-6v6h-2v-6H5v-2h6V5h2v6h6v2z"/></svg></div>
    </div>
    <script>document.getElementById('map').innerHTML = mapSVG(360, {h}, {{pins:{PHONE_PINS}, places:{PHONE_PLACES}, ox:330, oy:120, zoom:1.45}});</script>"""


def check_row(name, sub, checked):
    box = (f'<div style="width:24px;height:24px;border-radius:6px;background:{BRAND};display:flex;align-items:center;justify-content:center"><svg width="18" height="18" viewBox="0 0 24 24"><path fill="#fff" d="M9 16.2 4.8 12l-1.4 1.4L9 19 21 7l-1.4-1.4z"/></svg></div>'
           if checked else f'<div style="width:24px;height:24px;border-radius:6px;border:2px solid {MUTED}"></div>')
    return f'<div style="display:flex;align-items:center;gap:16px;padding:12px 24px;border-bottom:1px solid {LINE}">{box}<div><div style="font:600 17px/1.35 var(--ui);color:{INK}">{name}</div><div style="font:400 13px/1.35 var(--ui);color:{MUTED}">{sub}</div></div></div>'


def phone_pick(h):
    return f"""<div style="height:{h}px;background:#fff;display:flex;flex-direction:column">{status_bar()}
      <div style="padding:16px 24px 8px">
        <div style="width:60px;height:60px;border-radius:50%;background:#FEF3DC;display:flex;align-items:center;justify-content:center"><svg width="32" height="32" viewBox="0 0 24 24"><path fill="#B06000" d="M18.9 6c-.2-.6-.7-1-1.4-1h-11c-.7 0-1.2.4-1.4 1L3 12v8c0 .6.4 1 1 1h1c.6 0 1-.4 1-1v-1h12v1c0 .6.4 1 1 1h1c.6 0 1-.4 1-1v-8l-2.1-6zM6.5 16a1.5 1.5 0 1 1 0-3 1.5 1.5 0 0 1 0 3zm11 0a1.5 1.5 0 1 1 0-3 1.5 1.5 0 0 1 0 3zM5 11l1.5-4.5h11L19 11H5z"/></svg></div>
        <div style="font:700 24px/1.25 var(--ui);color:{INK};margin-top:14px">Who can see Family SUV?</div>
        <div style="font:400 15px/1.45 var(--ui);color:{MUTED};margin-top:8px">Everyone in a checked convoy sees where this car is and whether it's driving.</div>
        <div style="font:600 13px/1 var(--ui);color:{MUTED};margin-top:20px">Your convoys</div></div>
      {check_row('Family','4 people · 1 other car',True)}{check_row('Hockey carpool','5 people · 2 other cars',True)}{check_row('Work','9 people',False)}
      <div style="padding:16px 24px;font:600 15px/1 var(--ui);color:{BRAND}">+ Start a new convoy</div>
      <div style="flex:1"></div>
      <div style="padding:14px 24px 28px;border-top:1px solid {LINE}"><div style="font:400 13px/1.4 var(--ui);color:{MUTED};margin-bottom:12px">Only you can change who sees this car.</div>
        <div style="height:50px;border-radius:999px;background:{BRAND};color:#fff;font:600 16px/50px var(--ui);text-align:center">Save</div></div></div>"""


def phone_added(h):
    return f"""<div style="height:{h}px;background:#fff;display:flex;flex-direction:column">{status_bar()}
      <div style="flex:1;display:flex;flex-direction:column;justify-content:center;align-items:center;padding:0 32px;text-align:center">
        <div style="width:96px;height:96px;border-radius:50%;background:#E6F4EA;display:flex;align-items:center;justify-content:center"><svg width="48" height="48" viewBox="0 0 24 24"><path fill="#188038" d="M18.9 6c-.2-.6-.7-1-1.4-1h-11c-.7 0-1.2.4-1.4 1L3 12v8c0 .6.4 1 1 1h1c.6 0 1-.4 1-1v-1h12v1c0 .6.4 1 1 1h1c.6 0 1-.4 1-1v-8l-2.1-6zM6.5 16a1.5 1.5 0 1 1 0-3 1.5 1.5 0 0 1 0 3zm11 0a1.5 1.5 0 1 1 0-3 1.5 1.5 0 0 1 0 3zM5 11l1.5-4.5h11L19 11H5z"/></svg></div>
        <div style="font:700 26px/1.25 var(--ui);color:{INK};margin-top:22px">Family SUV is on your map</div>
        <div style="font:400 16px/1.5 var(--ui);color:{MUTED};margin-top:10px">Family can see it now. To change who sees it, tap the car in your list.</div></div>
      <div style="padding:0 24px 32px;display:flex;flex-direction:column;gap:10px">
        <div style="height:50px;border-radius:999px;background:{BRAND};color:#fff;font:600 16px/50px var(--ui);text-align:center">See the map</div>
        <div style="height:44px;color:{BRAND};font:600 15px/44px var(--ui);text-align:center">Share my location too</div></div></div>"""


def activity_row(av, text, when):
    return f'<div style="display:flex;align-items:center;gap:14px;padding:12px 20px;border-bottom:1px solid #F1F3F4">{av}<div style="flex:1"><div style="font:500 15px/1.4 var(--ui);color:{INK}">{text}</div><div style="font:400 13px/1.3 var(--ui);color:{MUTED}">{when}</div></div></div>'


def phone_activity(h):
    place = lambda: '<div style="flex:none;width:40px;height:40px;border-radius:50%;background:#EEEAFE;display:flex;align-items:center;justify-content:center"><svg width="22" height="22" viewBox="0 0 24 24"><path fill="#5B45D6" d="M12 2a7 7 0 0 0-7 7c0 5.3 7 13 7 13s7-7.7 7-13a7 7 0 0 0-7-7zm0 9.5A2.5 2.5 0 1 1 12 6.5a2.5 2.5 0 0 1 0 5z"/></svg></div>'
    notif = f"""<div style="margin:6px 14px 12px;padding:14px 16px;border-radius:18px;background:#F1F3F4;display:flex;gap:12px;align-items:center">
        <div style="width:36px;height:36px;border-radius:9px;overflow:hidden;flex:none">{ICON}</div>
        <div><div style="font:700 14px/1.3 var(--ui);color:{INK}">Convoy · now</div><div style="font:400 14px/1.35 var(--ui);color:{INK}">Ava arrived at School</div></div></div>"""
    return f"""<div style="height:{h}px;background:#fff">{status_bar()}{notif}
      <div style="font:700 24px/1.2 var(--ui);color:{INK};padding:6px 20px 4px">Activity</div>
      <div style="font:400 14px/1.4 var(--ui);color:{MUTED};padding:0 20px 10px">Family · today</div>
      {activity_row(p_avatar('person','A'), 'Ava arrived at School', '8:02 AM')}
      {activity_row(p_avatar('moving'), 'Sedan left Home', '7:46 AM')}
      {activity_row(p_avatar('person','S'), 'Sarah left Home', '7:45 AM')}
      {activity_row(p_avatar('parked'), 'Family SUV arrived at Home', 'Yesterday, 6:12 PM')}
      {activity_row(p_avatar('me','M'), 'You arrived at Home', 'Yesterday, 6:12 PM')}
      <div style="display:flex;align-items:center;gap:12px;padding:16px 20px">{place()}<div style="font:600 15px/1.3 var(--ui);color:#5B45D6">Places: Home, School, Work</div></div></div>"""


def phone_consent(h):
    item = lambda t, s: f'<div style="display:flex;gap:14px;padding:10px 0"><div style="width:8px;height:8px;border-radius:50%;background:{BRAND};margin-top:8px;flex:none"></div><div><div style="font:600 16px/1.35 var(--ui);color:{INK}">{t}</div><div style="font:400 14px/1.4 var(--ui);color:{MUTED}">{s}</div></div></div>'
    return f"""<div style="height:{h}px;background:#fff;display:flex;flex-direction:column">{status_bar()}
      <div style="padding:20px 24px 0">
        <div style="display:flex">{p_avatar('me','M',52)}<div style="margin-left:-12px;border:3px solid #fff;border-radius:50%">{p_avatar('person','S',52)}</div><div style="margin-left:-12px;border:3px solid #fff;border-radius:50%">{p_avatar('person','A',52)}</div></div>
        <div style="font:700 24px/1.25 var(--ui);color:{INK};margin-top:18px">Share your location with Family?</div>
        <div style="font:400 15px/1.45 var(--ui);color:{MUTED};margin-top:8px">4 people will see where you are. Nobody else.</div>
        <div style="margin-top:16px">{item('Where you are now','No trail of where you have been')}{item('Battery level','So they know before your phone dies')}{item('Arrivals and departures','At places like Home and School')}</div></div>
      <div style="flex:1"></div>
      <div style="padding:0 24px 30px;display:flex;flex-direction:column;gap:10px">
        <div style="font:400 13px/1.4 var(--ui);color:{MUTED};text-align:center;margin-bottom:4px">Turn it off for any convoy, any time.</div>
        <div style="height:50px;border-radius:999px;background:{BRAND};color:#fff;font:600 16px/50px var(--ui);text-align:center">Share my location</div>
        <div style="height:44px;color:{BRAND};font:600 15px/44px var(--ui);text-align:center">Not now</div></div></div>"""


PHONE_SHOTS = [
    ("1-map", "Everyone you love, live on one map", phone_map),
    ("2-who-can-see", "You decide who sees every car", phone_pick),
    ("3-add-car", "Add your car with one quick scan", phone_added),
    ("4-alerts", "Know the moment they arrive", phone_activity),
    ("5-privacy", "Private by design. Share only when you choose", phone_consent),
]


def phone_marketing(caption, screen_fn, w, h):
    """A captioned store screenshot: brand background, caption, the app screen in a generic rounded device."""
    dev_w = int(w * 0.80)
    dev_h = int(h * 0.86)  # runs past the bottom edge on purpose; nothing important sits that low
    screen_h = dev_h - 20
    return f"""<div style="width:{w}px;height:{h}px;background:linear-gradient(160deg,#2B83F0,#1557B0);position:relative;overflow:hidden">
      <div style="position:absolute;left:{w*0.08}px;right:{w*0.08}px;top:{h*0.04}px;font:800 {w*0.07}px/1.18 var(--ui);color:#fff;text-align:center;letter-spacing:-.01em">{caption}</div>
      <div style="position:absolute;left:{(w-dev_w)/2}px;top:{h*0.175}px;width:{dev_w}px;height:{dev_h}px;border-radius:{w*0.1}px;background:#0E1013;padding:10px;box-shadow:0 20px 60px rgba(0,0,0,.35)">
        <div style="width:100%;height:100%;border-radius:{w*0.085}px;overflow:hidden;background:#fff">
          <div style="width:360px;transform-origin:0 0;transform:scale({(dev_w-20)/360})">{screen_fn(int(screen_h/((dev_w-20)/360)))}</div></div></div></div>"""


# ---------------------------------------------------------------- feature graphic
def feature():
    car_w, car_h = 440, 290
    return f"""<div style="width:1024px;height:500px;background:linear-gradient(135deg,#2B83F0,#1557B0);position:relative;overflow:hidden">
      <div style="position:absolute;left:64px;top:118px;width:450px">
        <div style="display:flex;align-items:center;gap:20px"><div style="width:84px;height:84px;border-radius:22px;overflow:hidden;box-shadow:0 6px 18px rgba(0,0,0,.25)">{ICON}</div>
          <div style="font:800 64px/1 var(--ui);color:#fff;letter-spacing:-.02em">Convoy</div></div>
        <div style="font:700 34px/1.2 var(--ui);color:#fff;margin-top:30px">Your family and your cars, live on one map</div>
        <div style="font:500 19px/1.4 var(--ui);color:rgba(255,255,255,.85);margin-top:14px">Right on your car's screen. Message your convoy in one tap.</div></div>
      <div style="position:absolute;right:40px;top:56px;width:{car_w}px;height:{car_h}px;border-radius:20px;background:#0E1013;padding:8px;box-shadow:0 18px 50px rgba(0,0,0,.4)">
        <div style="position:relative;width:100%;height:100%;border-radius:14px;overflow:hidden">
          <div id="fmap" style="position:absolute;inset:0"></div>
          <div style="position:absolute;left:10px;top:10px;bottom:10px;width:170px;background:#1E2125;border-radius:12px;padding:10px 0">
            {"".join(f'<div style="display:flex;align-items:center;gap:8px;padding:8px 10px"><div style="width:18px;height:18px;border-radius:{r};background:{c}"></div><div><div style="font:500 11px/1.2 var(--car);color:#E8EAED">{t}</div><div style="font:400 9px/1.3 var(--car);color:#9AA0A6">{s}</div></div></div>' for c, r, t, s in [('#F29900','5px','Family SUV','Parked at Home'),('#188038','5px',"Sarah's Sedan",'Moving · 34 mph'),('#7B1FA2','50%','Michael','At Home'),('#1A73E8','50%','Ava','At School')])}
          </div></div></div>
      <div style="position:absolute;left:884px;top:222px;width:120px;height:236px;border-radius:22px;background:#0E1013;padding:5px;box-shadow:0 14px 40px rgba(0,0,0,.45)">
        <div style="position:relative;width:100%;height:100%;border-radius:18px;overflow:hidden;background:#fff"><div id="pmap" style="position:absolute;inset:0"></div>
          <div style="position:absolute;left:0;right:0;bottom:0;height:86px;background:#fff;border-radius:12px 12px 0 0;padding:10px 8px">
            {"".join(f'<div style="display:flex;align-items:center;gap:6px;padding:3px 0"><div style="width:13px;height:13px;border-radius:{r};background:{c}"></div><div style="font:600 8.5px/1.2 var(--ui);color:#1B1F24">{t}</div></div>' for c, r, t in [('#F29900','4px','Family SUV'),('#188038','4px',"Sarah's Sedan"),('#1A73E8','50%','Ava')])}
          </div></div></div></div>
      <script>
        document.getElementById('fmap').innerHTML = mapSVG(424, 274, {{dark:true, ox:228, oy:261, zoom:1.5, pins:[{{x:700,y:560,kind:'parked',size:26}},{{x:575,y:300,kind:'moving',size:26}},{{x:640,y:640,kind:'me',initial:'M',size:22}},{{x:700,y:420,kind:'person',initial:'A',size:22}}], places:[{{x:700,y:590,r:70,name:''}}]}});
        document.getElementById('pmap').innerHTML = mapSVG(110, 226, {{ox:470, oy:220, zoom:3.2, pins:[{{x:560,y:380,kind:'parked',size:18}},{{x:505,y:430,kind:'me',initial:'M',size:16}},{{x:520,y:300,kind:'moving',size:18}}]}});
      </script>"""


# ---------------------------------------------------------------- render
def shoot(page, html, path, w, h, scale=1):
    page.set_viewport_size({"width": w, "height": h})
    page.set_content(HEAD + html + "</body></html>")
    page.wait_for_timeout(150)
    path.parent.mkdir(parents=True, exist_ok=True)
    page.screenshot(path=str(path), clip={"x": 0, "y": 0, "width": w, "height": h}, omit_background=False)


def main(which):
    with sync_playwright() as p:
        b = p.chromium.launch()
        if which in ("car", "all"):
            pg = b.new_page(device_scale_factor=1)
            for d, (w, h), mapfn in [(OUT / "car-landscape-1024x768", (1024, 768), car_map_landscape),
                                     (OUT / "car-portrait-800x1280", (800, 1280), car_map_portrait)]:
                tag = d.name.split("-")[1]
                shoot(pg, mapfn(), d / f"car-{tag}-1-map.png", w, h)
                shoot(pg, car_card(w, h), d / f"car-{tag}-2-directions-message.png", w, h)
                shoot(pg, car_messages(w, h), d / f"car-{tag}-3-preset-messages.png", w, h)
                shoot(pg, car_menu(w, h), d / f"car-{tag}-4-settings.png", w, h)
                shoot(pg, car_qr(w, h), d / f"car-{tag}-5-add-car.png", w, h)
        if which in ("phone", "all"):
            for folder, (w, h), dsf in [("phone-1080x1920", (360, 640), 3), ("iphone-6.9in-1290x2796", (430, 932), 3)]:
                pg = b.new_page(device_scale_factor=dsf)
                for name, cap, fn in PHONE_SHOTS:
                    shoot(pg, phone_marketing(cap, fn, w, h), OUT / folder / f"{folder.split('-')[0]}-{name}.png", w, h)
        if which in ("feature", "all"):
            pg = b.new_page(device_scale_factor=2)
            shoot(pg, feature(), OUT / "feature-graphic" / "feature-graphic-2048x1000.png", 1024, 500)
        b.close()


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "all")

// Shared drawing helpers for Convoy store assets: a generic street map and design-system pins.
// Everything is invented geometry; no real map data or provider styling.

const TOKENS = {
  brand: '#1A73E8', brandDark: '#8AB4F8',
  me: '#7B1FA2', person: '#1A73E8', moving: '#188038', parked: '#F29900', place: '#7B61FF',
};

const CAR_PATH = 'M18.9 6c-.2-.6-.7-1-1.4-1h-11c-.7 0-1.2.4-1.4 1L3 12v8c0 .6.4 1 1 1h1c.6 0 1-.4 1-1v-1h12v1c0 .6.4 1 1 1h1c.6 0 1-.4 1-1v-8l-2.1-6zM6.5 16a1.5 1.5 0 1 1 0-3 1.5 1.5 0 0 1 0 3zm11 0a1.5 1.5 0 1 1 0-3 1.5 1.5 0 0 1 0 3zM5 11l1.5-4.5h11L19 11H5z';

// Map in a w×h box. Coordinates below are in a 1000×1000 space, scaled to fit (cover).
function mapSVG(w, h, { dark = false, pins = [], places = [], ox = 0, oy = 0, zoom = 1 } = {}) {
  const c = dark
    ? { land: '#1E2227', block: '#23282E', park: '#1F3A2B', water: '#17324D', minor: '#2E343B', major: '#454C55', majorEdge: '#1A1D21', label: '#8A9199' }
    : { land: '#EEF0F3', block: '#E3E6EA', park: '#CFEAD6', water: '#B9DAF5', minor: '#FFFFFF', major: '#FFFFFF', majorEdge: '#D3D8DE', label: '#6B7280' };
  const s = Math.max(w, h) / 1000 * zoom;
  const tx = (x) => (x - ox) * s, ty = (y) => (y - oy) * s;
  const P = (pts) => pts.map(([x, y], i) => `${i ? 'L' : 'M'}${tx(x).toFixed(1)} ${ty(y).toFixed(1)}`).join(' ');
  let out = `<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}" viewBox="0 0 ${w} ${h}"><rect width="${w}" height="${h}" fill="${c.land}"/>`;
  // city blocks
  for (let gx = -40; gx < 1100; gx += 92) for (let gy = -40; gy < 1100; gy += 84) {
    const jx = ((gx * 7 + gy * 3) % 17), jy = ((gx * 5 + gy * 11) % 13);
    out += `<rect x="${tx(gx + 10 + jx * 0.3)}" y="${ty(gy + 10 + jy * 0.3)}" width="${70 * s}" height="${62 * s}" rx="${4 * s}" fill="${c.block}"/>`;
  }
  // water and parks
  out += `<path d="${P([[640, -20], [700, 120], [690, 260], [760, 360], [900, 400], [1040, 380], [1040, -20]])} Z" fill="${c.water}"/>`;
  out += `<rect x="${tx(120)}" y="${ty(500)}" width="${200 * s}" height="${150 * s}" rx="${18 * s}" fill="${c.park}"/>`;
  out += `<rect x="${tx(560)}" y="${ty(720)}" width="${150 * s}" height="${120 * s}" rx="${18 * s}" fill="${c.park}"/>`;
  // minor streets
  const minor = [[[0, 170], [640, 170]], [[0, 330], [700, 330]], [[0, 690], [1000, 690]], [[0, 860], [1000, 860]], [[180, 0], [180, 1000]], [[360, 0], [360, 1000]], [[820, 400], [820, 1000]], [[920, 400], [920, 1000]]];
  for (const m of minor) out += `<path d="${P(m)}" stroke="${c.minor}" stroke-width="${9 * s}" fill="none" stroke-linecap="round"/>`;
  // major roads (edge + fill)
  const major = [[[0, 520], [300, 500], [560, 470], [740, 440], [1000, 470]], [[520, 1000], [540, 760], [560, 470], [600, 260], [620, 0]], [[0, 960], [260, 900], [520, 760], [800, 600], [1000, 560]]];
  for (const m of major) out += `<path d="${P(m)}" stroke="${c.majorEdge}" stroke-width="${26 * s}" fill="none" stroke-linecap="round" stroke-linejoin="round"/>`;
  for (const m of major) out += `<path d="${P(m)}" stroke="${c.major}" stroke-width="${20 * s}" fill="none" stroke-linecap="round" stroke-linejoin="round"/>`;
  // saved places (geofence rings)
  for (const pl of places) {
    out += `<circle cx="${tx(pl.x)}" cy="${ty(pl.y)}" r="${pl.r * s}" fill="${TOKENS.place}" fill-opacity="0.12" stroke="${TOKENS.place}" stroke-width="2"/>`;
  }
  out += '</svg>';
  // pins are HTML so they can use the UI font
  const pinHTML = pins.map((p) => pinEl(tx(p.x), ty(p.y), p, dark)).join('');
  const placeHTML = places.map((pl) => `<div style="position:absolute;left:${tx(pl.x)}px;top:${ty(pl.y) + pl.r * s + 6}px;transform:translateX(-50%);font:600 ${pl.size || 13}px/1 var(--ui);color:${dark ? '#C9B8FF' : '#5B45D6'};white-space:nowrap">${pl.name}</div>`).join('');
  return `<div style="position:absolute;inset:0;overflow:hidden">${out}${placeHTML}${pinHTML}</div>`;
}

function pinEl(x, y, p, dark) {
  const size = p.size || 44;
  const color = TOKENS[p.kind];
  const ink = p.kind === 'parked' ? '#1B1F24' : '#FFFFFF';
  const isCar = p.kind === 'moving' || p.kind === 'parked';
  const inner = isCar
    ? `<svg width="${size * 0.55}" height="${size * 0.55}" viewBox="0 0 24 24"><path fill="${ink}" d="${CAR_PATH}"/></svg>`
    : `<span style="font:700 ${size * 0.42}px/1 var(--ui);color:${ink}">${p.initial}</span>`;
  const shape = isCar ? `border-radius:${size * 0.3}px` : 'border-radius:50%';
  const label = p.label
    ? `<div style="position:absolute;left:50%;top:${size + 6}px;transform:translateX(-50%);white-space:nowrap;font:600 ${p.labelSize || 13}px/1.2 var(--ui);padding:4px 8px;border-radius:999px;background:${dark ? 'rgba(18,20,23,.88)' : 'rgba(255,255,255,.95)'};color:${dark ? '#E8EAED' : '#1B1F24'};box-shadow:0 1px 3px rgba(0,0,0,.25)">${p.label}</div>`
    : '';
  return `<div style="position:absolute;left:${x - size / 2}px;top:${y - size / 2}px;width:${size}px;height:${size}px">
    <div style="width:${size}px;height:${size}px;${shape};background:${color};border:3px solid #FFFFFF;box-sizing:border-box;display:flex;align-items:center;justify-content:center;box-shadow:0 2px 6px rgba(0,0,0,.3)">${inner}</div>${label}</div>`;
}

if (typeof module !== 'undefined') module.exports = { mapSVG, TOKENS, CAR_PATH };

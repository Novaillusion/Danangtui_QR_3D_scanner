// Detection worker: finds QR codes (jsQR) and trigger pictures (imagetarget.js) in camera frames,
// off the main thread so rendering never waits.
importScripts('https://cdn.jsdelivr.net/npm/jsqr@1.4.0/dist/jsQR.js', 'imagetarget.js?v=5');

let targets = [];   // prepared trigger pictures: { id, aspect, n, x, y, desc }

onmessage = (e) => {
  const m = e.data;

  if (m.type === 'targets') {
    targets = [];
    for (const t of m.list) {
      try { targets.push({ id: t.id, ...ImageTarget.prepareTarget(new Float32Array(t.gray), t.w, t.h) }); }
      catch (err) { /* skip a picture that can't be prepared */ }
    }
    return;   // no reply: replies are reserved for detect requests
  }

  // detect request: full frame as grey bytes (1 per pixel); qrRect = where to look for a QR code (null = don't);
  // image = look for pictures
  const { buf, w, h, qrRect, image } = m;
  const grey = new Uint8Array(buf);

  if (qrRect) {
    // jsQR wants RGBA: expand just the search area
    const cw = qrRect.w, ch = qrRect.h, data = new Uint8ClampedArray(cw * ch * 4);
    for (let y = 0; y < ch; y++) {
      let i = (qrRect.y + y) * w + qrRect.x, o = y * cw * 4;
      for (let x = 0; x < cw; x++, i++, o += 4) { const v = grey[i]; data[o] = data[o + 1] = data[o + 2] = v; data[o + 3] = 255; }
    }
    const code = jsQR(data, cw, ch, { inversionAttempts: 'dontInvert' });
    if (code) {
      const L = code.location;
      postMessage({ found: true, kind: 'qr', text: code.data,
        pts: [L.topLeftCorner, L.topRightCorner, L.bottomRightCorner, L.bottomLeftCorner].map((p) => [p.x + qrRect.x, p.y + qrRect.y]) });
      return;
    }
  }

  if (image && targets.length) {
    const gray = new Float32Array(grey);
    const F = ImageTarget.frameFeatures(gray, w, h);
    let best = null;
    for (const t of targets) {
      const r = ImageTarget.findTarget(F, t, { w, h });
      if (r && (!best || r.inliers > best.inliers)) best = { ...r, id: t.id };
    }
    if (best) { postMessage({ found: true, kind: 'image', id: best.id, pts: best.corners }); return; }
  }

  postMessage({ found: false });
};

// Detection worker: finds QR codes (jsQR) and trigger pictures (imagetarget.js) in camera frames,
// off the main thread so rendering never waits.
importScripts('https://cdn.jsdelivr.net/npm/jsqr@1.4.0/dist/jsQR.js', 'imagetarget.js');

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

  // detect request: full frame RGBA; qrRect = where to look for a QR code (null = don't); image = look for pictures
  const { buf, w, h, qrRect, image } = m;
  const rgba = new Uint8ClampedArray(buf);

  if (qrRect) {
    let data = rgba, cw = w, ch = h;
    if (qrRect.x || qrRect.y || qrRect.w !== w || qrRect.h !== h) {
      cw = qrRect.w; ch = qrRect.h;
      data = new Uint8ClampedArray(cw * ch * 4);
      for (let y = 0; y < ch; y++)
        data.set(rgba.subarray(((qrRect.y + y) * w + qrRect.x) * 4, ((qrRect.y + y) * w + qrRect.x + cw) * 4), y * cw * 4);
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
    const gray = ImageTarget.rgbaToGray(rgba, w, h);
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

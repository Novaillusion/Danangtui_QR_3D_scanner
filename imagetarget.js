// Image-target recognition for the AR viewer (runs in the detection worker).
// Finds a known picture (poster, painting, photo) in a camera frame:
//   1. FAST corners + intensity-centroid orientation + rotated BRIEF descriptors (ORB-style)
//   2. Hamming matching with a ratio test
//   3. RANSAC homography from the picture's plane to the frame
// The picture is prepared at several scales so it can be found near or far.
// Plane coordinates: picture width = 1, x right, y down, centred: x ∈ [-0.5, 0.5], y ∈ [-a/2, a/2], a = h / w.
(function (root) {
  'use strict';

  // ---------- image helpers ----------
  function rgbaToGray(rgba, w, h) {
    const g = new Float32Array(w * h);
    for (let i = 0, j = 0; i < g.length; i++, j += 4) g[i] = (rgba[j] * 77 + rgba[j + 1] * 150 + rgba[j + 2] * 29) / 256;
    return g;
  }

  // Area-average downscale by factor s (0 < s <= 1).
  function resize(src, w, h, s) {
    const nw = Math.max(1, Math.round(w * s)), nh = Math.max(1, Math.round(h * s));
    if (nw === w && nh === h) return { data: src, w, h };
    const out = new Float32Array(nw * nh);
    const sx = w / nw, sy = h / nh;
    for (let y = 0; y < nh; y++) {
      const y0 = y * sy, y1 = y0 + sy;
      for (let x = 0; x < nw; x++) {
        const x0 = x * sx, x1 = x0 + sx;
        let sum = 0, cnt = 0;
        for (let yy = Math.floor(y0); yy < Math.min(h, Math.ceil(y1)); yy++)
          for (let xx = Math.floor(x0); xx < Math.min(w, Math.ceil(x1)); xx++) { sum += src[yy * w + xx]; cnt++; }
        out[y * nw + x] = cnt ? sum / cnt : 0;
      }
    }
    return { data: out, w: nw, h: nh };
  }

  // Separable box blur, radius r, applied twice (≈ Gaussian). Row-major passes with clamped edges.
  function blur(src, w, h, r) {
    const k = 1 / (2 * r + 1), b = new Float32Array(w * h), acc = new Float32Array(w);
    let a = src;
    for (let pass = 0; pass < 2; pass++) {
      for (let y = 0; y < h; y++) {
        const row = y * w; let s = 0;
        for (let x = -r; x <= r; x++) s += a[row + (x < 0 ? 0 : x > w - 1 ? w - 1 : x)];
        for (let x = 0; x < w; x++) {
          b[row + x] = s * k;
          const xa = x + r + 1, xr = x - r;
          s += a[row + (xa > w - 1 ? w - 1 : xa)] - a[row + (xr < 0 ? 0 : xr)];
        }
      }
      const c = new Float32Array(w * h);
      acc.fill(0);
      for (let y = -r; y <= r; y++) { const rr = (y < 0 ? 0 : y > h - 1 ? h - 1 : y) * w; for (let x = 0; x < w; x++) acc[x] += b[rr + x]; }
      for (let y = 0; y < h; y++) {
        const row = y * w, ya = y + r + 1, yr = y - r;
        const ra = (ya > h - 1 ? h - 1 : ya) * w, rr = (yr < 0 ? 0 : yr) * w;
        for (let x = 0; x < w; x++) { c[row + x] = acc[x] * k; acc[x] += b[ra + x] - b[rr + x]; }
      }
      a = c;
    }
    return a;
  }

  // ---------- FAST-9 corners ----------
  const CIRCLE = [[0, -3], [1, -3], [2, -2], [3, -1], [3, 0], [3, 1], [2, 2], [1, 3],
    [0, 3], [-1, 3], [-2, 2], [-3, 1], [-3, 0], [-3, -1], [-2, -2], [-1, -3]];

  function fastCorners(g, w, h, t, border) {
    const offs = CIRCLE.map(([dx, dy]) => dy * w + dx);
    const score = new Float32Array(w * h);
    const cand = [];
    for (let y = border; y < h - border; y++) {
      for (let x = border; x < w - border; x++) {
        const i = y * w + x, p = g[i], hi = p + t, lo = p - t;
        // quick test on the 4 compass points: a 9-arc needs at least 2 of them
        const c0 = g[i + offs[0]], c4 = g[i + offs[4]], c8 = g[i + offs[8]], c12 = g[i + offs[12]];
        const nb = (c0 > hi) + (c4 > hi) + (c8 > hi) + (c12 > hi);
        const nd = (c0 < lo) + (c4 < lo) + (c8 < lo) + (c12 < lo);
        if (nb < 2 && nd < 2) continue;
        let mb = 0, md = 0, s = 0;
        for (let k = 0; k < 16; k++) {
          const v = g[i + offs[k]];
          if (v > hi) { mb |= 1 << k; s += v - hi; } else if (v < lo) { md |= 1 << k; s += lo - v; }
        }
        if (arc9(mb) || arc9(md)) { score[i] = s; cand.push(i); }
      }
    }
    // 3x3 non-maximum suppression
    const out = [];
    for (const i of cand) {
      const s = score[i];
      if (s >= score[i - 1] && s >= score[i + 1] && s >= score[i - w] && s >= score[i + w] &&
          s >= score[i - w - 1] && s >= score[i - w + 1] && s >= score[i + w - 1] && s >= score[i + w + 1])
        out.push({ x: i % w, y: (i / w) | 0, s });
    }
    return out;
  }
  function arc9(m) {
    if (m === 0) return false;
    let mm = m | (m << 16);
    let r = mm;
    for (let k = 1; k < 9; k++) r &= mm >>> k;
    return r !== 0;
  }

  // Keep the strongest corners, spread over the image (grid buckets).
  function selectSpread(kps, w, h, maxN, cell) {
    const cols = Math.ceil(w / cell), rows = Math.ceil(h / cell);
    const perCell = Math.max(2, Math.ceil(maxN / (cols * rows)) * 2);
    const buckets = new Map();
    for (const k of kps) {
      const key = ((k.y / cell) | 0) * cols + ((k.x / cell) | 0);
      let b = buckets.get(key);
      if (!b) buckets.set(key, b = []);
      b.push(k);
    }
    let kept = [];
    for (const b of buckets.values()) { b.sort((p, q) => q.s - p.s); kept.push(...b.slice(0, perCell)); }
    kept.sort((p, q) => q.s - p.s);
    return kept.slice(0, maxN);
  }

  // ---------- orientation + rotated BRIEF ----------
  const ORI_R = 12, PATCH = 13, NBITS = 256, NANG = 32;
  const PATTERN = (() => {
    let seed = 1234567;
    const rnd = () => (seed = (seed * 1103515245 + 12345) >>> 0) / 4294967296;
    const gauss = () => { // Box-Muller
      const u = Math.max(1e-9, rnd()), v = rnd();
      return Math.sqrt(-2 * Math.log(u)) * Math.cos(2 * Math.PI * v);
    };
    const clamp = (v) => Math.max(-PATCH, Math.min(PATCH, Math.round(v)));
    const p = new Int8Array(NBITS * 4);
    for (let k = 0; k < NBITS; k++) {
      p[4 * k] = clamp(gauss() * 5.5); p[4 * k + 1] = clamp(gauss() * 5.5);
      p[4 * k + 2] = clamp(gauss() * 5.5); p[4 * k + 3] = clamp(gauss() * 5.5);
    }
    return p;
  })();
  // pattern rotated to NANG angles, as (dx,dy) pairs
  const ROT = (() => {
    const out = [];
    for (let a = 0; a < NANG; a++) {
      const th = (a / NANG) * 2 * Math.PI, c = Math.cos(th), s = Math.sin(th);
      const r = new Int8Array(NBITS * 4);
      for (let k = 0; k < NBITS * 2; k++) {
        const x = PATTERN[2 * k], y = PATTERN[2 * k + 1];
        r[2 * k] = Math.round(c * x - s * y);
        r[2 * k + 1] = Math.round(s * x + c * y);
      }
      out.push(r);
    }
    return out;
  })();
  const BORDER = PATCH + 6 + 1; // rotated pattern reaches ≤ 13·√2 ≈ 19 px

  function describe(blurred, w, h, kps) {
    const n = kps.length;
    const desc = new Uint32Array(n * 8);
    const ang = new Float32Array(n);
    for (let k = 0; k < n; k++) {
      const { x, y } = kps[k];
      let m01 = 0, m10 = 0;
      for (let dy = -ORI_R; dy <= ORI_R; dy++) {
        const span = Math.floor(Math.sqrt(ORI_R * ORI_R - dy * dy));
        const row = (y + dy) * w + x;
        for (let dx = -span; dx <= span; dx++) {
          const v = blurred[row + dx];
          m10 += dx * v; m01 += dy * v;
        }
      }
      const th = Math.atan2(m01, m10);
      ang[k] = th;
      const bin = ((Math.round((th / (2 * Math.PI)) * NANG) % NANG) + NANG) % NANG;
      const r = ROT[bin], base = y * w + x;
      for (let b = 0; b < NBITS; b++) {
        const a = blurred[base + r[4 * b + 1] * w + r[4 * b]];
        const c = blurred[base + r[4 * b + 3] * w + r[4 * b + 2]];
        if (a < c) desc[k * 8 + (b >> 5)] |= 1 << (b & 31);
      }
    }
    return { desc, ang };
  }

  function features(gray, w, h, maxN, t) {
    let kps = fastCorners(gray, w, h, t, BORDER);
    if (kps.length < maxN * 0.6) kps = fastCorners(gray, w, h, t * 0.55, BORDER);
    kps = selectSpread(kps, w, h, maxN, Math.max(16, Math.sqrt((w * h) / maxN) * 1.6));
    const blurred = blur(gray, w, h, 2);
    const { desc } = describe(blurred, w, h, kps);
    const x = new Float32Array(kps.length), y = new Float32Array(kps.length);
    kps.forEach((k, i) => { x[i] = k.x; y[i] = k.y; });
    return { x, y, desc, n: kps.length };
  }

  // ---------- target preparation (multi-scale) ----------
  const TARGET_BASE = 480;
  const TARGET_SCALES = [1, 0.8, 0.64, 0.51, 0.41, 0.33, 0.26, 0.21];

  function prepareTarget(gray, w, h) {
    const s0 = Math.min(1, TARGET_BASE / Math.max(w, h));
    const base = resize(gray, w, h, s0);
    const aspect = base.h / base.w;
    const xs = [], ys = [], ds = [];
    for (const s of TARGET_SCALES) {
      const im = resize(base.data, base.w, base.h, s);
      if (im.w < 2 * BORDER + 8 || im.h < 2 * BORDER + 8) continue;
      const f = features(im.data, im.w, im.h, 260, 18);
      for (let i = 0; i < f.n; i++) {
        xs.push((f.x[i] / im.w) - 0.5);                 // plane coords (width = 1)
        ys.push((f.y[i] / im.h) * aspect - aspect / 2);
      }
      ds.push(f.desc);
    }
    const desc = new Uint32Array(xs.length * 8);
    let o = 0;
    for (const d of ds) { desc.set(d, o); o += d.length; }
    return { aspect, n: xs.length, x: Float32Array.from(xs), y: Float32Array.from(ys), desc };
  }

  function planeCorners(aspect) {
    const a = aspect / 2;
    return [[-0.5, -a], [0.5, -a], [0.5, a], [-0.5, a]];
  }

  // ---------- matching ----------
  function popcnt(v) {
    v = v - ((v >>> 1) & 0x55555555);
    v = (v & 0x33333333) + ((v >>> 2) & 0x33333333);
    return (((v + (v >>> 4)) & 0x0F0F0F0F) * 0x01010101) >>> 24;
  }

  function matchDescriptors(fd, fn, td, tn, maxDist = 72, ratio = 0.8) {
    const pairs = [];
    for (let i = 0; i < fn; i++) {
      const o = i * 8;
      const a0 = fd[o], a1 = fd[o + 1], a2 = fd[o + 2], a3 = fd[o + 3], a4 = fd[o + 4], a5 = fd[o + 5], a6 = fd[o + 6], a7 = fd[o + 7];
      let best = 999, second = 999, bj = -1;
      for (let j = 0, p = 0; j < tn; j++, p += 8) {
        const d = popcnt(a0 ^ td[p]) + popcnt(a1 ^ td[p + 1]) + popcnt(a2 ^ td[p + 2]) + popcnt(a3 ^ td[p + 3]) +
                  popcnt(a4 ^ td[p + 4]) + popcnt(a5 ^ td[p + 5]) + popcnt(a6 ^ td[p + 6]) + popcnt(a7 ^ td[p + 7]);
        if (d < best) { second = best; best = d; bj = j; } else if (d < second) second = d;
      }
      if (bj >= 0 && best <= maxDist && best < ratio * second) pairs.push([i, bj]);
    }
    return pairs;
  }

  // ---------- homography ----------
  function solve8(A, b) {
    const n = 8;
    for (let i = 0; i < n; i++) {
      let p = i;
      for (let r = i + 1; r < n; r++) if (Math.abs(A[r][i]) > Math.abs(A[p][i])) p = r;
      [A[i], A[p]] = [A[p], A[i]]; [b[i], b[p]] = [b[p], b[i]];
      if (Math.abs(A[i][i]) < 1e-12) return null;
      for (let r = i + 1; r < n; r++) {
        const f = A[r][i] / A[i][i];
        if (f === 0) continue;
        for (let c = i; c < n; c++) A[r][c] -= f * A[i][c];
        b[r] -= f * b[i];
      }
    }
    const x = new Array(n);
    for (let i = n - 1; i >= 0; i--) {
      let s = b[i];
      for (let c = i + 1; c < n; c++) s -= A[i][c] * x[c];
      x[i] = s / A[i][i];
    }
    return x;
  }
  function homographyLS(src, dst) {
    const n = src.length;
    let mx = 0, my = 0, ux = 0, uy = 0;
    for (let i = 0; i < n; i++) { mx += dst[i][0]; my += dst[i][1]; ux += src[i][0]; uy += src[i][1]; }
    mx /= n; my /= n; ux /= n; uy /= n;
    let md = 0, sd = 0;
    for (let i = 0; i < n; i++) { md += Math.hypot(dst[i][0] - mx, dst[i][1] - my); sd += Math.hypot(src[i][0] - ux, src[i][1] - uy); }
    const k = md > 0 ? Math.SQRT2 * n / md : 1, ks = sd > 0 ? Math.SQRT2 * n / sd : 1;
    const N = Array.from({ length: 8 }, () => new Float64Array(8)), r = new Float64Array(8), row = new Float64Array(8);
    for (let i = 0; i < n; i++) {
      const X = (src[i][0] - ux) * ks, Y = (src[i][1] - uy) * ks, u = (dst[i][0] - mx) * k, v = (dst[i][1] - my) * k;
      for (let pass = 0; pass < 2; pass++) {
        let t;
        if (pass === 0) { row.set([X, Y, 1, 0, 0, 0, -u * X, -u * Y]); t = u; }
        else { row.set([0, 0, 0, X, Y, 1, -v * X, -v * Y]); t = v; }
        for (let a = 0; a < 8; a++) { const ra = row[a]; if (!ra) continue; r[a] += ra * t; for (let c = 0; c < 8; c++) N[a][c] += ra * row[c]; }
      }
    }
    const h = solve8(N.map((x) => Array.from(x)), Array.from(r));
    if (!h) return null;
    const Hn = [[h[0], h[1], h[2]], [h[3], h[4], h[5]], [h[6], h[7], 1]];
    // H = Tdst^-1 · Hn · Tsrc
    const Ts = [[ks, 0, -ks * ux], [0, ks, -ks * uy], [0, 0, 1]];
    const Tdi = [[1 / k, 0, mx], [0, 1 / k, my], [0, 0, 1]];
    return mul3(mul3(Tdi, Hn), Ts);
  }
  function homography4(src, dst) {
    const A = [], b = [];
    for (let i = 0; i < 4; i++) {
      const [X, Y] = src[i], [u, v] = dst[i];
      A.push([X, Y, 1, 0, 0, 0, -u * X, -u * Y]); b.push(u);
      A.push([0, 0, 0, X, Y, 1, -v * X, -v * Y]); b.push(v);
    }
    const h = solve8(A, b);
    return h && [[h[0], h[1], h[2]], [h[3], h[4], h[5]], [h[6], h[7], 1]];
  }
  function mul3(A, B) {
    return [0, 1, 2].map((i) => [0, 1, 2].map((j) => A[i][0] * B[0][j] + A[i][1] * B[1][j] + A[i][2] * B[2][j]));
  }
  function applyH(H, x, y) {
    const w = H[2][0] * x + H[2][1] * y + H[2][2];
    return [(H[0][0] * x + H[0][1] * y + H[0][2]) / w, (H[1][0] * x + H[1][1] * y + H[1][2]) / w];
  }

  // Is the quad a plausible view of a flat picture? (convex, not tiny, not wildly stretched)
  function plausible(q, w, h) {
    let sign = 0;
    for (let i = 0; i < 4; i++) {
      const a = q[i], b = q[(i + 1) % 4], c = q[(i + 2) % 4];
      const cr = (b[0] - a[0]) * (c[1] - b[1]) - (b[1] - a[1]) * (c[0] - b[0]);
      if (cr === 0) return false;
      if (sign === 0) sign = Math.sign(cr); else if (Math.sign(cr) !== sign) return false;
    }
    let area = 0;
    for (let i = 0; i < 4; i++) area += q[i][0] * q[(i + 1) % 4][1] - q[(i + 1) % 4][0] * q[i][1];
    area = Math.abs(area) / 2;
    if (area < 1600 || area > w * h * 4) return false;
    const sides = q.map((p, i) => Math.hypot(q[(i + 1) % 4][0] - p[0], q[(i + 1) % 4][1] - p[1]));
    return Math.max(...sides) / Math.min(...sides) < 8;
  }

  let seed = 99;
  const rand = (n) => ((seed = (seed * 1664525 + 1013904223) >>> 0) % n);

  // Find `target` in a frame. Returns { corners: TL,TR,BR,BL in frame px, inliers } or null.
  function findTarget(frame, target, opts = {}) {
    const pairs = matchDescriptors(frame.desc, frame.n, target.desc, target.n);
    const minIn = opts.minInliers || 14;
    if (pairs.length < minIn) return null;
    const src = pairs.map(([, j]) => [target.x[j], target.y[j]]);
    const dst = pairs.map(([i]) => [frame.x[i], frame.y[i]]);
    const n = pairs.length, t2 = 5 * 5;
    let best = null, bestCount = 0;
    const iters = 400;
    for (let it = 0; it < iters; it++) {
      const a = rand(n), b = rand(n), c = rand(n), d = rand(n);
      if (a === b || a === c || a === d || b === c || b === d || c === d) continue;
      const H = homography4([src[a], src[b], src[c], src[d]], [dst[a], dst[b], dst[c], dst[d]]);
      if (!H) continue;
      let cnt = 0;
      for (let i = 0; i < n; i++) {
        const p = applyH(H, src[i][0], src[i][1]);
        const dx = p[0] - dst[i][0], dy = p[1] - dst[i][1];
        if (dx * dx + dy * dy < t2) cnt++;
      }
      if (cnt > bestCount) { bestCount = cnt; best = H; if (cnt > 0.8 * n) break; }
    }
    if (!best || bestCount < minIn) return null;
    let H = best;
    for (let pass = 0; pass < 2; pass++) {
      const is = [], id = [];
      for (let i = 0; i < n; i++) {
        const p = applyH(H, src[i][0], src[i][1]);
        const dx = p[0] - dst[i][0], dy = p[1] - dst[i][1];
        if (dx * dx + dy * dy < t2) { is.push(src[i]); id.push(dst[i]); }
      }
      if (is.length < minIn) return null;
      H = homographyLS(is, id) || H;
      bestCount = is.length;
    }
    const corners = planeCorners(target.aspect).map(([x, y]) => applyH(H, x, y));
    if (!plausible(corners, opts.w || 1e9, opts.h || 1e9)) return null;
    return { corners, inliers: bestCount, matches: n };
  }

  // Frame features: tuned for a 640px-wide camera frame.
  function frameFeatures(gray, w, h) { return features(gray, w, h, 500, 20); }

  const api = { rgbaToGray, prepareTarget, frameFeatures, findTarget, planeCorners, _features: features };
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  else root.ImageTarget = api;
})(typeof self !== 'undefined' ? self : this);

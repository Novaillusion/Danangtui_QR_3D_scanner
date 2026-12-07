// Video converter for the upload site: turns a .mov / .mp4 / .m4v into a light, phone-friendly MP4
// (H.264 video + AAC sound, moov box first) entirely in the browser.
//   1. read the QuickTime / MP4 container ourselves (no libraries)
//   2. decode with WebCodecs (uses the computer's video hardware), resize / rotate on a canvas
//   3. encode H.264 with WebCodecs, sound with AAC
//   4. write a standard MP4 ourselves
// Videos the browser can't decode (ProRes, DNxHR, ...) are reported with a clear message.

export class ConvertError extends Error {
  constructor(message, kind) { super(message); this.kind = kind; }
}

export const QUALITIES = {
  '540': { label: '540p · 1.5 Mbit/s (smallest)', side: 960, bitrate: 1_500_000 },
  '720': { label: '720p · 2.5 Mbit/s (recommended)', side: 1280, bitrate: 2_500_000 },
  '1080': { label: '1080p · 5 Mbit/s (sharpest, bigger)', side: 1920, bitrate: 5_000_000 },
};

export const canConvert = () => typeof VideoDecoder !== 'undefined' && typeof VideoEncoder !== 'undefined';
export const isContainerSupported = (name) => /\.(mov|mp4|m4v|qt)$/i.test(name);

// =====================================================================================
// QuickTime / ISO-BMFF reading
// =====================================================================================
const fourcc = (dv, o) => String.fromCharCode(dv.getUint8(o), dv.getUint8(o + 1), dv.getUint8(o + 2), dv.getUint8(o + 3));

// children of a box: [{ type, start (of payload), end }]
function children(dv, start, end) {
  const out = [];
  let o = start;
  while (o + 8 <= end) {
    let size = dv.getUint32(o);
    const type = fourcc(dv, o + 4);
    let hdr = 8;
    if (size === 1) { size = Number(dv.getBigUint64(o + 8)); hdr = 16; }
    else if (size === 0) size = end - o;
    if (size < hdr || o + size > end) break;
    out.push({ type, start: o + hdr, end: o + size });
    o += size;
  }
  return out;
}
const find = (dv, box, type) => children(dv, box.start, box.end).find((b) => b.type === type);
const path = (dv, box, ...types) => types.reduce((b, t) => (b ? find(dv, b, t) : null), box);

// Find and read the moov box of a file (it may be at the start or the end).
async function readMoov(file) {
  let o = 0;
  while (o + 8 <= file.size) {
    const head = new DataView(await file.slice(o, o + 16).arrayBuffer());
    let size = head.getUint32(0);
    const type = fourcc(head, 4);
    if (size === 1) size = Number(head.getBigUint64(8));
    else if (size === 0) size = file.size - o;
    if (size < 8) break;
    if (o === 0 && !['ftyp', 'wide', 'free', 'mdat', 'moov', 'skip', 'pnot', 'uuid'].includes(type))
      throw new ConvertError('This file is not a MOV / MP4 video.', 'container');
    if (type === 'moov') {
      if (size > 200 * 1048576) throw new ConvertError('This video\'s index is unusually large.', 'container');
      const buf = await file.slice(o, o + size).arrayBuffer();
      const dv = new DataView(buf);
      const hdr = dv.getUint32(0) === 1 ? 16 : 8;
      return { dv, box: { type: 'moov', start: hdr, end: size } };
    }
    o += size;
  }
  throw new ConvertError('Could not find the video index (moov) – the file may be incomplete.', 'container');
}

const PRORES = /^(apc[nhso]|ap4[hx]|aprh|aprn)$/;
const DNX = /^(AVdh|AVdn|AVd1)$/;
function codecName(t) {
  if (PRORES.test(t)) return 'Apple ProRes';
  if (DNX.test(t)) return 'Avid DNxHD / DNxHR';
  return { avc1: 'H.264', avc3: 'H.264', hvc1: 'H.265 (HEVC)', hev1: 'H.265 (HEVC)', mp4v: 'MPEG-4', jpeg: 'Motion JPEG', mjpa: 'Motion JPEG',
    vp09: 'VP9', av01: 'AV1', 'raw ': 'uncompressed', v210: 'uncompressed 10-bit', CFHD: 'GoPro CineForm' }[t] || t.trim();
}
const hex2 = (v) => v.toString(16).padStart(2, '0');
function avcCodec(c) { return 'avc1.' + hex2(c[1]) + hex2(c[2]) + hex2(c[3]); }
function hevcCodec(type, c) {
  const space = c[1] >> 6, tier = (c[1] >> 5) & 1, idc = c[1] & 31;
  let compat = ((c[2] << 24) | (c[3] << 16) | (c[4] << 8) | c[5]) >>> 0, rev = 0;
  for (let i = 0; i < 32; i++) { rev = (rev << 1) | (compat & 1); compat >>>= 1; }
  const cons = [...c.subarray(6, 12)];
  while (cons.length && cons[cons.length - 1] === 0) cons.pop();
  return [type + '.' + ['', 'A', 'B', 'C'][space] + idc, (rev >>> 0).toString(16).toUpperCase(), (tier ? 'H' : 'L') + c[12],
    ...cons.map((b) => b.toString(16).toUpperCase())].join('.');
}

// Video track: codec, size, rotation and the sample table (offset, size, dts, pts, key) in decode order.
function parseVideo(dv, moov) {
  let audio = false, video = null;
  for (const trak of children(dv, moov.start, moov.end).filter((b) => b.type === 'trak')) {
    const mdia = find(dv, trak, 'mdia');
    const hdlr = mdia && find(dv, mdia, 'hdlr');
    if (!hdlr) continue;
    const handler = fourcc(dv, hdlr.start + 8);
    if (handler === 'soun') { audio = true; continue; }
    if (handler !== 'vide' || video) continue;

    const mdhd = find(dv, mdia, 'mdhd');
    const v1 = dv.getUint8(mdhd.start) === 1;
    const timescale = dv.getUint32(mdhd.start + (v1 ? 20 : 12));

    // rotation from the track matrix (phones record sideways and store the angle here)
    const tkhd = find(dv, trak, 'tkhd');
    const mo = tkhd.start + (dv.getUint8(tkhd.start) === 1 ? 52 : 40);
    const a = dv.getInt32(mo) / 65536, b = dv.getInt32(mo + 4) / 65536;
    const rotation = ((Math.round(Math.atan2(b, a) * 180 / Math.PI / 90) * 90) % 360 + 360) % 360;

    const stbl = path(dv, mdia, 'minf', 'stbl');
    const stsd = find(dv, stbl, 'stsd');
    const entry = children(dv, stsd.start + 8, stsd.end)[0];
    const type = entry.type;
    const width = dv.getUint16(entry.start + 24), height = dv.getUint16(entry.start + 26);
    let codec = null, description = null;
    const kids = children(dv, entry.start + 78, entry.end);
    const avcC = kids.find((k) => k.type === 'avcC'), hvcC = kids.find((k) => k.type === 'hvcC');
    if (avcC) { description = new Uint8Array(dv.buffer.slice(avcC.start, avcC.end)); codec = avcCodec(description); }
    else if (hvcC) { description = new Uint8Array(dv.buffer.slice(hvcC.start, hvcC.end)); codec = hevcCodec(type === 'hev1' ? 'hev1' : 'hvc1', description); }

    // sample table
    const u32 = (o) => dv.getUint32(o);
    const stsz = find(dv, stbl, 'stsz');
    const count = u32(stsz.start + 8), fixed = u32(stsz.start + 4);
    const sizes = new Array(count);
    for (let i = 0; i < count; i++) sizes[i] = fixed || u32(stsz.start + 12 + 4 * i);
    const stco = find(dv, stbl, 'stco'), co64 = find(dv, stbl, 'co64');
    const chunkOffsets = [];
    if (stco) for (let i = 0, n = u32(stco.start + 4); i < n; i++) chunkOffsets.push(u32(stco.start + 8 + 4 * i));
    else for (let i = 0, n = u32(co64.start + 4); i < n; i++) chunkOffsets.push(Number(dv.getBigUint64(co64.start + 8 + 8 * i)));
    const stsc = find(dv, stbl, 'stsc');
    const runs = [];
    for (let i = 0, n = u32(stsc.start + 4); i < n; i++) runs.push([u32(stsc.start + 8 + 12 * i), u32(stsc.start + 12 + 12 * i)]);
    const offsets = new Array(count), chunkOf = new Array(count);
    let s = 0;
    for (let r = 0; r < runs.length && s < count; r++) {
      const [first, per] = runs[r], last = r + 1 < runs.length ? runs[r + 1][0] - 1 : chunkOffsets.length;
      for (let ch = first; ch <= last && s < count; ch++) {
        let off = chunkOffsets[ch - 1];
        for (let k = 0; k < per && s < count; k++, s++) { offsets[s] = off; chunkOf[s] = ch; off += sizes[s]; }
      }
    }
    const stts = find(dv, stbl, 'stts');
    const dts = new Array(count);
    let t = 0;
    s = 0;
    for (let i = 0, n = u32(stts.start + 4); i < n; i++) {
      const c = u32(stts.start + 8 + 8 * i), d = u32(stts.start + 12 + 8 * i);
      for (let k = 0; k < c && s < count; k++, s++) { dts[s] = t; t += d; }
    }
    while (s < count) dts[s++] = t;
    const pts = dts.slice();
    const ctts = find(dv, stbl, 'ctts');
    if (ctts) {
      s = 0;
      for (let i = 0, n = u32(ctts.start + 4); i < n; i++) {
        const c = u32(ctts.start + 8 + 8 * i), off = dv.getInt32(ctts.start + 12 + 8 * i);
        for (let k = 0; k < c && s < count; k++, s++) pts[s] += off;
      }
    }
    const stss = find(dv, stbl, 'stss');
    const key = new Uint8Array(count).fill(stss ? 0 : 1);
    if (stss) for (let i = 0, n = u32(stss.start + 4); i < n; i++) key[u32(stss.start + 8 + 4 * i) - 1] = 1;
    const minPts = pts.reduce((m, v) => Math.min(m, v), Infinity);
    video = { type, codecName: codecName(type), codec, description, width, height, rotation, timescale, count,
      duration: t / timescale, sizes, offsets, chunkOf, dts, pts: pts.map((p) => p - minPts), key };
  }
  if (!video) throw new ConvertError('This file has no video track.', 'container');
  return { video, audio };
}

// =====================================================================================
// MP4 writing (ftyp, moov first for instant playback, then mdat)
// =====================================================================================
class Bytes {
  constructor() { this.parts = []; this.length = 0; }
  push(u8) { this.parts.push(u8); this.length += u8.length; return this; }
  u8(...v) { return this.push(Uint8Array.from(v)); }
  u16(v) { return this.u8((v >> 8) & 255, v & 255); }
  u32(v) { const b = new Uint8Array(4); new DataView(b.buffer).setUint32(0, v >>> 0); return this.push(b); }
  i32(v) { const b = new Uint8Array(4); new DataView(b.buffer).setInt32(0, v); return this.push(b); }
  str(s) { return this.push(new TextEncoder().encode(s)); }
  zeros(n) { return this.push(new Uint8Array(n)); }
  join() { const out = new Uint8Array(this.length); let o = 0; for (const p of this.parts) { out.set(p, o); o += p.length; } return out; }
}
function box(type, ...content) {
  const b = new Bytes();
  const len = 8 + content.reduce((s, c) => s + c.length, 0);
  b.u32(len).str(type);
  for (const c of content) b.push(c);
  return b.join();
}
const full = (version, flags) => new Bytes().u8(version, (flags >> 16) & 255, (flags >> 8) & 255, flags & 255).join();
const data = (fn) => { const b = new Bytes(); fn(b); return b.join(); };
const MATRIX = data((b) => { for (const v of [0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x40000000]) b.u32(v); });

// tracks: [{ kind: 'video'|'audio', timescale, samples: [{ data, dts, cts, key }], width, height, desc, sampleRate, channels }]
export function writeMp4(tracks) {
  for (const t of tracks) {
    t.samples.forEach((s, i) => { s.dur = i + 1 < t.samples.length ? t.samples[i + 1].dts - s.dts : (t.samples.length > 1 ? t.samples[i - 1].dur : t.timescale / 30); });
    t.duration = t.samples.reduce((a, s) => a + s.dur, 0);
  }
  // mdat order: interleaved by time
  const order = [];
  for (const [ti, t] of tracks.entries()) t.samples.forEach((s) => order.push({ ti, s, time: s.dts / t.timescale }));
  order.sort((a, b) => a.time - b.time || a.ti - b.ti);

  const ftyp = box('ftyp', data((b) => b.str('isom').u32(0x200).str('isom').str('iso2').str('avc1').str('mp41')));
  const movieDur = tracks.reduce((m, t) => Math.max(m, t.duration / t.timescale), 0);
  const build = (base) => {
    let o = base;
    for (const { s } of order) { s.offset = o; o += s.data.length; }
    const traks = tracks.map((t, i) => trak(t, i + 1));
    const mvhd = box('mvhd', full(0, 0), data((b) => {
      b.u32(0).u32(0).u32(1000).u32(Math.round(movieDur * 1000)).u32(0x10000).u16(0x100).zeros(10).push(MATRIX).zeros(24).u32(tracks.length + 1);
    }));
    return box('moov', mvhd, ...traks);
  };
  const probe = build(0);
  const mdatSize = order.reduce((a, { s }) => a + s.data.length, 0);
  if (ftyp.length + probe.length + 8 + mdatSize > 0xFFFFFFFF) throw new ConvertError('The converted video would be over 4 GB.', 'size');
  const moov = build(ftyp.length + probe.length + 8);
  const parts = [ftyp, moov, data((b) => b.u32(8 + mdatSize).str('mdat'))];
  for (const { s } of order) parts.push(s.data);
  return new Blob(parts, { type: 'video/mp4' });
}

function trak(t, id) {
  const vid = t.kind === 'video';
  const durMovie = Math.round(t.duration / t.timescale * 1000);
  const tkhd = box('tkhd', full(0, 3), data((b) => {
    b.u32(0).u32(0).u32(id).u32(0).u32(durMovie).zeros(8).u16(0).u16(vid ? 0 : 1).u16(vid ? 0 : 0x100).u16(0).push(MATRIX)
      .u32(vid ? t.width * 65536 : 0).u32(vid ? t.height * 65536 : 0);
  }));
  // composition offsets (only if the encoder reordered frames): shift decode times back so offsets are >= 0
  const shift = t.samples.reduce((m, s) => Math.max(m, s.dts - s.cts), 0);
  const ctsOff = t.samples.map((s) => s.cts - s.dts + shift);
  const needCtts = ctsOff.some((v) => v !== 0);
  const edts = needCtts ? box('edts', box('elst', full(0, 0), data((b) => b.u32(1).u32(durMovie).u32(shift).u32(0x10000)))) : new Uint8Array(0);

  const mdhd = box('mdhd', full(0, 0), data((b) => b.u32(0).u32(0).u32(t.timescale).u32(t.duration).u16(0x55c4).u16(0)));
  const hdlr = box('hdlr', full(0, 0), data((b) => b.u32(0).str(vid ? 'vide' : 'soun').zeros(12).str(vid ? 'VideoHandler' : 'SoundHandler').u8(0)));
  const xmhd = vid ? box('vmhd', full(0, 1), new Uint8Array(8)) : box('smhd', full(0, 0), new Uint8Array(4));
  const dinf = box('dinf', box('dref', full(0, 0), data((b) => b.u32(1)), box('url ', full(0, 1))));

  let entry;
  if (vid) {
    entry = box('avc1', data((b) => {
      b.zeros(6).u16(1).u16(0).u16(0).zeros(12).u16(t.width).u16(t.height).u32(0x480000).u32(0x480000).u32(0).u16(1).zeros(32).u16(0x18).u16(0xffff);
    }), box('avcC', t.desc));
  } else {
    const asc = t.desc;
    const dsi = data((b) => b.u8(0x05, asc.length).push(asc));
    const dcd = data((b) => b.u8(0x04, 13 + dsi.length, 0x40, 0x15, 0, 0, 0).u32(t.bitrate || 128000).u32(t.bitrate || 128000).push(dsi));
    const esd = data((b) => b.u8(0x03, 3 + dcd.length + 3).u16(id).u8(0).push(dcd).u8(0x06, 1, 2));
    entry = box('mp4a', data((b) => {
      b.zeros(6).u16(1).zeros(8).u16(t.channels).u16(16).u16(0).u16(0).u32(t.sampleRate * 65536 >>> 0);
    }), box('esds', full(0, 0), esd));
  }
  const stsd = box('stsd', full(0, 0), data((b) => b.u32(1)), entry);

  // run-length time-to-sample
  const runs = [];
  for (const s of t.samples) { const r = runs[runs.length - 1]; if (r && r[1] === s.dur) r[0]++; else runs.push([1, s.dur]); }
  const stts = box('stts', full(0, 0), data((b) => { b.u32(runs.length); for (const [c, d] of runs) b.u32(c).u32(d); }));
  let ctts = new Uint8Array(0);
  if (needCtts) {
    const cr = [];
    for (const v of ctsOff) { const r = cr[cr.length - 1]; if (r && r[1] === v) r[0]++; else cr.push([1, v]); }
    ctts = box('ctts', full(0, 0), data((b) => { b.u32(cr.length); for (const [c, v] of cr) b.u32(c).u32(v); }));
  }
  let stss = new Uint8Array(0);
  if (vid) {
    const keys = [];
    t.samples.forEach((s, i) => { if (s.key) keys.push(i + 1); });
    stss = box('stss', full(0, 0), data((b) => { b.u32(keys.length); for (const k of keys) b.u32(k); }));
  }
  const stsc = box('stsc', full(0, 0), data((b) => b.u32(1).u32(1).u32(1).u32(1)));     // one sample per chunk
  const stsz = box('stsz', full(0, 0), data((b) => { b.u32(0).u32(t.samples.length); for (const s of t.samples) b.u32(s.data.length); }));
  const stco = box('stco', full(0, 0), data((b) => { b.u32(t.samples.length); for (const s of t.samples) b.u32(s.offset); }));
  const stbl = box('stbl', stsd, stts, ctts, stss, stsc, stsz, stco);
  return box('trak', tkhd, edts, box('mdia', mdhd, hdlr, box('minf', xmhd, dinf, stbl)));
}

// =====================================================================================
// Conversion
// =====================================================================================
const tick = () => new Promise((r) => setTimeout(r, 0));
const even = (v) => Math.max(2, Math.round(v / 2) * 2);

async function pickEncoderConfig(width, height, bitrate, framerate) {
  // Main profile (plays everywhere), level 4.0 covers 1080p30; fall back to Baseline / High
  for (const codec of ['avc1.4d0028', 'avc1.42e028', 'avc1.640028', 'avc1.4d0033', 'avc1.42001f']) {
    for (const hardwareAcceleration of ['prefer-hardware', 'no-preference']) {
      const cfg = { codec, width, height, bitrate, framerate, bitrateMode: 'variable', latencyMode: 'quality',
        hardwareAcceleration, avc: { format: 'avc' } };
      try { if ((await VideoEncoder.isConfigSupported(cfg)).supported) return cfg; } catch { /* try next */ }
    }
  }
  throw new ConvertError('This browser cannot create H.264 video. Use Chrome or Edge on a computer.', 'encoder');
}

/**
 * Convert a .mov / .mp4 / .m4v File to a light MP4.
 * opts: { quality: '540'|'720'|'1080', maxFps = 30, audio = true, onProgress({ frac, phase, fps }), signal }
 * Returns { file, notes[] }.
 */
export async function convertVideo(file, opts = {}) {
  try { return await convertOnce(file, opts, false); }
  catch (e) {
    // a few decoders give frames the encoder can't take directly: retry through the canvas route
    if (e.kind === 'encode') return convertOnce(file, opts, true);
    throw e;
  }
}

// RGBA (sRGB) → I420, BT.709 limited range: the standard for H.264 video
function rgbaToI420(rgba, w, h, out) {
  const cw = w >> 1, uo = w * h, vo = uo + cw * (h >> 1);
  for (let y = 0; y < h; y++) {
    for (let x = 0, i = y * w * 4, o = y * w; x < w; x++, i += 4, o++)
      out[o] = ((47 * rgba[i] + 157 * rgba[i + 1] + 16 * rgba[i + 2] + 128) >> 8) + 16;
  }
  for (let y = 0; y < h; y += 2) {
    for (let x = 0; x < w; x += 2) {
      const a = (y * w + x) * 4, b = a + w * 4;
      const r = (rgba[a] + rgba[a + 4] + rgba[b] + rgba[b + 4]) / 4;
      const g = (rgba[a + 1] + rgba[a + 5] + rgba[b + 1] + rgba[b + 5]) / 4;
      const bl = (rgba[a + 2] + rgba[a + 6] + rgba[b + 2] + rgba[b + 6]) / 4;
      const o = (y >> 1) * cw + (x >> 1);
      out[uo + o] = Math.max(16, Math.min(240, Math.round((-26 * r - 87 * g + 112 * bl) / 256) + 128));
      out[vo + o] = Math.max(16, Math.min(240, Math.round((112 * r - 102 * g - 10 * bl) / 256) + 128));
    }
  }
  return out;
}
const BT709 = { matrix: 'bt709', primaries: 'bt709', transfer: 'bt709', fullRange: false };
const DIRECT_FORMATS = [null, 'I420', 'NV12', 'I420A'];

async function convertOnce(file, opts, forceCanvas) {
  const q = QUALITIES[opts.quality || '720'];
  const onProgress = opts.onProgress || (() => {});
  const signal = opts.signal;
  const aborted = () => { if (signal?.aborted) throw new ConvertError('Conversion cancelled.', 'cancel'); };
  if (!canConvert()) throw new ConvertError('This browser cannot convert videos. Use Chrome or Edge (version 94 or newer) on a computer.', 'browser');
  if (!isContainerSupported(file.name)) throw new ConvertError('Only .mov, .mp4 and .m4v files can be converted here.', 'container');
  const notes = [];

  onProgress({ frac: 0, phase: 'Reading the video…' });
  const { dv, box: moov } = await readMoov(file);
  const { video: V, audio: hasAudio } = parseVideo(dv, moov);
  if (!V.codec) {
    throw new ConvertError(`This video uses ${V.codecName}, which browsers can't decode. In DaVinci Resolve export it as ` +
      'MP4 / H.264 (or H.265), then choose that file – or upload that export directly.', 'codec');
  }
  const decCfg = { codec: V.codec, codedWidth: V.width, codedHeight: V.height, description: V.description };
  let decOk = false;
  try { decOk = (await VideoDecoder.isConfigSupported(decCfg)).supported; } catch { /* unsupported */ }
  if (!decOk) {
    throw new ConvertError(`This computer's browser can't decode this ${V.codecName} video${/HEVC/.test(V.codecName) ?
      ' (H.265 needs hardware support / the HEVC extension on Windows)' : ''}. Export it from DaVinci Resolve as MP4 / H.264 instead.`, 'codec');
  }

  // output size: upright, long side limited, even numbers
  const rot = V.rotation, sideways = rot === 90 || rot === 270;
  const srcW = sideways ? V.height : V.width, srcH = sideways ? V.width : V.height;
  const s = Math.min(1, q.side / Math.max(srcW, srcH));
  const W = even(srcW * s), H = even(srcH * s);
  const srcFps = V.count / Math.max(0.001, V.duration);
  const fps = Math.min(opts.maxFps || 30, Math.round(srcFps * 100) / 100);
  const minGap = 1e6 / fps * 0.9;            // drop frames closer than this (e.g. 60 → 30 fps)
  const encCfg = await pickEncoderConfig(W, H, q.bitrate, fps);

  // Frames go straight from the decoder to the encoder (which scales them on the GPU and keeps the
  // colours exactly). Rotated videos – and the retry route – are drawn on a canvas instead, then
  // converted to standard video colours here: a canvas frame would otherwise be labelled "full range"
  // and look washed out on phones.
  const canvas = new OffscreenCanvas(W, H);
  const ctx = canvas.getContext('2d', { alpha: false, willReadFrequently: true });
  ctx.imageSmoothingQuality = 'high';
  const yuv = new Uint8Array(W * H * 3 / 2);

  const vSamples = [];
  let avcDesc = null, encError = null, decError = null;
  const encoder = new VideoEncoder({
    output: (chunk, meta) => {
      if (meta?.decoderConfig?.description && !avcDesc) avcDesc = new Uint8Array(meta.decoderConfig.description);
      const d = new Uint8Array(chunk.byteLength);
      chunk.copyTo(d);
      vSamples.push({ data: d, ts: chunk.timestamp, key: chunk.type === 'key' });
    },
    error: (e) => { encError = e; },
  });
  encoder.configure(encCfg);

  let lastKept = -Infinity, lastKey = -Infinity, decoded = 0, encodedFrames = 0;
  const t0 = performance.now();
  const durUs = V.duration * 1e6;
  const decoder = new VideoDecoder({
    output: (frame) => {
      try {
        const ts = frame.timestamp;
        decoded++;
        if (ts - lastKept < minGap) return;
        lastKept = ts;
        const keyFrame = ts - lastKey >= 2e6;     // a key frame every 2 s
        if (keyFrame) lastKey = ts;
        if (!rot && !forceCanvas && DIRECT_FORMATS.includes(frame.format)) {
          encoder.encode(frame, { keyFrame });
        } else {
          ctx.save();
          if (rot) {
            ctx.translate(W / 2, H / 2);
            ctx.rotate(rot * Math.PI / 180);
            const dw = sideways ? H : W, dh = sideways ? W : H;
            ctx.drawImage(frame, -dw / 2, -dh / 2, dw, dh);
          } else ctx.drawImage(frame, 0, 0, W, H);
          ctx.restore();
          rgbaToI420(ctx.getImageData(0, 0, W, H).data, W, H, yuv);
          const out = new VideoFrame(yuv, { format: 'I420', codedWidth: W, codedHeight: H, timestamp: ts,
            duration: Math.round(1e6 / fps), colorSpace: BT709 });
          encoder.encode(out, { keyFrame });
          out.close();
        }
        encodedFrames++;
        const sec = (performance.now() - t0) / 1000;
        onProgress({ frac: Math.min(0.97, ts / durUs) * (hasAudio && opts.audio !== false ? 0.92 : 1), phase: 'Converting video…',
          fps: encodedFrames / Math.max(0.001, sec), speed: (ts / 1e6) / Math.max(0.001, sec) });
      } finally { frame.close(); }
    },
    error: (e) => { decError = e; },
  });
  decoder.configure({ ...decCfg, hardwareAcceleration: 'no-preference' });

  const toUs = (v) => Math.round(v * 1e6 / V.timescale);
  const fail = () => {
    if (decError) throw new ConvertError('The video could not be decoded: ' + decError.message, 'decode');
    if (encError) throw new ConvertError('The video could not be encoded: ' + encError.message, 'encode');
  };
  try {
    // read whole chunks of samples at a time (samples in a chunk are stored back to back)
    let i = 0;
    while (i < V.count) {
      aborted(); fail();
      let j = i, end = V.offsets[i] + V.sizes[i];
      while (j + 1 < V.count && V.offsets[j + 1] === end && end - V.offsets[i] < 8 * 1048576) { j++; end += V.sizes[j]; }
      const buf = new Uint8Array(await file.slice(V.offsets[i], end).arrayBuffer());
      for (let k = i; k <= j; k++) {
        const off = V.offsets[k] - V.offsets[i];
        decoder.decode(new EncodedVideoChunk({ type: V.key[k] ? 'key' : 'delta', timestamp: toUs(V.pts[k]),
          duration: k + 1 < V.count ? toUs(V.dts[k + 1] - V.dts[k]) : undefined, data: buf.subarray(off, off + V.sizes[k]) }));
        // don't run ahead of the decoder / encoder
        while (decoder.decodeQueueSize > 12 || encoder.encodeQueueSize > 12) { await tick(); aborted(); fail(); }
      }
      i = j + 1;
    }
    await decoder.flush();
    fail();
    await encoder.flush();
    fail();
  } finally {
    if (decoder.state !== 'closed') decoder.close();
    if (encoder.state !== 'closed') encoder.close();
  }
  if (!vSamples.length || !avcDesc) throw new ConvertError('No video frames could be converted.', 'decode');
  if (decoded < V.count * 0.9) notes.push(`${V.count - decoded} frame(s) could not be read and were skipped.`);

  // video samples: decode order as output, times in a 90 kHz timescale
  const VTS = 90000;
  const ptsList = vSamples.map((x) => x.ts).sort((a, b) => a - b);
  const first = ptsList[0];
  const tracks = [{ kind: 'video', timescale: VTS, width: W, height: H, desc: avcDesc,
    samples: vSamples.map((x, k) => ({ data: x.data, key: x.key, dts: Math.round((ptsList[k] - first) * VTS / 1e6), cts: Math.round((x.ts - first) * VTS / 1e6) })) }];

  // sound: decoded by the browser from the original file, re-encoded as AAC
  if (hasAudio && opts.audio !== false) {
    aborted();
    onProgress({ frac: 0.93, phase: 'Converting sound…' });
    try {
      const a = await encodeAudio(file, V.duration, signal);
      if (a) tracks.push(a); else notes.push('The sound could not be converted on this computer, so the MP4 has no sound.');
    } catch (e) {
      if (e.kind === 'cancel') throw e;
      notes.push('The sound could not be converted (' + e.message + '), so the MP4 has no sound.');
    }
  }
  aborted();
  onProgress({ frac: 0.99, phase: 'Writing the MP4…' });
  const blob = writeMp4(tracks);
  onProgress({ frac: 1, phase: 'Done' });
  const name = file.name.replace(/\.[^.]+$/, '') + '.mp4';
  return { file: new File([blob], name, { type: 'video/mp4' }), notes, width: W, height: H, fps };
}

async function encodeAudio(file, duration, signal) {
  if (typeof AudioEncoder === 'undefined') return null;
  if (file.size > 1.2 * 1073741824) throw new ConvertError('the file is too big to decode its sound in the browser', 'audio');
  const ac = new (window.AudioContext || window.webkitAudioContext)({ sampleRate: 48000 });
  let buf;
  try { buf = await ac.decodeAudioData(await file.arrayBuffer()); }
  catch { throw new ConvertError('the browser could not read the sound track', 'audio'); }
  finally { ac.close(); }
  if (signal?.aborted) throw new ConvertError('Conversion cancelled.', 'cancel');
  const ch = Math.min(2, buf.numberOfChannels), rate = buf.sampleRate;
  const cfg = { codec: 'mp4a.40.2', sampleRate: rate, numberOfChannels: ch, bitrate: 128000 };
  let ok = false;
  try { ok = (await AudioEncoder.isConfigSupported(cfg)).supported; } catch { /* unsupported */ }
  if (!ok) return null;

  const chunks = [];
  let asc = null, err = null;
  const enc = new AudioEncoder({
    output: (c, meta) => {
      if (meta?.decoderConfig?.description && !asc) asc = new Uint8Array(meta.decoderConfig.description);
      const d = new Uint8Array(c.byteLength);
      c.copyTo(d);
      chunks.push(d);
    },
    error: (e) => { err = e; },
  });
  enc.configure(cfg);
  const total = Math.min(buf.length, Math.ceil((duration + 0.05) * rate));
  const block = 4800;
  const planes = [...Array(ch)].map((_, c) => buf.getChannelData(c));
  for (let o = 0; o < total; o += block) {
    const n = Math.min(block, total - o);
    const d = new Float32Array(n * ch);
    for (let c = 0; c < ch; c++) d.set(planes[c].subarray(o, o + n), c * n);
    const ad = new AudioData({ format: 'f32-planar', sampleRate: rate, numberOfFrames: n, numberOfChannels: ch, timestamp: Math.round(o * 1e6 / rate), data: d });
    enc.encode(ad);
    ad.close();
    while (enc.encodeQueueSize > 20) await tick();
    if (err) break;
  }
  await enc.flush();
  enc.close();
  if (err || !asc || !chunks.length) return null;
  return { kind: 'audio', timescale: rate, sampleRate: rate, channels: ch, desc: asc, bitrate: 128000,
    samples: chunks.map((d, k) => ({ data: d, dts: k * 1024, cts: k * 1024, key: true })) };
}

// for tests
export const _internal = { readMoov, parseVideo };

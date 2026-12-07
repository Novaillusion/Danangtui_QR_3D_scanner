// QR 3D Uploader – web version.
// Adds / edits / deletes the AR website's content (models.json + files in models/) through the GitHub API.
// The preview uses the same three.js rendering rules as the AR viewer (index.html), so it looks the same.
import * as THREE from 'three';
import { OrbitControls } from 'three/addons/controls/OrbitControls.js';
import { TransformControls } from 'three/addons/controls/TransformControls.js';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';
import { FBXLoader } from 'three/addons/loaders/FBXLoader.js';
import { RoomEnvironment } from 'three/addons/environments/RoomEnvironment.js';
import { clone as cloneSkinned } from 'three/addons/utils/SkeletonUtils.js';
import { createVideoMaterial, setChroma, DEFAULT_CHROMA } from '../chroma.js';
import { convertVideo, canConvert, isContainerSupported, QUALITIES } from './convert.js?v=2';

const $ = (id) => document.getElementById(id);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const DEG = Math.PI / 180;
const MAX_MB = 50;
const UNDO_LIMIT = 10;
// Same defaults as the AR viewer (index.html → DEFAULT_LIGHTING).
const DEFAULT_LIGHTING = { ambient: 1.6, ambientColor: '#ffffff', sun: 2.2, sunColor: '#ffffff', environment: 0.6,
  sunAzimuth: 26.6, sunElevation: 53.3, exposure: 1.0, shadow: 0.55 };

// =====================================================================================
// Settings (kept in this browser only)
// =====================================================================================
const STORE = 'qr3d-uploader';
const guessOwner = location.hostname.endsWith('.github.io') ? location.hostname.split('.')[0] : 'Novaillusion';
const guessRepo = location.hostname.endsWith('.github.io') ? (location.pathname.split('/')[1] || 'Danangtui_QR_3D_scanner') : 'Danangtui_QR_3D_scanner';
const settings = { owner: guessOwner, repo: guessRepo, branch: 'main', token: '', site: new URL('../', location.href).href, snap: 1 };
try { Object.assign(settings, JSON.parse(localStorage.getItem(STORE) || '{}')); } catch { /* private mode */ }
// the token is never kept with the other settings: it lives in memory, or in token storage when "remembered"
const TOKEN_KEY = 'qr3d-token';
const oldToken = settings.token;      // earlier versions saved it with the settings
settings.token = '';
const saveSettings = () => { try { localStorage.setItem(STORE, JSON.stringify({ ...settings, token: undefined })); } catch { /* ignore */ } };
function storedToken() {
  try { return sessionStorage.getItem(TOKEN_KEY) || localStorage.getItem(TOKEN_KEY) || ''; } catch { return ''; }
}
function keepToken(token, remember) {
  try {
    localStorage.removeItem(TOKEN_KEY); sessionStorage.removeItem(TOKEN_KEY);
    (remember ? localStorage : sessionStorage).setItem(TOKEN_KEY, token);
  } catch { /* private mode: memory only */ }
}
function dropToken() {
  try { localStorage.removeItem(TOKEN_KEY); sessionStorage.removeItem(TOKEN_KEY); } catch { /* ignore */ }
  settings.token = '';
}
if (oldToken) { keepToken(oldToken, true); saveSettings(); }
const withSlash = (u) => (u.endsWith('/') ? u : u + '/');

// =====================================================================================
// GitHub client (contents API). Uploads use XHR so the progress bar shows real bytes sent.
// =====================================================================================
function errMsg(status, data) {
  const m = (data && data.message) || '';
  if (status === 0) return 'Network error – check your internet connection.';
  if (status === 401) return 'GitHub rejected the token (401). Check it in Settings.';
  if (status === 403) return 'GitHub refused access (403): ' + m;
  if (status === 404) return 'Not found (404). Check owner/repository in Settings and that the token can access this repository.';
  if (status === 409) return 'The website changed at the same moment (409) – try again.';
  return `GitHub error ${status}: ${m}`;
}
const gh = {
  url(path) {
    return `https://api.github.com/repos/${settings.owner}/${settings.repo}/contents/${path.split('/').map(encodeURIComponent).join('/')}`;
  },
  headers(accept = 'application/vnd.github+json') {
    return { Authorization: 'Bearer ' + settings.token, Accept: accept, 'X-GitHub-Api-Version': '2022-11-28' };
  },
  async json(method, url, body) {
    try {
      const r = await fetch(url, { method, cache: 'no-store',
        headers: { ...this.headers(), ...(body ? { 'Content-Type': 'application/json' } : {}) },
        body: body ? JSON.stringify(body) : undefined });
      let data = null;
      try { data = await r.json(); } catch { /* empty body */ }
      return { ok: r.ok, status: r.status, data, error: r.ok ? '' : errMsg(r.status, data) };
    } catch (e) { return { ok: false, status: 0, data: null, error: errMsg(0) }; }
  },
  async getFile(path) {
    const r = await this.json('GET', this.url(path) + '?ref=' + encodeURIComponent(settings.branch));
    r.sha = r.ok && r.data ? r.data.sha : '';
    return r;
  },
  async getBlob(path) {
    const r = await fetch(this.url(path) + '?ref=' + encodeURIComponent(settings.branch),
      { headers: this.headers('application/vnd.github.raw+json'), cache: 'no-store' });
    if (!r.ok) throw new Error(errMsg(r.status));
    return r.blob();
  },
  put(path, b64, message, sha, onProgress) {
    return new Promise((resolve) => {
      const x = new XMLHttpRequest();
      x.open('PUT', this.url(path));
      for (const [k, v] of Object.entries(this.headers())) x.setRequestHeader(k, v);
      x.setRequestHeader('Content-Type', 'application/json');
      if (onProgress) x.upload.onprogress = (e) => { if (e.lengthComputable) onProgress(e.loaded, e.total); };
      x.onload = () => {
        let d = null;
        try { d = JSON.parse(x.responseText); } catch { /* ignore */ }
        resolve({ ok: x.status >= 200 && x.status < 300, status: x.status, data: d, error: errMsg(x.status, d) });
      };
      x.onerror = () => resolve({ ok: false, status: 0, data: null, error: errMsg(0) });
      const body = { message, content: b64, branch: settings.branch };
      if (sha) body.sha = sha;
      x.send(JSON.stringify(body));
    });
  },
  del(path, message, sha) { return this.json('DELETE', this.url(path), { message, sha, branch: settings.branch }); },
  async checkAccess() {
    const r = await this.json('GET', `https://api.github.com/repos/${settings.owner}/${settings.repo}`);
    if (r.ok && r.data && r.data.permissions && !r.data.permissions.push) {
      r.ok = false;
      r.error = "This token can read the repository but not write to it. Give it 'Contents: Read and write'.";
    }
    return r;
  },
};

const b64ToText = (b64) => new TextDecoder().decode(Uint8Array.from(atob(b64.replace(/\s/g, '')), (c) => c.charCodeAt(0)));
function textToB64(text) {
  const bytes = new TextEncoder().encode(text);
  let s = '';
  for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
  return btoa(s);
}
const fileToB64 = (file) => new Promise((resolve, reject) => {
  const fr = new FileReader();
  fr.onload = () => resolve(String(fr.result).split(',')[1] || '');
  fr.onerror = () => reject(fr.error);
  fr.readAsDataURL(file);
});

// Create or overwrite a file; retries when the repository changed at the same moment (409/422).
async function uploadFile(path, b64, message, onProgress) {
  let r;
  for (let attempt = 0; attempt < 4; attempt++) {
    const ex = await gh.getFile(path);
    r = await gh.put(path, b64, message, ex.ok ? ex.sha : '', onProgress);
    if (r.ok || (r.status !== 409 && r.status !== 422)) return r;
    await sleep(1500 * (attempt + 1));
  }
  return r;
}

// Read models.json, change it with `mutate(cfg)`, write it back (retrying on conflicts).
async function updateModelsJson(message, mutate) {
  for (let attempt = 0; attempt < 4; attempt++) {
    const r = await gh.getFile('models.json');
    if (!r.ok) throw new Error('Could not read models.json: ' + r.error);
    const cfg = JSON.parse(b64ToText(r.data.content));
    if (!cfg.models || typeof cfg.models !== 'object') cfg.models = {};
    mutate(cfg);
    const p = await gh.put('models.json', textToB64(JSON.stringify(cfg, null, 2) + '\n'), message, r.sha);
    if (p.ok) return cfg;
    if (p.status !== 409 || attempt === 3) throw new Error('Could not update models.json: ' + p.error);
    await sleep(1500 * (attempt + 1));
  }
}

// =====================================================================================
// Password lock: the GitHub token is stored in the repo only encrypted with the password
// (upload/vault.json: PBKDF2-SHA256 600k iterations → AES-256-GCM). The page itself is public,
// but nothing can be changed on the website without the token.
// =====================================================================================
const VAULT_FILE = 'upload/vault.json';
const KDF_ITER = 600000;
const enc = new TextEncoder();
const toB64 = (u8) => btoa(String.fromCharCode(...u8));
const fromB64 = (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
async function deriveKey(password, salt, iterations) {
  const base = await crypto.subtle.importKey('raw', enc.encode(password), 'PBKDF2', false, ['deriveKey']);
  return crypto.subtle.deriveKey({ name: 'PBKDF2', salt, iterations, hash: 'SHA-256' }, base,
    { name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt']);
}
async function sealVault(secret, password) {
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const key = await deriveKey(password, salt, KDF_ITER);
  const data = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, key, enc.encode(JSON.stringify(secret))));
  return { v: 1, kdf: 'PBKDF2-SHA256', iterations: KDF_ITER, cipher: 'AES-256-GCM', salt: toB64(salt), iv: toB64(iv), data: toB64(data) };
}
async function openVault(vault, password) {
  const key = await deriveKey(password, fromB64(vault.salt), vault.iterations || KDF_ITER);
  const plain = await crypto.subtle.decrypt({ name: 'AES-GCM', iv: fromB64(vault.iv) }, key, fromB64(vault.data));
  return JSON.parse(new TextDecoder().decode(plain));     // throws on a wrong password
}
async function fetchVault() {
  try {
    const r = await fetch(new URL('vault.json', location.href).href + '?t=' + Date.now(), { cache: 'no-store' });
    return r.ok ? await r.json() : null;
  } catch { return null; }
}
async function saveVault(password) {
  const vault = await sealVault({ token: settings.token, owner: settings.owner, repo: settings.repo, branch: settings.branch }, password);
  const r = await uploadFile(VAULT_FILE, textToB64(JSON.stringify(vault, null, 2) + '\n'), 'Update upload password');
  if (!r.ok) throw new Error('Could not save the password: ' + r.error);
  return vault;
}
const pwProblem = (pw, pw2) => (pw.length < 12 ? 'Use at least 12 characters.' : pw !== pw2 ? 'The two passwords are different.' : '');

let vaultCache = null;
function showLock(mode, note = '') {
  $('lock').hidden = false;
  $('lockLoading').hidden = mode !== 'loading';
  $('unlockForm').hidden = mode !== 'unlock';
  $('setupForm').hidden = mode !== 'setup';
  $('toUnlock').hidden = !vaultCache;
  $('setupIntro').textContent = vaultCache
    ? 'Set a new password with your GitHub token. The old password stops working.'
    : 'First-time setup: paste your GitHub token once and choose a password. Afterwards only the password is needed, on any device.';
  $('unlockMsg').textContent = mode === 'unlock' ? note : '';
  $('unlockMsg').className = 'msg bad';
  $('setupMsg').textContent = mode === 'setup' ? note : '';
  $('setupMsg').className = 'msg bad';
  if (mode === 'unlock') setTimeout(() => $('pwIn').focus(), 50);
  if (mode === 'setup') setTimeout(() => $('suToken').focus(), 50);
}
function unlocked(token) {
  settings.token = token;
  $('lock').hidden = true;
  $('pwIn').value = $('suPw').value = $('suPw2').value = $('suToken').value = '';
  refreshList(S.key || undefined);
}
function lockNow() {
  dropToken();
  S.models = {};
  S.collections = [];
  loadEntry('');
  showLock(vaultCache ? 'unlock' : 'setup');
}
$('unlockForm').addEventListener('submit', async (e) => {
  e.preventDefault();
  const pw = $('pwIn').value;
  if (!pw) return;
  $('unlockMsg').className = 'msg';
  $('unlockMsg').textContent = 'Unlocking…';
  try {
    const secret = await openVault(vaultCache, pw);
    Object.assign(settings, { owner: secret.owner || settings.owner, repo: secret.repo || settings.repo, branch: secret.branch || settings.branch });
    saveSettings();
    keepToken(secret.token, $('rememberChk').checked);
    unlocked(secret.token);
    const r = await gh.checkAccess();
    if (!r.ok) status('The saved GitHub token no longer works (' + r.error + '). Set up again with a new token.', 'bad');
  } catch {
    await sleep(800);                    // small delay against rapid guessing
    $('unlockMsg').className = 'msg bad';
    $('unlockMsg').textContent = 'Wrong password.';
    $('pwIn').select();
  }
});
$('setupForm').addEventListener('submit', async (e) => {
  e.preventDefault();
  const token = $('suToken').value.trim(), pw = $('suPw').value, pw2 = $('suPw2').value;
  const msg = $('setupMsg');
  msg.className = 'msg bad';
  if (!token) { msg.textContent = 'Paste your GitHub token.'; return; }
  const problem = pwProblem(pw, pw2);
  if (problem) { msg.textContent = problem; return; }
  msg.className = 'msg';
  msg.textContent = 'Checking the token…';
  settings.token = token;
  const r = await gh.checkAccess();
  if (!r.ok) { settings.token = ''; msg.className = 'msg bad'; msg.textContent = r.error; return; }
  msg.textContent = 'Encrypting and saving…';
  try {
    vaultCache = await saveVault(pw);
  } catch (err) { settings.token = ''; msg.className = 'msg bad'; msg.textContent = err.message; return; }
  saveSettings();
  keepToken(token, $('suRemember').checked);
  unlocked(token);
  status('Password saved. From now on, only the password is needed on any device (the website needs about a minute to pick it up).', 'good');
});
$('toSetup').onclick = () => showLock('setup');
$('toUnlock').onclick = () => showLock('unlock');
$('lockBtn').onclick = lockNow;
async function startLock() {
  showLock('loading');
  vaultCache = await fetchVault();
  const token = storedToken();
  if (token) { unlocked(token); return; }
  showLock(vaultCache ? 'unlock' : 'setup');
}

// =====================================================================================
// Status bar, toast, progress, dialogs
// =====================================================================================
let toastTimer = 0;
function status(msg, kind = '') {
  const s = $('statusText');
  s.textContent = msg; s.title = msg; s.className = kind;
  const t = $('toast');
  t.textContent = msg; t.className = kind; t.style.display = 'block';
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { t.style.display = 'none'; }, kind === 'bad' ? 10000 : 5000);
}
function progress(frac) {
  const p = $('progress');
  if (frac === null) { p.style.display = 'none'; return; }
  p.style.display = 'block';
  const pct = Math.round(Math.min(1, Math.max(0, frac)) * 100);
  p.firstElementChild.style.width = pct + '%';
  p.lastElementChild.textContent = pct + '%';
}

// Small modal: ask(title, text, {input, okText, cancelText}) → input text / true, or null when cancelled.
function ask(title, text, opts = {}) {
  const d = $('askDlg');
  $('askTitle').textContent = title;
  $('askText').textContent = text;
  const inp = $('askInput');
  inp.hidden = opts.input === undefined;
  inp.type = opts.password ? 'password' : 'text';
  inp.value = opts.input ?? '';
  $('askOk').textContent = opts.okText || 'OK';
  $('askCancel').textContent = opts.cancelText || 'Cancel';
  $('askCancel').hidden = opts.cancelText === false;
  return new Promise((resolve) => {
    const done = (v) => { d.close(); $('askOk').onclick = $('askCancel').onclick = inp.onkeydown = null; resolve(v); };
    $('askOk').onclick = () => done(opts.input !== undefined ? inp.value : true);
    $('askCancel').onclick = () => done(null);
    inp.onkeydown = (e) => { if (e.key === 'Enter') done(inp.value); };
    d.oncancel = (e) => { e.preventDefault(); done(null); };
    d.showModal();
    if (!inp.hidden) { inp.focus(); inp.select(); }
  });
}

// =====================================================================================
// Blender-style number field: drag left/right (Shift = finer, Ctrl = snap), click to type (maths ok)
// =====================================================================================
class NumField {
  constructor({ min, max, step, value, snap, clamp = false, onInput }) {
    Object.assign(this, { min, max, step, snap: snap || step * 10, clamp, onInput });
    this.decimals = step < 1 ? Math.min(4, Math.ceil(-Math.log10(step) - 1e-9)) : 0;
    this.el = document.createElement('div');
    this.el.className = 'num';
    this.fill = document.createElement('div');
    this.fill.className = 'fill';
    this.input = document.createElement('input');
    this.input.type = 'text';
    this.input.readOnly = true;
    this.input.inputMode = 'decimal';
    this.el.append(this.fill, this.input);
    this.value = value;
    this.render();
    let drag = null;
    this.el.addEventListener('pointerdown', (e) => {
      if (!this.input.readOnly) return;
      e.preventDefault();
      this.el.setPointerCapture(e.pointerId);
      drag = { x: e.clientX, moved: 0, start: this.value, acc: 0 };
    });
    this.el.addEventListener('pointermove', (e) => {
      if (!drag) return;
      const dx = e.clientX - drag.x;
      drag.x = e.clientX;
      drag.moved += Math.abs(dx);
      if (drag.moved < 3) return;
      let per = Math.max(this.step, (this.max - this.min) / 400);
      if (e.shiftKey) per *= 0.1;
      drag.acc += dx * per;
      let v = drag.start + drag.acc;
      if (e.ctrlKey || e.metaKey) v = Math.round(v / this.snap) * this.snap;
      this.set(v, true);
    });
    const end = () => {
      if (drag && drag.moved < 3) this.edit();
      drag = null;
    };
    this.el.addEventListener('pointerup', end);
    this.el.addEventListener('pointercancel', () => { drag = null; });
    this.input.addEventListener('keydown', (e) => {
      if (e.key === 'Enter') this.input.blur();
      if (e.key === 'Escape') { this.input.readOnly = true; this.render(); this.input.blur(); }
      e.stopPropagation();
    });
    this.input.addEventListener('blur', () => this.commit());
  }
  edit() { this.input.readOnly = false; this.input.focus(); this.input.select(); }
  commit() {
    if (this.input.readOnly) return;
    const t = this.input.value.trim().replace(/,/g, '.');
    if (/^[-+*/().\d\seE]+$/.test(t)) {
      try {
        const v = Function('"use strict";return (' + t + ')')();
        if (Number.isFinite(v)) this.set(v, true);
      } catch { /* not a valid expression */ }
    }
    this.input.readOnly = true;
    this.render();
  }
  set(v, fromUser = false) {
    if (this.clamp) v = Math.min(this.max, Math.max(this.min, v));
    v = +v.toFixed(this.decimals);
    this.value = v;
    this.render();
    if (fromUser && this.onInput) this.onInput(v);
  }
  render() {
    this.input.value = this.value.toFixed(this.decimals);
    const f = (this.value - this.min) / (this.max - this.min);
    this.fill.style.width = Math.min(100, Math.max(0, f * 100)) + '%';
  }
}

function row(parent, label, control, cls = '') {
  const r = document.createElement('div');
  r.className = 'row ' + cls;
  const l = document.createElement('label');
  l.textContent = label;
  r.append(l, control);
  parent.append(r);
  return r;
}
function colorInput(value, onInput) {
  const c = document.createElement('input');
  c.type = 'color';
  c.value = value;
  c.addEventListener('input', () => onInput(c.value));
  return c;
}

// =====================================================================================
// 3D preview (same look as the phone: AgX tone mapping, studio environment, hemisphere + sun)
// =====================================================================================
const vp = $('vp');
const renderer = new THREE.WebGLRenderer({ antialias: true });
renderer.setPixelRatio(Math.min(devicePixelRatio, 2));
renderer.outputColorSpace = THREE.SRGBColorSpace;
renderer.toneMapping = THREE.AgXToneMapping;
vp.prepend(renderer.domElement);
const scene = new THREE.Scene();
scene.background = new THREE.Color('#393939');
scene.environment = new THREE.PMREMGenerator(renderer).fromScene(new RoomEnvironment(), 0.04).texture;
const camera = new THREE.PerspectiveCamera(45, 1, 0.01, 200);
const orbit = new OrbitControls(camera, renderer.domElement);
orbit.enableDamping = true;
function frameView() {
  orbit.target.set(0, 0.3, 0);
  camera.position.set(1.35, 1.45, 1.95);
  orbit.update();
}
frameView();

const anchor = new THREE.Group();          // = the QR code / picture on the phone
scene.add(anchor);
const hemi = new THREE.HemisphereLight(0xffffff, 0x8a96a6, 1.6);
hemi.position.set(0, 1, 0);
scene.add(hemi);
const sun = new THREE.DirectionalLight(0xffffff, 2.2);
anchor.add(sun, sun.target);

// grid floor (X red, Z blue)
const grid = new THREE.GridHelper(12, 48, 0x5a5a5a, 0x474747);
grid.position.y = -0.006;
scene.add(grid);
for (const [a, b, col] of [[[-6, 0, 0], [6, 0, 0], 0xee5252], [[0, 0, -6], [0, 0, 6], 0x528cff]]) {
  const g = new THREE.BufferGeometry().setFromPoints([new THREE.Vector3(...a), new THREE.Vector3(...b)]);
  const l = new THREE.Line(g, new THREE.LineBasicMaterial({ color: col }));
  l.position.y = -0.005;
  scene.add(l);
}

// ground: stand-in QR code, or the trigger picture
const fakeQR = (() => {
  const n = 25, c = document.createElement('canvas');
  c.width = c.height = n;
  const g = c.getContext('2d');
  let s = 7;
  const r = () => (s = (s * 16807) % 2147483647) / 2147483647;
  for (let y = 0; y < n; y++) for (let x = 0; x < n; x++) { g.fillStyle = r() < 0.5 ? '#111' : '#fff'; g.fillRect(x, y, 1, 1); }
  for (const [ox, oy] of [[0, 0], [n - 7, 0], [0, n - 7]]) for (let y = 0; y < 7; y++) for (let x = 0; x < 7; x++) {
    const b = Math.max(Math.abs(x - 3), Math.abs(y - 3));
    g.fillStyle = b === 3 || b <= 1 ? '#111' : '#fff';
    g.fillRect(ox + x, oy + y, 1, 1);
  }
  const t = new THREE.CanvasTexture(c);
  t.magFilter = THREE.NearestFilter;
  t.colorSpace = THREE.SRGBColorSpace;
  return t;
})();
const ground = new THREE.Mesh(new THREE.PlaneGeometry(1, 1), new THREE.MeshBasicMaterial({ map: fakeQR }));
ground.rotation.x = -Math.PI / 2;
anchor.add(ground);
const paper = new THREE.Mesh(new THREE.PlaneGeometry(1.4, 1.4), new THREE.MeshBasicMaterial({ color: 0xffffff }));
paper.rotation.x = -Math.PI / 2;
paper.position.y = -0.002;
anchor.add(paper);
const shadowTex = (() => {
  const c = document.createElement('canvas');
  c.width = c.height = 128;
  const g = c.getContext('2d');
  const grd = g.createRadialGradient(64, 64, 0, 64, 64, 64);
  grd.addColorStop(0, 'rgba(0,0,0,1)');
  grd.addColorStop(1, 'rgba(0,0,0,0)');
  g.fillStyle = grd;
  g.fillRect(0, 0, 128, 128);
  return new THREE.CanvasTexture(c);
})();
const shadow = new THREE.Mesh(new THREE.PlaneGeometry(1.3, 1.3),
  new THREE.MeshBasicMaterial({ map: shadowTex, transparent: true, depthWrite: false, opacity: 0.55 }));
shadow.rotation.x = -Math.PI / 2;
shadow.position.y = 0.002;
anchor.add(shadow);

// wrap = the user's transform (same as the AR viewer); content = fitted model or video plane
const wrap = new THREE.Group();
anchor.add(wrap);
let content = null, mixer = null, videoMesh = null;

// transform gizmo
const tc = new TransformControls(camera, renderer.domElement);
tc.attach(wrap);
tc.setSize(0.9);
scene.add(tc.getHelper());

function resize() {
  const w = vp.clientWidth, h = vp.clientHeight;
  if (!w || !h) return;
  renderer.setSize(w, h, false);
  camera.aspect = w / h;
  camera.updateProjectionMatrix();
}
new ResizeObserver(resize).observe(vp);

const clock = new THREE.Clock();
renderer.setAnimationLoop(() => {
  const dt = clock.getDelta();
  orbit.update();
  if (mixer) mixer.update(dt);
  renderer.render(scene, camera);
});

// =====================================================================================
// Editing state
// =====================================================================================
const S = {
  models: {},          // models.json entries
  key: '',             // key being edited ('' = new)
  type: 'model',
  files: { model: null, video: null, target: null, textures: {} },   // files chosen on this device
  targetRemoved: false,
  remote: { file: '', video: '', target: '' },                       // what the entry currently uses
  tf: { p: [0, 0, 0], r: [0, 0, 0], s: [1, 1, 1] },
  light: { ...DEFAULT_LIGHTING }, lightDirty: false,
  overrides: {},       // material overrides: { '*': {...}, name: {...} }
  chroma: { ...DEFAULT_CHROMA },
  busy: false,
  collections: [],     // collection names, in order (models.json → "collections"); entries have "collection"
};
let loadToken = 0;      // cancels stale async loads when the selection changes

function setBusy(on) {
  S.busy = on;
  $('uploadBtn').disabled = on;
  $('deleteBtn').disabled = on || !S.key;
  $('qrBtn').disabled = on || !S.key;
}

// =====================================================================================
// Transform panel + gizmo + undo
// =====================================================================================
const tfFields = { p: [], r: [], s: [] };
{
  const box = $('tfFields');
  const axes = ['X', 'Y', 'Z'];
  axes.forEach((a, i) => tfFields.p.push(new NumField({ min: -5, max: 5, step: 0.001, snap: 0.1, value: 0, onInput: (v) => { S.tf.p[i] = v; fieldEdited(); } })));
  axes.forEach((a, i) => tfFields.r.push(new NumField({ min: -180, max: 180, step: 0.1, snap: 15, value: 0, onInput: (v) => { S.tf.r[i] = v; fieldEdited(); } })));
  axes.forEach((a, i) => tfFields.s.push(new NumField({ min: 0, max: 5, step: 0.001, snap: 0.1, value: 1, onInput: (v) => {
    if ($('uniformChk').checked) { S.tf.s = [v, v, v]; tfFields.s.forEach((f) => f.set(v)); } else S.tf.s[i] = v;
    fieldEdited();
  } })));
  axes.forEach((a, i) => row(box, 'Position ' + a, tfFields.p[i].el));
  axes.forEach((a, i) => row(box, 'Rotation ' + a + ' °', tfFields.r[i].el));
  axes.forEach((a, i) => row(box, 'Scale ' + a, tfFields.s[i].el));
}
function applyTransform() {
  wrap.position.fromArray(S.tf.p);
  wrap.rotation.set(S.tf.r[0] * DEG, S.tf.r[1] * DEG, S.tf.r[2] * DEG, 'XYZ');
  wrap.scale.fromArray(S.tf.s);
}
function showTransform() {
  for (let i = 0; i < 3; i++) { tfFields.p[i].set(S.tf.p[i]); tfFields.r[i].set(S.tf.r[i]); tfFields.s[i].set(S.tf.s[i]); }
}
function readTransformFromWrap() {
  S.tf.p = wrap.position.toArray().map((v) => +v.toFixed(4));
  const e = new THREE.Euler().setFromQuaternion(wrap.quaternion, 'XYZ');
  S.tf.r = [e.x, e.y, e.z].map((v) => +(v / DEG).toFixed(2));
  S.tf.s = wrap.scale.toArray().map((v) => +v.toFixed(4));
  showTransform();
}

// undo / redo (transform only, like the PC app)
let undoStack = [], redoStack = [], committed = null, changeOpen = false, editTimer = 0;
const snap = () => JSON.stringify({ tf: S.tf, u: $('uniformChk').checked });
function beginChange() {
  if (changeOpen) return;
  changeOpen = true;
  if (committed === null) committed = snap();
  if (undoStack[undoStack.length - 1] !== committed) {
    undoStack.push(committed);
    if (undoStack.length > UNDO_LIMIT) undoStack.shift();
  }
  redoStack = [];
  updateUndoButtons();
}
function endChange() {
  clearTimeout(editTimer);
  changeOpen = false;
  committed = snap();
  if (undoStack[undoStack.length - 1] === committed) undoStack.pop();
  updateUndoButtons();
}
function fieldEdited() {
  beginChange();
  applyTransform();
  clearTimeout(editTimer);
  editTimer = setTimeout(endChange, 700);
}
function restore(s) {
  const o = JSON.parse(s);
  S.tf = o.tf;
  $('uniformChk').checked = o.u;
  applyTransform();
  showTransform();
}
function undo() {
  if (changeOpen) endChange();
  if (!undoStack.length) return status('Nothing to undo.');
  redoStack.push(snap());
  committed = undoStack.pop();
  restore(committed);
  updateUndoButtons();
}
function redo() {
  if (changeOpen) endChange();
  if (!redoStack.length) return status('Nothing to redo.');
  undoStack.push(snap());
  committed = redoStack.pop();
  restore(committed);
  updateUndoButtons();
}
function clearHistory() { undoStack = []; redoStack = []; changeOpen = false; committed = snap(); updateUndoButtons(); }
function updateUndoButtons() { $('undoBtn').disabled = !undoStack.length; $('redoBtn').disabled = !redoStack.length; }

// gizmo: snapping (Ctrl or the magnet toggle), precise (Shift), uniform scale
const keys = { ctrl: false, shift: false };
let snapAlways = false, dragStart = null;
for (let pct = 5; pct <= 100; pct += 5) $('snapSel').add(new Option(pct + '%', pct));
$('snapSel').selectedIndex = Math.min(19, Math.max(0, settings.snap ?? 1));
const snapFrac = () => (+$('snapSel').value) / 100;
function updateSnap() {
  const on = keys.ctrl || snapAlways;
  const f = snapFrac();
  tc.setTranslationSnap(on ? f : null);
  tc.setRotationSnap(on ? f * 90 * DEG : null);
  tc.setScaleSnap(on ? f : null);
  $('snapSel').title = `move ${f.toFixed(2)} · scale ${f.toFixed(2)} · rotate ${+(f * 90).toFixed(1)}°`;
}
updateSnap();
tc.addEventListener('dragging-changed', (e) => {
  orbit.enabled = !e.value;
  if (e.value) {
    beginChange();
    dragStart = { p: wrap.position.clone(), q: wrap.quaternion.clone(), s: wrap.scale.clone() };
  } else {
    dragStart = null;
    readTransformFromWrap();
    endChange();
  }
});
tc.addEventListener('objectChange', () => {
  if (dragStart && keys.shift) {               // precise: 10× smaller change
    wrap.position.lerpVectors(dragStart.p, wrap.position.clone(), 0.1);
    wrap.quaternion.slerpQuaternions(dragStart.q, wrap.quaternion.clone(), 0.1);
    wrap.scale.lerpVectors(dragStart.s, wrap.scale.clone(), 0.1);
  }
  if (dragStart && tc.mode === 'scale' && $('uniformChk').checked) {
    const r = [0, 1, 2].map((i) => wrap.scale.getComponent(i) / dragStart.s.getComponent(i));
    const k = r.reduce((a, b) => (Math.abs(b - 1) > Math.abs(a - 1) ? b : a), 1);
    wrap.scale.copy(dragStart.s).multiplyScalar(k);
  }
  readTransformFromWrap();
});
function setMode(mode) {
  tc.setMode(mode);
  document.querySelectorAll('#tools button').forEach((b) => b.classList.toggle('on', b.dataset.mode === mode));
}

// =====================================================================================
// Lighting panel (same maths as the AR viewer)
// =====================================================================================
const lightUI = {};
{
  const box = $('lightFields');
  const num = (k, label, min, max, step) => {
    lightUI[k] = new NumField({ min, max, step, value: DEFAULT_LIGHTING[k], onInput: (v) => { S.light[k] = v; S.lightDirty = true; applyLighting(); } });
    row(box, label, lightUI[k].el);
  };
  const col = (k, label) => {
    lightUI[k] = colorInput(DEFAULT_LIGHTING[k], (v) => { S.light[k] = v; S.lightDirty = true; applyLighting(); });
    row(box, label, lightUI[k]);
  };
  num('ambient', 'Ambient light', 0, 6, 0.05);
  col('ambientColor', 'Ambient colour');
  num('sun', 'Sun light', 0, 10, 0.05);
  col('sunColor', 'Sun colour');
  num('sunAzimuth', 'Sun direction °', -180, 180, 1);
  num('sunElevation', 'Sun height °', 0, 90, 1);
  num('exposure', 'Exposure', 0.1, 4, 0.05);
  num('environment', 'Reflections', 0, 3, 0.05);
  num('shadow', 'Ground shadow', 0, 1, 0.05);
}
function applyLighting() {
  const L = S.light;
  hemi.intensity = L.ambient; hemi.color.set(L.ambientColor);
  sun.intensity = L.sun; sun.color.set(L.sunColor);
  const az = L.sunAzimuth * DEG, el = L.sunElevation * DEG;
  sun.position.set(Math.sin(az) * Math.cos(el), Math.sin(el), Math.cos(az) * Math.cos(el)).multiplyScalar(5);
  renderer.toneMappingExposure = L.exposure;
  scene.environmentIntensity = L.environment;
  shadow.material.opacity = L.shadow;
}
function showLighting() {
  for (const [k, c] of Object.entries(lightUI)) {
    if (c instanceof NumField) c.set(+S.light[k]); else c.value = S.light[k];
  }
  applyLighting();
}

// =====================================================================================
// Materials (overrides applied to copies of the model's materials, like the AR viewer)
// =====================================================================================
let matRecs = [];       // { orig, clone, name }
const texCache = {};    // 'local:<name>' or repo path → THREE.Texture
let isFbx = false;
const matUI = {};
{
  const box = $('matFields');
  const sel = () => $('matSel').value;
  const set = (field, v) => { (S.overrides[sel()] ||= {})[field] = v; applyMaterials(); };
  matUI.color = colorInput('#ffffff', (v) => set('color', v)); row(box, 'Base colour', matUI.color);
  matUI.metalness = new NumField({ min: 0, max: 1, step: 0.01, clamp: true, value: 0, onInput: (v) => set('metalness', v) }); row(box, 'Metalness', matUI.metalness.el);
  matUI.roughness = new NumField({ min: 0, max: 1, step: 0.01, clamp: true, value: 1, onInput: (v) => set('roughness', v) }); row(box, 'Roughness', matUI.roughness.el);
  matUI.emissive = colorInput('#000000', (v) => set('emissive', v)); row(box, 'Glow colour', matUI.emissive);
  matUI.emissiveIntensity = new NumField({ min: 0, max: 20, step: 0.1, value: 1, onInput: (v) => set('emissiveIntensity', v) }); row(box, 'Glow strength', matUI.emissiveIntensity.el);
  matUI.opacity = new NumField({ min: 0, max: 1, step: 0.01, clamp: true, value: 1, onInput: (v) => set('opacity', v) }); row(box, 'Opacity', matUI.opacity.el);
}
function collectMaterials(root) {
  matRecs = [];
  const copies = new Map();
  root.traverse((o) => {
    if (!o.isMesh || !o.material) return;
    const list = Array.isArray(o.material) ? o.material : [o.material];
    const out = list.map((m) => {
      if (!copies.has(m)) {
        const c = m.clone();
        copies.set(m, c);
        matRecs.push({ orig: m, clone: c, name: m.name || '' });
      }
      return copies.get(m);
    });
    o.material = Array.isArray(o.material) ? out : out[0];
  });
  const names = [...new Set(matRecs.map((r) => r.name).filter(Boolean))].sort();
  const s = $('matSel');
  const prev = s.value;
  s.innerHTML = '';
  s.add(new Option('All materials', '*'));
  for (const n of names) s.add(new Option(n, n));
  s.value = names.includes(prev) ? prev : '*';
}
function applyMaterials() {
  for (const rec of matRecs) {
    const c = rec.clone;
    c.copy(rec.orig);
    const ov = { ...(S.overrides['*'] || {}), ...(S.overrides[rec.name] || {}) };
    if (ov.color != null && c.color) c.color.set(ov.color);
    if (ov.metalness != null && 'metalness' in c) c.metalness = ov.metalness;
    if (ov.roughness != null && 'roughness' in c) c.roughness = ov.roughness;
    if (ov.emissive != null && c.emissive) c.emissive.set(ov.emissive);
    if (ov.emissiveIntensity != null && 'emissiveIntensity' in c) c.emissiveIntensity = ov.emissiveIntensity;
    if (ov.opacity != null) { c.opacity = ov.opacity; c.transparent = ov.opacity < 1; c.depthWrite = ov.opacity >= 1; }
    if (ov.map === '') c.map = null;
    else if (ov.map && texCache[ov.map]) c.map = texCache[ov.map];
    c.needsUpdate = true;
  }
  showMaterialUI();
}
function showMaterialUI() {
  const name = $('matSel').value || '*';
  const rec = matRecs.find((r) => name === '*' || r.name === name);
  const c = rec ? rec.clone : null;
  matUI.color.value = c && c.color ? '#' + c.color.getHexString() : '#ffffff';
  matUI.metalness.set(c && 'metalness' in c ? c.metalness : 0);
  matUI.roughness.set(c && 'roughness' in c ? c.roughness : 1);
  matUI.emissive.value = c && c.emissive ? '#' + c.emissive.getHexString() : '#000000';
  matUI.emissiveIntensity.set(c && 'emissiveIntensity' in c ? c.emissiveIntensity : 1);
  matUI.opacity.set(c ? c.opacity : 1);
  const ov = { ...(S.overrides['*'] || {}), ...(name === '*' ? {} : S.overrides[name] || {}) };
  $('texName').textContent = ov.map === undefined ? '(original)' : ov.map === '' ? '(removed)' : ov.map.replace(/^local:/, '');
}
async function loadTexture(key, url) {
  const t = await new THREE.TextureLoader().loadAsync(url);
  t.colorSpace = THREE.SRGBColorSpace;
  t.flipY = isFbx;          // glTF textures aren't flipped; FBX ones are
  texCache[key] = t;
  return t;
}
async function fetchRemoteTextures(token) {
  for (const ov of Object.values(S.overrides)) {
    const m = ov.map;
    if (!m || m.startsWith('local:') || texCache[m]) continue;
    try {
      const url = m.startsWith('http') ? m : objUrl(await gh.getBlob(m));
      if (token !== loadToken) return;
      await loadTexture(m, url);
    } catch { /* missing texture: keep original */ }
  }
  if (token === loadToken) applyMaterials();
}

// =====================================================================================
// Video (green screen) panel
// =====================================================================================
const chromaUI = {};
{
  const box = $('chromaFields');
  const num = (k, label, min, max, step) => {
    chromaUI[k] = new NumField({ min, max, step, clamp: true, value: DEFAULT_CHROMA[k], onInput: (v) => { S.chroma[k] = v; updateChroma(); } });
    row(box, label, chromaUI[k].el);
  };
  num('similarity', 'Similarity', 0, 1, 0.01);
  num('smoothness', 'Edge softness', 0, 0.5, 0.005);
  num('spill', 'Spill removal', 0, 0.5, 0.005);
}
function updateChroma() {
  S.chroma.enabled = $('keyChk').checked;
  S.chroma.color = $('keyColor').value;
  if (videoMesh) setChroma(THREE, videoMesh.material, S.chroma);
}
function showChroma() {
  $('keyChk').checked = !!S.chroma.enabled;
  $('keyColor').value = S.chroma.color;
  for (const k of ['similarity', 'smoothness', 'spill']) chromaUI[k].set(+S.chroma[k]);
  updateChroma();
}
const videoEl = document.createElement('video');
videoEl.muted = true; videoEl.loop = true; videoEl.playsInline = true; videoEl.crossOrigin = 'anonymous';
videoEl.style.cssText = 'position:fixed;width:2px;height:2px;opacity:0;pointer-events:none;left:0;top:0';
document.body.append(videoEl);

let picking = false;
function setPicking(on) {
  picking = on && !!videoMesh;
  $('pickHint').style.display = picking ? 'block' : 'none';
  $('pickBtn').classList.toggle('on', picking);
  renderer.domElement.style.cursor = picking ? 'crosshair' : '';
}
// picking runs before the gizmo/orbit handlers (capture phase)
renderer.domElement.addEventListener('pointerdown', (e) => {
  if (!picking) return;
  e.stopImmediatePropagation();
  e.preventDefault();
  const rect = renderer.domElement.getBoundingClientRect();
  const ndc = new THREE.Vector2(((e.clientX - rect.left) / rect.width) * 2 - 1, -((e.clientY - rect.top) / rect.height) * 2 + 1);
  const ray = new THREE.Raycaster();
  ray.setFromCamera(ndc, camera);
  const hit = ray.intersectObject(videoMesh)[0];
  if (!hit || !videoEl.videoWidth) return status('Click on the video itself.');
  const vw = videoEl.videoWidth, vh = videoEl.videoHeight;
  const c = document.createElement('canvas');
  c.width = vw; c.height = vh;
  const g = c.getContext('2d', { willReadFrequently: true });
  g.drawImage(videoEl, 0, 0, vw, vh);
  const x = Math.min(vw - 3, Math.max(2, Math.round(hit.uv.x * vw))), y = Math.min(vh - 3, Math.max(2, Math.round((1 - hit.uv.y) * vh)));
  const d = g.getImageData(x - 2, y - 2, 5, 5).data;
  let r = 0, gg = 0, b = 0;
  for (let i = 0; i < d.length; i += 4) { r += d[i]; gg += d[i + 1]; b += d[i + 2]; }
  const n = d.length / 4;
  const hex = '#' + [r, gg, b].map((v) => Math.round(v / n).toString(16).padStart(2, '0')).join('');
  $('keyColor').value = hex;
  $('keyChk').checked = true;
  updateChroma();
  setPicking(false);
  status(`Key colour ${hex} picked. Adjust Similarity / Edge softness if edges remain.`, 'good');
}, true);

// =====================================================================================
// Loading content into the preview
// =====================================================================================
// ---- Per-project resources: released when another project is opened, so nothing carries over ----
let projectUrls = [];   // blob: URLs made for the open project (downloads and chosen files)
function objUrl(blob) { const u = URL.createObjectURL(blob); projectUrls.push(u); return u; }
function disposeMaterial(m) {
  if (!m) return;
  for (const v of Object.values(m)) if (v && v.isTexture) v.dispose();
  if (m.uniforms) for (const u of Object.values(m.uniforms)) if (u.value && u.value.isTexture) u.value.dispose();
  m.dispose();
}
// Free the GPU memory of the previewed model / video (geometry, materials, textures).
function disposeContent() {
  if (content) content.traverse((o) => {
    if (o.geometry) o.geometry.dispose();
    if (o.material) (Array.isArray(o.material) ? o.material : [o.material]).forEach(disposeMaterial);
  });
  for (const r of matRecs) { disposeMaterial(r.orig); disposeMaterial(r.clone); }
}
let entryGen = 0;       // changes whenever another project is opened; late downloads for the old one are dropped
function releaseProject() {
  entryGen++;
  loadToken++;          // cancels model / video / texture loads still running for the old project
  clearContent();
  videoEl.removeAttribute('src'); videoEl.load();   // drop the old video from memory
  for (const k of Object.keys(texCache)) { texCache[k].dispose(); delete texCache[k]; }
  setGroundPicture(null);
  $('targetThumb').removeAttribute('src');
  for (const u of projectUrls) URL.revokeObjectURL(u);
  projectUrls = [];
}

function clearContent() {
  disposeContent();
  if (content) { wrap.remove(content); content = null; }
  mixer = null; videoMesh = null; matRecs = [];
  videoEl.pause();
  setPicking(false);
  collectMaterials(new THREE.Group());
  shadow.visible = true;
}
function fitModel(obj) {
  const box = new THREE.Box3().setFromObject(obj);
  const size = box.getSize(new THREE.Vector3());
  obj.scale.multiplyScalar(0.9 / Math.max(size.x, size.z, size.y * 0.8, 1e-6));
  const box2 = new THREE.Box3().setFromObject(obj);
  const c = box2.getCenter(new THREE.Vector3());
  obj.position.x -= c.x; obj.position.z -= c.z; obj.position.y -= box2.min.y;
  return obj;
}
async function showModel(url, ext, token) {
  clearContent();
  isFbx = ext === 'fbx';
  status('Loading model…');
  try {
    let sceneObj, clips;
    if (isFbx) { const g = await new FBXLoader().loadAsync(url); sceneObj = g; clips = g.animations || []; }
    else { const g = await new GLTFLoader().loadAsync(url); sceneObj = g.scene; clips = g.animations; }
    if (token !== loadToken) return;
    const obj = fitModel(cloneSkinned(sceneObj));
    collectMaterials(obj);
    content = new THREE.Group();
    content.add(obj);
    wrap.add(content);
    if (clips.length) {
      const a = $('animIn').value.trim();
      const clip = a === '' ? clips[0] : /^\d+$/.test(a) ? clips[+a] : THREE.AnimationClip.findByName(clips, a);
      if (clip) { mixer = new THREE.AnimationMixer(obj); mixer.clipAction(clip).play(); }
    }
    applyMaterials();
    await fetchRemoteTextures(token);
    status('Model loaded. Adjust it, then Upload.');
  } catch (e) {
    console.error(e);
    if (token === loadToken) status("Couldn't load this model for the preview: " + e.message, 'bad');
  }
}
async function showVideo(url, token) {
  clearContent();
  status('Loading video…');
  videoEl.src = url;
  videoEl.loop = $('loopChk').checked;
  try {
    await new Promise((res, rej) => {
      videoEl.onloadeddata = () => res();
      videoEl.onerror = () => rej(new Error('this browser cannot play the video'));
      videoEl.load();
    });
  } catch (e) {
    if (token === loadToken) status("Couldn't play this video: " + e.message + '. Use .mp4 (H.264).', 'bad');
    return;
  }
  if (token !== loadToken) return;
  const tex = new THREE.VideoTexture(videoEl);
  tex.colorSpace = THREE.SRGBColorSpace;
  const aspect = (videoEl.videoHeight || 9) / (videoEl.videoWidth || 16);
  videoMesh = new THREE.Mesh(new THREE.PlaneGeometry(1, aspect), createVideoMaterial(THREE, tex, S.chroma));
  videoMesh.renderOrder = 2;
  content = new THREE.Group();
  content.add(videoMesh);
  wrap.add(content);
  placeVideo();
  shadow.visible = false;
  videoEl.play().catch(() => {});
  status('Video loaded. Set up the green screen in the Video tab, then Upload.');
}
function placeVideo() {
  if (!videoMesh) return;
  const aspect = videoMesh.geometry.parameters.height;
  videoMesh.rotation.set(0, 0, 0);
  videoMesh.position.set(0, 0, 0);
  if ($('placeSel').value === 'upright') videoMesh.position.y = aspect / 2;
  else { videoMesh.rotation.x = -Math.PI / 2; videoMesh.position.y = 0.002; }
}
async function urlFor(path) {
  return path.startsWith('http') ? path : objUrl(await gh.getBlob(path));
}
async function refreshPreview() {
  const token = ++loadToken;
  if (S.type === 'video') {
    if (S.files.video) return showVideo(objUrl(S.files.video), token);
    if (S.remote.video) {
      try { return showVideo(await urlFor(S.remote.video), token); } catch (e) { return status('Could not download the video: ' + e.message, 'bad'); }
    }
    clearContent();
    return;
  }
  if (S.files.model) return showModel(objUrl(S.files.model), S.files.model.name.split('.').pop().toLowerCase(), token);
  if (S.remote.file && S.remote.file !== 'builtin') {
    try { return showModel(await urlFor(S.remote.file), S.remote.file.split('?')[0].split('.').pop().toLowerCase(), token); }
    catch (e) { return status('Could not download the model: ' + e.message, 'bad'); }
  }
  clearContent();
  if (S.remote.file === 'builtin') status("This is the website's built-in crystal (nothing to preview).");
}

// trigger picture on the ground + recognisability check (uses the AR viewer's own detector)
// Put a picture on the ground (img), or the stand-in QR code (null). Frees the previous picture.
function setGroundPicture(img) {
  const old = ground.material.map;
  if (old && old !== fakeQR) old.dispose();
  ground.geometry.dispose();
  if (!img) {
    ground.geometry = new THREE.PlaneGeometry(1, 1);
    ground.material.map = fakeQR;
    paper.visible = true;
  } else {
    const t = new THREE.Texture(img);
    t.colorSpace = THREE.SRGBColorSpace;
    t.needsUpdate = true;
    ground.geometry = new THREE.PlaneGeometry(1, img.naturalHeight / img.naturalWidth);
    ground.material.map = t;
    paper.visible = false;
  }
  ground.material.needsUpdate = true;
}
let targetGen = 0;
async function showTarget(url) {
  const gen = ++targetGen;    // only the latest call may change the picture
  if (!url) {
    setGroundPicture(null);
    $('targetThumb').hidden = true;
    $('targetHint').textContent = '';
    return;
  }
  const img = new Image();
  img.crossOrigin = 'anonymous';
  img.src = url;
  await img.decode();
  if (gen !== targetGen) return;   // another project / picture was chosen meanwhile
  setGroundPicture(img);
  $('targetThumb').src = url;
  $('targetThumb').hidden = false;
  // how many distinctive points the phone will find in it
  try {
    const s = Math.min(1, 640 / Math.max(img.naturalWidth, img.naturalHeight));
    const w = Math.round(img.naturalWidth * s), h = Math.round(img.naturalHeight * s);
    const c = document.createElement('canvas');
    c.width = w; c.height = h;
    const g = c.getContext('2d', { willReadFrequently: true });
    g.drawImage(img, 0, 0, w, h);
    const prep = window.ImageTarget.prepareTarget(window.ImageTarget.rgbaToGray(g.getImageData(0, 0, w, h).data, w, h), w, h);
    const hint = $('targetHint');
    if (prep.n < 350) { hint.className = 'note bad'; hint.textContent = `Only ${prep.n} recognisable details – phones may struggle. Choose a busier, higher-contrast picture.`; }
    else if (prep.n < 900) { hint.className = 'note warn'; hint.textContent = `${prep.n} recognisable details – should work when printed large and well lit.`; }
    else { hint.className = 'note good'; hint.textContent = `${prep.n} recognisable details – good for recognition.`; }
  } catch { /* detector not available */ }
}

// =====================================================================================
// Form: content type, names, files
// =====================================================================================
const cleanKey = (s) => s.normalize('NFD').replace(/[̀-ͯ]/g, '').replace(/[đĐ]/g, 'd').toLowerCase()
  .replace(/\s+/g, '-').replace(/[^a-z0-9_-]/g, '');
const slugName = (s) => cleanKey(s).replace(/-+/g, '-').replace(/^-|-$/g, '');
let keyTouched = false;

function setType(t) {
  S.type = t;
  $('typeSel').value = t;
  document.querySelectorAll('.only-model').forEach((e) => { e.hidden = t !== 'model'; });
  document.querySelectorAll('.only-video').forEach((e) => { e.hidden = t !== 'video'; });
  const page = document.querySelector('#ptabs button.on')?.dataset.page;
  if ((t === 'video' && (page === 'lighting' || page === 'material')) || (t === 'model' && page === 'video')) showPage('content');
}
function showPage(name) {
  document.querySelectorAll('#ptabs button').forEach((b) => b.classList.toggle('on', b.dataset.page === name));
  document.querySelectorAll('.page').forEach((p) => p.classList.toggle('on', p.id === 'page-' + name));
  $('ptitle').textContent = document.querySelector(`#ptabs button[data-page="${name}"]`).title;
}

function loadEntry(key) {
  releaseProject();
  const gen = entryGen;
  const e = key ? JSON.parse(JSON.stringify(S.models[key] || {})) : {};
  S.key = key;
  S.files = { model: null, video: null, target: null, textures: {} };
  S.targetRemoved = false;
  S.remote = { file: e.file || '', video: e.video || '', target: e.target || '' };
  keyTouched = !!key;
  $('nameIn').value = e.name || '';
  $('keyIn').value = key;
  $('animIn').value = e.animation !== undefined ? String(e.animation) : '';
  fillCollSel(e.collection || '');
  $('modelName').textContent = e.file || 'No file chosen';
  $('videoName').textContent = e.video || 'No video chosen';
  $('targetName').textContent = e.target || 'None – shown by its QR code only';
  // transform (older entries used rotationY / offsetY)
  const sc = e.scale ?? 1;
  S.tf = {
    p: (e.position || [0, e.offsetY || 0, 0]).map(Number),
    r: (e.rotation || [0, e.rotationY || 0, 0]).map(Number),
    s: Array.isArray(sc) ? sc.map(Number) : [sc, sc, sc],
  };
  $('uniformChk').checked = !Array.isArray(sc) || (sc[0] === sc[1] && sc[1] === sc[2]);
  applyTransform();
  showTransform();
  clearHistory();
  S.light = { ...DEFAULT_LIGHTING, ...(e.lighting || {}) };
  S.lightDirty = !!e.lighting;
  showLighting();
  S.overrides = JSON.parse(JSON.stringify(e.materials || {}));
  S.chroma = { ...DEFAULT_CHROMA, ...(e.chromaKey || {}) };
  showChroma();
  $('placeSel').value = e.videoPlacement === 'upright' ? 'upright' : 'flat';
  $('loopChk').checked = e.loop !== false;
  $('soundChk').checked = !!e.sound;
  setType(e.type === 'video' ? 'video' : 'model');
  $('qrChk').checked = e.trigger !== 'picture';
  updateQrChk();
  $('vpTitle').textContent = key ? 'Edit: ' + (e.name || key) : 'New content';
  $('draftChk').checked = !!e.draft;
  $('videoLighter').hidden = true;
  updateUploadLabel();
  setBusy(S.busy);
  renderList();
  refreshPreview();
  showTarget('');
  if (S.remote.target) {
    urlFor(S.remote.target)
      .then((u) => { if (gen === entryGen) return showTarget(u); })
      .catch(() => { if (gen === entryGen) showTarget(''); });
  }
}

function updateUploadLabel() {
  $('uploadLbl').textContent = $('draftChk').checked ? 'Save draft' : S.key ? 'Save changes' : 'Upload';
}

function pickModel(file) {
  if (!/\.(glb|fbx)$/i.test(file.name)) return status('Choose a .glb or .fbx file.', 'bad');
  S.files.model = file;
  $('modelName').textContent = file.name;
  if (!$('nameIn').value.trim()) { $('nameIn').value = file.name.replace(/\.[^.]+$/, '').replace(/[_-]+/g, ' '); nameChanged(); }
  // a different model has different materials: keep only the "all materials" settings
  S.overrides = S.overrides['*'] ? { '*': S.overrides['*'] } : {};
  S.files.textures = {};
  setType('model');
  refreshPreview();
  if (file.size > MAX_MB * 1048576) status(`${file.name} is ${(file.size / 1048576).toFixed(0)} MB – the limit is ${MAX_MB} MB.`, 'bad');
}
// .mov files and big videos: offer to convert them to a light MP4 first
const needsLighter = (f) => canConvert() && isContainerSupported(f.name) && (!/\.mp4$/i.test(f.name) || f.size > 30 * 1048576);
function pickVideo(file, opts = {}) {
  if (!opts.checked && needsLighter(file)) { offerConvert(file, false); return; }
  S.files.video = file;
  const convertible = canConvert() && isContainerSupported(file.name);
  $('videoLighter').hidden = !convertible;
  $('videoName').textContent = file.name;
  if (!$('nameIn').value.trim()) { $('nameIn').value = file.name.replace(/\.[^.]+$/, '').replace(/[_-]+/g, ' '); nameChanged(); }
  setType('video');
  // the message about this file is shown once the preview has loaded (which sets its own message)
  const mb = file.size / 1048576, fix = convertible ? ' Use “Make lighter…” to convert it.' : ' Export it at 720p first.';
  let note = opts.note || '', kind = opts.noteKind || 'good';
  if (mb > MAX_MB) { note = `${file.name} is ${mb.toFixed(0)} MB – the limit is ${MAX_MB} MB.` + fix; kind = 'bad'; }
  else if (!/\.(mp4|m4v)$/i.test(file.name)) { note = `${file.name} is not an MP4 – it may not play on Android phones.` + (convertible ? fix : ' Export an MP4.'); kind = 'warn'; }
  else if (mb > 30 && !note) { note = `${file.name} is ${mb.toFixed(0)} MB – it will work, but under 30 MB loads faster on phones.` + (convertible ? fix : ''); kind = 'warn'; }
  refreshPreview().then(() => { if (note && S.files.video === file) status(note, kind); });
}
// ---------- Convert dialog ----------
let convAbort = null;
function offerConvert(file, manual) {
  const d = $('convDlg'), mb = file.size / 1048576, isMp4 = /\.(mp4|m4v)$/i.test(file.name);
  const fmt = (v) => v.toFixed(v < 10 ? 1 : 0);
  $('convInfo').textContent = `${file.name} · ${fmt(mb)} MB. ` +
    (isMp4 ? (mb > 30 ? 'Big videos take long to load on phones. ' : '') : 'Phones (especially Android) play MP4 best. ') +
    'Converting makes a small H.264 MP4 that plays smoothly in AR. Your original file is not changed.';
  const q = $('convQ');
  q.innerHTML = '';
  for (const [k, v] of Object.entries(QUALITIES)) q.add(new Option(v.label, k));
  q.value = QUALITIES[settings.convQ] ? settings.convQ : '720';
  q.disabled = false;
  $('convProg').hidden = true;
  $('convBar').style.width = '0';
  $('convMsg').textContent = '';
  $('convMsg').className = '';
  const go = $('convGo'), skip = $('convSkip'), cancel = $('convCancel');
  go.hidden = false; go.disabled = false;
  skip.hidden = manual; skip.disabled = mb > MAX_MB;
  skip.title = mb > MAX_MB ? `Over the ${MAX_MB} MB limit – convert it` : '';
  const idle = () => { convAbort = null; go.disabled = false; q.disabled = false; skip.disabled = mb > MAX_MB; };

  skip.onclick = () => { d.close(); pickVideo(file, { checked: true }); };
  cancel.onclick = () => { if (convAbort) convAbort.abort(); else d.close(); };
  d.oncancel = (e) => { e.preventDefault(); cancel.onclick(); };
  go.onclick = async () => {
    settings.convQ = q.value; saveSettings();
    convAbort = new AbortController();
    go.disabled = true; q.disabled = true; skip.disabled = true;
    $('convProg').hidden = false;
    $('convMsg').textContent = '';
    const t0 = performance.now();
    try {
      const r = await convertVideo(file, { quality: q.value, signal: convAbort.signal, onProgress: (p) => {
        $('convBar').style.width = Math.round(p.frac * 100) + '%';
        const sec = (performance.now() - t0) / 1000;
        const left = p.frac > 0.03 ? Math.max(0, sec / p.frac * (1 - p.frac)) : null;
        $('convStat').textContent = `${p.phase} ${Math.round(p.frac * 100)}%` +
          (p.speed ? ` · ${p.speed.toFixed(1)}× real time` : '') + (left !== null && p.frac < 1 ? ` · about ${Math.ceil(left)} s left` : '');
      } });
      const outMb = r.file.size / 1048576;
      if (outMb > MAX_MB) {
        $('convMsg').className = 'bad';
        $('convMsg').textContent = `The result is still ${fmt(outMb)} MB (limit ${MAX_MB} MB). Choose a lower quality, or shorten the video.`;
        idle();
        return;
      }
      d.close();
      convAbort = null;
      pickVideo(r.file, { checked: true, noteKind: r.notes.length ? 'warn' : 'good',
        note: `Converted: ${fmt(mb)} MB → ${fmt(outMb)} MB (${r.width}×${r.height}, ${r.fps} fps).` + (r.notes.length ? ' ' + r.notes.join(' ') : '') });
    } catch (e) {
      if (e.kind === 'cancel') { d.close(); convAbort = null; status('Conversion cancelled.'); return; }
      console.error(e);
      $('convMsg').className = 'bad';
      $('convMsg').textContent = e.message;
      if (['codec', 'browser', 'container'].includes(e.kind)) go.hidden = true;
      $('convProg').hidden = true;
      idle();
    }
  };
  d.showModal();
}

// "picture only" needs a trigger picture
const hasTarget = () => !!(S.files.target || (S.remote.target && !S.targetRemoved));
function updateQrChk() {
  const t = hasTarget();
  $('qrChk').disabled = !t;
  if (!t) $('qrChk').checked = true;
}
function pickTarget(file) {
  S.files.target = file;
  S.targetRemoved = false;
  setTimeout(updateQrChk);
  $('targetName').textContent = file.name;
  showTarget(objUrl(file));
}
async function pickTexture(file) {
  const sel = $('matSel').value || '*';
  const key = 'local:' + file.name;
  await loadTexture(key, objUrl(file));
  S.files.textures[sel] = file;
  (S.overrides[sel] ||= {}).map = key;
  applyMaterials();
}
function nameChanged() {
  if (!keyTouched) $('keyIn').value = slugName($('nameIn').value);
  if (S.key) $('vpTitle').textContent = 'Edit: ' + ($('nameIn').value || S.key);
}

// =====================================================================================
// Outliner list
// =====================================================================================
// ---------- Outliner: projects grouped in collections ----------
// Collection names in order: models.json "collections", plus any used by an entry but missing from it.
function collectionsOf(cfg, prefer) {
  const out = [];
  const add = (n) => { if (typeof n === 'string' && n.trim() && !out.includes(n.trim())) out.push(n.trim()); };
  (Array.isArray(cfg.collections) ? cfg.collections : []).forEach(add);
  (prefer || []).forEach(add);
  Object.values(cfg.models || {}).forEach((e) => add(e && e.collection));
  return out;
}
const collapsed = new Set(Array.isArray(settings.collapsed) ? settings.collapsed : []);
const saveCollapsed = () => { settings.collapsed = [...collapsed]; saveSettings(); };
let dragKey = null;

function fillCollSel(value) {
  const sel = $('collSel');
  sel.innerHTML = '';
  sel.add(new Option('— None —', ''));
  for (const c of S.collections) sel.add(new Option(c, c));
  if (value && !S.collections.includes(value)) sel.add(new Option(value, value));
  sel.add(new Option('New collection…', '__new'));
  sel.value = value || '';
  sel.dataset.prev = sel.value;
}

function makeItem(k, coll) {
  const e = S.models[k];
  const it = document.createElement('div');
  it.className = 'item' + (k === S.key ? ' sel' : '') + (coll ? ' in' : '');
  it.dataset.coll = coll;
  it.draggable = true;
  it.title = 'Drag onto a collection to move it';
  it.innerHTML = `<svg class="i"><use href="#${e.type === 'video' ? 'i-film' : 'i-cube'}"/></svg>
    <span class="name"></span><span class="key"></span>
    <span class="acts"><button class="flat" data-a="rename" title="Rename"><svg class="i"><use href="#i-edit"/></svg></button>
    <button class="flat" data-a="delete" title="Delete"><svg class="i"><use href="#i-trash"/></svg></button></span>`;
  it.querySelector('.name').textContent = e.name || k;
  it.querySelector('.key').textContent = k;
  if (e.draft) {
    it.classList.add('draft');
    const b = document.createElement('span');
    b.className = 'badge'; b.textContent = 'draft'; b.title = 'Draft – not shown in the AR viewer';
    it.querySelector('.key').before(b);
  }
  it.addEventListener('click', (ev) => {
    const a = ev.target.closest('button')?.dataset.a;
    if (k !== S.key) loadEntry(k);
    if (a === 'rename') renameEntry(k);
    else if (a === 'delete') deleteEntry(k);
    else $('outliner').classList.remove('open');
  });
  it.addEventListener('dblclick', () => renameEntry(k));
  it.addEventListener('dragstart', (ev) => {
    dragKey = k;
    ev.dataTransfer.effectAllowed = 'move';
    ev.dataTransfer.setData('text/plain', k);
    it.classList.add('dragging');
  });
  it.addEventListener('dragend', () => { dragKey = null; it.classList.remove('dragging'); clearDrop(); });
  return it;
}

function makeColl(name, count) {
  const el = document.createElement('div');
  el.className = 'coll' + (collapsed.has(name) ? ' closed' : '');
  el.dataset.coll = name;
  el.innerHTML = `<svg class="i chev"><use href="#i-chev"/></svg><svg class="i"><use href="#i-folder"/></svg>
    <span class="name"></span><span class="count"></span>
    <span class="acts"><button class="flat" data-a="rename" title="Rename collection"><svg class="i"><use href="#i-edit"/></svg></button>
    <button class="flat" data-a="delete" title="Delete collection (its projects are kept)"><svg class="i"><use href="#i-trash"/></svg></button></span>`;
  el.querySelector('.name').textContent = name;
  el.querySelector('.count').textContent = count;
  el.addEventListener('click', (ev) => {
    const a = ev.target.closest('button')?.dataset.a;
    if (a === 'rename') return renameCollection(name);
    if (a === 'delete') return deleteCollection(name);
    if (collapsed.has(name)) collapsed.delete(name); else collapsed.add(name);
    saveCollapsed();
    renderList();
  });
  el.addEventListener('dblclick', (ev) => { if (!ev.target.closest('button')) renameCollection(name); });
  return el;
}

function renderList() {
  const list = $('list');
  list.innerHTML = '';
  const keys = Object.keys(S.models).sort((a, b) => (S.models[a].name || a).localeCompare(S.models[b].name || b));
  if (!keys.length && !S.collections.length) {
    list.innerHTML = `<div id="listEmpty">${settings.token ? 'Nothing on the website yet.' : 'Open Settings and add your GitHub token.'}</div>`;
    return;
  }
  const groups = new Map(S.collections.map((c) => [c, []]));
  const loose = [];
  for (const k of keys) {
    const c = S.models[k].collection;
    if (c && groups.has(c)) groups.get(c).push(k); else loose.push(k);
  }
  for (const [name, ks] of groups) {
    list.append(makeColl(name, ks.length));
    if (collapsed.has(name)) continue;
    for (const k of ks) list.append(makeItem(k, name));
    if (!ks.length) {
      const hint = document.createElement('div');
      hint.className = 'collEmpty';
      hint.dataset.coll = name;
      hint.textContent = 'Empty – drag projects here';
      list.append(hint);
    }
  }
  for (const k of loose) list.append(makeItem(k, ''));
  const sel = $('collSel');
  if (sel) fillCollSel(sel.value === '__new' ? '' : sel.value);
}

// drag a project onto a collection (or onto empty space / a loose project = out of its collection)
function dropTargetOf(el) { const t = el.closest('[data-coll]'); return t ? t.dataset.coll : ''; }
function clearDrop() { document.querySelectorAll('#list .drop, #list.drop').forEach((x) => x.classList.remove('drop')); }
{
  const list = $('list');
  list.addEventListener('dragover', (ev) => {
    if (!dragKey) return;
    ev.preventDefault();
    ev.dataTransfer.dropEffect = 'move';
    const c = dropTargetOf(ev.target);
    clearDrop();
    if (c) list.querySelector(`.coll[data-coll="${CSS.escape(c)}"]`)?.classList.add('drop');
    else list.classList.add('drop');
  });
  list.addEventListener('dragleave', (ev) => { if (!list.contains(ev.relatedTarget)) clearDrop(); });
  list.addEventListener('drop', (ev) => {
    if (!dragKey) return;
    ev.preventDefault();
    const k = dragKey, c = dropTargetOf(ev.target);
    dragKey = null;
    clearDrop();
    if ((S.models[k]?.collection || '') !== c) moveToCollection(k, c);
  });
}

async function moveToCollection(key, coll) {
  if (S.busy || !S.models[key]) return;
  setBusy(true);
  const label = S.models[key].name || key;
  status(coll ? `Moving '${label}' to '${coll}'…` : `Taking '${label}' out of its collection…`);
  try {
    const cfg = await updateModelsJson(coll ? `Move '${key}' to collection '${coll}'` : `Move '${key}' out of its collection`, (c) => {
      if (!c.models[key]) throw new Error(`'${key}' is no longer on the website.`);
      if (coll) c.models[key].collection = coll; else delete c.models[key].collection;
      c.collections = collectionsOf(c, S.collections);
    });
    S.collections = cfg.collections;
    if (coll) S.models[key].collection = coll; else delete S.models[key].collection;
    if (coll) collapsed.delete(coll), saveCollapsed();
    if (S.key === key) fillCollSel(coll);
    renderList();
    status(coll ? `'${label}' is now in '${coll}'.` : `'${label}' is no longer in a collection.`, 'good');
  } catch (e) { status(e.message, 'bad'); if (S.key === key) fillCollSel(S.models[key]?.collection || ''); }
  setBusy(false);
}

async function askCollectionName(title, current = '') {
  const name = await ask(title, 'Collection name (only used in this uploader, to keep projects organised):', { input: current, okText: 'OK' });
  if (name === null) return null;
  const n = name.trim();
  if (!n || n === current) return null;
  if (n === '__new') { status('Choose another name.', 'bad'); return null; }
  if (S.collections.includes(n)) { status(`There is already a collection called '${n}'.`, 'bad'); return null; }
  return n;
}

async function newCollection() {
  if (S.busy) return null;
  const n = await askCollectionName('New collection');
  if (!n) return null;
  setBusy(true);
  status(`Creating collection '${n}'…`);
  try {
    const cfg = await updateModelsJson(`Add collection '${n}'`, (c) => { c.collections = collectionsOf(c, [...S.collections, n]); });
    S.collections = cfg.collections;
    renderList();
    status(`Collection '${n}' created. Drag projects onto it, or choose it under Content → Collection.`, 'good');
    setBusy(false);
    return n;
  } catch (e) { status(e.message, 'bad'); setBusy(false); return null; }
}

async function renameCollection(old) {
  if (S.busy) return;
  const n = await askCollectionName('Rename collection', old);
  if (!n) return;
  setBusy(true);
  status(`Renaming collection '${old}'…`);
  try {
    const cfg = await updateModelsJson(`Rename collection '${old}' to '${n}'`, (c) => {
      for (const e of Object.values(c.models)) if (e && e.collection === old) e.collection = n;
      c.collections = collectionsOf(c, S.collections.map((x) => (x === old ? n : x))).filter((x) => x !== old);
    });
    S.collections = cfg.collections;
    for (const e of Object.values(S.models)) if (e.collection === old) e.collection = n;
    if (collapsed.delete(old)) { collapsed.add(n); saveCollapsed(); }
    const cur = $('collSel').value;
    renderList();
    fillCollSel(cur === old ? n : cur);
    status(`Collection renamed to '${n}'.`, 'good');
  } catch (e) { status(e.message, 'bad'); }
  setBusy(false);
}

async function deleteCollection(name) {
  if (S.busy) return;
  const count = Object.values(S.models).filter((e) => e.collection === name).length;
  const ok = await ask('Delete collection?', count
    ? `Remove the collection “${name}”? Its ${count} project(s) are NOT deleted – they move out of the collection and keep working.`
    : `Remove the empty collection “${name}”?`, { okText: 'Delete collection' });
  if (!ok) return;
  setBusy(true);
  status(`Removing collection '${name}'…`);
  try {
    const cfg = await updateModelsJson(`Remove collection '${name}'`, (c) => {
      for (const e of Object.values(c.models)) if (e && e.collection === name) delete e.collection;
      c.collections = collectionsOf(c, S.collections).filter((x) => x !== name);
    });
    S.collections = cfg.collections;
    for (const e of Object.values(S.models)) if (e.collection === name) delete e.collection;
    collapsed.delete(name); saveCollapsed();
    const cur = $('collSel').value;
    renderList();
    fillCollSel(cur === name ? '' : cur);
    status(`Collection '${name}' removed. Its projects are kept.`, 'good');
  } catch (e) { status(e.message, 'bad'); }
  setBusy(false);
}

// Content → Collection: moves a saved project right away; for a new project it's used when uploading.
$('collSel').addEventListener('change', async () => {
  const sel = $('collSel');
  let v = sel.value;
  if (v === '__new') {
    v = await newCollection();
    if (!v) { fillCollSel(sel.dataset.prev || ''); return; }
    fillCollSel(v);
  }
  sel.dataset.prev = v;
  if (S.key && S.models[S.key] && (S.models[S.key].collection || '') !== v) moveToCollection(S.key, v);
});

async function refreshList(selectKey) {
  if (!settings.token) { renderList(); return; }
  status('Loading the list from the website…');
  const r = await gh.getFile('models.json');
  if (!r.ok) { status('Could not load models.json: ' + r.error, 'bad'); return; }
  try {
    const cfg = JSON.parse(b64ToText(r.data.content));
    S.models = cfg.models || {};
    S.collections = collectionsOf(cfg);
  } catch { status('models.json is not valid JSON.', 'bad'); return; }
  renderList();
  status(`${Object.keys(S.models).length} item(s) on the website.`);
  if (selectKey !== undefined && S.models[selectKey]) loadEntry(selectKey);
}

async function renameEntry(key) {
  if (S.busy) return;
  const cur = S.models[key]?.name || key;
  const name = await ask('Rename', 'New name (the QR key stays the same, so printed codes keep working):', { input: cur, okText: 'Rename' });
  if (name === null || !name.trim() || name.trim() === cur) return;
  setBusy(true);
  status(`Renaming '${key}'…`);
  try {
    await updateModelsJson(`Rename '${key}' to '${name.trim()}'`, (cfg) => {
      if (!cfg.models[key]) throw new Error(`'${key}' is no longer on the website.`);
      cfg.models[key].name = name.trim();
    });
    if (S.key === key) { $('nameIn').value = name.trim(); $('vpTitle').textContent = 'Edit: ' + name.trim(); }
    S.models[key].name = name.trim();
    renderList();
    status(`Renamed to '${name.trim()}'. The website shows it in about a minute.`, 'good');
  } catch (e) { status(e.message, 'bad'); }
  setBusy(false);
}

async function deleteEntry(key) {
  if (S.busy || !key) return;
  const ok = await ask('Delete from the website?', `Remove “${S.models[key]?.name || key}”? Its printed QR codes and trigger picture will stop showing anything. Its files are deleted too.`,
    { okText: 'Delete' });
  if (!ok) return;
  setBusy(true);
  progress(0);
  status(`Removing '${key}'…`);
  try {
    let old = {};
    const cfg = await updateModelsJson(`Remove '${key}'`, (c) => { old = c.models[key] || {}; delete c.models[key]; });
    progress(0.5);
    const used = JSON.stringify(cfg);
    const files = [old.file, old.video, old.target, ...Object.values(old.materials || {}).map((m) => m.map)]
      .filter((f) => typeof f === 'string' && f.startsWith('models/') && !used.includes('"' + f + '"'));
    for (const f of files) {
      const info = await gh.getFile(f);
      if (info.ok && info.sha) await gh.del(f, `Delete file of '${key}'`, info.sha);
    }
    progress(1);
    delete S.models[key];
    if (S.key === key) loadEntry('');
    renderList();
    status(`'${key}' was removed from the website.`, 'good');
  } catch (e) { status(e.message, 'bad'); }
  setTimeout(() => progress(null), 1500);
  setBusy(false);
}

// =====================================================================================
// Upload / save
// =====================================================================================
async function upload() {
  if (S.busy) return;
  if (!settings.token) { showLock(vaultCache ? 'unlock' : 'setup'); return; }
  const key = cleanKey($('keyIn').value.trim());
  $('keyIn').value = key;
  const name = $('nameIn').value.trim() || key;
  const isVideo = S.type === 'video';
  if (!/^[a-z0-9_-]+$/.test(key)) return status('Enter a QR key (letters a–z, numbers, - or _).', 'bad');
  if (key !== S.key && S.models[key]) return status(`The key '${key}' is already used. Pick another one.`, 'bad');
  const missing = isVideo ? !S.files.video && !S.remote.video : !S.files.model && !S.remote.file;
  if (missing && !$('draftChk').checked) {
    const what = isVideo ? 'video' : '3D model';
    const ok = await ask('Save as a draft?', `“${name}” has no ${what} yet. Save it as a draft? Everything you've set so far is kept, ` +
      `but it won't appear in the AR viewer. Add the ${what} later, untick “Draft” and save to publish it.`, { okText: 'Save draft' });
    if (!ok) return;
    $('draftChk').checked = true;
    updateUploadLabel();
  }
  const isDraft = $('draftChk').checked;

  const ext = (f) => f.name.split('.').pop().toLowerCase();
  const jobs = [];
  if (!isVideo && S.files.model) jobs.push({ file: S.files.model, path: `models/${key}.${ext(S.files.model)}`, set: (e, p) => { e.file = p; } });
  if (isVideo && S.files.video) jobs.push({ file: S.files.video, path: `models/${key}.${ext(S.files.video)}`, set: (e, p) => { e.video = p; } });
  if (S.files.target) jobs.push({ file: S.files.target, path: `models/${key}-target.${ext(S.files.target)}`, set: (e, p) => { e.target = p; } });
  if (!isVideo) {
    for (const [mat, file] of Object.entries(S.files.textures)) {
      if (!(S.overrides[mat]?.map || '').startsWith('local:')) continue;
      jobs.push({ file, path: `models/${key}-${mat === '*' ? 'all' : slugName(mat) || 'mat'}.${ext(file)}`, mat });
    }
  }
  const big = jobs.find((j) => j.file.size > MAX_MB * 1048576);
  if (big) return status(`${big.file.name} is ${(big.file.size / 1048576).toFixed(0)} MB – the limit is ${MAX_MB} MB.`, 'bad');

  setBusy(true);
  progress(0);
  const entry = JSON.parse(JSON.stringify(S.models[S.key] || {}));
  entry.name = name;
  try {
    const total = jobs.reduce((a, j) => a + j.file.size * 1.37, 0) + 20000;
    let done = 0;
    for (const j of jobs) {
      status(`Uploading ${j.file.name} (${(j.file.size / 1048576).toFixed(1)} MB)…`);
      const b64 = await fileToB64(j.file);
      const r = await uploadFile(j.path, b64, `Upload ${j.path.split('/').pop()} for '${key}'`, (l) => progress((done + l) / total));
      if (!r.ok) throw new Error(`Upload of ${j.file.name} failed: ${r.error}`);
      done += b64.length;
      if (j.set) j.set(entry, j.path);
      if (j.mat) { texCache[j.path] = texCache[S.overrides[j.mat].map]; S.overrides[j.mat].map = j.path; }
    }
    if (S.targetRemoved && !S.files.target) delete entry.target;
    if ($('qrChk').checked || !entry.target) delete entry.trigger;
    else entry.trigger = 'picture';            // picture only: its QR code is ignored

    // settings used by the AR viewer
    const r3 = (a, d) => a.map((v) => +(+v).toFixed(d));
    entry.position = r3(S.tf.p, 4);
    entry.rotation = r3(S.tf.r, 2);
    entry.scale = $('uniformChk').checked ? +(+S.tf.s[0]).toFixed(4) : r3(S.tf.s, 4);
    delete entry.rotationY;
    delete entry.offsetY;
    if (isVideo) {
      entry.type = 'video';
      for (const f of ['file', 'materials', 'animation', 'lighting']) delete entry[f];
      entry.chromaKey = { ...S.chroma, enabled: $('keyChk').checked, color: $('keyColor').value };
      entry.videoPlacement = $('placeSel').value;
      entry.loop = $('loopChk').checked;
      entry.sound = $('soundChk').checked;
    } else {
      for (const f of ['type', 'video', 'chromaKey', 'videoPlacement', 'loop', 'sound']) delete entry[f];
      if (S.lightDirty) entry.lighting = { ...S.light }; else delete entry.lighting;
      const mats = Object.fromEntries(Object.entries(S.overrides).filter(([, v]) => v && Object.keys(v).length));
      if (Object.keys(mats).length) entry.materials = mats; else delete entry.materials;
      const a = $('animIn').value.trim();
      if (a === '') delete entry.animation; else entry.animation = /^\d+$/.test(a) ? +a : a;
    }

    const coll = $('collSel').value;
    if (coll) entry.collection = coll; else delete entry.collection;
    if (isDraft) entry.draft = true; else delete entry.draft;

    status(`Linking '${key}' to its QR code…`);
    const oldKey = S.key;
    const cfg = await updateModelsJson(`Add/update '${key}'`, (c) => {
      if (oldKey && oldKey !== key) delete c.models[oldKey];
      c.models[key] = entry;
      c.collections = collectionsOf(c, S.collections);
    });
    S.models = cfg.models;
    S.collections = cfg.collections;
    progress(1);
    const uploaded = jobs.length > 0;
    setBusy(false);
    loadEntry(key);
    if (isDraft) {
      status(`Draft '${name}' saved. It isn't shown in the AR viewer until you untick “Draft” and save.`, 'good');
      await ask('Draft saved', `“${name}” is saved as a draft (QR key: ${key}). Open it from the list any time to continue. ` +
        'It stays hidden from the AR viewer until you untick “Draft” and save.', { okText: 'OK', cancelText: false });
    } else {
      status(`Done! '${name}' is saved. The website updates in about 1 minute.`, 'good');
      const go = await ask(uploaded ? 'Upload successful' : 'Saved successfully',
        `${uploaded ? 'Uploaded successfully!' : 'Changes saved successfully!'} “${name}” (QR key: ${key}) will appear on the website in about 1 minute.`,
        { okText: 'Show QR code', cancelText: 'Close' });
      if (go) showQR();
    }
  } catch (e) {
    console.error(e);
    status(e.message, 'bad');
    setBusy(false);
  }
  setTimeout(() => progress(null), 2500);
}

function showQR() {
  if (S.key) window.open(withSlash(settings.site) + 'qr.html?m=' + encodeURIComponent(S.key), '_blank', 'noopener');
}

// =====================================================================================
// Settings
// =====================================================================================
function openSettings() {
  $('sOwner').value = settings.owner;
  $('sRepo').value = settings.repo;
  $('sBranch').value = settings.branch;
  $('sToken').value = settings.token;
  $('sSite').value = settings.site;
  $('settingsDlg').showModal();
}
$('sCancel').onclick = () => $('settingsDlg').close();
$('sPassword').onclick = async () => {
  $('settingsDlg').close();
  if (!settings.token) return showLock('setup');
  const pw = await ask('Change password', 'New password (at least 12 characters). The old password stops working.', { input: '', password: true, okText: 'Next' });
  if (pw === null) return;
  const pw2 = await ask('Change password', 'Repeat the new password.', { input: '', password: true, okText: 'Save password' });
  if (pw2 === null) return;
  const problem = pwProblem(pw, pw2);
  if (problem) return status(problem, 'bad');
  status('Saving the new password…');
  try { vaultCache = await saveVault(pw); status('Password changed.', 'good'); }
  catch (e) { status(e.message, 'bad'); }
};
$('sSave').onclick = async () => {
  settings.owner = $('sOwner').value.trim();
  settings.repo = $('sRepo').value.trim();
  settings.branch = $('sBranch').value.trim() || 'main';
  const newToken = $('sToken').value.trim();
  if (newToken !== settings.token) { settings.token = newToken; keepToken(newToken, !!(() => { try { return localStorage.getItem(TOKEN_KEY); } catch { return null; } })()); }
  settings.site = withSlash($('sSite').value.trim() || new URL('../', location.href).href);
  saveSettings();
  $('settingsDlg').close();
  status(`Checking access to ${settings.owner}/${settings.repo}…`);
  const r = await gh.checkAccess();
  if (!r.ok) return status(r.error, 'bad');
  status(`Connected to ${settings.owner}/${settings.repo}.`, 'good');
  refreshList(S.key || undefined);
};

// =====================================================================================
// Wiring
// =====================================================================================
$('newBtn').onclick = () => { loadEntry(''); showPage('content'); };
$('settingsBtn').onclick = openSettings;
$('refreshBtn').onclick = () => refreshList(S.key || undefined);
$('newCollBtn').onclick = () => newCollection();
$('draftChk').onchange = updateUploadLabel;
$('videoLighter').onclick = () => { if (S.files.video) offerConvert(S.files.video, true); };

// ---------- Resizable panels (sizes remembered in this browser) ----------
{
  const DEF = { left: 250, right: 390, vp: 0 };   // vp = viewport height on narrow screens (0 = 46% of the screen)
  const P = { ...DEF, ...(settings.panels || {}) };
  const main = $('main'), narrow = matchMedia('(max-width: 900px)');
  const MIN_L = 170, MIN_R = 300, MIN_VP = 260;
  function apply() {
    const W = main.clientWidth - 8 - 12;           // padding + the two borders
    if (!narrow.matches && W > 0) {
      // keep the viewport usable when the window gets smaller
      P.left = Math.max(MIN_L, Math.min(P.left, W - MIN_R - MIN_VP));
      P.right = Math.max(MIN_R, Math.min(P.right, W - P.left - MIN_VP));
    }
    main.style.setProperty('--lw', P.left + 'px');
    main.style.setProperty('--rw', P.right + 'px');
    if (P.vp) main.style.setProperty('--vph', P.vp + 'px'); else main.style.removeProperty('--vph');
  }
  const save = () => { settings.panels = { ...P }; saveSettings(); };
  function drag(el, which) {
    el.addEventListener('pointerdown', (ev) => {
      if (ev.button !== 0) return;
      ev.preventDefault();
      el.setPointerCapture(ev.pointerId);
      const rows = which === 'right' && narrow.matches;
      const sx = ev.clientX, sy = ev.clientY, start = { ...P };
      const vpH = $('vpArea').getBoundingClientRect().height;
      el.classList.add('drag');
      document.body.classList.add('resizing');
      document.body.classList.toggle('rows', rows);
      const move = (e) => {
        const dx = e.clientX - sx, dy = e.clientY - sy;
        if (rows) P.vp = Math.round(Math.max(160, Math.min(main.clientHeight - 160, vpH + dy)));
        else if (which === 'left') P.left = Math.round(start.left + dx);
        else P.right = Math.round(start.right - dx);
        apply();
      };
      const up = () => {
        el.removeEventListener('pointermove', move);
        el.removeEventListener('pointerup', up);
        el.removeEventListener('pointercancel', up);
        el.classList.remove('drag');
        document.body.classList.remove('resizing', 'rows');
        save();
      };
      el.addEventListener('pointermove', move);
      el.addEventListener('pointerup', up);
      el.addEventListener('pointercancel', up);
    });
    el.addEventListener('dblclick', () => {
      if (which === 'right' && narrow.matches) P.vp = 0; else P[which] = DEF[which];
      apply(); save();
    });
  }
  drag($('splitL'), 'left');
  drag($('splitR'), 'right');
  addEventListener('resize', apply);
  apply();
}
$('uploadBtn').onclick = upload;
$('qrBtn').onclick = showQR;
$('deleteBtn').onclick = () => deleteEntry(S.key);
$('menuBtn').onclick = () => $('outliner').classList.toggle('open');
$('undoBtn').onclick = undo;
$('redoBtn').onclick = redo;
$('frameBtn').onclick = frameView;
$('snapToggle').onclick = () => { snapAlways = !snapAlways; $('snapToggle').classList.toggle('on', snapAlways); updateSnap(); };
$('snapSel').onchange = () => { settings.snap = $('snapSel').selectedIndex; saveSettings(); updateSnap(); };
document.querySelectorAll('#tools button').forEach((b) => { b.onclick = () => setMode(b.dataset.mode); });
document.querySelectorAll('#ptabs button').forEach((b) => { b.onclick = () => showPage(b.dataset.page); });
document.querySelectorAll('#views button').forEach((b) => {
  b.onclick = () => {
    const d = camera.position.distanceTo(orbit.target);
    const dir = { x: [1, 0, 0], y: [0, 1, 0.0001], z: [0, 0, 1] }[b.dataset.view];
    camera.position.copy(orbit.target).add(new THREE.Vector3(...dir).normalize().multiplyScalar(d));
    orbit.update();
  };
});
$('uniformChk').onchange = () => {
  beginChange();
  if ($('uniformChk').checked) { const v = S.tf.s[0]; S.tf.s = [v, v, v]; showTransform(); applyTransform(); }
  endChange();
};
$('resetTf').onclick = () => {
  beginChange();
  S.tf = { p: [0, 0, 0], r: [0, 0, 0], s: [1, 1, 1] };
  $('uniformChk').checked = true;
  applyTransform();
  showTransform();
  endChange();
};
$('resetLight').onclick = () => { S.light = { ...DEFAULT_LIGHTING }; S.lightDirty = false; showLighting(); };
$('matSel').onchange = showMaterialUI;
$('resetMat').onclick = () => { delete S.overrides[$('matSel').value]; applyMaterials(); };
$('texPick').onclick = () => $('texFile').click();
$('texRemove').onclick = () => { (S.overrides[$('matSel').value] ||= {}).map = ''; applyMaterials(); };
$('texOrig').onclick = () => { const o = S.overrides[$('matSel').value]; if (o) delete o.map; applyMaterials(); };
$('typeSel').onchange = () => { setType($('typeSel').value); refreshPreview(); };
$('modelPick').onclick = () => $('modelFile').click();
$('videoPick').onclick = () => $('videoFile').click();
$('targetPick').onclick = () => $('targetFile').click();
$('targetRemove').onclick = () => {
  S.files.target = null;
  S.targetRemoved = !!S.remote.target;
  $('targetName').textContent = 'None – shown by its QR code only';
  showTarget('');
  updateQrChk();
};
$('modelFile').onchange = (e) => { const f = e.target.files[0]; if (f) pickModel(f); e.target.value = ''; };
$('videoFile').onchange = (e) => { const f = e.target.files[0]; if (f) pickVideo(f); e.target.value = ''; };
$('targetFile').onchange = (e) => { const f = e.target.files[0]; if (f) pickTarget(f); e.target.value = ''; };
$('texFile').onchange = (e) => { const f = e.target.files[0]; if (f) pickTexture(f); e.target.value = ''; };
$('nameIn').oninput = nameChanged;
$('keyIn').oninput = () => {
  keyTouched = true;
  const i = $('keyIn'), pos = i.selectionStart, clean = cleanKey(i.value);
  if (clean !== i.value) { i.value = clean; i.setSelectionRange(Math.min(pos, clean.length), Math.min(pos, clean.length)); }
};
$('animIn').onchange = () => { if (S.type === 'model') refreshPreview(); };
$('placeSel').onchange = placeVideo;
$('loopChk').onchange = () => { videoEl.loop = $('loopChk').checked; };
$('keyChk').onchange = updateChroma;
$('keyColor').oninput = () => { $('keyChk').checked = true; updateChroma(); };
$('pickBtn').onclick = () => {
  if (!videoMesh) return status('Load a video first.', 'bad');
  setPicking(!picking);
};

// keyboard
const typing = (e) => /^(INPUT|SELECT|TEXTAREA)$/.test(e.target.tagName) && !e.target.readOnly;
addEventListener('keydown', (e) => {
  keys.ctrl = e.ctrlKey || e.metaKey;
  keys.shift = e.shiftKey;
  updateSnap();
  const mod = e.ctrlKey || e.metaKey;
  if (mod && e.key.toLowerCase() === 's') { e.preventDefault(); upload(); return; }
  if (typing(e)) return;
  if (mod && e.key.toLowerCase() === 'z') { e.preventDefault(); if (e.shiftKey) redo(); else undo(); return; }
  if (mod && e.key.toLowerCase() === 'y') { e.preventDefault(); redo(); return; }
  if (mod) return;
  const k = e.key.toLowerCase();
  if (k === 'w') setMode('translate');
  else if (k === 'e') setMode('rotate');
  else if (k === 'r') setMode('scale');
  else if (k === 'f') frameView();
  else if (k === 'escape') setPicking(false);
  else if (e.key === 'F2' && S.key) renameEntry(S.key);
});
addEventListener('keyup', (e) => { keys.ctrl = e.ctrlKey || e.metaKey; keys.shift = e.shiftKey; updateSnap(); });
addEventListener('blur', () => { keys.ctrl = keys.shift = false; updateSnap(); });

// drag & drop files from the computer
let dragDepth = 0;
const fileDrag = (e) => !dragKey && [...(e.dataTransfer?.types || [])].includes('Files');   // not an outliner drag
addEventListener('dragenter', (e) => { if (!fileDrag(e)) return; e.preventDefault(); dragDepth++; $('dropHint').style.display = 'flex'; });
addEventListener('dragleave', (e) => { if (!fileDrag(e)) return; if (--dragDepth <= 0) { dragDepth = 0; $('dropHint').style.display = 'none'; } });
addEventListener('dragover', (e) => e.preventDefault());
addEventListener('drop', (e) => {
  e.preventDefault();
  dragDepth = 0;
  $('dropHint').style.display = 'none';
  for (const f of e.dataTransfer.files) {
    const n = f.name.toLowerCase();
    if (/\.(glb|fbx)$/.test(n)) pickModel(f);
    else if (/\.(mp4|webm|mov|m4v)$/.test(n)) pickVideo(f);
    else if (/\.(png|jpe?g|webp)$/.test(n)) {
      const page = document.querySelector('#ptabs button.on')?.dataset.page;
      if (page === 'material' && S.type === 'model') pickTexture(f); else pickTarget(f);
    } else status(`Can't use ${f.name} – drop a .glb/.fbx model, an .mp4 video or a .jpg/.png picture.`, 'bad');
  }
});

// start
loadEntry('');
startLock();

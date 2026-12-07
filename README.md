# Danangtui QR 3D Scanner

Browser-based AR: point your phone at any QR code and a 3D model appears standing on top of it.

**Live:** https://ar.danangtui.vn/

## Features
- Works in the browser – no app install (Chrome, Safari, Firefox on phone or desktop)
- Each model is linked to its own QR code; other QR codes show nothing
- Tracks the code's position and tilt every frame and anchors the model to it
- Scanning a code with the phone's normal camera app opens the viewer

## Adding your own models
1. Put your model in the `models/` folder (e.g. `models/dragon.glb`). Supported: `.glb` (recommended), `.gltf`, `.fbx`.
   For `.fbx`, embed the textures when exporting, or put the texture files next to the `.fbx` in `models/`.
2. Add an entry to [`models.json`](models.json). The key (`dragon`) becomes part of the QR code:
   ```json
   "dragon": { "name": "Dragon", "file": "models/dragon.glb" }
   ```
   Optional settings per model (the PC uploader app in `godot-uploader/` sets these for you):
   | field | meaning | default |
   |---|---|---|
   | `position` | `[x, y, z]` offset, in QR widths (y = up from the code) | `[0, 0, 0]` |
   | `rotation` | `[x, y, z]` in degrees (XYZ order) | `[0, 0, 0]` |
   | `scale` | number, or `[x, y, z]` (1 = fits the QR code) | `1` |
   | `animation` | animation name or number to play | first one |
   | `lighting` | `ambient`, `ambientColor`, `sun`, `sunColor`, `sunAzimuth`, `sunElevation`, `exposure`, `shadow` | see `index.html` |
   | `materials` | `{ "*": {...}, "<material name>": {...} }` with `color`, `metalness`, `roughness`, `emissive`, `emissiveIntensity`, `opacity`, `map` (texture path, `""` removes it) | model's own |
3. Commit and push. Then open **[qr.html](https://ar.danangtui.vn/qr.html)**
   to print or download the QR code for each model.

### Videos and trigger pictures
An entry can show a **video** instead of a 3D model, and can also be triggered by a **picture**
(poster, painting, photo) instead of only its QR code:
```json
"intro": {
  "name": "Intro video",
  "type": "video",
  "video": "models/intro.mp4",
  "target": "models/intro-target.jpg",
  "videoPlacement": "flat",
  "loop": true,
  "sound": false,
  "chromaKey": { "enabled": true, "color": "#00ff00", "similarity": 0.4, "smoothness": 0.08, "spill": 0.1 }
}
```
- `videoPlacement`: `"flat"` (lying on the picture/code, 1 picture-width wide) or `"upright"` (standing on it).
- `chromaKey` makes the green-screen colour transparent (see `chroma.js`).
- `"trigger": "picture"` makes an entry **picture only**: its QR code is ignored and it appears only when its
  `target` picture is recognised. Visitors open https://ar.danangtui.vn/ (qr.html offers a general QR code for
  that), tap Start and point the camera at the picture. Both uploaders have a checkbox for this.
- `target` works for 3D models too. The picture is recognised by `imagetarget.js` (in `worker.js`), then
  followed every frame by `tracker.js`. Detailed, high-contrast pictures work best; the picture should
  fill at least about a quarter of the screen width.
- The PC uploader sets all of this up (Content tab → Type: Video, Trigger picture; Video tab → green screen).

Each QR code contains `https://ar.danangtui.vn/?m=<key>` (older codes with the github.io address keep working).
To remove a model, delete its entry; its old printed codes then show nothing.

## Upload website
**https://ar.danangtui.vn/upload/** – add, edit, rename and delete content
from any browser (PC, Android, iPhone). Same features as the PC uploader app: 3D models and videos, trigger
pictures, transform gizmo (Shift precise, Ctrl snap), lighting, materials, green screen with live preview,
undo/redo. **Password-protected**: on first use you paste your GitHub token once and choose a password;
the token is stored in the repo only encrypted with that password (`upload/vault.json`, PBKDF2 600k + AES-256-GCM).
After that only the password is needed on any device. Use a strong password (12+ characters).

- **Collections** – group projects in the outliner (folder button; drag projects onto a collection, or use
  Content → Collection). Saved in `models.json` (`"collections"` + each entry's `"collection"`); the viewer ignores them.
- **Drafts** – tick *Draft* (or save without a model / video) to keep unfinished work. Drafts are saved in
  `models.json` with `"draft": true` and are hidden from the AR viewer until published.
- **Video conversion** – .mov files and videos over 30 MB are offered a conversion to a light H.264 MP4
  (540p / 720p / 1080p) in the browser (Chrome / Edge, WebCodecs, `upload/convert.js`). ProRes / DNxHR can't be
  decoded by browsers: export those as MP4 from DaVinci Resolve.
- **Resizable panels** – drag the borders between panels; double-click to reset.

## How it works
1. **Find** – [jsQR](https://github.com/cozmo/jsQR) decodes the QR code in a Web Worker and returns its four corners.
2. **Track** – `tracker.js` follows ~80 feature points inside the code from frame to frame with pyramidal
   Lucas–Kanade optical flow and fits a homography with RANSAC (≈5–10 ms per frame), so the model
   updates on every camera frame instead of waiting for a slow decode.
3. **Correct** – jsQR re-checks the code a few times per second to read its text and fix any drift.
4. **Render** – the homography gives the camera pose of the code; [three.js](https://threejs.org) draws the
   model over the exact camera frame that was tracked, so model and video never drift apart.

## Notes
- Camera access requires HTTPS (GitHub Pages is fine) or `localhost`.
- If the model looks slightly too near or far, adjust `ASSUMED_FOV_DEG` in `index.html`.
- Best results: printed code ≥ 5 cm wide, good lighting.
- Performance check: open `https://ar.danangtui.vn/?debug` to see frame rates and the milliseconds spent per step
  (camera capture, tracking, 3D rendering, detection) on that phone. Add `&capture=sync` (blocking GPU read) or `&capture=2d` to compare with the
  older capture methods, or `&track=480` to try a smaller tracking image.

## Run locally
```
npx serve .
```
then open http://localhost:3000

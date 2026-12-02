# QR 3D Uploader (Godot 4.7)

A small PC app that uploads 3D models to the QR AR website and links each one to its own QR code.

## Open it
1. Install **Godot 4.7** (standard version, no .NET needed).
2. In the Godot Project Manager click **Import**, choose this folder's `project.godot`, then **Run** (F5).

## First-time setup
1. Click **Settings**.
2. Create a GitHub token: **Open GitHub token page** →
   - Token name: `QR 3D Uploader`
   - Repository access: **Only select repositories** → `Danangtui_QR_3D_scanner`
   - Permissions → Repository permissions → **Contents: Read and write**
   - Generate, copy the token (starts with `github_pat_`).
3. Paste it into **Access token** and click **Save**. The app checks it can write to the repo.

The token is stored only on this PC (in Godot's user data folder, `user://settings.cfg`).

## Layout (Blender style)
- **Top bar**: File / Edit / View / Help menus, and *Show QR*, *Delete*, **Upload to website** on the right.
- **3D Viewport** (centre): tool strip on the left (Move / Rotate / Scale), navigation gizmo top-right
  (click X/Y/Z to look along an axis, drag it to orbit), snap size, live video preview, undo/redo.
- **Outliner** (top right): everything on the website (cube = 3D model, film = video). + New, Refresh, Settings.
  **Right-click** an item for *Rename…*, *Show QR code* and *Delete…* (or double-click / **F2** to rename,
  **Delete** key to delete). Renaming keeps the QR key, so printed codes keep working.
- **Properties** (bottom right): icon tabs on the left – Content, Transform, Lighting, Material, Video.
  Number fields work like Blender's: drag left/right (Shift precise, Ctrl snap), click to type (maths ok).
- **Status bar** (bottom): shortcuts, messages and upload progress.

## Interface size
The app opens maximized and picks an interface size from your screen (resolution and Windows display
scaling). Change it in **Settings → Interface size**, or with **Ctrl +** / **Ctrl −** (**Ctrl 0** = automatic).

## Transform gizmo
Above the preview: **Move (W)**, **Rotate (E)**, **Scale (R)**.
- Move: drag the red/green/blue arrows (X/Y/Z) or the yellow square (slide along the ground).
- Rotate: drag a ring – each ring changes one Rotation value in the Transform tab.
- Scale: drag an axis cube, or the white centre cube for uniform scale (drag up = bigger).
  With *Uniform scale* ticked, axis cubes scale evenly too.
- **Undo / Redo** (Ctrl+Z, Ctrl+Y or Ctrl+Shift+Z) for the last 10 transform changes. Each gizmo drag
  is one step; quick slider/number edits within 0.7 s count as one step.
- Hold **Shift** while dragging for 10× slower, precise changes.
- Hold **Ctrl** while dragging to snap. Snap size is chosen next to the buttons (5–100 %):
  move and scale snap to that fraction of the QR/picture width, rotation to that fraction of 90°.

## Preview controls
| action | how |
|---|---|
| Orbit | left-drag |
| Pan | **Space + left-drag**, or middle-drag |
| Zoom | **Ctrl + Shift + left-drag** (up = in, down = out), or mouse wheel |
| Reset view | **F** (mouse over the view) |

## Add a model
1. **+ New** → **Choose file…** (`.glb` or `.fbx`), or drag the file from Explorer onto the window.
2. Use the tabs on the right:
   - **Model** – name, QR key (filled in automatically), animation.
   - **Transform** – position, rotation and scale (X/Y/Z; tick *Uniform scale* to scale evenly).
     Units are QR-code widths.
   - **Lighting** – ambient and sun brightness/colour, sun direction and height, exposure, ground shadow.
   - **Material** – pick *All materials* or one material, then change base colour, metalness, roughness,
     glow, opacity, or replace its texture with an image from this PC (or drop a .png/.jpg on the window).
3. **Upload to website**. The model, any new textures and all settings are uploaded; after about a
   minute the phone AR view looks the same as the preview.
4. **Show QR** opens the printable code in your browser.

## Videos and trigger pictures
- **Content tab → Type: Video**, then **Choose video…** (or drop an .mp4 on the window).
  Use .mp4 (H.264), 720p, under ~30 MB (max 50 MB).
- **Trigger picture** (optional, also for 3D models): **Choose…** a .jpg/.png – the content then also appears
  when the phone sees that picture. The app tells you if the picture has too little detail to be recognised.
- **Video tab**: placement (lying on the picture or standing up), loop, sound, and **green screen**:
  tick *Make the background colour transparent*, then **Open live preview in browser**.
  Godot can't play .mp4, so the preview runs in your browser (served by this app on 127.0.0.1) and
  follows your settings live. **Click the green background in the preview** to pick the key colour,
  then adjust *Similarity*, *Edge softness* and *Spill removal*.
- Exporting the app as an .exe: add `preview/*` to *Export → Resources → Filters to export non-resource files*.

## Edit or delete
Select a model in the list on the left. Change its settings and **Save changes**, choose a new file
to replace the model, or **Delete** it (its printed codes then show nothing).

## How it works
The website is static (GitHub Pages). The app uses the GitHub API to:
- save the model as `models/<key>.glb` (or `.fbx`) in the repo, then
- add/update the entry in `models.json`.

GitHub Pages republishes the site automatically after each change.

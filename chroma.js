// Video material with green-screen (chroma key) removal.
// Shared by the AR viewer (index.html) and the uploader's browser preview
// (godot-uploader/preview/chroma.js is a copy — keep them identical).
//
// Settings (models.json → "chromaKey"):
//   enabled     true/false
//   color       key colour, e.g. "#00ff00"
//   similarity  how close to the key colour becomes transparent (0–1, default 0.4)
//   smoothness  soft edge width (0–1, default 0.08)
//   spill       removes green tint left on edges (0–1, default 0.1)

export const DEFAULT_CHROMA = { enabled: false, color: '#00ff00', similarity: 0.4, smoothness: 0.08, spill: 0.1 };

export function createVideoMaterial(THREE, texture, chroma) {
  const mat = new THREE.ShaderMaterial({
    uniforms: {
      map: { value: texture },
      keyOn: { value: false },
      keyColor: { value: new THREE.Color('#00ff00') },
      similarity: { value: 0.4 },
      smoothness: { value: 0.08 },
      spill: { value: 0.1 },
    },
    vertexShader: /* glsl */`
      varying vec2 vUv;
      void main() {
        vUv = uv;
        gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
      }`,
    fragmentShader: /* glsl */`
      uniform sampler2D map;
      uniform bool keyOn;
      uniform vec3 keyColor;
      uniform float similarity;
      uniform float smoothness;
      uniform float spill;
      varying vec2 vUv;
      // colour difference measured on chroma only (like OBS), so shadows on the green screen key out too
      vec2 chromaUV(vec3 rgb) {
        return vec2(rgb.r * -0.169 + rgb.g * -0.331 + rgb.b * 0.5 + 0.5,
                    rgb.r * 0.5 + rgb.g * -0.419 + rgb.b * -0.081 + 0.5);
      }
      void main() {
        vec4 c = texture2D(map, vUv);
        vec3 srgb = pow(max(c.rgb, 0.0), vec3(1.0 / 2.2));        // key in display colours
        if (keyOn) {
          float d = distance(chromaUV(srgb), chromaUV(keyColor)) - similarity;
          c.a *= pow(clamp(d / max(smoothness, 0.0001), 0.0, 1.0), 1.5);
          float spillAmt = pow(clamp(d / max(spill, 0.0001), 0.0, 1.0), 1.5);
          float grey = dot(c.rgb, vec3(0.2126, 0.7152, 0.0722));
          c.rgb = mix(vec3(grey), c.rgb, spillAmt);
        }
        if (c.a < 0.003) discard;
        gl_FragColor = c;
        #include <colorspace_fragment>
      }`,
    transparent: true,
    depthWrite: false,
    side: THREE.DoubleSide,
    toneMapped: false,
  });
  setChroma(THREE, mat, chroma);
  return mat;
}

export function setChroma(THREE, mat, chroma) {
  const k = { ...DEFAULT_CHROMA, ...(chroma || {}) };
  const u = mat.uniforms;
  u.keyOn.value = !!k.enabled;
  u.keyColor.value.set(k.color).convertLinearToSRGB();   // compare in display (sRGB) colours
  u.similarity.value = +k.similarity;
  u.smoothness.value = +k.smoothness;
  u.spill.value = +k.spill;
}

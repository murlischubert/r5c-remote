// Interactive version of the app's simulator: the same studio set, drawn with WebGL 2.
// Draws only when something changes. Nothing is loaded from other servers.
(() => {
  const root = document.getElementById('demo');
  if (!root) return;
  const view = root.querySelector('#demo-view'), W = 960, H = 540;
  let studio;
  try { studio = Studio.open(view); } catch (error) { console.error(error); }
  if (!studio) { root.classList.add('is-static'); return; }
  const { gl } = studio;

  // The aids, with the same limits as in the app.
  const aidShader = `#version 300 es
  precision highp float;
  in vec2 uv; out vec4 result;
  uniform sampler2D signal; uniform bool zebra, peaking, falseColor;
  float luma(ivec2 p) { return floor(dot(floor(texelFetch(signal, clamp(p, ivec2(0), ivec2(${W - 1}, ${H - 1})), 0).rgb * 255. + .5), vec3(54, 183, 19)) / 256.); }
  void main() {
    ivec2 p = ivec2(gl_FragCoord.xy); vec3 color = texelFetch(signal, p, 0).rgb; float l = luma(p), s = l / 2.55;
    if (falseColor) color = s < 3. ? vec3(110, 0, 160) / 255. : s < 10. ? vec3(0, 70, 220) / 255. : s >= 38. && s < 43. ? vec3(0, 180, 60) / 255.
      : s >= 55. && s < 64. ? vec3(255, 140, 170) / 255. : s >= 97. ? vec3(230, 0, 0) / 255. : s >= 90. ? vec3(255, 220, 0) / 255. : vec3(l / 255.);
    if (zebra && s >= 70. && (p.x + p.y) % 10 < 5) color = vec3(0);
    if (peaking && abs(luma(p + ivec2(1, 0)) - luma(p - ivec2(1, 0))) + abs(luma(p + ivec2(0, 1)) - luma(p - ivec2(0, 1))) >= 64.) color = vec3(1, 0, 0);
    result = vec4(color, 1);
  }`;

  let aids, scene, signal;
  try {
    aids = studio.program(aidShader);
    signal = studio.target(W, H, gl.RGBA8, gl.UNSIGNED_BYTE); scene = studio.stage(W, H);
  } catch (error) { console.error(error); root.classList.add('is-static'); return; }

  const isos = [100, 200, 400, 800, 1600, 3200, 6400, 12800], stops = [2.8, 4, 5.6, 8, 11, 16], speeds = [1000, 500, 250, 125, 60, 30];
  const input = (name) => root.querySelector(`[name=${name}]`), shown = (name, text) => { root.querySelector(`[data-value=${name}]`).textContent = text; };
  const pixels = new Uint8Array(W * H * 4);

  function draw() {
    const iso = isos[input('iso').value], aperture = stops[input('aperture').value], speed = speeds[input('shutter').value], focus = Number(input('focus').value);
    shown('iso', iso); shown('aperture', `f/${aperture}`); shown('shutter', `1/${speed}`); shown('focus', focus < 6 ? 'Near' : focus > 24 ? 'Far' : `${((focus / 6 + 2.7)).toFixed(1)} m`);
    studio.shoot(scene, { focus, aperture, iso, gain: iso / 400 * 16 / (aperture * aperture) * 125 / speed }, signal.buffer);
    gl.readPixels(0, 0, W, H, gl.RGBA, gl.UNSIGNED_BYTE, pixels);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null); gl.useProgram(aids.made); gl.bindTexture(gl.TEXTURE_2D, signal.texture);
    for (const name of ['zebra', 'peaking', 'falseColor']) gl.uniform1i(aids.at(name), input(name).checked ? 1 : 0);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
    scopes();
  }

  const parade = root.querySelector('#demo-parade'), vector = root.querySelector('#demo-vector'), histogram = root.querySelector('#demo-histogram');
  const COLUMNS = 160, ROWS = 128, GAP = 6, SIZE = 128, tints = [[255, 77, 69], [77, 230, 107], [89, 140, 255]];
  parade.width = COLUMNS * 3 + GAP * 2; parade.height = ROWS; vector.width = vector.height = SIZE; histogram.width = 256; histogram.height = 128;

  function scopes() {
    const wave = new Uint32Array(COLUMNS * ROWS * 3), cells = new Uint32Array(SIZE * SIZE), counts = [new Uint32Array(256), new Uint32Array(256), new Uint32Array(256)];
    let samples = 0;
    for (let y = 0; y < H; y += 2) for (let x = 0; x < W; x += 2) {
      const i = (y * W + x) * 4, r = pixels[i], g = pixels[i + 1], b = pixels[i + 2], column = Math.floor(x * COLUMNS / W);
      [r, g, b].forEach((v, c) => { counts[c][v]++; wave[(c * ROWS + ROWS - 1 - (v >> 1)) * COLUMNS + column]++; });
      cells[(SIZE - 1 - ((128 * r - 116 * g - 12 * b + 32768) >> 9)) * SIZE + ((128 * b - 29 * r - 99 * g + 32768) >> 9)]++;
      samples++;
    }
    let pen = parade.getContext('2d'), image = pen.createImageData(parade.width, ROWS);
    const perColumn = samples / COLUMNS;
    for (let c = 0; c < 3; c++) for (let row = 0; row < ROWS; row++) for (let column = 0; column < COLUMNS; column++) {
      const n = wave[(c * ROWS + row) * COLUMNS + column];
      if (!n) continue;
      const v = Math.min(1, .25 + 40 * n / perColumn), o = (row * parade.width + c * (COLUMNS + GAP) + column) * 4;
      for (let k = 0; k < 3; k++) image.data[o + k] = tints[c][k] * v;
      image.data[o + 3] = 255;
    }
    pen.putImageData(image, 0, 0);
    pen = vector.getContext('2d'); image = pen.createImageData(SIZE, SIZE);
    cells.forEach((n, i) => {
      if (!n) return;
      const v = Math.min(1, .25 + 600 * n / samples) * 255, cb = (i % SIZE + .5) / SIZE - .5, cr = .5 - (Math.floor(i / SIZE) + .5) / SIZE;
      image.data.set([(.65 + 1.5748 * cr) * v, (.65 - .1873 * cb - .4681 * cr) * v, (.65 + 1.8556 * cb) * v, 255], i * 4);
    });
    pen.putImageData(image, 0, 0);
    pen = histogram.getContext('2d'); pen.clearRect(0, 0, 256, 128); pen.globalCompositeOperation = 'lighter';
    const peak = Math.sqrt(Math.max(...counts.map((list) => Math.max(...list.slice(1, 255)))));
    counts.forEach((list, c) => {
      pen.fillStyle = ['#9e211c', '#1f8033', '#2442b3'][c]; pen.beginPath(); pen.moveTo(0, 128);
      list.forEach((n, v) => pen.lineTo(v, 128 - 124 * Math.min(1, Math.sqrt(n) / peak))); pen.lineTo(255, 128); pen.fill();
    });
    pen.globalCompositeOperation = 'source-over';
  }

  let queued = false;
  const request = () => { if (!queued) { queued = true; requestAnimationFrame(() => { queued = false; draw(); }); } };
  let pulling = 0;
  root.addEventListener('input', () => { cancelAnimationFrame(pulling); request(); });
  view.addEventListener('webglcontextlost', () => root.classList.add('is-static'));
  root.classList.add('is-live');
  draw();

  // One focus pull from front to back when the demo first comes into view.
  if (matchMedia('(prefers-reduced-motion: reduce)').matches) return;
  new IntersectionObserver((entries, observer) => {
    if (!entries.some((entry) => entry.isIntersecting)) return;
    observer.disconnect();
    const slider = input('focus'), from = 2, to = 21.6; let start;
    const step = (now) => {
      start ??= now;
      const t = Math.min(1, (now - start) / 2600), eased = t * t * (3 - 2 * t);
      slider.value = from + (to - from) * eased; draw();
      if (t < 1) pulling = requestAnimationFrame(step);
    };
    pulling = requestAnimationFrame(step);
  }, { threshold: .5 }).observe(view);
})();

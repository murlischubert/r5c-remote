// Interactive version of the app's simulator: the same studio set, drawn with WebGL 2.
// Draws only when something changes. Nothing is loaded from other servers.
(() => {
  const root = document.getElementById('demo');
  if (!root) return;
  const view = root.querySelector('#demo-view'), W = 960, H = 540;
  const gl = view.getContext('webgl2', { antialias: false });
  if (!gl || !gl.getExtension('EXT_color_buffer_float')) { root.classList.add('is-static'); return; }

  const vertex = `#version 300 es
  out vec2 uv;
  void main() { uv = vec2(gl_VertexID & 1, gl_VertexID >> 1); gl_Position = vec4(uv * 2. - 1., 0, 1); }`;

  // Geometry and light, calculated once. Alpha holds the focus position at which a pixel is sharp.
  const sceneShader = `#version 300 es
  precision highp float;
  in vec2 uv; out vec4 result;
  const vec3 key = vec3(-3.2, 4.6, -3.4), eye = vec3(0, 1.05, -4.4);
  const vec4 balls[3] = vec4[](vec4(-1.05, .8, .6, .8), vec4(1.3, .5, -.7, .5), vec4(.28, .27, -1.45, .27));
  const vec3 tints[3] = vec3[](vec3(.50, .29, .205), vec3(.03, .10, .42), vec3(.62, .07, .04));
  const float gloss[3] = float[](.10, .9, .6);
  const vec3 chart[24] = vec3[](
    vec3(.17,.08,.05), vec3(.55,.30,.22), vec3(.12,.20,.34), vec3(.10,.15,.05), vec3(.23,.22,.43), vec3(.14,.51,.40),
    vec3(.68,.21,.02), vec3(.08,.11,.38), vec3(.54,.09,.12), vec3(.11,.05,.14), vec3(.34,.50,.05), vec3(.75,.37,.03),
    vec3(.04,.05,.30), vec3(.06,.30,.07), vec3(.43,.03,.04), vec3(.80,.57,.01), vec3(.50,.09,.30), vec3(.01,.24,.38),
    vec3(.88,.88,.85), vec3(.59,.59,.58), vec3(.36), vec3(.19), vec3(.09), vec3(.031));
  float hit(vec4 ball, vec3 from, vec3 ray) {
    vec3 o = from - ball.xyz; float b = dot(o, ray), root = b * b - dot(o, o) + ball.w * ball.w;
    if (root <= 0.) return 1e9;
    float t = -b - sqrt(root); return t > .001 ? t : 1e9;
  }
  float shade(vec3 p, vec3 n) {
    vec3 offsets[4] = vec3[](vec3(-.35, 0, 0), vec3(.35, 0, .2), vec3(0, 0, -.35), vec3(.1, 0, .4));
    float open = 0.;
    for (int i = 0; i < 4; i++) {
      vec3 l = normalize(key + offsets[i] - p), s = p + n * .002; bool free = true;
      for (int j = 0; j < 3; j++) if (hit(balls[j], s, l) < 1e8) free = false;
      if (free) open += .25;
    }
    return .16 + .10 * max(0., n.y) + 1.02 * max(0., dot(n, normalize(key - p))) * open;
  }
  vec4 trace(vec3 ray) {
    float best = 1e9; vec3 light = vec3(0);
    float lamp = hit(vec4(-2.75, 2.05, 3.2, .24), eye, ray);
    if (lamp < best) { best = lamp; light = vec3(5.5, 4.1, 2.6); }
    for (int i = 0; i < 3; i++) {
      float t = hit(balls[i], eye, ray);
      if (t < best) {
        best = t; vec3 p = eye + ray * t, n = (p - balls[i].xyz) / balls[i].w, m = reflect(ray, n);
        float spot = pow(max(0., dot(m, normalize(key - p))), 180.) * 3.2, sky = .07 * max(0., m.y) + .05 * pow(1. - abs(dot(ray, n)), 3.);
        light = tints[i] * shade(p, n) + (vec3(spot) + vec3(.8, .95, 1) * sky) * gloss[i];
      }
    }
    float t = (1.9 - eye.z) / ray.z; vec3 p = eye + ray * t; vec2 c = vec2((p.x - .25) / 2.1, (p.y - .12) / 1.4);
    if (t < best && all(greaterThanEqual(c, vec2(0))) && all(lessThan(c, vec2(1)))) {
      best = t; vec2 g = vec2(c.x * 6., (1. - c.y) * 4.), f = abs(fract(g) - .5);
      vec3 color = f.x < .43 && f.y < .42 ? chart[int(g.y) * 6 + int(g.x)] : vec3(.022);
      light = color * shade(p, vec3(0, 0, -1)) * 1.12;
    }
    if (ray.y < 0.) {
      t = -eye.y / ray.y; p = eye + ray * t;
      if (t < best && p.z < 5.) {
        best = t; vec2 g = abs(p.xz * 1.6 - round(p.xz * 1.6));
        light = vec3(.17, .155, .14) * (min(g.x, g.y) < .018 ? .35 : 1.) * shade(p, vec3(0, 1, 0));
      }
    }
    if (best > 1e8) {
      best = (5. - eye.z) / ray.z; p = eye + ray * best; vec2 d = p.xy - vec2(-3.4, 2.4);
      light = vec3(.030, .052, .062) * (1.25 - .18 * p.y) + vec3(1, .72, .42) * .2 * exp(-dot(d, d) * .5);
    }
    return vec4(light, (eye.z + ray.z * best + 1.7) * 6.);
  }
  void main() {
    vec4 sum = vec4(0); float near = 1e9; vec2 size = vec2(${W}, ${H});
    for (int i = 0; i < 4; i++) {
      vec2 p = (gl_FragCoord.xy + vec2(i & 1, i >> 1) * .5 - .25) / size;
      vec4 s = trace(normalize(vec3((p.x - .5) * 2. * size.x / size.y, p.y * 2. - 1.12, 2.6)));
      sum += s; near = min(near, s.a);
    }
    result = vec4(sum.rgb / 4., near);
  }`;

  // What the camera does: depth of field, exposure, Rec. 709 curve, noise.
  const cameraShader = `#version 300 es
  precision highp float;
  in vec2 uv; out vec4 result;
  uniform sampler2D scene; uniform float gain, focus, aperture, iso;
  float circle(float d) { return min(21., abs(d - focus) * .42 * 4. / aperture * 1.5); }
  float random(vec2 p) { vec3 q = fract(vec3(p.xyx) * .1031); q += dot(q, q.yzx + 33.33); return fract((q.x + q.y) * q.z); }
  void main() {
    vec2 px = 1. / vec2(${W}, ${H}); vec4 here = texture(scene, uv); float r = circle(here.a), weight = 1.; vec3 sum = here.rgb;
    for (int i = 1; i < 72; i++) {
      float d = sqrt(float(i) / 72.) * 21., a = float(i) * 2.39996;
      vec4 s = texture(scene, uv + vec2(cos(a), sin(a)) * d * px);
      // Blurred things in front spread over sharp ones, but not the other way round.
      float reach = s.a > here.a ? min(circle(s.a), r) : circle(s.a), w = smoothstep(d - 1.5, d + 1.5, reach);
      sum += s.rgb * w; weight += w;
    }
    vec3 v = sum / weight * gain;
    vec3 code = mix(4.5 * v, 1.099 * pow(max(v, 1e-5), vec3(.45)) - .099, step(.018, v));
    vec3 noise = vec3(random(gl_FragCoord.xy), random(gl_FragCoord.xy + 91.7), random(gl_FragCoord.xy + 17.3)) - .5;
    result = vec4(code + noise * 1.3 * sqrt(iso / 100.) / 255., 1);
  }`;

  // The aids, with the same limits as in the app.
  const aidShader = `#version 300 es
  precision highp float;
  in vec2 uv; out vec4 result;
  uniform sampler2D signal; uniform bool zebra, peaking, falseColor;
  float luma(ivec2 p) { return floor(dot(floor(texelFetch(signal, clamp(p, ivec2(0), ivec2(${W - 1}, ${H - 1})), 0).rgb * 255. + .5), vec3(54, 183, 19)) / 256.); }
  void main() {
    ivec2 p = ivec2(gl_FragCoord.xy); vec3 color = texelFetch(signal, p, 0).rgb; float l = luma(p), s = l / 2.55;
    if (falseColor) color = s < 3. ? vec3(110, 0, 160) / 255. : s < 10. ? vec3(0, 70, 220) / 255. : s >= 38. && s < 43. ? vec3(0, 180, 60) / 255.
      : s >= 52. && s < 57. ? vec3(255, 140, 170) / 255. : s >= 97. ? vec3(230, 0, 0) / 255. : s >= 90. ? vec3(255, 220, 0) / 255. : vec3(l / 255.);
    if (zebra && s >= 70. && (p.x + p.y) % 10 < 5) color = vec3(0);
    if (peaking && abs(luma(p + ivec2(1, 0)) - luma(p - ivec2(1, 0))) + abs(luma(p + ivec2(0, 1)) - luma(p - ivec2(0, 1))) >= 64.) color = vec3(1, 0, 0);
    result = vec4(color, 1);
  }`;

  function program(fragment) {
    const made = gl.createProgram();
    for (const [type, source] of [[gl.VERTEX_SHADER, vertex], [gl.FRAGMENT_SHADER, fragment]]) {
      const shader = gl.createShader(type);
      gl.shaderSource(shader, source.trim()); gl.compileShader(shader);
      if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(shader));
      gl.attachShader(made, shader);
    }
    gl.linkProgram(made);
    if (!gl.getProgramParameter(made, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(made));
    return { made, at: (name) => gl.getUniformLocation(made, name) };
  }
  function target(format, type) {
    const texture = gl.createTexture(), buffer = gl.createFramebuffer();
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.texImage2D(gl.TEXTURE_2D, 0, format, W, H, 0, gl.RGBA, type, null);
    for (const [key, value] of [[gl.TEXTURE_MIN_FILTER, gl.NEAREST], [gl.TEXTURE_MAG_FILTER, gl.NEAREST], [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE]]) gl.texParameteri(gl.TEXTURE_2D, key, value);
    gl.bindFramebuffer(gl.FRAMEBUFFER, buffer);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0);
    return { texture, buffer };
  }

  let camera, aids, scene, signal;
  try {
    const set = program(sceneShader);
    camera = program(cameraShader); aids = program(aidShader);
    scene = target(gl.RGBA16F, gl.HALF_FLOAT); signal = target(gl.RGBA8, gl.UNSIGNED_BYTE);
    gl.viewport(0, 0, W, H);
    gl.bindFramebuffer(gl.FRAMEBUFFER, scene.buffer); gl.useProgram(set.made); gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
  } catch (error) { console.error(error); root.classList.add('is-static'); return; }

  const isos = [100, 200, 400, 800, 1600, 3200, 6400, 12800], stops = [2.8, 4, 5.6, 8, 11, 16], speeds = [1000, 500, 250, 125, 60, 30];
  const input = (name) => root.querySelector(`[name=${name}]`), shown = (name, text) => { root.querySelector(`[data-value=${name}]`).textContent = text; };
  const pixels = new Uint8Array(W * H * 4);

  function draw() {
    const iso = isos[input('iso').value], aperture = stops[input('aperture').value], speed = speeds[input('shutter').value], focus = Number(input('focus').value);
    shown('iso', iso); shown('aperture', `f/${aperture}`); shown('shutter', `1/${speed}`); shown('focus', focus < 6 ? 'Near' : focus > 24 ? 'Far' : `${((focus / 6 + 2.7)).toFixed(1)} m`);
    gl.bindFramebuffer(gl.FRAMEBUFFER, signal.buffer); gl.useProgram(camera.made); gl.bindTexture(gl.TEXTURE_2D, scene.texture);
    gl.uniform1f(camera.at('gain'), iso / 400 * 16 / (aperture * aperture) * 125 / speed); gl.uniform1f(camera.at('focus'), focus);
    gl.uniform1f(camera.at('aperture'), aperture); gl.uniform1f(camera.at('iso'), iso);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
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

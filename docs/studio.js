// The studio set of the app's simulator for WebGL 2, shared by the stage at the top and the demo with the scopes.
// Geometry and light are the same as in the app. Nothing is loaded from other servers.
const Studio = (() => {
  const vertex = `#version 300 es
  out vec2 uv;
  void main() { uv = vec2(gl_VertexID & 1, gl_VertexID >> 1); gl_Position = vec4(uv * 2. - 1., 0, 1); }`;

  // Calculated once for a size. Alpha holds the focus position at which a pixel is sharp. `center` is where the middle of the set is, from 0 to 1.
  const scene = `#version 300 es
  precision highp float;
  in vec2 uv; out vec4 result;
  uniform vec2 size; uniform float center, zoom;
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
    vec4 sum = vec4(0); float near = 1e9;
    for (int i = 0; i < 4; i++) {
      vec2 p = (gl_FragCoord.xy + vec2(i & 1, i >> 1) * .5 - .25) / size;
      vec4 s = trace(normalize(vec3((p.x - center) * 2. * size.x / size.y * zoom, (p.y * 2. - 1.) * zoom - .12, 2.6)));
      sum += s; near = min(near, s.a);
    }
    result = vec4(sum.rgb / 4., near);
  }`;

  // What the camera does: depth of field, exposure, Rec. 709 curve, noise. `reach` is the largest blur in pixels.
  const camera = `#version 300 es
  precision highp float;
  in vec2 uv; out vec4 result;
  uniform sampler2D scene; uniform vec2 size; uniform float gain, focus, aperture, iso, reach; uniform int samples; uniform bool smooths;
  float circle(float d) { return min(reach, abs(d - focus) * .42 * 4. / aperture * 1.5 * size.y / 540.); }
  float random(vec2 p) { vec3 q = fract(vec3(p.xyx) * .1031); q += dot(q, q.yzx + 33.33); return fract((q.x + q.y) * q.z); }
  void main() {
    vec2 px = 1. / size; vec4 here = texture(scene, uv); float r = circle(here.a), weight = 1., turn = smooths ? random(gl_FragCoord.xy + 5.1) * 6.283 : 0.; vec3 sum = here.rgb;
    for (int i = 1; i < samples; i++) {
      float d = sqrt(float(i) / float(samples)) * reach, a = float(i) * 2.39996 + turn;
      vec4 s = texture(scene, uv + vec2(cos(a), sin(a)) * d * px);
      // Blurred things in front spread over sharp ones, but not the other way round.
      float near = s.a > here.a ? min(circle(s.a), r) : circle(s.a), w = smoothstep(d - 1.5, d + 1.5, near);
      sum += s.rgb * w; weight += w;
    }
    vec3 v = sum / weight * gain;
    vec3 code = mix(4.5 * v, 1.099 * pow(max(v, 1e-5), vec3(.45)) - .099, step(.018, v));
    vec3 noise = vec3(random(gl_FragCoord.xy), random(gl_FragCoord.xy + 91.7), random(gl_FragCoord.xy + 17.3)) - .5;
    result = vec4(code + noise * 1.3 * sqrt(iso / 100.) / 255., 1);
  }`;

  /// A context with everything the set needs, or nothing if this browser cannot draw it.
  function open(canvas) {
    const gl = canvas.getContext('webgl2', { antialias: false });
    if (!gl || !gl.getExtension('EXT_color_buffer_float')) return null;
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
    function target(width, height, format, type) {
      const texture = gl.createTexture(), buffer = gl.createFramebuffer();
      gl.bindTexture(gl.TEXTURE_2D, texture);
      gl.texImage2D(gl.TEXTURE_2D, 0, format, width, height, 0, gl.RGBA, type, null);
      for (const [key, value] of [[gl.TEXTURE_MIN_FILTER, gl.NEAREST], [gl.TEXTURE_MAG_FILTER, gl.NEAREST], [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE]]) gl.texParameteri(gl.TEXTURE_2D, key, value);
      gl.bindFramebuffer(gl.FRAMEBUFFER, buffer);
      gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0);
      return { texture, buffer };
    }
    const set = program(scene), body = program(camera);
    /// Builds the set for a picture of this size.
    function stage(width, height, center = .5, zoom = 1) {
      const made = target(width, height, gl.RGBA16F, gl.HALF_FLOAT);
      gl.viewport(0, 0, width, height); gl.useProgram(set.made);
      gl.uniform2f(set.at('size'), width, height); gl.uniform1f(set.at('center'), center); gl.uniform1f(set.at('zoom'), zoom);
      gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
      return { ...made, width, height };
    }
    /// Takes the picture into `buffer`, or onto the canvas.
    function shoot(stage, { focus, aperture, iso = 400, gain = 1, reach = 21, samples = 72, smooths = false }, buffer = null) {
      gl.bindFramebuffer(gl.FRAMEBUFFER, buffer); gl.useProgram(body.made); gl.bindTexture(gl.TEXTURE_2D, stage.texture);
      gl.uniform2f(body.at('size'), stage.width, stage.height); gl.uniform1i(body.at('samples'), samples); gl.uniform1i(body.at('smooths'), smooths ? 1 : 0);
      for (const [name, value] of Object.entries({ gain, focus, aperture, iso, reach })) gl.uniform1f(body.at(name), value);
      gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
    }
    /// The focus position at which a place is sharp, given from 0 to 1 from the top left.
    function distance(stage, x, y) {
      const value = new Float32Array(4);
      gl.bindFramebuffer(gl.FRAMEBUFFER, stage.buffer);
      gl.readPixels(Math.min(stage.width - 1, Math.floor(x * stage.width)), Math.min(stage.height - 1, Math.floor((1 - y) * stage.height)), 1, 1, gl.RGBA, gl.FLOAT, value);
      return value[3];
    }
    function drop(stage) { gl.deleteTexture(stage.texture); gl.deleteFramebuffer(stage.buffer); }
    return { gl, program, target, stage, shoot, distance, drop };
  }
  return { open };
})();

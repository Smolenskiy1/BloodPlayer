// @shader name("Rain")
// @about("Raindrops on moody glass refracting blurred cover-colored bokeh.")
struct Params {
  // @color default(var(--cover-1, #f22e47)) label("Bokeh 1")
  c1: vec3f,
  // @color default(var(--cover-2, #ff9e38)) label("Bokeh 2")
  c2: vec3f,
  // @color default(var(--cover-3, #2ec7ff)) label("Bokeh 3")
  c3: vec3f,
  // @range(0.2, 2) step(0.05) default(1) label("Speed")
  speed: f32,
}

fn rn_hash21(p: vec2f) -> f32 {
  let q = fract(p * vec2f(123.34, 456.21));
  let r = q + dot(q, q + 45.32);
  return fract(r.x * r.y);
}

fn rn_noise(p: vec2f) -> f32 {
  let i = floor(p);
  let f = fract(p);
  let u = f * f * (3.0 - 2.0 * f);
  let a = rn_hash21(i);
  let b = rn_hash21(i + vec2f(1.0, 0.0));
  let c = rn_hash21(i + vec2f(0.0, 1.0));
  let d = rn_hash21(i + vec2f(1.0, 1.0));
  return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

fn rn_fbm(p: vec2f) -> f32 {
  var v: f32 = 0.0;
  var a: f32 = 0.5;
  var q = p;
  for (var i: i32 = 0; i < 4; i = i + 1) {
    v += a * rn_noise(q);
    q = q * 2.03 + vec2f(17.1, 31.7);
    a *= 0.5;
  }
  return v;
}

fn rn_tonemap(x: vec3f) -> vec3f {
  return (x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14);
}

fn shade(uv: vec2f, px: vec2f) -> vec4f {
  let t = frame.time * max(params.speed, 0.2);
  let p = aspect_uv(px);
  let c1 = params.c1;
  let c2 = params.c2;
  let c3 = params.c3;

  var bg = vec3f(0.025, 0.02, 0.035);
  for (var i: i32 = 0; i < 10; i = i + 1) {
    let fi = f32(i);
    let bp = vec2f(sin(fi * 2.13 + 0.5 + t * 0.05) * 0.85, cos(fi * 1.67 + t * 0.04) * 0.42 - 0.05);
    let br = 0.14 + 0.09 * rn_hash21(vec2f(fi, 7.3)) + sound.bass * 0.03;
    let d = length(p - bp);
    let b = smoothstep(br, br * 0.15, d);
    var bc = c3;
    if (i % 3 == 0) { bc = c1; }
    if (i % 3 == 1) { bc = c2; }
    bg += bc * b * (0.34 + 0.28 * sin(t * 1.1 + fi * 2.3) + sound.beat * 0.18);
  }

  var refr = vec2f(0.0, 0.0);
  var spec_hi: f32 = 0.0;
  for (var layer: i32 = 0; layer < 2; layer = layer + 1) {
    let fl = f32(layer);
    let scale = select(24.0, 14.0, layer == 0);
    var gv = uv * vec2f(scale * 1.75, scale * 0.55);
    let col_h = rn_hash21(vec2f(floor(gv.x), fl * 17.0));
    gv.y = gv.y - (t * (0.35 + col_h * 0.55 + sound.high * 0.25) + col_h * 10.0);
    let id = floor(gv);
    let f = fract(gv) - 0.5;
    let drop_h = rn_hash21(id + fl * 31.7);
    let dx = (drop_h - 0.5) * 0.55 + sin(gv.y * 2.4 + drop_h * 6.0) * 0.08;
    let dy = sin(t * 0.8 + drop_h * 20.0) * 0.15;
    let dp = vec2f((f.x - dx) * 1.5, (f.y - dy) * 0.75);
    let d = length(dp);
    let r = 0.11 + drop_h * 0.09 + sound.kick * 0.02;
    if (d < r) {
      let k = 1.0 - d / r;
      refr += dp * k * 0.22;
      spec_hi += pow(clamp(1.0 - length(dp - vec2f(-0.04, 0.05)) / r, 0.0, 1.0), 4.0) * 0.8;
    }
    let trail = smoothstep(0.055, 0.01, abs(f.x - dx)) * smoothstep(0.0, 0.45, f.y - dy) * smoothstep(0.5, 0.15, f.y);
    spec_hi += trail * 0.10 * (0.6 + sound.mid * 0.5);
  }

  var col = bg;
  let pr = p + refr * 0.5;
  let sheen = rn_fbm(pr * 3.5 + vec2f(0.0, t * 0.06));
  col += mix(c1, c3, 0.5) * (spec_hi * (0.7 + sound.high * 0.6) + sheen * 0.05);
  col += vec3f(1.0, 0.96, 0.94) * spec_hi * 0.35;
  let dd = uv - 0.5;
  col *= 1.0 - 0.3 * dot(dd, dd) * 1.9;
  return vec4f(clamp(rn_tonemap(col), vec3f(0.0), vec3f(1.0)), 1.0);
}

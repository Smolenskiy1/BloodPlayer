// @shader name("Aurora")
// @about("Silky flowing northern lights ribbons reacting to mids and vocals.")
struct Params {
  // @color default(var(--cover-1, #eb2957)) label("Ribbon 1")
  c1: vec3f,
  // @color default(var(--cover-2, #f5b847)) label("Ribbon 2")
  c2: vec3f,
  // @color default(var(--cover-3, #1adbc2)) label("Ribbon 3")
  c3: vec3f,
  // @range(0.2, 2) step(0.05) default(1) label("Speed")
  speed: f32,
}

fn au_hash21(p: vec2f) -> f32 {
  let q = fract(p * vec2f(123.34, 456.21));
  let r = q + dot(q, q + 45.32);
  return fract(r.x * r.y);
}

fn au_noise(p: vec2f) -> f32 {
  let i = floor(p);
  let f = fract(p);
  let u = f * f * (3.0 - 2.0 * f);
  let a = au_hash21(i);
  let b = au_hash21(i + vec2f(1.0, 0.0));
  let c = au_hash21(i + vec2f(0.0, 1.0));
  let d = au_hash21(i + vec2f(1.0, 1.0));
  return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

fn au_fbm(p: vec2f) -> f32 {
  var v: f32 = 0.0;
  var a: f32 = 0.5;
  var q = p;
  for (var i: i32 = 0; i < 4; i = i + 1) {
    v += a * au_noise(q);
    q = q * 2.03 + vec2f(17.1, 31.7);
    a *= 0.5;
  }
  return v;
}

fn au_tonemap(x: vec3f) -> vec3f {
  return (x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14);
}

fn shade(uv: vec2f, px: vec2f) -> vec4f {
  let t = frame.time * (0.35 + 0.35 * max(params.speed, 0.2));
  let p = aspect_uv(px);
  var col = vec3f(0.015, 0.018, 0.038);

  let sg = floor(p * 125.0);
  let sh = au_hash21(sg);
  if (sh > 0.991) {
    col += vec3f(0.85, 0.92, 1.0) * (0.35 + 0.65 * sin(t * 3.0 + sh * 40.0)) * (0.5 + sound.high * 0.8);
  }

  let c1 = params.c1;
  let c2 = params.c2;
  let c3 = params.c3;

  for (var i: i32 = 0; i < 4; i = i + 1) {
    let fi = f32(i);
    let phase = fi * 1.7 + t * (0.45 + fi * 0.1);
    var band_y = -0.18 + fi * 0.13 + sin(p.x * 1.8 + phase) * (0.14 + sound.mid * 0.08) + (au_fbm(vec2f(p.x * 1.6 + phase * 0.3, fi * 3.1)) - 0.5) * 0.28;
    band_y += (spectrum(clamp(abs(p.x) * 0.55 + fi * 0.12, 0.0, 1.0)) - 0.2) * 0.22;
    let dist = p.y - band_y;
    let curtain = exp(-max(dist, 0.0) * (4.2 - sound.loudness * 1.1)) * smoothstep(-0.08, 0.03, dist);
    let rays = 0.55 + 0.45 * sin(p.x * 22.0 + au_fbm(vec2f(p.x * 4.0, t * 0.4 + fi)) * 6.0);
    var rc = mix(c1, c3, 0.5);
    if (i == 0) { rc = c1; }
    if (i == 1) { rc = c3; }
    if (i == 2) { rc = c2; }
    col += rc * curtain * rays * (0.62 + sound.beat * 0.3 + sound.drop * 0.4);
  }

  col += mix(c1, c3, 0.5) * exp(-max(p.y + 0.55, 0.0) * 5.0) * (0.12 + sound.bass * 0.15);
  return vec4f(clamp(au_tonemap(col), vec3f(0.0), vec3f(1.0)), 1.0);
}

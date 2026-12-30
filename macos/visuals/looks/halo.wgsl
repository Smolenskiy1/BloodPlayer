// @shader name("Halo")
// @about("Circular radial spectrum equalizer with a pulsing atmospheric aura.")
struct Params {
  // @color default(var(--cover-1, #eb1738)) label("Base")
  c1: vec3f,
  // @color default(var(--cover-2, #ff429e)) label("Peak")
  c2: vec3f,
  // @color default(var(--cover-3, #f2d9e6)) label("Wave")
  c3: vec3f,
  // @range(0.2, 2) step(0.05) default(1) label("Speed")
  speed: f32,
}

fn hl_hash21(p: vec2f) -> f32 {
  let q = fract(p * vec2f(123.34, 456.21));
  let r = q + dot(q, q + 45.32);
  return fract(r.x * r.y);
}

fn hl_noise(p: vec2f) -> f32 {
  let i = floor(p);
  let f = fract(p);
  let u = f * f * (3.0 - 2.0 * f);
  let a = hl_hash21(i);
  let b = hl_hash21(i + vec2f(1.0, 0.0));
  let c = hl_hash21(i + vec2f(0.0, 1.0));
  let d = hl_hash21(i + vec2f(1.0, 1.0));
  return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

fn hl_fbm(p: vec2f) -> f32 {
  var v: f32 = 0.0;
  var a: f32 = 0.5;
  var q = p;
  for (var i: i32 = 0; i < 4; i = i + 1) {
    v += a * hl_noise(q);
    q = q * 2.03 + vec2f(17.1, 31.7);
    a *= 0.5;
  }
  return v;
}

fn hl_tonemap(x: vec3f) -> vec3f {
  return (x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14);
}

fn shade(uv: vec2f, px: vec2f) -> vec4f {
  let t = frame.time * max(params.speed, 0.2);
  let p = aspect_uv(px);
  let r = length(p) + 0.001;
  let a = atan2(p.y, p.x);
  let sym_a = abs(a) / PI;
  let c1 = params.c1;
  let c2 = params.c2;
  let c3 = params.c3;
  var col = vec3f(0.018, 0.012, 0.018);

  let base_r = 0.24 + sound.bass * 0.04 + sound.kick * 0.03;
  let neb = hl_fbm(p * 3.0 + vec2f(cos(t * 0.25), sin(t * 0.22)) * 1.4);
  let halo = exp(-abs(r - base_r) * (4.5 - sound.loudness * 1.2)) * (0.45 + neb * 0.55);
  col += mix(c1, c2, sym_a) * halo * (0.75 + sound.beat * 0.45 + sound.drop * 0.5);

  let bars: f32 = 72.0;
  let ang01 = (a + PI) / TAU;
  let bi = floor(ang01 * bars);
  let bf = abs(fract(ang01 * bars) - 0.5);
  let freq = abs((bi / bars) * 2.0 - 1.0);
  let amp = spectrum(clamp(pow(freq, 1.35) * 0.85, 0.0, 1.0)) * 0.26 + 0.018 + sound.kick * 0.03;
  let in_bar = smoothstep(0.28, 0.14, bf);
  let bar_r = smoothstep(base_r - 0.004, base_r + 0.004, r) * smoothstep(base_r + amp + 0.006, base_r + amp - 0.004, r);
  let h_grad = clamp((r - base_r) / max(amp, 0.01), 0.0, 1.0);
  let bc = mix(c1, mix(c2, vec3f(1.0, 0.96, 0.95), h_grad), h_grad);
  col += bc * in_bar * bar_r * (1.5 + sound.beat * 0.5);

  let inner_ring = exp(-abs(r - (base_r - 0.018)) * 90.0);
  col += mix(c1, vec3f(1.0, 0.9, 0.92), 0.4) * inner_ring * (1.0 + sound.high * 0.7);

  let w = wave(uv.x) * 0.045;
  col += c3 * exp(-abs(p.y - w) * 65.0) * smoothstep(base_r * 0.8, base_r * 0.3, abs(p.x)) * (0.45 + sound.mid * 0.6);
  return vec4f(clamp(hl_tonemap(col), vec3f(0.0), vec3f(1.0)), 1.0);
}

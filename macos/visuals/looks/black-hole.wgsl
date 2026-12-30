// @shader name("Black Hole")
// @about("Gravitational lensing ring and fiery accretion disk pulsing on drops.")
struct Params {
  // @color default(var(--cover-1, #fa333d)) label("Ring")
  c1: vec3f,
  // @color default(var(--cover-2, #ffad3d)) label("Disk")
  c2: vec3f,
  // @range(0.2, 2) step(0.05) default(1) label("Speed")
  speed: f32,
}

fn bh_hash21(p: vec2f) -> f32 {
  let q = fract(p * vec2f(123.34, 456.21));
  let r = q + dot(q, q + 45.32);
  return fract(r.x * r.y);
}

fn bh_noise(p: vec2f) -> f32 {
  let i = floor(p);
  let f = fract(p);
  let u = f * f * (3.0 - 2.0 * f);
  let a = bh_hash21(i);
  let b = bh_hash21(i + vec2f(1.0, 0.0));
  let c = bh_hash21(i + vec2f(0.0, 1.0));
  let d = bh_hash21(i + vec2f(1.0, 1.0));
  return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

fn bh_fbm(p: vec2f) -> f32 {
  var v: f32 = 0.0;
  var a: f32 = 0.5;
  var q = p;
  for (var i: i32 = 0; i < 4; i = i + 1) {
    v += a * bh_noise(q);
    q = q * 2.03 + vec2f(17.1, 31.7);
    a *= 0.5;
  }
  return v;
}

fn bh_tonemap(x: vec3f) -> vec3f {
  return (x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14);
}

fn shade(uv: vec2f, px: vec2f) -> vec4f {
  let t = frame.time * max(params.speed, 0.2);
  let p = aspect_uv(px);
  let r = length(p) + 0.001;
  let a = atan2(p.y, p.x);
  let eh = 0.165 + sound.bass * 0.02 + sound.kick * 0.015;

  let warp = 1.0 + 0.11 / (r * r + 0.04);
  let wp = p * warp;
  let st = floor(wp * 95.0);
  let sh = bh_hash21(st);
  var col = vec3f(0.008, 0.006, 0.012);
  if (sh > 0.992 && r > eh * 1.1) {
    col += vec3f(0.9, 0.85, 1.0) * (0.4 + 0.6 * sh) * smoothstep(eh, eh + 0.2, r);
  }

  let c1 = params.c1;
  let c2 = params.c2;

  let ring_d = abs(r - eh * 1.28);
  let photon = exp(-ring_d * 28.0) * (1.2 + sound.kick * 0.9 + sound.drop * 0.8);
  let swirl_n = bh_fbm(vec2f(a * 3.0 + t * 0.9, r * 14.0 - t * 1.4));
  col += mix(c1, vec3f(1.0, 0.92, 0.85), clamp(photon * 0.6, 0.0, 1.0)) * photon * (0.65 + 0.55 * swirl_n);

  var dp = rot2(p, -0.18);
  dp.y = dp.y * 3.8;
  let dr = length(dp) + 0.001;
  let da = atan2(dp.y, dp.x);
  let disk_mask = exp(-abs(dr - 0.34) * 7.5) * smoothstep(eh * 1.05, eh * 1.3, dr);
  let streaks = bh_fbm(vec2f(da * 4.0 + t * (1.8 + sound.mid * 1.2) + 3.0 / (dr + 0.15), dr * 16.0));
  let doppler = 0.72 + 0.45 * cos(da + 0.6);
  var disk_col = mix(c1, c2, clamp(streaks * 1.25, 0.0, 1.0));
  disk_col = mix(disk_col, vec3f(1.0, 0.95, 0.9), pow(clamp(streaks * doppler, 0.0, 1.0), 3.0));
  let spec_hit = spectrum(clamp(abs(da) / PI, 0.0, 1.0));
  col += disk_col * disk_mask * (0.55 + streaks * 1.35 + spec_hit * 0.7 + sound.beat * 0.45) * doppler;

  let arc_d = abs(r - eh * 1.55) * select(2.5, 1.0, p.y > 0.0);
  col += mix(c1, c2, 0.5) * exp(-arc_d * 18.0) * (0.45 + 0.4 * swirl_n) * (0.7 + sound.high * 0.8);

  col *= smoothstep(eh * 0.96, eh * 1.05, r);
  return vec4f(clamp(bh_tonemap(col), vec3f(0.0), vec3f(1.0)), 1.0);
}

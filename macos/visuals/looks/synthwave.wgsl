// @shader name("Synthwave")
// @about("Neon perspective grid, striped retro sunset, and subtle CRT scanlines.")
struct Params {
  // @color default(var(--cover-1, #f52985)) label("Primary")
  c1: vec3f,
  // @color default(var(--cover-2, #ff8c33)) label("Secondary")
  c2: vec3f,
  // @color default(var(--cover-3, #29d9ff)) label("Grid")
  c3: vec3f,
  // @range(0.2, 2) step(0.05) default(1) label("Speed")
  speed: f32,
}

fn sw_hash21(p: vec2f) -> f32 {
  let q = fract(p * vec2f(123.34, 456.21));
  let r = q + dot(q, q + 45.32);
  return fract(r.x * r.y);
}

fn sw_tonemap(x: vec3f) -> vec3f {
  return (x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14);
}

fn shade(uv: vec2f, px: vec2f) -> vec4f {
  let t = frame.time * max(params.speed, 0.2);
  let p = aspect_uv(px);
  let hor: f32 = -0.05;
  let c1 = params.c1;
  let c2 = params.c2;
  let c3 = params.c3;

  var col = mix(
    vec3f(0.03, 0.01, 0.06),
    mix(c1 * 0.22, vec3f(0.01, 0.0, 0.03), clamp((p.y - hor) * 1.4, 0.0, 1.0)),
    clamp(p.y - hor + 0.15, 0.0, 1.0)
  );

  if (p.y > hor) {
    let st = floor(p * 110.0);
    let h = sw_hash21(st);
    if (h > 0.992) {
      col += vec3f(0.9, 0.85, 1.0) * (0.4 + 0.6 * sin(t * 2.5 + h * 50.0)) * (0.4 + sound.high);
    }
  }

  let sp = p - vec2f(0.0, hor + 0.24);
  let sr = length(sp);
  let sun_r = 0.26 + sound.bass * 0.03 + sound.kick * 0.025;
  let sun_glow = exp(-max(sr - sun_r, 0.0) * 5.0) * (0.55 + sound.kick * 0.45);
  col += mix(c1, c2, 0.4) * sun_glow * smoothstep(hor - 0.1, hor + 0.12, p.y);
  if (sr < sun_r && p.y > hor) {
    let grad = clamp((sp.y + sun_r) / (2.0 * sun_r), 0.0, 1.0);
    let sun_col = mix(c1 * 1.35, mix(vec3f(1.0, 0.52, 0.22), vec3f(1.0, 0.92, 0.55), grad), grad);
    let stripe = sin((sp.y + sun_r) * 75.0 - t * 1.2);
    let cut = smoothstep(-0.1, 0.1, stripe + grad * 1.45 - 0.25);
    col = mix(col, sun_col, cut);
  }

  col += mix(c1, c2, 0.35) * exp(-abs(p.y - hor) * 26.0) * (0.9 + sound.beat * 0.6 + sound.drop * 0.8);

  if (p.y < hor) {
    let dy = max(hor - p.y, 0.004);
    let z = 0.55 / dy;
    let wave_h = spectrum(clamp(abs(p.x) * 0.65, 0.0, 1.0)) * 0.18 * exp(-abs(p.x) * 0.45);
    let gx = p.x * z * 1.4;
    let gz = z + t * (2.8 + sound.loudness * 1.8) + wave_h;
    let lx = abs(fract(gx - 0.5) - 0.5) / max(0.015, 0.012 * z);
    let lz = abs(fract(gz - 0.5) - 0.5) / max(0.015, 0.006 * z * z);
    let line_v = max(1.0 - clamp(lx * 0.75, 0.0, 1.0), 1.0 - clamp(lz * 0.75, 0.0, 1.0));
    let fade = exp(-z * 0.085);
    let grid_col = mix(c1, c3, clamp(sin(z * 0.25 - t) * 0.5 + 0.5, 0.0, 1.0));
    col += grid_col * line_v * fade * (1.25 + sound.kick * 0.75 + sound.beat * 0.35);
    col += c1 * exp(-dy * 9.0) * 0.18 * (0.6 + sound.bass);
  }

  col *= 0.90 + 0.10 * sin(px.y * 1.57);
  let d = uv - 0.5;
  col *= 1.0 - 0.28 * dot(d, d) * 2.2;
  return vec4f(clamp(sw_tonemap(col), vec3f(0.0), vec3f(1.0)), 1.0);
}

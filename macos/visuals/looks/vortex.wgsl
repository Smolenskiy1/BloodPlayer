// @shader name("Vortex")
// @about("Swirling fractal vortex with MilkDrop-style motion feedback trails.")
struct Params {
  // @color default(var(--cover-1, #f5294d)) label("Primary")
  c1: vec3f,
  // @color default(var(--cover-2, #ff703d)) label("Accent")
  c2: vec3f,
  // @color default(var(--cover-3, #2edbf0)) label("Swirl")
  c3: vec3f,
  // @range(0.2, 2) step(0.05) default(1) label("Speed")
  speed: f32,
}

fn vx_tonemap(x: vec3f) -> vec3f {
  return (x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14);
}

fn shade(uv: vec2f, px: vec2f) -> vec4f {
  let t = frame.time * max(params.speed, 0.2);
  let p = aspect_uv(px);
  let r = length(p) + 0.001;
  let a = atan2(p.y, p.x);

  let d = uv - 0.5;
  let zoom = 0.968 - sound.bass * 0.016 - sound.kick * 0.012;
  let twist = 0.028 * sin(t * 0.45) + sound.mid * 0.022;
  let fuv = clamp(rot2(d * zoom, twist) + 0.5, vec2f(0.0), vec2f(1.0));
  let prev = last(fuv).rgb * (0.915 - sound.drop * 0.03);

  let c1 = params.c1;
  let c2 = params.c2;
  let c3 = params.c3;
  let rings = abs(sin(r * 16.0 - t * 2.4 + sin(a * 3.0 + t) * 1.4));
  let rib = pow(clamp(1.0 - rings, 0.0, 1.0), 6.0);
  let sp = spectrum(clamp(abs(a) / PI, 0.0, 1.0));
  var fresh = mix(c1, c3, clamp(sin(a * 2.0 + t * 0.8) * 0.5 + 0.5, 0.0, 1.0));
  fresh = mix(fresh, c2, clamp(sp * 1.2 + sound.high * 0.4, 0.0, 1.0));
  let center_ring = exp(-abs(r - (0.19 + sound.bass * 0.06 + sound.kick * 0.04)) * 38.0);
  var col = prev + fresh * rib * (0.28 + sound.beat * 0.35 + sp * 0.25) * smoothstep(1.2, 0.08, r);
  col += mix(c1, vec3f(1.0, 0.95, 0.9), 0.35) * center_ring * (0.55 + sound.kick * 0.7 + sound.drop * 0.5);
  return vec4f(clamp(vx_tonemap(col), vec3f(0.0), vec3f(1.0)), 1.0);
}

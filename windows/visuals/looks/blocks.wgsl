// @shader name("Blocks")
// @crisp
// @about("A poster of simple shapes that is laid anew all the time. Kicks turn them, snares change their colours, and each part of the song brings a new poster.")
struct Params {
  // @color default(var(--cover-1, #e8132b)) label("Colour 1")
  one: vec3f,
  // @color default(var(--cover-2, #f2a71b)) label("Colour 2")
  two: vec3f,
  // @color default(#f1eadb) label("Paper")
  paper: vec3f,
  // @color default(#141211) label("Ink")
  ink: vec3f,
  // @range(2, 7) step(1) default(4) label("Rows")
  rows: f32,
}

fn since(signal: f32) -> f32 { return -0.5 * log(max(signal, 0.000001)); }
// A quarter turn: quick, a little too far, and back.
fn snap_(age: f32) -> f32 { return 1.0 - exp(-age * 13.0) * cos(age * 17.0); }

// Album colours, kept away from the paper, the ink and each other.
fn apart(c: vec3f, light: f32) -> vec3f {
  let o = srgb_to_oklab(c);
  let l = clamp(o.x, light - 0.09, light + 0.09);
  return clamp(oklab_to_srgb(vec3f(l, o.yz * 1.15)), vec3f(0.0), vec3f(1.0));
}

fn colour(k: i32) -> vec3f {
  let i = ((k % 4) + 4) % 4;
  if (i == 0) { return params.paper; }
  if (i == 1) { return apart(params.one, 0.58); }
  if (i == 2) { return params.ink; }
  return apart(params.two, 0.76);
}

// How far `q` (-0.5..0.5 in its square) is from the shape; under 0 inside.
fn shape(q: vec2f, kind: i32, swell: f32) -> f32 {
  let c = q + vec2f(0.5);
  if (kind == 0) { return length(c) - 1.0; }
  if (kind == 1) { return max(length(q) - 0.5, -q.y); }
  if (kind == 2) { return length(q) - 0.36 * swell; }
  if (kind == 3) { return (q.x + q.y) * 0.7071; }
  if (kind == 4) { return abs(abs(length(c) - 0.5) - 0.25) - 0.125; }
  if (kind == 5) { return max(length(q - vec2f(0.0, 0.5)) - 0.5, 0.0) * step(0.0, q.y) + max(length(q + vec2f(0.0, 0.0)) - 0.5, 0.0) * step(q.y, 0.0); }
  if (kind == 6) { return abs(fract(q.x * 3.0) - 0.5) / 3.0 - 0.0833; }
  return max(length(c) - 1.0, 0.34 * (2.0 - swell) - length(c));
}

fn shade(uv: vec2f, px: vec2f) -> vec4f {
  let p = aspect_uv(px);
  let turned = -1.4 * log(max(sound.turn, 0.0001));
  let kick = since(sound.kick);
  let snare = since(sound.snare);
  let quiet = sound.beats * 0.5;

  let cell_new = floor(p * params.rows + 100.0);
  // A new part runs over the poster from the middle out.
  let late = length(cell_new - 100.0) * 0.055 + 0.10 * hash12(cell_new);
  let fresh = turned > late;
  let seed = sound.part + select(-1.0, 0.0, fresh);
  let grow = select(1.0, 1.0 - exp(-(turned - late) * 9.0), fresh && turned < 3.0);

  // Now and then four squares are one large one.
  let quad = floor((p * params.rows + 100.0) * 0.5);
  let large = hash12(quad + seed * 7.3) < 0.26;
  let rows = select(params.rows, params.rows * 0.5, large);
  let at = p * rows + select(100.0, 50.0, large);
  let cell = floor(at) + select(0.0, 900.0, large);
  let h = hash12(cell + seed * 3.7);
  let h2 = hash12(cell * 1.7 + 41.0 + seed * 1.3);
  let h3 = hash12(cell * 0.7 + 87.0 + seed * 2.1);

  // Turns are counted, so that a square keeps what it did.
  let rate = 0.30 + 0.30 * h2;
  let full = floor(sound.kicks * rate + h);
  let was = floor((sound.kicks - 1.0) * rate + h);
  let slow = floor(quiet * 0.35 + h3);
  let slow_was = floor((floor(quiet) - 1.0) * 0.35 + h3);
  let slow_now = floor(floor(quiet) * 0.35 + h3);
  let beat_age = fract(quiet) * 120.0 / clamp(sound.tempo, 60.0, 200.0);
  let turns = mix(was, full, snap_(kick)) + mix(slow_was, slow_now, snap_(beat_age));
  let q = rot2(fract(at) - 0.5, turns * PI * 0.5 * select(-1.0, 1.0, h3 > 0.5));

  let pick = i32(h2 * 9.99);
  let kind = select(select(select(select(select(select(6, 7, pick == 7), 4, pick == 6), 3, pick == 5), 2, pick == 4), 1, pick == 3 || pick == 8), 0, pick < 3);
  let swell = 1.0 + 0.28 * sound.bass * sound.alive;
  let size = max(grow, 0.001);
  let d = shape(q / size, kind, swell) * size;
  let dot_ = rows / min(frame.resolution.x, frame.resolution.y);
  let on = smoothstep(dot_ * 0.75, -dot_ * 0.75, d);

  // A snare gives some squares other colours; they come in from one side.
  let pace = 0.22 + 0.2 * h;
  let c_now = i32(floor(sound.snares * pace + h3 * 9.0));
  let c_was = i32(floor((sound.snares - 1.0) * pace + h3 * 9.0));
  let across = smoothstep(-dot_, dot_, (1.0 - exp(-snare * 14.0)) * 1.02 - fract(at.x));
  let base = i32(h * 11.0);
  let back_now = base + c_now;
  let back_was = base + c_was;
  let step_ = 1 + i32(h2 * 17.0) % 3;
  let back = mix(colour(back_was), colour(back_now), across);
  let front = mix(colour(back_was + step_), colour(back_now + step_), across);
  var c = mix(back, front, on);
  c += grain(px, 0.018);
  return vec4f(clamp(c, vec3f(0.0), vec3f(1.0)), 1.0);
}

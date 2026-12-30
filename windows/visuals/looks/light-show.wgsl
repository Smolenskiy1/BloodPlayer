// @shader name("Light show")
// @about("Lasers in a dark room. A kick opens a star, a snare throws a fan, hats step single beams round, and between them it is black. A drop keeps every lamp on. Without drums a few beams turn slowly with the tune.")
struct Params {
  // @enum(show, violet, cyan, green, magenta, red, blue, white) default(show) label("Colours")
  colour: u32,
  // @range(0.4, 1.6) step(0.05) default(1) label("Beams")
  beams: f32,
  // @range(0, 2) step(0.05) default(1) label("Haze")
  haze: f32,
  // @range(0, 3) step(0.05) default(1) label("Room light")
  room: f32,
  // @range(0.25, 2) step(0.05) default(1) label("Speed")
  speed: f32,
}

const SIDE = 0.125;

// Each colour has a trace of the others, so that the hottest places turn white.
fn lamp(k: i32) -> vec3f {
  if (k == 1) { return vec3f(0.003, 0.72, 1.00); }
  if (k == 2) { return vec3f(0.012, 1.00, 0.055); }
  if (k == 3) { return vec3f(1.00, 0.008, 0.62); }
  if (k == 4) { return vec3f(1.00, 0.010, 0.006); }
  if (k == 5) { return vec3f(0.022, 0.15, 1.00); }
  if (k == 6) { return vec3f(0.45, 1.00, 0.008); }
  if (k == 7) { return vec3f(0.75, 0.88, 1.00); }
  return vec3f(0.36, 0.022, 1.00);
}

// The colours of a part of the song: three that go together, and which of them this is.
fn ink(part: f32, which: i32) -> vec3f {
  if (params.colour > 0u) { return lamp(select(i32(params.colour) - 1, 7, params.colour == 7u)); }
  let trio = i32(part + 0.5) % 5;
  let w = (which % 3 + 3) % 3;
  if (trio == 0) { return lamp(select(select(5, 1, w == 1), 0, w == 0)); }
  if (trio == 1) { return lamp(select(select(3, 6, w == 1), 2, w == 0)); }
  if (trio == 2) { return lamp(select(select(0, 3, w == 1), 1, w == 0)); }
  if (trio == 3) { return lamp(select(select(3, 5, w == 1), 4, w == 0)); }
  return lamp(select(select(5, 0, w == 1), 2, w == 0));
}

// `n` beams from `at`, `gap` apart, around the direction `mid`. Every second one has the other colour.
fn fan(p: vec2f, at: vec2f, mid: f32, gap: f32, n: f32, a: vec3f, b: vec3f) -> vec3f {
  let q = p - at;
  let r = length(q);
  let dot_ = 1.0 / min(frame.resolution.x, frame.resolution.y);
  let thin = 0.00085 + 0.0014 * r;
  // Never under a pixel; what is wider than it should be is dimmer for it.
  let w = max(thin, 0.62 * dot_);
  let dim = pow(thin / w, 0.85);
  let off = atan2(q.y, q.x) - mid;
  let turn = off - TAU * floor(off / TAU + 0.5);
  let hot = 0.25 + exp(-r * 3.2);
  // The two beams nearest to here; the others are too far to be seen.
  let place = turn / max(gap, 0.0001) + 0.5 * (n - 1.0);
  let near = clamp(floor(place), 0.0, max(n - 2.0, 0.0));
  var sum = vec3f(0.0);
  for (var i = 0; i < 2; i++) {
    let k = near + f32(i);
    let d = turn - (k - 0.5 * (n - 1.0)) * gap;
    if (k > n - 1.0 || abs(d) > 1.5) { continue; }
    let away = abs(r * sin(d)) / w;
    let light = exp(-away * away) + 0.022 * params.haze / (1.0 + away * away * 0.05);
    // White hot in the middle, near the lamp the most.
    let core = light * light;
    sum += mix(a, b, f32(i32(k) % 2)) * light + vec3f(0.42) * core * core * hot;
  }
  // Closed up they lie on each other, and are as bright as all together, nearly.
  let crowd = clamp(w * 2.0 / (max(gap, 0.0001) * max(r, 0.002)), 1.0, max(min(n, 5.0) * 0.6, 1.0));
  return sum * crowd * dim * (1.5 + 2.0 * exp(-r * 5.0));
}

// The glass a beam comes from: white hot, with a little light around.
fn point(p: vec2f, at: vec2f, c: vec3f) -> vec3f {
  let q = p - at;
  let r = dot(q, q);
  return (c + 0.10) * exp(-r * 60000.0) * 14.0 + c * (0.00009 / (r + 0.00005) + 0.022 * params.haze * exp(-r * 45.0));
}

fn even(n: f32) -> f32 { return max(floor(n * params.beams + 0.5), 1.0); }

// Out fast, then ever slower.
fn ease(age: f32, speed: f32) -> f32 { return 1.0 - exp(-age * speed); }

// A gesture that began `age` seconds ago: a shape opens and turns on. `kind` says which, `n` counts them, `big` lights all three lamps.
fn gesture(p: vec2f, kind: i32, age: f32, n: f32, big: bool, thick: f32, a: vec3f, b: vec3f) -> vec3f {
  let open = ease(age, 15.0);
  let odd = select(-1.0, 1.0, i32(n) % 2 == 0);
  let go = odd * params.speed;
  let m = vec2f(-p.x, p.y);
  // Half of it, and the same in the mirror.
  var mid = 0.0;
  var gap = 0.0;
  var many = 7.0;
  var tilt = 0.0;
  let less = 1.0 - 0.5 * thick;
  var twin = true;
  var three = big;
  if (kind == 0) {
    // A flat line that opens into a star.
    many = even(select(9.0, 7.0, big) * less);
    gap = PI / many * open;
    mid = go * 0.10 * ease(age, 5.0);
    tilt = 0.13;
  } else if (kind == 1) {
    // Three stars, all turning one way.
    many = even(5.0 * less);
    gap = PI / many;
    mid = go * (0.55 * open + 0.35 * age);
    tilt = 0.21;
    three = true;
  } else if (kind == 2) {
    // An X that spreads.
    many = even(4.0 * less);
    gap = 0.030 + 0.075 * open;
    mid = 0.62 + go * 0.10 * open;
    tilt = 0.12;
  } else if (kind == 3) {
    // An hourglass.
    many = even(9.0 * less);
    gap = 0.02 + 0.135 * open;
    mid = PI * 0.5;
    twin = false;
  } else if (kind == 4) {
    // Up: three narrow fans that open.
    many = even(8.0 * less);
    gap = 0.012 + 0.095 * open;
    mid = PI * 0.5;
    tilt = -0.20 * open;
    twin = false;
    three = true;
  } else if (kind == 5) {
    // To one side, then to the other.
    many = even(9.0 * less);
    gap = 0.03 + 0.060 * open;
    mid = select(PI, 0.0, odd > 0.0) + odd * (0.34 - 0.30 * open);
    twin = false;
  } else if (kind == 6) {
    // A fan swept over the ceiling.
    many = even(11.0 * less);
    gap = 0.075;
    mid = PI * 0.5 - go * (0.95 - 1.25 * ease(age, 7.0));
    twin = false;
  } else {
    // Down to the floor, and a line to each side.
    many = even(8.0 * less);
    gap = 0.22 * open;
    mid = -PI * 0.5;
    twin = false;
  }
  var c = vec3f(0.0);
  let left = vec2f(-SIDE, 0.0);
  let right = vec2f(SIDE, 0.0);
  c += fan(p, vec2f(0.0), mid, gap, many, a, b);
  if (twin) { c += fan(m, vec2f(0.0), mid, gap, many, a, b); }
  if (kind == 3) { c += fan(p, vec2f(0.0), -mid, gap, many, b, a); }
  if (kind == 7) {
    c += fan(p, vec2f(0.0), 0.0, PI, 1.0, b, b);
    c += fan(p, vec2f(0.0), PI, PI, 1.0, b, b);
  }
  c += point(p, vec2f(0.0), a);
  if (three) {
    c += fan(p, left, mid + tilt, gap, many, b, a);
    c += fan(p, right, mid - tilt, gap, many, b, a);
    if (twin) {
      c += fan(m, left, mid + tilt, gap, many, b, a);
      c += fan(m, right, mid - tilt, gap, many, b, a);
    }
    c += point(p, left, b) + point(p, right, b);
  }
  return c;
}

// How bright a hit is: full at once, held, and black again in a twentieth of a second.
fn hold(age: f32, long: f32) -> f32 {
  return (1.0 - 0.35 * clamp(age / long, 0.0, 1.0)) * (1.0 - smoothstep(long, long + 0.05, age));
}

fn since(signal: f32) -> f32 { return -0.5 * log(max(signal, 0.000001)); }

// Bare concrete, seen only by what the beams throw on it: a wall, its corners, the floor, a table.
fn concrete(p: vec2f) -> f32 {
  let wide = 0.5 * frame.resolution.x / min(frame.resolution.x, frame.resolution.y);
  let high = 0.5 * frame.resolution.y / min(frame.resolution.x, frame.resolution.y);
  let wall = vec2f(0.60 * wide, 0.62 * high);
  let c = vec2f(p.x + 0.05 * wide, p.y - 0.10 * high);
  let q = abs(c) / wall;
  let deep = max(max(q.x, q.y), 1.0);
  let on = c / deep;
  var v = 0.0;
  if (deep <= 1.0) {
    // Boards left their lines in it.
    let plate = vec2f(p.x * 3.1 + 0.4, p.y * 3.1 + 0.2);
    let seam = min(abs(fract(plate.x) - 0.5), abs(fract(plate.y) - 0.5));
    v = 0.75 - 0.30 * smoothstep(0.012, 0.0, seam) + 0.16 * gnoise(p * 5.0) + 0.10 * gnoise(p * 23.0);
    v *= 0.55 + 0.45 * smoothstep(1.0, 0.80, max(q.x, q.y));
  } else {
    let side = q.x > q.y;
    let along = select(on.x / wall.x, on.y / wall.y, side) * 3.0;
    v = select(select(0.30, 0.62, c.y < 0.0), 0.42, side) + 0.12 * gnoise(vec2f(along, log(deep) * 7.0) * 2.0);
    v *= 0.55 + 0.45 * smoothstep(1.0, 1.14, deep);
  }
  return v;
}

fn shade(uv: vec2f, px: vec2f) -> vec4f {
  let p = aspect_uv(px);
  let m = vec2f(-p.x, p.y);
  let part = sound.part;
  let turned = -1.4 * log(max(sound.turn, 0.0001));
  let t = sound.flow * params.speed;
  let dropped = -1.1 * log(max(sound.drop, 0.0001));
  let kick = since(sound.kick);
  let snare = since(sound.snare);
  let hat = since(sound.hat);
  let beat = 60.0 / clamp(sound.tempo, 70.0, 180.0);
  var c = vec3f(0.0);
  // What the walls get of it.
  var lit = vec3f(0.0);

  let peak = smoothstep(0.05, 0.12, sound.drop) * smoothstep(0.1, 0.4, sound.loudness);
  // A hit lasts a part of the beat, and what it looks like was settled when it began.
  let long = clamp(beat * 0.34, 0.12, 0.26);
  // A lone thump in a quiet song is no drum.
  let firm = 0.4 + 0.6 * max(min(sound.drums, 1.0), smoothstep(0.0, 0.3, sound.drop));
  // The thicker they come, the fewer beams each has, so that a fast song is a dance and not a strobe.
  let thick = clamp(sound.drums - 1.0, 0.0, 1.0);
  if (sound.kicks > 0.0 && kick < long + 0.05) {
    let n = sound.kicks;
    let mine = part - select(0.0, 1.0, turned < kick && turned < 1.0);
    // The next hit takes the lamps over.
    let on = hold(kick, long) * firm * (1.0 - 0.4 * thick) * (1.0 - 0.75 * peak) * select(1.0, 1.0 - smoothstep(0.0, 0.05, snare), snare < kick);
    let kinds = i32(n) % 5;
    let kind = select(select(select(0, 2, kinds == 1), 3, kinds == 2), 1, kinds == 3);
    c += gesture(p, kind, kick, n, (sound.force > 0.6 && (thick < 0.5 || dropped - kick < 0.6)) || (kinds == 4 && thick < 0.5), thick, ink(mine, i32(n)), ink(mine, i32(n) + 1)) * on;
    lit += ink(mine, i32(n)) * on;
  }
  if (sound.snares > 0.0 && snare < long * 0.9 + 0.05) {
    let n = sound.snares;
    let mine = part - select(0.0, 1.0, turned < snare && turned < 1.0);
    let on = hold(snare, long * 0.9) * firm * (1.0 - 0.4 * thick) * (1.0 - 0.75 * peak) * select(1.0, 1.0 - smoothstep(0.0, 0.05, kick), kick < snare);
    let kind = 4 + (i32(n) * 3 + i32(floor(n / 4.0))) % 4;
    c += gesture(p, kind, snare, n, sound.force > 0.6 && (thick < 0.5 || dropped - snare < 0.6), thick, ink(mine, i32(n) + 2), ink(mine, i32(n))) * on;
    lit += ink(mine, i32(n) + 2) * on;
  }
  // Hats: one beam to each side, a step further each time.
  if (sound.hats > 0.0 && hat < 0.13) {
    let n = sound.hats;
    let mid = -0.9 + 0.36 * f32(i32(n) % 8);
    let one = ink(part, i32(n) / 8 + 1);
    let split = i32(n) / 16 % 3 == 2;
    let on = 0.8 * hold(hat, 0.08);
    c += fan(p, vec2f(0.0), mid, 1.0, 1.0, one, one) * on;
    c += fan(m, vec2f(0.0), mid, 1.0, 1.0, one, one) * on * select(1.0, 0.0, split);
    c += point(p, vec2f(0.0), one) * 0.6 * on;
    lit += one * 0.25 * on;
  }

  // A drop: for three seconds all lamps stay on, turning, and every kick whips them on.
  if (peak > 0.002) {
    let turn = t * 0.30 + 0.30 * (sound.kicks - exp(-kick * 11.0) + dropped * 0.5) * params.speed;
    let many = even(6.0);
    let gap = PI / many;
    let a = ink(part, 0);
    let b = ink(part, 1);
    let on = peak * (0.62 + 0.38 * exp(-kick * 7.0));
    c += fan(p, vec2f(0.0), turn, gap, many, a, b) * on;
    c += fan(-p, vec2f(0.0), turn, gap, many, a, b) * on;
    c += fan(p, vec2f(-SIDE, 0.0), -turn, gap, many, b, a) * on;
    c += fan(-p, vec2f(SIDE, 0.0), -turn, gap, many, b, a) * on;
    c += fan(p, vec2f(SIDE, 0.0), PI * 0.5 - turn, gap, many, b, a) * on;
    c += fan(-p, vec2f(-SIDE, 0.0), PI * 0.5 - turn, gap, many, b, a) * on;
    c += (point(p, vec2f(0.0), a) + point(p, vec2f(-SIDE, 0.0), b) + point(p, vec2f(SIDE, 0.0), b)) * on;
    lit += a * on;
  }

  // No drums for a while: a few beams turn with the tune.
  let calm = (1.0 - peak) * max(1.0 - sound.drums, 0.0) * (1.0 - smoothstep(0.35, 0.6, sound.build));
  let tune = calm * sound.alive * smoothstep(0.02, 0.75, sound.loudness);
  if (tune > 0.002) {
    let a = ink(part, 0);
    let b = ink(part, 1);
    let sway = 0.5 + 0.5 * sin(t * 0.62);
    let low = 3.0;
    let gap = 0.10 + 0.12 * sway;
    // Below they breathe on both sides; above, a fan goes from wall to wall.
    let rest_ = -0.45 - 0.35 * sin(t * 0.21);
    c += fan(p, vec2f(0.0), rest_, gap, low, a, a) * tune;
    c += fan(m, vec2f(0.0), rest_, gap, low, a, a) * tune;
    let over_ = PI * 0.5 + 0.95 * sin(t * 0.35);
    let up = smoothstep(0.15, 0.7, sound.mid_slow + 0.4 * sound.high_slow);
    c += fan(p, vec2f(0.0), over_, 0.06 + 0.10 * (1.0 - sway), 5.0, b, b) * tune * up;
    c += point(p, vec2f(0.0), mix(a, b, 0.5)) * tune;
    lit += mix(a, b, 0.4 * up) * 0.7 * tune;
    // When it is loud, the lamps beside join.
    let wide = tune * smoothstep(0.65, 0.95, sound.loudness) * 0.8;
    let turn = t * 0.30;
    c += fan(p, vec2f(-SIDE, 0.0), turn, PI / 3.0, 6.0, b, a) * wide;
    c += fan(p, vec2f(SIDE, 0.0), PI - turn, PI / 3.0, 6.0, b, a) * wide;
    c += (point(p, vec2f(-SIDE, 0.0), b) + point(p, vec2f(SIDE, 0.0), b)) * wide;
    lit += b * 0.4 * wide;
  }

  // It builds: more and more beams, stepping faster and faster.
  let rise = smoothstep(0.35, 0.6, sound.build) * sound.alive * smoothstep(0.1, 0.4, sound.loudness);
  if (rise > 0.002) {
    let fast = select(select(1.0, 2.0, sound.build > 0.62), 4.0, sound.build > 0.85);
    let n = floor(sound.beats * fast);
    let into = fract(sound.beats * fast);
    let many = even(1.0 + floor(sound.build * 6.0));
    let mid = -1.2 + 2.4 * hash11(n * 0.37 + 3.0) + select(-0.3, 0.3, i32(n) % 2 == 0) * ease(into, 3.0) * params.speed;
    let a = ink(part, i32(n));
    let step_ = (0.16 + 0.12 * hash11(n + 0.7)) * ease(into, 9.0);
    let x = select(m, p, i32(n) % 2 == 0);
    let on = rise * 0.9;
    c += fan(p, vec2f(-SIDE, 0.0), mid, step_, many, a, a) * on;
    c += fan(m, vec2f(-SIDE, 0.0), mid, step_, many, a, a) * on;
    c += fan(x, vec2f(0.0), PI - mid, step_, many, a, a) * on;
    c += (point(p, vec2f(-SIDE, 0.0), a) + point(p, vec2f(SIDE, 0.0), a) + point(p, vec2f(0.0), a)) * on;
    lit += a * 0.6 * on;
  }

  // Nobody plays anything: two beams, dim and slow.
  let idle = 1.0 - smoothstep(0.02, 0.2, sound.alive);
  if (idle > 0.002) {
    let s = frame.time * 0.10 * params.speed;
    let a = ink(0.0, 0);
    let b = ink(0.0, 1);
    c += fan(p, vec2f(0.0), PI * 0.5 + 0.8 * sin(s), 0.5 + 0.2 * sin(s * 1.7), 3.0, a, b) * 0.6 * idle;
    c += point(p, vec2f(0.0), a) * 0.6 * idle;
    lit += a * 0.4 * idle;
  }

  // Smoke hangs in the room, thicker here than there.
  if (c.x + c.y + c.z > 0.0005) { c *= 1.0 + params.haze * (0.30 * gnoise(p * 4.0 + vec2f(frame.time * 0.05, frame.time * 0.02)) + 0.16 * gnoise(p * 13.0 - vec2f(frame.time * 0.08, 0.0))); }

  if (params.room > 0.0 && lit.x + lit.y + lit.z > 0.001) { c += lit * concrete(p) * 0.034 * params.room / (0.45 + 4.5 * dot(p, p)); }
  return vec4f(linear_to_srgb(vec3f(1.0) - exp(-c * 1.5)), 1.0);
}

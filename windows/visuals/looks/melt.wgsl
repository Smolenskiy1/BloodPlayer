// @shader name("Melt")
// @about("The bass pulls liquid colour out of a tunnel and the mids stir it. A drop sends a wave through it, and each new part of the song moves its colours on.")
struct Params {
  // @color default(#12063a) label("Night")
  night: vec3f,
  // @color default(#ff2d6f) label("Hot")
  hot: vec3f,
  // @color default(#ffb23e) label("Gold")
  gold: vec3f,
  // @color default(#12d3c4) label("Sea")
  sea: vec3f,
  // @color default(#6b2bff) label("Violet")
  violet: vec3f,
  // @color default(var(--cover-1, #808080)) label("From the cover")
  cover_ink: vec3f,
  // @color default(var(--cover-dark, #808080)) label("Its shade")
  cover_dark: vec3f,
  // @range(0, 1) step(0.01) default(0.5) label("Cover")
  cover: f32,
  // @range(0, 2) step(0.01) default(1) label("Speed")
  speed: f32,
  // @range(0, 2) step(0.01) default(1) label("Swirl")
  swirl: f32,
  // @range(0, 1) step(0.01) default(0.5) label("Folds")
  folds: f32,
  // @range(0, 1) step(0.01) default(0.7) label("Shine")
  shine: f32,
}

// The opposite of aspect_uv.
fn to_uv(p: vec2f) -> vec2f {
  let r = frame.resolution;
  return vec2f(p.x, -p.y) * min(r.x, r.y) / r + 0.5;
}

// The four bright colours in a ring, mixed as light.
fn dye(x: f32, a: vec3f, b: vec3f, c: vec3f, d: vec3f) -> vec3f {
  let k = fract(x) * 4.0;
  let f = smoothstep(0.1, 0.9, fract(k));
  if (k < 1.0) { return mix(a, b, f); }
  if (k < 2.0) { return mix(b, c, f); }
  if (k < 3.0) { return mix(c, d, f); }
  return mix(d, a, f);
}

// A colour of the palette, drawn towards the cover's: by `near` in full, and it stays as strong as it was. A cover without
// colour (grey, or none at all) draws nothing.
fn drawn(own: vec3f, to: vec3f, near: f32) -> vec3f {
  let a = srgb_to_oklab(own);
  let k = near * smoothstep(0.02, 0.07, length(to.yz));
  let ab = mix(a.yz, to.yz, k);
  let much = mix(length(a.yz), length(to.yz), k);
  // Of opposite colours grey would be left: half of what is lost comes back.
  let back = mix(length(ab), much, 0.5) / max(length(ab), 0.02);
  return max(oklab_to_linear(vec3f(mix(a.x, to.x, k * 0.8), ab * back)), vec3f(0.0));
}

// The alpha of a picture is the height of the liquid there; the colours are made from it anew each time, so they never
// turn to mud.
fn height(p: vec2f) -> f32 {
  return last(to_uv(p)).a;
}

// Two noises at once, from the same corners: gnoise3 twice costs twice as much.
fn corner(i: vec3f, f: vec3f) -> vec2f {
  let g = hash33(i) * 2.0 - 1.0;
  let n = g / max(length(g), 0.0001);
  return vec2f(dot(n, f), dot(n.yzx * vec3f(-1.0, 1.0, 1.0), f));
}
fn twin(p: vec3f) -> vec2f {
  let i = floor(p);
  let f = p - i;
  let u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
  let e = vec2f(0.0, 1.0);
  let near = mix(mix(corner(i, f), corner(i + e.yxx, f - e.yxx), u.x), mix(corner(i + e.xyx, f - e.xyx), corner(i + e.yyx, f - e.yyx), u.x), u.y);
  let far = mix(mix(corner(i + e.xxy, f - e.xxy), corner(i + e.yxy, f - e.yxy), u.x), mix(corner(i + e.xyy, f - e.xyy), corner(i + e.yyy, f - e.yyy), u.x), u.y);
  return mix(near, far, u.z);
}

fn shade(uv: vec2f, px: vec2f) -> vec4f {
  let p = aspect_uv(px);
  let t = sound.flow;
  let go = sound.pace * params.speed * 0.8;
  let r = length(p);
  let live = 0.2 + 0.8 * sound.loudness * sound.alive;

  // Seconds since the drop, and the wave that runs out from it.
  let since = -1.1 * log(max(sound.drop, 0.0001));
  let front = r - since * 0.9;
  let shock = (exp(-front * front * 700.0) + 0.35 * exp(-max(-front, 0.0) * 7.0) * step(front, 0.0)) * smoothstep(0.03, 0.2, sound.drop);

  // Where the liquid here was a picture ago: nearer the middle, a little turned, pushed about by slow currents.
  let eye = 0.07 * vec2f(sin(t * 0.31), cos(t * 0.23));
  var q = p - eye;
  let near = length(q);
  q *= 1.0 - (0.0035 + 0.010 * sound.bass_slow + 0.014 * sound.bass * sound.bass) * live * go - shock * 0.05 * sound.pace;
  q = rot2(q, (0.011 * sin(t * 0.17) + 0.006 * sin(sound.beats * PI * 0.125)) * params.swirl * go * live * (1.4 - near));
  q += eye;
  let s = p * 2.1;
  let push = twin(vec3f(s, t * 0.16));
  let fine = twin(vec3f(s * 2.7 + push * 2.0, t * 0.3 + 9.0));
  q += (push * 0.0085 + fine * 0.0050 * (0.4 + sound.mid_slow)) * live * go * params.swirl;

  // Near things pull together, far ones push apart: this is what makes folds and drops out of a blur. The wide blur is a
  // smaller copy of the picture, so it costs little.
  let size = 0.008 + 0.0075 * r;
  let h0 = height(q);
  let close = glow(to_uv(q), size).a;
  let wide = glow(to_uv(q), size * 5.0).a;
  var h = mix(h0, close, 0.35 * min(go, 1.5));
  h += (close - wide) * (0.10 + 0.16 * params.folds) * min(go, 1.5);
  h = mix(h, 0.5 + 0.5 * tanh((h - 0.5) * 2.4), 0.05 * go);

  // What the music pours in: a ring bent by the waveform, and arms for the spectrum.
  let a = atan2(p.y - eye.y, p.x - eye.x);
  let turn = a / TAU + 0.5;
  let sway = 0.5 - 0.5 * cos(turn * TAU);
  let ring = 0.085 + 0.055 * sound.bass + 0.085 * wave(turn) * sway;
  let line = smoothstep(0.012, 0.0, abs(near - ring) - 0.002);
  let arms = 3.0 + floor((sound.beats / 32.0) % 3.0);
  let fan = abs(fract(turn * arms + t * 0.05) * 2.0 - 1.0);
  let petal = smoothstep(0.10, 0.0, abs(near - 0.10 - 0.30 * spectrum(fan * 0.85) * sway)) * smoothstep(0.9, 0.2, fan);
  let odd = f32(i32(floor(sound.beats)) % 2) * 2.0 - 1.0;
  h += (line * (0.16 + 0.25 * sound.beat) * odd + petal * 0.035 * odd * sound.mid) * sound.alive * sound.pace;
  // Without music it still breathes.
  h += 0.010 * gnoise3(vec3f(p * 3.0, frame.time * 0.1)) * sound.pace;
  h += shock * 0.10 * sound.pace;
  h = clamp(h, 0.0, 1.0);

  // The surface: a broad slope makes it round, a fine one gives it edges, and both catch the light.
  let e = 0.004;
  let fine_ = vec2f(height(p + vec2f(e, 0.0)) - height(p - vec2f(e, 0.0)), height(p + vec2f(0.0, e)) - height(p - vec2f(0.0, e)));
  let w = size * 3.2;
  let broad = vec2f(
    glow(to_uv(p + vec2f(w, 0.0)), w).a - glow(to_uv(p - vec2f(w, 0.0)), w).a,
    glow(to_uv(p + vec2f(0.0, w)), w).a - glow(to_uv(p - vec2f(0.0, w)), w).a);
  let n = normalize(vec3f(-fine_ * 3.0 - broad * 2.1, 1.0));
  let lamp = normalize(vec3f(0.6 * sin(t * 0.2), 0.8, 0.6));
  let light = max(dot(n, lamp), 0.0);
  let gloss = pow(max(dot(n, normalize(lamp + vec3f(0.0, 0.0, 1.0))), 0.0), 90.0);
  let rim = pow(1.0 - n.z, 1.5);

  // Dark in the valleys, one colour on the hills, the next one where they are steep.
  let place = r * 0.34 - t * 0.03 + 0.12 * push.x + sound.beats / 80.0
    + 0.16 * (sound.part - 1.0 + smoothstep(0.0, 4.0, -1.4 * log(max(sound.turn, 0.0001))));
  // Its own colours, related to the cover: the hot one becomes the cover's, the others go a part of the way.
  let to = srgb_to_oklab(params.cover_ink);
  // A cover much like the gold is in the palette already: then the hot one stays more its own.
  let like = 1.0 - smoothstep(0.03, 0.12, length(to.yz - srgb_to_oklab(params.gold).yz));
  let hot = drawn(params.hot, to, min(params.cover * mix(1.9, 0.5, like), 1.0));
  let tinted = smoothstep(0.02, 0.07, length(to.yz));
  let dim = 1.0 - 0.7 * params.cover * tinted * (1.0 - like);
  let gold = drawn(params.gold, to, params.cover * 0.8) * dim;
  let sea = drawn(params.sea, to, params.cover * 0.8) * dim;
  let violet = drawn(params.violet, to, params.cover * 0.8) * dim;
  let night = mix(srgb_to_linear(params.night), srgb_to_linear(params.cover_dark), params.cover * 1.3 * tinted);
  let deep = glow(to_uv(p), w).a;
  let hill = smoothstep(0.30, 0.78, h);
  var c = mix(night * (0.35 + 0.9 * deep), dye(place + 0.13 * deep, hot, gold, sea, violet), hill) * (0.12 + 1.25 * light * light);
  // Thin rings along the shores, like in agate.
  let shore = deep * (1.0 - deep) * 4.0;
  let vein = pow(0.5 + 0.5 * cos((deep + 0.15 * h) * TAU * 7.0 - t * 2.0), 6.0);
  c += dye(place + 0.40 + deep * 0.3, hot, gold, sea, violet) * vein * shore * (0.10 + 0.5 * sound.mid_slow) * 0.8;
  c += dye(place + 0.30, hot, gold, sea, violet) * rim * 1.5 * (0.25 + 0.75 * hill);
  c *= 0.26 + 0.45 * sound.alive * smoothstep(0.0, 0.8, sound.mid_slow + sound.bass_slow) + 0.12 * sound.bass_slow;
  // Deep in the tunnel it is dark, and towards the edges too.
  c *= smoothstep(-0.02, 0.26, near) * (1.0 - 0.6 * smoothstep(0.40, 1.15, r));
  c += dye(place + 0.2, hot, gold, sea, violet) * line * (0.25 + 1.5 * sound.beat) * sound.alive;
  c += mix(vec3f(1.0), dye(place + 0.30, hot, gold, sea, violet), 0.3) * gloss * 0.8 * params.shine * (0.25 + 0.75 * sound.alive) * smoothstep(0.05, 0.3, near);
  c += mix(vec3f(1.0), dye(place, hot, gold, sea, violet), 0.5) * shock * 0.8;
  c += srgb_to_linear(glow(uv, 0.04).rgb) * 0.12 + srgb_to_linear(glow(uv, 0.2).rgb) * 0.12;
  // A little more colour than light has by itself.
  c = max(mix(vec3f(luma(c)), c, 1.22), vec3f(0.0));
  c = c * (2.51 * c + 0.03) / (c * (2.43 * c + 0.59) + 0.14);
  return vec4f(mix(linear_to_srgb(c), last(to_uv(q)).rgb, pow(0.35, sound.pace)), h);
}

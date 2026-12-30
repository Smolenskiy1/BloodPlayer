// @shader name("NAME")
// @about("One line about it.")
struct Params {
  // @color default(var(--cover-1, #ff5a3c)) label("Colour")
  ink: vec3f,
  // @range(0, 2) step(0.01) default(1) label("Size")
  size: f32,
}

// uv is 0..1 from the top left; px is the pixel.
fn shade(uv: vec2f, px: vec2f) -> vec4f {
  let p = aspect_uv(px);  // 0 in the middle, y up, the short side is -0.5..0.5
  // A ring that jumps with the bass, bent by the waveform.
  let r = 0.22 * params.size * (1.0 + 0.3 * sound.bass) + 0.04 * wave(abs(atan2(p.y, p.x)) / PI);
  let ring = smoothstep(0.012, 0.0, abs(length(p) - r));
  // The last picture, a little larger and darker, leaves a trail.
  let trail = last((uv - 0.5) * 0.985 + 0.5).rgb * 0.94;
  let c = max(trail, params.ink * ring * (0.4 + 0.8 * sound.beat));
  return vec4f(c, 1.0);
}

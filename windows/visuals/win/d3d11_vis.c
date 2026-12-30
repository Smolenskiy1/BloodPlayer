// Direct3D 11 + HLSL audio-reactive visualizer engine for bloodPlayer on Windows 11.
// Supports all 5 built-in looks (melt, light-show, blocks, tunnel, minimal) plus fallback,
// with ping-pong feedback target (last(uv)), audio FFT/waveform/history texture, and
// smooth RGBA8 readback into Blood's D3D12 ui.Window external pixel slot.
#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d3d11.h>
#include <d3dcompiler.h>
#include <dxgi.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define AUDIO_TEX_W 128u
#define AUDIO_TEX_H 130u // row 0: spectrum[128], row 1: wave_L/R, rows 2..129: past[64]

typedef struct VwUniforms {
    float res_x, res_y, time, past_part;
    // 30 audio signals in bloodPlayer order, padded to 32 floats
    float sig[32];
    // 4 RGB colors extracted from cover / params
    float col0[4];
    float col1[4];
    float col2[4];
    float col3[4];
    // 8 custom slider scalars
    float sl[8];
} VwUniforms;

struct vw_stage {
    ID3D11Device *dev;
    ID3D11DeviceContext *ctx;
    ID3D11VertexShader *vs;
    ID3D11PixelShader *ps;
    ID3D11Buffer *cb;
    ID3D11SamplerState *samp_lin;
    ID3D11SamplerState *samp_clamp;
    ID3D11Texture2D *audio_tex;
    ID3D11ShaderResourceView *audio_srv;
    ID3D11Texture2D *rt[2];
    ID3D11RenderTargetView *rtv[2];
    ID3D11ShaderResourceView *srv[2];
    ID3D11Texture2D *staging[2];
    uint32_t w, h;
    uint32_t cur;
    int look_id;
    bool first_frame;
    bool staging_ready[2];
    float *audio_buf;
    double last_gpu_ms;
};

static const char *HLSL_VS =
"struct VSOut { float4 pos : SV_POSITION; float2 uv : TEXCOORD0; };\n"
"VSOut main(uint id : SV_VertexID) {\n"
"  VSOut o;\n"
"  float2 uv = float2(id & 2, (id << 1) & 2);\n"
"  o.uv = float2(uv.x, 1.0 - uv.y);\n"
"  o.pos = float4(uv * 2.0 - 1.0, 0.0, 1.0);\n"
"  return o;\n"
"}\n";

static const char *HLSL_COMMON =
"cbuffer CB : register(b0) {\n"
"  float4 u_res_time;\n"
"  float4 u_sig0;\n" // bass, mid, high, bass_slow
"  float4 u_sig1;\n" // mid_slow, high_slow, loudness, onset
"  float4 u_sig2;\n" // beat, phase, beats, tempo
"  float4 u_sig3;\n" // sure, build, drop, kick
"  float4 u_sig4;\n" // snare, hat, kicks, snares
"  float4 u_sig5;\n" // hats, drums, part, turn
"  float4 u_sig6;\n" // force, width, flow, alive
"  float4 u_sig7;\n" // clock, pace, 0, 0
"  float4 u_c0;\n"
"  float4 u_c1;\n"
"  float4 u_c2;\n"
"  float4 u_c3;\n"
"  float4 u_sl0;\n"
"  float4 u_sl1;\n"
"};\n"
"Texture2D u_last : register(t0);\n"
"Texture2D<float> u_audio : register(t1);\n"
"SamplerState s_lin : register(s0);\n"
"SamplerState s_clamp : register(s1);\n"
"#define PI 3.14159265359\n"
"#define TAU 6.28318530718\n"
"float2 aspect_uv(float2 uv) {\n"
"  float2 res = max(u_res_time.xy, float2(1.0, 1.0));\n"
"  float s = min(res.x, res.y);\n"
"  float2 p = (uv - 0.5) * res / s;\n"
"  p.y = -p.y;\n"
"  return p;\n"
"}\n"
"float2 rot2(float2 p, float a) { float c = cos(a), s = sin(a); return float2(c*p.x - s*p.y, s*p.x + c*p.y); }\n"
"float spec(float x) { return u_audio.SampleLevel(s_clamp, float2(saturate(x), 0.5 / 130.0), 0.0); }\n"
"float wave(float x) { return u_audio.SampleLevel(s_clamp, float2(saturate(x), 1.5 / 130.0), 0.0); }\n"
"float past(float x, float secs) {\n"
"  float row = clamp(secs * 43.0 + u_res_time.w, 0.0, 126.0);\n"
"  return u_audio.SampleLevel(s_clamp, float2(saturate(x) * 0.5, (2.5 + row) / 130.0), 0.0);\n"
"}\n"
"float hash21(float2 p) { p = frac(p * float2(123.34, 456.21)); p += dot(p, p + 45.32); return frac(p.x * p.y); }\n"
"float noise2(float2 p) {\n"
"  float2 i = floor(p), f = frac(p);\n"
"  f = f * f * (3.0 - 2.0 * f);\n"
"  return lerp(lerp(hash21(i), hash21(i + float2(1,0)), f.x),\n"
"              lerp(hash21(i + float2(0,1)), hash21(i + float2(1,1)), f.x), f.y);\n"
"}\n"
"float fbm(float2 p) {\n"
"  float v = 0.0, a = 0.5;\n"
"  for (int i = 0; i < 4; i++) { v += a * noise2(p); p = rot2(p * 2.03, 0.55) + 13.7; a *= 0.5; }\n"
"  return v;\n"
"}\n"
"float3 tonemap(float3 c) { return c / (1.0 + c * 0.55); }\n";

// 0: Melt — liquid color tunnel pulled by bass, stirred by mids, drop waves
static const char *HLSL_MELT =
"float4 main(float4 pos : SV_POSITION, float2 uv : TEXCOORD0) : SV_TARGET {\n"
"  float bass = u_sig0.x, mid = u_sig0.y, high = u_sig0.z, loud = u_sig1.z;\n"
"  float beat = u_sig2.x, drop = u_sig3.z, kick = u_sig3.w, part = u_sig5.z;\n"
"  float t = u_res_time.z * (0.45 + 0.35 * u_sl0.x);\n"
"  float2 p = aspect_uv(uv);\n"
"  float r = length(p) + 0.001;\n"
"  float a = atan2(p.y, p.x);\n"
"  float swirl = mid * 1.4 + sin(t * 0.35 + part * 1.7) * 0.6;\n"
"  float2 q = float2(a / PI, 0.42 / (r + 0.08) - t * (0.35 + loud * 0.4 + bass * 0.25));\n"
"  q.x += sin(q.y * 2.6 + t * 0.7) * 0.14 * (1.0 + mid);\n"
"  q = rot2(q, swirl * 0.08);\n"
"  float w1 = fbm(q * 2.3 + float2(t * 0.15, -t * 0.28));\n"
"  float w2 = fbm(q * 3.8 + float2(-w1 * 1.7, w1 * 1.4 + t * 0.12));\n"
"  float ring = sin((r - drop * 0.85) * 28.0) * exp(-abs(r - drop * 0.85) * 5.0) * drop;\n"
"  float band = saturate(w2 * 1.2 + ring * 0.9 + kick * 0.22 * (1.0 - smoothstep(0.0, 0.8, r)));\n"
"  float3 night = u_c0.rgb;\n"
"  float3 hot = u_c1.rgb;\n"
"  float3 gold = u_c2.rgb;\n"
"  float3 sea = u_c3.rgb;\n"
"  float3 col = lerp(night, sea, smoothstep(0.1, 0.55, w1));\n"
"  col = lerp(col, hot, smoothstep(0.32, 0.78, band + bass * 0.22));\n"
"  col = lerp(col, gold, smoothstep(0.68, 1.0, band + high * 0.25 + beat * 0.18));\n"
"  float core = exp(-r * (4.5 - bass * 1.8)) * (0.28 + kick * 0.65 + loud * 0.3);\n"
"  col += lerp(hot, gold, 0.5) * core;\n"
"  float wv = wave(saturate(r * 0.9 + 0.05));\n"
"  col += sea * smoothstep(0.025, 0.0, abs(abs(p.y) - abs(wv) * 0.18 * (0.4 + loud))) * 0.22;\n"
"  float vig = smoothstep(1.35, 0.18, r);\n"
"  col *= 0.38 + 0.72 * vig;\n"
"  float2 trail_uv = (uv - 0.5) * (0.986 - bass * 0.012 - kick * 0.01) + 0.5;\n"
"  float3 prev = u_last.SampleLevel(s_lin, trail_uv, 0.0).rgb;\n"
"  float keep = 0.72 + 0.14 * (1.0 - saturate(loud));\n"
"  col = lerp(col, max(col, prev * 0.96), keep * 0.55);\n"
"  col = saturate(tonemap(col * (1.05 + kick * 0.18)));\n"
"  return float4(col, 1.0);\n"
"}\n";

// 1: Light show — lasers in a dark room
static const char *HLSL_LIGHT_SHOW =
"float3 lamp(int k) {\n"
"  if (k == 1) return float3(0.02, 0.75, 1.00);\n"
"  if (k == 2) return float3(0.05, 1.00, 0.14);\n"
"  if (k == 3) return float3(1.00, 0.04, 0.65);\n"
"  if (k == 4) return float3(1.00, 0.05, 0.04);\n"
"  if (k == 5) return float3(0.08, 0.25, 1.00);\n"
"  if (k == 6) return float3(0.55, 1.00, 0.06);\n"
"  return float3(0.95, 0.97, 1.00);\n"
"}\n"
"float4 main(float4 pos : SV_POSITION, float2 uv : TEXCOORD0) : SV_TARGET {\n"
"  float bass = u_sig0.x, mid = u_sig0.y, high = u_sig0.z, loud = u_sig1.z;\n"
"  float beat = u_sig2.x, drop = u_sig3.z, kick = u_sig3.w;\n"
"  float snare = u_sig4.x, hat = u_sig4.y, kicks = u_sig4.z, snares = u_sig4.w;\n"
"  float hats = u_sig5.x, part = u_sig5.z;\n"
"  float t = u_res_time.z * max(u_sl0.w, 0.25);\n"
"  float beam_scale = max(u_sl0.x, 0.4);\n"
"  float haze_k = u_sl0.y;\n"
"  float room_k = u_sl0.z;\n"
"  int mode = (int)(u_sl1.x + 0.5);\n"
"  float2 p = aspect_uv(uv);\n"
"  float3 c_main = (mode > 0) ? lamp(mode) : lamp(1 + ((int)(part + floor(snares * 0.25)) % 6));\n"
"  float3 c_alt  = (mode > 0) ? lerp(lamp(mode), float3(1,1,1), 0.35) : lamp(1 + ((int)(part + 3 + floor(kicks * 0.25)) % 6));\n"
"  float3 col = float3(0.008, 0.006, 0.012) * (0.6 + room_k * 0.5);\n"
"  // Volumetric haze\n"
"  float hz = fbm(p * 3.0 + float2(t * 0.14, -t * 0.09)) * haze_k;\n"
"  col += c_main * hz * (0.04 + 0.08 * bass + 0.06 * drop);\n"
"  // Kick star from origin\n"
"  float r = length(p) + 0.0005;\n"
"  float ang = atan2(p.y, p.x);\n"
"  float n_star = floor(6.0 + 6.0 * beam_scale);\n"
"  float star = pow(abs(cos((ang + t * 0.35 + kicks * 0.4) * n_star * 0.5)), 24.0 / max(0.5, beam_scale));\n"
"  col += c_main * star * exp(-r * 1.4) * (0.18 + kick * 1.45 + drop * 0.9);\n"
"  // Snare fan from top\n"
"  float2 pt = p - float2(0.0, 0.58);\n"
"  float at = atan2(pt.y, pt.x);\n"
"  float fan = pow(abs(sin(at * 9.0 + sin(t * 0.8 + snares * 0.5) * 1.4)), 30.0);\n"
"  col += c_alt * fan * exp(-length(pt) * 0.8) * (0.12 + snare * 1.35 + mid * 0.45 + drop * 0.7);\n"
"  // Side hat lasers\n"
"  for (int i = -1; i <= 1; i += 2) {\n"
"    float2 o = float2(i * 0.78, 0.36);\n"
"    float2 d = p - o;\n"
"    float a = atan2(d.y, d.x) + sin(t * 1.1 + hats * 0.7 + i) * 0.5;\n"
"    float beam = pow(abs(cos(a * 4.0)), 64.0);\n"
"    col += lerp(c_main, c_alt, 0.5 + 0.5 * i) * beam * exp(-length(d) * 0.65) * (0.08 + hat * 0.95 + high * 0.4);\n"
"  }\n"
"  // Room ambient floor glow\n"
"  float floor_g = smoothstep(0.05, -0.55, p.y) * room_k;\n"
"  col += (c_main * 0.08 + c_alt * 0.04) * floor_g * (0.25 + loud * 0.9 + beat * 0.4);\n"
"  float3 prev = u_last.SampleLevel(s_lin, uv, 0.0).rgb;\n"
"  col = max(col, prev * 0.84);\n"
"  col = saturate(tonemap(col * (1.0 + drop * 0.35)));\n"
"  return float4(col, 1.0);\n"
"}\n";

// 2: Blocks — Swiss Bauhaus geometric poster turning on kicks, swapping colors on snares
static const char *HLSL_BLOCKS =
"float4 main(float4 pos : SV_POSITION, float2 uv : TEXCOORD0) : SV_TARGET {\n"
"  float bass = u_sig0.x, loud = u_sig1.z, beat = u_sig2.x, kick = u_sig3.w;\n"
"  float snare = u_sig4.x, kicks = u_sig4.z, snares = u_sig4.w, part = u_sig5.z;\n"
"  float rows = clamp(floor(u_sl0.x + 0.5), 2.0, 7.0);\n"
"  float2 p = aspect_uv(uv);\n"
"  float scale = rows;\n"
"  float2 g = p * scale + float2(scale * 0.5, scale * 0.5);\n"
"  float2 cell = floor(g);\n"
"  float2 f = frac(g) - 0.5;\n"
"  float seed = hash21(cell + floor(part) * 13.7 + floor(snares * 0.5) * 3.1);\n"
"  float turn_q = floor(kicks + seed * 4.0) * (PI * 0.5);\n"
"  float snap = 1.0 - exp(-max(0.0, 1.0 - kick) * 8.0) * 0.25;\n"
"  f = rot2(f, turn_q + kick * 0.25 * (seed > 0.5 ? 1.0 : -1.0) * snap);\n"
"  float3 c1 = u_c0.rgb, c2 = u_c1.rgb, paper = u_c2.rgb, ink = u_c3.rgb;\n"
"  float band = spec(frac(seed * 3.7 + abs(cell.x) * 0.13));\n"
"  float3 fg = (seed < 0.34) ? c1 : ((seed < 0.67) ? c2 : ink);\n"
"  float3 bg = (frac(seed * 7.3) < 0.72) ? paper : ((seed < 0.5) ? c2 : c1);\n"
"  if (frac(snares * 0.25) > 0.5 && seed > 0.55) { float3 tmp = fg; fg = bg; bg = tmp; }\n"
"  float shape = 0.0;\n"
"  float kind = frac(seed * 11.3);\n"
"  float r = 0.32 + band * 0.16 + bass * 0.08;\n"
"  if (kind < 0.28) shape = smoothstep(0.015, -0.015, length(f) - r);\n"
"  else if (kind < 0.56) shape = smoothstep(0.015, -0.015, length(f - float2(-0.5, -0.5)) - (0.68 + band * 0.18));\n"
"  else if (kind < 0.80) shape = smoothstep(0.015, -0.015, f.x + f.y + (band - 0.3) * 0.2);\n"
"  else shape = smoothstep(0.015, -0.015, abs(f.y) - (0.14 + band * 0.22 + beat * 0.06));\n"
"  float3 col = lerp(bg, fg, shape);\n"
"  // Subtle grid rule\n"
"  float line_d = min(0.5 - abs(frac(g.x) - 0.5), 0.5 - abs(frac(g.y) - 0.5));\n"
"  col = lerp(ink, col, smoothstep(0.012, 0.025, line_d));\n"
"  // Paper grain\n"
"  float gr = (hash21(pos.xy + floor(u_res_time.z * 24.0)) - 0.5) * 0.035;\n"
"  col = saturate(col + gr + snare * 0.03 * loud);\n"
"  return float4(col, 1.0);\n"
"}\n";

// 3: Tunnel — endless flight through a concrete/neon tunnel with kick waves
static const char *HLSL_TUNNEL =
"float4 main(float4 pos : SV_POSITION, float2 uv : TEXCOORD0) : SV_TARGET {\n"
"  float bass = u_sig0.x, mid = u_sig0.y, loud = u_sig1.z;\n"
"  float kick = u_sig3.w, drop = u_sig3.z;\n"
"  float speed = max(u_sl0.x, 0.3);\n"
"  float curve_k = u_sl0.y;\n"
"  float bloom_k = u_sl0.z;\n"
"  float wall_k = u_sl0.w;\n"
"  float film_k = u_sl1.y;\n"
"  float t = u_res_time.z;\n"
"  float2 p = aspect_uv(uv);\n"
"  p.x += sin(t * 0.45) * 0.14 * curve_k;\n"
"  p.y += cos(t * 0.33) * 0.08 * curve_k;\n"
"  float r = length(p) + 0.002;\n"
"  float a = atan2(p.y, p.x);\n"
"  float z = 0.65 / r;\n"
"  float travel = t * (2.6 + loud * 2.2 + bass * 1.4) * speed;\n"
"  float zt = z + travel;\n"
"  float rib = pow(abs(sin(zt * 1.25)), 18.0);\n"
"  float wave_kick = exp(-abs(frac(zt * 0.15 - t * 0.4) - 0.5) * 9.0) * (0.35 + kick * 1.6 + drop * 1.0);\n"
"  float side = smoothstep(0.0, 0.5, abs(cos(a * 2.0 + mid * 0.4)));\n"
"  float3 one = u_c0.rgb, two = u_c1.rgb;\n"
"  float3 lamp_c = lerp(one, two, 0.5 + 0.5 * sin(zt * 0.25 + a));\n"
"  float wall_tex = fbm(float2(a * 3.0, zt * 0.6)) * wall_k;\n"
"  float fog = exp(-z * 0.16);\n"
"  float3 col = float3(0.018, 0.016, 0.022) + wall_tex * float3(0.08, 0.075, 0.085) * (1.0 - fog);\n"
"  col += lamp_c * rib * (0.35 + side * 0.9) * (0.45 + wave_kick) * bloom_k * (0.4 + 0.6 * fog);\n"
"  float core = exp(-r * 6.0) * (0.45 + kick * 0.8 + drop * 0.9);\n"
"  col += lerp(one, two, 0.5) * core * bloom_k;\n"
"  float gr = (hash21(pos.xy + frac(t) * 197.0) - 0.5) * 0.055 * film_k;\n"
"  col = max(col, u_last.SampleLevel(s_lin, (uv - 0.5) * 0.992 + 0.5, 0.0).rgb * 0.45);\n"
"  col = saturate(tonemap(col) + gr);\n"
"  return float4(col, 1.0);\n"
"}\n";

// 4: Minimal — crisp Swiss-poster oscilloscope hills driven by 2s past spectrum history
static const char *HLSL_MINIMAL =
"float4 main(float4 pos : SV_POSITION, float2 uv : TEXCOORD0) : SV_TARGET {\n"
"  float bass_s = u_sig0.w, beat = u_sig2.x, phase = u_sig2.y, drop = u_sig3.z, build = u_sig3.y;\n"
"  float sure = u_sig3.x;\n"
"  float lines = clamp(floor(u_sl0.x + 0.5), 12.0, 64.0);\n"
"  float thick = max(u_sl0.y, 0.5);\n"
"  float height_k = max(u_sl0.z, 0.0);\n"
"  float2 p = aspect_uv(uv);\n"
"  float short_px = min(u_res_time.x, u_res_time.y);\n"
"  float pen = max(0.0014 * thick, 0.85 / max(short_px, 1.0));\n"
"  float3 paper = u_c0.rgb;\n"
"  float3 ink = u_c1.rgb;\n"
"  float3 accent = u_c2.rgb;\n"
"  float3 col = lerp(paper, accent, smoothstep(0.5, 0.92, drop) * 0.12);\n"
"  float radius = (0.28 + 0.015 * bass_s) * (1.0 - 0.22 * build * build);\n"
"  // Draw back-to-front Joy Division / Minimal ridge lines\n"
"  int n = (int)lines;\n"
"  float x_norm = abs(p.x) / max(radius * 1.45, 0.01);\n"
"  if (x_norm < 1.35) {\n"
"    for (int i = n - 1; i >= 0; i--) {\n"
"      float fi = (float)i / max(1.0, (float)(n - 1));\n"
"      float y0 = lerp(-radius * 0.88, radius * 0.78, fi);\n"
"      float secs = (1.0 - fi) * 2.1;\n"
"      float band = saturate(pow(x_norm * 0.78, 0.65));\n"
"      float amp = past(band, secs) * 0.24 * height_k * smoothstep(1.2, 0.0, x_norm);\n"
"      float y_line = y0 + amp;\n"
"      if (p.y < y_line && p.y > y0 - 0.12) {\n"
"        col = paper;\n"
"      }\n"
"      float d = abs(p.y - y_line);\n"
"      float line_a = smoothstep(pen * 1.25, pen * 0.35, d);\n"
"      col = lerp(col, ink, line_a * (0.45 + 0.55 * (1.0 - fi)));\n"
"    }\n"
"  }\n"
"  // Orbiting 4-beat indicator dot\n"
"  float ang = -phase * TAU * 0.25 + PI * 0.5;\n"
"  float2 dot_p = float2(cos(ang), sin(ang)) * (radius + 0.075);\n"
"  float dot_r = 0.012 + beat * 0.008 + sure * 0.004;\n"
"  float dot_a = smoothstep(dot_r + pen, dot_r - pen, length(p - dot_p));\n"
"  col = lerp(col, lerp(ink, accent, saturate(0.35 + sure * 0.65)), dot_a);\n"
"  return float4(saturate(col), 1.0);\n"
"}\n";

// 5: Synthwave — retro neon perspective grid, striped sunset sun, CRT scanlines
static const char *HLSL_SYNTHWAVE =
"float4 main(float4 pos : SV_POSITION, float2 uv : TEXCOORD0) : SV_TARGET {\n"
"  float bass = u_sig0.x, mid = u_sig0.y, high = u_sig0.z, loud = u_sig1.z;\n"
"  float beat = u_sig2.x, kick = u_sig3.w, drop = u_sig3.z;\n"
"  float spd = max(u_sl0.x, 0.2);\n"
"  float t = u_res_time.z * spd;\n"
"  float2 p = aspect_uv(uv);\n"
"  float3 c1 = u_c1.rgb, c2 = u_c2.rgb, c3 = u_c3.rgb;\n"
"  float hor = -0.05;\n"
"  // Deep sky gradient\n"
"  float3 col = lerp(float3(0.03, 0.01, 0.06), lerp(c1 * 0.22, float3(0.01, 0.0, 0.03), saturate((p.y - hor) * 1.4)), saturate(p.y - hor + 0.15));\n"
"  // Stars\n"
"  if (p.y > hor) {\n"
"    float2 st = floor(p * 110.0);\n"
"    float h = hash21(st);\n"
"    if (h > 0.992) col += float3(0.9, 0.85, 1.0) * (0.4 + 0.6 * sin(t * 2.5 + h * 50.0)) * (0.4 + high);\n"
"  }\n"
"  // Striped sunset sun\n"
"  float2 sp = p - float2(0.0, hor + 0.24);\n"
"  float sr = length(sp);\n"
"  float sun_r = 0.26 + bass * 0.03 + kick * 0.025;\n"
"  float sun_glow = exp(-max(sr - sun_r, 0.0) * 5.0) * (0.55 + kick * 0.45);\n"
"  col += lerp(c1, c2, 0.4) * sun_glow * smoothstep(hor - 0.1, hor + 0.12, p.y);\n"
"  if (sr < sun_r && p.y > hor) {\n"
"    float grad = saturate((sp.y + sun_r) / (2.0 * sun_r));\n"
"    float3 sun_col = lerp(c1 * 1.35, lerp(float3(1.0, 0.52, 0.22), float3(1.0, 0.92, 0.55), grad), grad);\n"
"    float stripe = sin((sp.y + sun_r) * 75.0 - t * 1.2);\n"
"    float cut = smoothstep(-0.1, 0.1, stripe + grad * 1.45 - 0.25);\n"
"    col = lerp(col, sun_col, cut);\n"
"  }\n"
"  // Horizon glow\n"
"  col += lerp(c1, c2, 0.35) * exp(-abs(p.y - hor) * 26.0) * (0.9 + beat * 0.6 + drop * 0.8);\n"
"  // Perspective neon grid floor\n"
"  if (p.y < hor) {\n"
"    float dy = max(hor - p.y, 0.004);\n"
"    float z = 0.55 / dy;\n"
"    float wave_h = spec(saturate(abs(p.x) * 0.65)) * 0.18 * exp(-abs(p.x) * 0.45);\n"
"    float gx = p.x * z * 1.4;\n"
"    float gz = z + t * (2.8 + loud * 1.8) + wave_h;\n"
"    float lx = abs(frac(gx - 0.5) - 0.5) / max(fwidth(gx), 0.015);\n"
"    float lz = abs(frac(gz - 0.5) - 0.5) / max(fwidth(gz), 0.015);\n"
"    float line_v = max(1.0 - saturate(lx * 0.75), 1.0 - saturate(lz * 0.75));\n"
"    float fade = exp(-z * 0.085);\n"
"    float3 grid_col = lerp(c1, c3, saturate(sin(z * 0.25 - t) * 0.5 + 0.5));\n"
"    col += grid_col * line_v * fade * (1.25 + kick * 0.75 + beat * 0.35);\n"
"    col += c1 * exp(-dy * 9.0) * 0.18 * (0.6 + bass);\n"
"  }\n"
"  // Subtle CRT scanlines + vignette\n"
"  col *= 0.90 + 0.10 * sin(pos.y * 1.57);\n"
"  col *= 1.0 - 0.28 * dot(uv - 0.5, uv - 0.5) * 2.2;\n"
"  return float4(saturate(tonemap(col)), 1.0);\n"
"}\n";

// 6: Aurora — flowing northern lights ribbons reacting to mids & vocals
static const char *HLSL_AURORA =
"float4 main(float4 pos : SV_POSITION, float2 uv : TEXCOORD0) : SV_TARGET {\n"
"  float bass = u_sig0.x, mid = u_sig0.y, high = u_sig0.z, loud = u_sig1.z;\n"
"  float beat = u_sig2.x, drop = u_sig3.z;\n"
"  float t = u_res_time.z * (0.35 + 0.35 * max(u_sl0.x, 0.2));\n"
"  float2 p = aspect_uv(uv);\n"
"  float3 col = float3(0.015, 0.018, 0.038);\n"
"  // Starfield\n"
"  float2 sg = floor(p * 125.0);\n"
"  float sh = hash21(sg);\n"
"  if (sh > 0.991) {\n"
"    col += float3(0.85, 0.92, 1.0) * (0.35 + 0.65 * sin(t * 3.0 + sh * 40.0)) * (0.5 + high * 0.8);\n"
"  }\n"
"  float3 c1 = u_c1.rgb, c2 = u_c2.rgb, c3 = u_c3.rgb;\n"
"  // Layered silk ribbons\n"
"  for (int i = 0; i < 4; i++) {\n"
"    float fi = (float)i;\n"
"    float phase = fi * 1.7 + t * (0.45 + fi * 0.1);\n"
"    float band_y = -0.18 + fi * 0.13 + sin(p.x * 1.8 + phase) * (0.14 + mid * 0.08) + (fbm(float2(p.x * 1.6 + phase * 0.3, fi * 3.1)) - 0.5) * 0.28;\n"
"    band_y += (spec(saturate(abs(p.x) * 0.55 + fi * 0.12)) - 0.2) * 0.22;\n"
"    float dist = p.y - band_y;\n"
"    float curtain = exp(-max(dist, 0.0) * (4.2 - loud * 1.1)) * smoothstep(-0.08, 0.03, dist);\n"
"    float rays = 0.55 + 0.45 * sin(p.x * 22.0 + fbm(float2(p.x * 4.0, t * 0.4 + fi)) * 6.0);\n"
"    float3 rc = (i == 0) ? c1 : ((i == 1) ? c3 : ((i == 2) ? c2 : lerp(c1, c3, 0.5)));\n"
"    col += rc * curtain * rays * (0.62 + beat * 0.3 + drop * 0.4);\n"
"  }\n"
"  // Subtle atmospheric bottom glow\n"
"  col += lerp(c1, c3, 0.5) * exp(-max(p.y + 0.55, 0.0) * 5.0) * (0.12 + bass * 0.15);\n"
"  return float4(saturate(tonemap(col)), 1.0);\n"
"}\n";

// 7: Black Hole — gravitational lensing ring & fiery accretion disk
static const char *HLSL_BLACK_HOLE =
"float4 main(float4 pos : SV_POSITION, float2 uv : TEXCOORD0) : SV_TARGET {\n"
"  float bass = u_sig0.x, mid = u_sig0.y, high = u_sig0.z;\n"
"  float beat = u_sig2.x, kick = u_sig3.w, drop = u_sig3.z;\n"
"  float t = u_res_time.z * max(u_sl0.x, 0.2);\n"
"  float2 p = aspect_uv(uv);\n"
"  float r = length(p) + 0.001;\n"
"  float a = atan2(p.y, p.x);\n"
"  float eh = 0.165 + bass * 0.02 + kick * 0.015;\n"
"  // Warped background starfield\n"
"  float warp = 1.0 + 0.11 / (r * r + 0.04);\n"
"  float2 wp = p * warp;\n"
"  float2 st = floor(wp * 95.0);\n"
"  float sh = hash21(st);\n"
"  float3 col = float3(0.008, 0.006, 0.012);\n"
"  if (sh > 0.992 && r > eh * 1.1) {\n"
"    col += float3(0.9, 0.85, 1.0) * (0.4 + 0.6 * sh) * smoothstep(eh, eh + 0.2, r);\n"
"  }\n"
"  float3 c1 = u_c1.rgb, c2 = u_c2.rgb;\n"
"  // Photon ring (lensing halo)\n"
"  float ring_d = abs(r - eh * 1.28);\n"
"  float photon = exp(-ring_d * 28.0) * (1.2 + kick * 0.9 + drop * 0.8);\n"
"  float swirl_n = fbm(float2(a * 3.0 + t * 0.9, r * 14.0 - t * 1.4));\n"
"  col += lerp(c1, float3(1.0, 0.92, 0.85), saturate(photon * 0.6)) * photon * (0.65 + 0.55 * swirl_n);\n"
"  // Tilted accretion disk\n"
"  float2 dp = rot2(p, -0.18);\n"
"  dp.y *= 3.8;\n"
"  float dr = length(dp) + 0.001;\n"
"  float da = atan2(dp.y, dp.x);\n"
"  float disk_mask = exp(-abs(dr - 0.34) * 7.5) * smoothstep(eh * 1.05, eh * 1.3, dr);\n"
"  float streaks = fbm(float2(da * 4.0 + t * (1.8 + mid * 1.2) + 3.0 / (dr + 0.15), dr * 16.0));\n"
"  float doppler = 0.72 + 0.45 * cos(da + 0.6);\n"
"  float3 disk_col = lerp(c1, c2, saturate(streaks * 1.25));\n"
"  disk_col = lerp(disk_col, float3(1.0, 0.95, 0.9), pow(saturate(streaks * doppler), 3.0));\n"
"  float spec_hit = spec(saturate(abs(da) / PI));\n"
"  col += disk_col * disk_mask * (0.55 + streaks * 1.35 + spec_hit * 0.7 + beat * 0.45) * doppler;\n"
"  // Upper lensed arc behind event horizon\n"
"  float arc_d = abs(r - eh * 1.55) * (p.y > 0.0 ? 1.0 : 2.5);\n"
"  col += lerp(c1, c2, 0.5) * exp(-arc_d * 18.0) * (0.45 + 0.4 * swirl_n) * (0.7 + high * 0.8);\n"
"  // Pure black event horizon core\n"
"  col *= smoothstep(eh * 0.96, eh * 1.05, r);\n"
"  return float4(saturate(tonemap(col)), 1.0);\n"
"}\n";

// 8: Rain on Glass — moody raindrops & streaks refracting blurred cover-colored bokeh
static const char *HLSL_RAIN =
"float4 main(float4 pos : SV_POSITION, float2 uv : TEXCOORD0) : SV_TARGET {\n"
"  float bass = u_sig0.x, mid = u_sig0.y, high = u_sig0.z;\n"
"  float beat = u_sig2.x, kick = u_sig3.w;\n"
"  float t = u_res_time.z * max(u_sl0.x, 0.2);\n"
"  float2 p = aspect_uv(uv);\n"
"  float3 c1 = u_c1.rgb, c2 = u_c2.rgb, c3 = u_c3.rgb;\n"
"  // Soft bokeh city lights behind window\n"
"  float3 bg = float3(0.025, 0.02, 0.035);\n"
"  for (int i = 0; i < 10; i++) {\n"
"    float fi = (float)i;\n"
"    float2 bp = float2(sin(fi * 2.13 + 0.5 + t * 0.05) * 0.85, cos(fi * 1.67 + t * 0.04) * 0.42 - 0.05);\n"
"    float br = 0.14 + 0.09 * hash21(float2(fi, 7.3)) + bass * 0.03;\n"
"    float d = length(p - bp);\n"
"    float b = smoothstep(br, br * 0.15, d);\n"
"    float3 bc = (i % 3 == 0) ? c1 : ((i % 3 == 1) ? c2 : c3);\n"
"    bg += bc * b * (0.34 + 0.28 * sin(t * 1.1 + fi * 2.3) + beat * 0.18);\n"
"  }\n"
"  // Raindrop refraction streaks\n"
"  float2 refract = float2(0.0, 0.0);\n"
"  float spec_hi = 0.0;\n"
"  for (int layer = 0; layer < 2; layer++) {\n"
"    float fl = (float)layer;\n"
"    float scale = (layer == 0) ? 14.0 : 24.0;\n"
"    float2 gv = uv * float2(scale * 1.75, scale * 0.55);\n"
"    float col_h = hash21(float2(floor(gv.x), fl * 17.0));\n"
"    gv.y -= t * (0.35 + col_h * 0.55 + high * 0.25) + col_h * 10.0;\n"
"    float2 id = floor(gv);\n"
"    float2 f = frac(gv) - 0.5;\n"
"    float drop_h = hash21(id + fl * 31.7);\n"
"    float dx = (drop_h - 0.5) * 0.55 + sin(gv.y * 2.4 + drop_h * 6.0) * 0.08;\n"
"    float dy = sin(t * 0.8 + drop_h * 20.0) * 0.15;\n"
"    float2 dp = float2((f.x - dx) * 1.5, (f.y - dy) * 0.75);\n"
"    float d = length(dp);\n"
"    float r = 0.11 + drop_h * 0.09 + kick * 0.02;\n"
"    if (d < r) {\n"
"      float k = 1.0 - d / r;\n"
"      refract += dp * k * 0.22;\n"
"      spec_hi += pow(saturate(1.0 - length(dp - float2(-0.04, 0.05)) / r), 4.0) * 0.8;\n"
"    }\n"
"    // Vertical trail above drop\n"
"    float trail = smoothstep(0.055, 0.01, abs(f.x - dx)) * smoothstep(0.0, 0.45, f.y - dy) * smoothstep(0.5, 0.15, f.y);\n"
"    spec_hi += trail * 0.10 * (0.6 + mid * 0.5);\n"
"  }\n"
"  // Re-sample bokeh slightly shifted for refraction glow\n"
"  float3 col = bg;\n"
"  float2 pr = p + refract * 0.5;\n"
"  float sheen = fbm(pr * 3.5 + float2(0.0, t * 0.06));\n"
"  col += lerp(c1, c3, 0.5) * (spec_hi * (0.7 + high * 0.6) + sheen * 0.05);\n"
"  col += float3(1.0, 0.96, 0.94) * spec_hi * 0.35;\n"
"  col *= 1.0 - 0.3 * dot(uv - 0.5, uv - 0.5) * 1.9;\n"
"  return float4(saturate(tonemap(col)), 1.0);\n"
"}\n";

// 9: Circular Spectrum Halo — crisp radial equalizer ring with pulsing nebula aura
static const char *HLSL_HALO =
"float4 main(float4 pos : SV_POSITION, float2 uv : TEXCOORD0) : SV_TARGET {\n"
"  float bass = u_sig0.x, mid = u_sig0.y, high = u_sig0.z, loud = u_sig1.z;\n"
"  float beat = u_sig2.x, kick = u_sig3.w, drop = u_sig3.z;\n"
"  float t = u_res_time.z * max(u_sl0.x, 0.2);\n"
"  float2 p = aspect_uv(uv);\n"
"  float r = length(p) + 0.001;\n"
"  float a = atan2(p.y, p.x);\n"
"  float sym_a = abs(a) / PI;\n"
"  float3 c1 = u_c1.rgb, c2 = u_c2.rgb, c3 = u_c3.rgb;\n"
"  float3 col = float3(0.018, 0.012, 0.018);\n"
"  // Atmospheric nebula halo\n"
"  float base_r = 0.24 + bass * 0.04 + kick * 0.03;\n"
"  float neb = fbm(p * 3.0 + float2(cos(t * 0.25), sin(t * 0.22)) * 1.4);\n"
"  float halo = exp(-abs(r - base_r) * (4.5 - loud * 1.2)) * (0.45 + neb * 0.55);\n"
"  col += lerp(c1, c2, sym_a) * halo * (0.75 + beat * 0.45 + drop * 0.5);\n"
"  // Radial equalizer bars (72 crisp bars)\n"
"  float bars = 72.0;\n"
"  float ang01 = (a + PI) / TAU;\n"
"  float bi = floor(ang01 * bars);\n"
"  float bf = abs(frac(ang01 * bars) - 0.5);\n"
"  float freq = abs((bi / bars) * 2.0 - 1.0);\n"
"  float amp = spec(saturate(pow(freq, 1.35) * 0.85)) * 0.26 + 0.018 + kick * 0.03;\n"
"  float in_bar = smoothstep(0.28, 0.14, bf);\n"
"  float bar_r = smoothstep(base_r - 0.004, base_r + 0.004, r) * smoothstep(base_r + amp + 0.006, base_r + amp - 0.004, r);\n"
"  float h_grad = saturate((r - base_r) / max(amp, 0.01));\n"
"  float3 bc = lerp(c1, lerp(c2, float3(1.0, 0.96, 0.95), h_grad), h_grad);\n"
"  col += bc * in_bar * bar_r * (1.5 + beat * 0.5);\n"
"  // Inner thin glowing ring\n"
"  float inner_ring = exp(-abs(r - (base_r - 0.018)) * 90.0);\n"
"  col += lerp(c1, float3(1.0, 0.9, 0.92), 0.4) * inner_ring * (1.0 + high * 0.7);\n"
"  // Center subtle waveform pulse\n"
"  float w = wave(uv.x) * 0.045;\n"
"  float wd = abs(p.y - w) * smoothstep(base_r * 0.85, base_r * 0.2, r);\n"
"  col += c3 * exp(-abs(p.y - w) * 65.0) * smoothstep(base_r * 0.8, base_r * 0.3, abs(p.x)) * (0.45 + mid * 0.6);\n"
"  return float4(saturate(tonemap(col)), 1.0);\n"
"}\n";

// 10: Feedback Vortex — MilkDrop-style swirling fractal vortex using previous frame feedback
static const char *HLSL_VORTEX =
"float4 main(float4 pos : SV_POSITION, float2 uv : TEXCOORD0) : SV_TARGET {\n"
"  float bass = u_sig0.x, mid = u_sig0.y, high = u_sig0.z;\n"
"  float beat = u_sig2.x, kick = u_sig3.w, drop = u_sig3.z;\n"
"  float spd = max(u_sl0.x, 0.2);\n"
"  float t = u_res_time.z * spd;\n"
"  float2 p = aspect_uv(uv);\n"
"  float r = length(p) + 0.001;\n"
"  float a = atan2(p.y, p.x);\n"
"  // Sample feedback buffer with subtle zoom + swirl\n"
"  float2 d = uv - 0.5;\n"
"  float zoom = 0.968 - bass * 0.016 - kick * 0.012;\n"
"  float twist = 0.028 * sin(t * 0.45) + mid * 0.022;\n"
"  float2 fuv = rot2(d * zoom, twist) + 0.5;\n"
"  float3 prev = u_last.SampleLevel(s_lin, saturate(fuv), 0.0).rgb * (0.915 - drop * 0.03);\n"
"  // Inject fresh swirling glowing ribbons\n"
"  float3 c1 = u_c1.rgb, c2 = u_c2.rgb, c3 = u_c3.rgb;\n"
"  float rings = abs(sin(r * 16.0 - t * 2.4 + sin(a * 3.0 + t) * 1.4));\n"
"  float rib = pow(saturate(1.0 - rings), 6.0);\n"
"  float sp = spec(saturate(abs(a) / PI));\n"
"  float3 fresh = lerp(c1, c3, saturate(sin(a * 2.0 + t * 0.8) * 0.5 + 0.5));\n"
"  fresh = lerp(fresh, c2, saturate(sp * 1.2 + high * 0.4));\n"
"  float center_ring = exp(-abs(r - (0.19 + bass * 0.06 + kick * 0.04)) * 38.0);\n"
"  float3 col = prev + fresh * rib * (0.28 + beat * 0.35 + sp * 0.25) * smoothstep(1.2, 0.08, r);\n"
"  col += lerp(c1, float3(1.0, 0.95, 0.9), 0.35) * center_ring * (0.55 + kick * 0.7 + drop * 0.5);\n"
"  return float4(saturate(tonemap(col)), 1.0);\n"
"}\n";

static const char *ps_for_look(int id) {
    switch (id) {
        case 1: return HLSL_LIGHT_SHOW;
        case 2: return HLSL_BLOCKS;
        case 3: return HLSL_TUNNEL;
        case 4: return HLSL_MINIMAL;
        case 5: return HLSL_SYNTHWAVE;
        case 6: return HLSL_AURORA;
        case 7: return HLSL_BLACK_HOLE;
        case 8: return HLSL_RAIN;
        case 9: return HLSL_HALO;
        case 10: return HLSL_VORTEX;
        default: return HLSL_MELT;
    }
}

static ID3D11PixelShader *compile_ps(ID3D11Device *dev, int look_id) {
    const char *body = ps_for_look(look_id);
    size_t len = strlen(HLSL_COMMON) + strlen(body) + 1;
    char *src = (char *)malloc(len);
    if (!src) return NULL;
    memcpy(src, HLSL_COMMON, strlen(HLSL_COMMON));
    memcpy(src + strlen(HLSL_COMMON), body, strlen(body) + 1);

    ID3DBlob *blob = NULL, *err = NULL;
    HRESULT hr = D3DCompile(src, len - 1, "vis.hlsl", NULL, NULL, "main", "ps_5_0", D3DCOMPILE_OPTIMIZATION_LEVEL3, 0, &blob, &err);
    free(src);
    if (err) {
        ID3D10Blob_Release(err);
    }
    if (FAILED(hr) || !blob) return NULL;

    ID3D11PixelShader *ps = NULL;
    hr = ID3D11Device_CreatePixelShader(dev, ID3D10Blob_GetBufferPointer(blob), ID3D10Blob_GetBufferSize(blob), NULL, &ps);
    ID3D10Blob_Release(blob);
    return SUCCEEDED(hr) ? ps : NULL;
}

static void release_targets(struct vw_stage *s) {
    for (int i = 0; i < 2; i++) {
        if (s->srv[i]) { ID3D11ShaderResourceView_Release(s->srv[i]); s->srv[i] = NULL; }
        if (s->rtv[i]) { ID3D11RenderTargetView_Release(s->rtv[i]); s->rtv[i] = NULL; }
        if (s->rt[i]) { ID3D11Texture2D_Release(s->rt[i]); s->rt[i] = NULL; }
        if (s->staging[i]) { ID3D11Texture2D_Release(s->staging[i]); s->staging[i] = NULL; }
        s->staging_ready[i] = false;
    }
}

static bool create_targets(struct vw_stage *s, uint32_t w, uint32_t h) {
    release_targets(s);
    if (w < 16) w = 16;
    if (h < 16) h = 16;
    D3D11_TEXTURE2D_DESC td;
    memset(&td, 0, sizeof(td));
    td.Width = w;
    td.Height = h;
    td.MipLevels = 1;
    td.ArraySize = 1;
    td.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    td.SampleDesc.Count = 1;
    td.Usage = D3D11_USAGE_DEFAULT;
    td.BindFlags = D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE;

    D3D11_TEXTURE2D_DESC sd = td;
    sd.Usage = D3D11_USAGE_STAGING;
    sd.BindFlags = 0;
    sd.CPUAccessFlags = D3D11_CPU_ACCESS_READ;

    float zero[4] = { 0.04f, 0.03f, 0.03f, 1.0f };
    for (int i = 0; i < 2; i++) {
        if (FAILED(ID3D11Device_CreateTexture2D(s->dev, &td, NULL, &s->rt[i]))) return false;
        if (FAILED(ID3D11Device_CreateRenderTargetView(s->dev, (ID3D11Resource *)s->rt[i], NULL, &s->rtv[i]))) return false;
        if (FAILED(ID3D11Device_CreateShaderResourceView(s->dev, (ID3D11Resource *)s->rt[i], NULL, &s->srv[i]))) return false;
        if (FAILED(ID3D11Device_CreateTexture2D(s->dev, &sd, NULL, &s->staging[i]))) return false;
        ID3D11DeviceContext_ClearRenderTargetView(s->ctx, s->rtv[i], zero);
    }
    s->w = w;
    s->h = h;
    s->cur = 0;
    s->first_frame = true;
    return true;
}

struct vw_stage *vw_open(uint32_t w, uint32_t h, int32_t look_id) {
    struct vw_stage *s = (struct vw_stage *)calloc(1, sizeof(struct vw_stage));
    if (!s) return NULL;

    D3D_FEATURE_LEVEL levels[2] = { D3D_FEATURE_LEVEL_11_0, D3D_FEATURE_LEVEL_10_1 };
    D3D_FEATURE_LEVEL got = D3D_FEATURE_LEVEL_11_0;
    HRESULT hr = D3D11CreateDevice(
        NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0,
        levels, 2, D3D11_SDK_VERSION,
        &s->dev, &got, &s->ctx
    );
    if (FAILED(hr) || !s->dev) {
        hr = D3D11CreateDevice(
            NULL, D3D_DRIVER_TYPE_WARP, NULL, 0,
            levels, 2, D3D11_SDK_VERSION,
            &s->dev, &got, &s->ctx
        );
    }
    if (FAILED(hr) || !s->dev) {
        free(s);
        return NULL;
    }

    ID3DBlob *vsb = NULL, *err = NULL;
    hr = D3DCompile(HLSL_VS, strlen(HLSL_VS), "vs.hlsl", NULL, NULL, "main", "vs_5_0", 0, 0, &vsb, &err);
    if (err) ID3D10Blob_Release(err);
    if (FAILED(hr) || !vsb) {
        ID3D11DeviceContext_Release(s->ctx);
        ID3D11Device_Release(s->dev);
        free(s);
        return NULL;
    }
    hr = ID3D11Device_CreateVertexShader(s->dev, ID3D10Blob_GetBufferPointer(vsb), ID3D10Blob_GetBufferSize(vsb), NULL, &s->vs);
    ID3D10Blob_Release(vsb);
    if (FAILED(hr) || !s->vs) {
        ID3D11DeviceContext_Release(s->ctx);
        ID3D11Device_Release(s->dev);
        free(s);
        return NULL;
    }

    s->look_id = look_id;
    s->ps = compile_ps(s->dev, look_id);
    if (!s->ps) {
        ID3D11VertexShader_Release(s->vs);
        ID3D11DeviceContext_Release(s->ctx);
        ID3D11Device_Release(s->dev);
        free(s);
        return NULL;
    }

    D3D11_BUFFER_DESC bd;
    memset(&bd, 0, sizeof(bd));
    bd.ByteWidth = (UINT)sizeof(VwUniforms);
    bd.Usage = D3D11_USAGE_DYNAMIC;
    bd.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
    bd.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
    if (FAILED(ID3D11Device_CreateBuffer(s->dev, &bd, NULL, &s->cb))) {
        ID3D11PixelShader_Release(s->ps);
        ID3D11VertexShader_Release(s->vs);
        ID3D11DeviceContext_Release(s->ctx);
        ID3D11Device_Release(s->dev);
        free(s);
        return NULL;
    }

    D3D11_SAMPLER_DESC sd;
    memset(&sd, 0, sizeof(sd));
    sd.Filter = D3D11_FILTER_MIN_MAG_MIP_LINEAR;
    sd.AddressU = D3D11_TEXTURE_ADDRESS_CLAMP;
    sd.AddressV = D3D11_TEXTURE_ADDRESS_CLAMP;
    sd.AddressW = D3D11_TEXTURE_ADDRESS_CLAMP;
    sd.MaxLOD = D3D11_FLOAT32_MAX;
    ID3D11Device_CreateSamplerState(s->dev, &sd, &s->samp_lin);
    ID3D11Device_CreateSamplerState(s->dev, &sd, &s->samp_clamp);

    D3D11_TEXTURE2D_DESC ad;
    memset(&ad, 0, sizeof(ad));
    ad.Width = AUDIO_TEX_W;
    ad.Height = AUDIO_TEX_H;
    ad.MipLevels = 1;
    ad.ArraySize = 1;
    ad.Format = DXGI_FORMAT_R32_FLOAT;
    ad.SampleDesc.Count = 1;
    ad.Usage = D3D11_USAGE_DYNAMIC;
    ad.BindFlags = D3D11_BIND_SHADER_RESOURCE;
    ad.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
    ID3D11Device_CreateTexture2D(s->dev, &ad, NULL, &s->audio_tex);
    ID3D11Device_CreateShaderResourceView(s->dev, (ID3D11Resource *)s->audio_tex, NULL, &s->audio_srv);

    s->audio_buf = (float *)calloc(AUDIO_TEX_W * AUDIO_TEX_H, sizeof(float));

    if (!create_targets(s, w, h)) {
        // cleanup
        free(s->audio_buf);
        if (s->audio_srv) ID3D11ShaderResourceView_Release(s->audio_srv);
        if (s->audio_tex) ID3D11Texture2D_Release(s->audio_tex);
        if (s->samp_lin) ID3D11SamplerState_Release(s->samp_lin);
        if (s->samp_clamp) ID3D11SamplerState_Release(s->samp_clamp);
        ID3D11Buffer_Release(s->cb);
        ID3D11PixelShader_Release(s->ps);
        ID3D11VertexShader_Release(s->vs);
        ID3D11DeviceContext_Release(s->ctx);
        ID3D11Device_Release(s->dev);
        free(s);
        return NULL;
    }
    return s;
}

void vw_close(struct vw_stage *s) {
    if (!s) return;
    release_targets(s);
    free(s->audio_buf);
    if (s->audio_srv) ID3D11ShaderResourceView_Release(s->audio_srv);
    if (s->audio_tex) ID3D11Texture2D_Release(s->audio_tex);
    if (s->samp_lin) ID3D11SamplerState_Release(s->samp_lin);
    if (s->samp_clamp) ID3D11SamplerState_Release(s->samp_clamp);
    if (s->cb) ID3D11Buffer_Release(s->cb);
    if (s->ps) ID3D11PixelShader_Release(s->ps);
    if (s->vs) ID3D11VertexShader_Release(s->vs);
    if (s->ctx) ID3D11DeviceContext_Release(s->ctx);
    if (s->dev) ID3D11Device_Release(s->dev);
    free(s);
}

int32_t vw_set_look(struct vw_stage *s, int32_t look_id) {
    if (!s) return -1;
    if (s->look_id == look_id && s->ps) return 0;
    ID3D11PixelShader *np = compile_ps(s->dev, look_id);
    if (!np) return -1;
    if (s->ps) ID3D11PixelShader_Release(s->ps);
    s->ps = np;
    s->look_id = look_id;
    s->first_frame = true;
    s->staging_ready[0] = false;
    s->staging_ready[1] = false;
    return 0;
}

int32_t vw_resize(struct vw_stage *s, uint32_t w, uint32_t h) {
    if (!s) return -1;
    if (s->w == w && s->h == h) return 0;
    return create_targets(s, w, h) ? 0 : -1;
}

double vw_last_ms(struct vw_stage *s) {
    return s ? s->last_gpu_ms : 0.0;
}

// Draws one frame and writes RGBA8 pixels into `out` (must hold w*h*4 bytes).
// Returns 1 when `out` was updated with a fresh frame, 0 if still warming up, <0 on error.
int32_t vw_draw(
    struct vw_stage *s,
    const float *uniforms, size_t u_count,
    const float *audio, size_t a_count,
    uint8_t *out, size_t out_len
) {
    if (!s || !uniforms || !out) return -1;
    size_t need = (size_t)s->w * (size_t)s->h * 4u;
    if (out_len < need) return -1;

    static LARGE_INTEGER freq;
    if (freq.QuadPart == 0) QueryPerformanceFrequency(&freq);
    LARGE_INTEGER t0, t1;
    QueryPerformanceCounter(&t0);

    // Upload uniforms
    D3D11_MAPPED_SUBRESOURCE mr;
    if (SUCCEEDED(ID3D11DeviceContext_Map(s->ctx, (ID3D11Resource *)s->cb, 0, D3D11_MAP_WRITE_DISCARD, 0, &mr))) {
        VwUniforms u;
        memset(&u, 0, sizeof(u));
        size_t cp = u_count * sizeof(float);
        if (cp > sizeof(u)) cp = sizeof(u);
        memcpy(&u, uniforms, cp);
        memcpy(mr.pData, &u, sizeof(u));
        ID3D11DeviceContext_Unmap(s->ctx, (ID3D11Resource *)s->cb, 0);
    }

    // Upload audio texture (packed Ear floats: 128 spectrum + 512 wave pairs + 128*64 past)
    if (audio && a_count >= 128 && s->audio_buf) {
        memset(s->audio_buf, 0, AUDIO_TEX_W * AUDIO_TEX_H * sizeof(float));
        // row 0: spectrum[128]
        memcpy(s->audio_buf, audio, 128 * sizeof(float));
        // row 1: waveform left (downsampled to 128)
        if (a_count >= 128 + 512) {
            for (uint32_t i = 0; i < 128; i++) {
                s->audio_buf[AUDIO_TEX_W + i] = audio[128 + i * 4];
            }
        }
        // rows 2..129: past[row * 64 + i]
        size_t past_off = 128 + 512;
        if (a_count > past_off) {
            for (uint32_t r = 0; r < 128; r++) {
                size_t src = past_off + r * 64u;
                if (src + 64u > a_count) break;
                memcpy(s->audio_buf + (2 + r) * AUDIO_TEX_W, audio + src, 64u * sizeof(float));
            }
        }
        if (SUCCEEDED(ID3D11DeviceContext_Map(s->ctx, (ID3D11Resource *)s->audio_tex, 0, D3D11_MAP_WRITE_DISCARD, 0, &mr))) {
            uint8_t *dst = (uint8_t *)mr.pData;
            for (uint32_t r = 0; r < AUDIO_TEX_H; r++) {
                memcpy(dst + r * mr.RowPitch, s->audio_buf + r * AUDIO_TEX_W, AUDIO_TEX_W * sizeof(float));
            }
            ID3D11DeviceContext_Unmap(s->ctx, (ID3D11Resource *)s->audio_tex, 0);
        }
    }

    uint32_t dst_i = s->cur;
    uint32_t prev_i = 1u - s->cur;

    // Unbind SRVs before binding RTV
    ID3D11ShaderResourceView *null_srvs[2] = { NULL, NULL };
    ID3D11DeviceContext_PSSetShaderResources(s->ctx, 0, 2, null_srvs);

    ID3D11DeviceContext_OMSetRenderTargets(s->ctx, 1, &s->rtv[dst_i], NULL);
    D3D11_VIEWPORT vp = { 0.0f, 0.0f, (float)s->w, (float)s->h, 0.0f, 1.0f };
    ID3D11DeviceContext_RSSetViewports(s->ctx, 1, &vp);
    ID3D11DeviceContext_IASetPrimitiveTopology(s->ctx, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    ID3D11DeviceContext_IASetInputLayout(s->ctx, NULL);
    ID3D11DeviceContext_VSSetShader(s->ctx, s->vs, NULL, 0);
    ID3D11DeviceContext_PSSetShader(s->ctx, s->ps, NULL, 0);
    ID3D11DeviceContext_PSSetConstantBuffers(s->ctx, 0, 1, &s->cb);
    ID3D11ShaderResourceView *srvs[2] = { s->first_frame ? NULL : s->srv[prev_i], s->audio_srv };
    ID3D11DeviceContext_PSSetShaderResources(s->ctx, 0, 2, srvs);
    ID3D11SamplerState *samps[2] = { s->samp_lin, s->samp_clamp };
    ID3D11DeviceContext_PSSetSamplers(s->ctx, 0, 2, samps);

    ID3D11DeviceContext_Draw(s->ctx, 3, 0);

    ID3D11DeviceContext_PSSetShaderResources(s->ctx, 0, 2, null_srvs);
    ID3D11RenderTargetView *null_rtv = NULL;
    ID3D11DeviceContext_OMSetRenderTargets(s->ctx, 1, &null_rtv, NULL);

    // Queue async copy to current staging buffer
    ID3D11DeviceContext_CopyResource(s->ctx, (ID3D11Resource *)s->staging[dst_i], (ID3D11Resource *)s->rt[dst_i]);
    s->staging_ready[dst_i] = true;

    // Read back from previous staging buffer (zero stall on GPU!), or current on first frame.
    int32_t read_i = s->staging_ready[prev_i] ? (int32_t)prev_i : (int32_t)dst_i;
    if (!s->staging_ready[prev_i]) {
        ID3D11DeviceContext_Flush(s->ctx);
    }
    int32_t got = 0;
    D3D11_MAPPED_SUBRESOURCE rmr;
    if (SUCCEEDED(ID3D11DeviceContext_Map(s->ctx, (ID3D11Resource *)s->staging[read_i], 0, D3D11_MAP_READ, 0, &rmr))) {
        uint8_t *src = (uint8_t *)rmr.pData;
        size_t row_bytes = (size_t)s->w * 4u;
        for (uint32_t y = 0; y < s->h; y++) {
            memcpy(out + (size_t)y * row_bytes, src + (size_t)y * rmr.RowPitch, row_bytes);
        }
        ID3D11DeviceContext_Unmap(s->ctx, (ID3D11Resource *)s->staging[read_i], 0);
        got = 1;
    }

    s->cur = prev_i;
    s->first_frame = false;

    QueryPerformanceCounter(&t1);
    s->last_gpu_ms = ((double)(t1.QuadPart - t0.QuadPart) * 1000.0) / (double)freq.QuadPart;
    return got;
}

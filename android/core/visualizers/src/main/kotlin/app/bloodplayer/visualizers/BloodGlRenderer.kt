package app.bloodplayer.visualizers

import android.opengl.GLES30
import android.opengl.GLSurfaceView
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.opengles.GL10
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.sin

/**
 * OpenGL ES 3.0 рендерер полноэкранных процедурных шейдеров в стиле Blood Obsidian.
 * Не требует разрешения RECORD_AUDIO: использует плавную реактивную огибающую,
 * синхронизированную с состоянием воспроизведения.
 */
class BloodGlRenderer : GLSurfaceView.Renderer {

    @Volatile var mode: VisualizerMode = VisualizerMode.CIRCULAR_HALO
    @Volatile var isPlaying: Boolean = false
    @Volatile var accentMix: Float = 0f // 0 = Blood (#E0122F), 1 = Yandex Wave (#FF3B1F -> #FFB800)

    private var width = 1
    private var height = 1
    private var startNs = System.nanoTime()
    private var lastNs = startNs
    private var animTime = 0f

    private var bass = 0.1f
    private var mid = 0.1f
    private var high = 0.1f
    private var beat = 0f

    private val programs = mutableMapOf<VisualizerMode, Int>()

    override fun onSurfaceCreated(gl: GL10?, config: EGLConfig?) {
        GLES30.glClearColor(0.067f, 0.051f, 0.055f, 1f)
        programs.clear()
        val vert = compileShader(GLES30.GL_VERTEX_SHADER, VERTEX_SHADER)
        if (vert == 0) return
        for (m in VisualizerMode.entries) {
            val frag = compileShader(GLES30.GL_FRAGMENT_SHADER, fragmentShaderFor(m))
            if (frag != 0) {
                val p = linkProgram(vert, frag)
                if (p != 0) programs[m] = p
                GLES30.glDeleteShader(frag)
            }
        }
        GLES30.glDeleteShader(vert)
        startNs = System.nanoTime()
        lastNs = startNs
    }

    override fun onSurfaceChanged(gl: GL10?, width: Int, height: Int) {
        this.width = max(1, width)
        this.height = max(1, height)
        GLES30.glViewport(0, 0, this.width, this.height)
    }

    override fun onDrawFrame(gl: GL10?) {
        val now = System.nanoTime()
        val dt = ((now - lastNs) / 1e9f).coerceIn(0f, 0.1f)
        lastNs = now

        val rate = if (isPlaying) 1.0f else 0.18f
        animTime += dt * rate

        val targetBass = if (isPlaying) 0.42f + 0.35f * abs(sin(animTime * 2.6f)) + 0.15f * sin(animTime * 5.2f) else 0.12f
        val targetMid = if (isPlaying) 0.35f + 0.30f * abs(sin(animTime * 3.9f + 1.1f)) else 0.08f
        val targetHigh = if (isPlaying) 0.28f + 0.28f * abs(sin(animTime * 6.3f + 2.4f)) else 0.05f
        val pulseRaw = if (isPlaying) max(0f, sin(animTime * 2.1f * 3.14159f)) else 0f
        val targetBeat = pulseRaw * pulseRaw * pulseRaw

        val s = (dt * 8f).coerceIn(0f, 1f)
        bass += (targetBass.coerceIn(0f, 1f) - bass) * s
        mid += (targetMid.coerceIn(0f, 1f) - mid) * s
        high += (targetHigh.coerceIn(0f, 1f) - high) * s
        beat += (targetBeat - beat) * s

        val program = programs[mode] ?: programs[VisualizerMode.CIRCULAR_HALO] ?: return
        GLES30.glUseProgram(program)

        val uRes = GLES30.glGetUniformLocation(program, "uResolution")
        val uTime = GLES30.glGetUniformLocation(program, "uTime")
        val uBass = GLES30.glGetUniformLocation(program, "uBass")
        val uMid = GLES30.glGetUniformLocation(program, "uMid")
        val uHigh = GLES30.glGetUniformLocation(program, "uHigh")
        val uBeat = GLES30.glGetUniformLocation(program, "uBeat")
        val uAccent = GLES30.glGetUniformLocation(program, "uAccentMix")

        GLES30.glUniform2f(uRes, width.toFloat(), height.toFloat())
        GLES30.glUniform1f(uTime, animTime)
        GLES30.glUniform1f(uBass, bass)
        GLES30.glUniform1f(uMid, mid)
        GLES30.glUniform1f(uHigh, high)
        GLES30.glUniform1f(uBeat, beat)
        GLES30.glUniform1f(uAccent, accentMix.coerceIn(0f, 1f))

        GLES30.glDrawArrays(GLES30.GL_TRIANGLES, 0, 3)
    }

    private fun compileShader(type: Int, src: String): Int {
        val shader = GLES30.glCreateShader(type)
        if (shader == 0) return 0
        GLES30.glShaderSource(shader, src)
        GLES30.glCompileShader(shader)
        val ok = IntArray(1)
        GLES30.glGetShaderiv(shader, GLES30.GL_COMPILE_STATUS, ok, 0)
        if (ok[0] == 0) {
            GLES30.glDeleteShader(shader)
            return 0
        }
        return shader
    }

    private fun linkProgram(vert: Int, frag: Int): Int {
        val program = GLES30.glCreateProgram()
        if (program == 0) return 0
        GLES30.glAttachShader(program, vert)
        GLES30.glAttachShader(program, frag)
        GLES30.glLinkProgram(program)
        val ok = IntArray(1)
        GLES30.glGetProgramiv(program, GLES30.GL_LINK_STATUS, ok, 0)
        if (ok[0] == 0) {
            GLES30.glDeleteProgram(program)
            return 0
        }
        return program
    }

    private fun fragmentShaderFor(m: VisualizerMode): String {
        val body = when (m) {
            VisualizerMode.CIRCULAR_HALO -> HALO_BODY
            VisualizerMode.AURORA_FLOW -> AURORA_BODY
            VisualizerMode.BLOOD_WAVES -> WAVES_BODY
            VisualizerMode.CRIMSON_PULSAR -> PULSAR_BODY
            VisualizerMode.OBSIDIAN_NEBULA -> NEBULA_BODY
        }
        return FRAG_COMMON + body
    }

    companion object {
        private const val VERTEX_SHADER = """#version 300 es
precision highp float;
out vec2 vUv;
void main() {
    vec2 pos[3] = vec2[3](
        vec2(-1.0, -1.0),
        vec2( 3.0, -1.0),
        vec2(-1.0,  3.0)
    );
    vec2 p = pos[gl_VertexID];
    gl_Position = vec4(p, 0.0, 1.0);
    vUv = p * 0.5 + 0.5;
}
"""

        private const val FRAG_COMMON = """#version 300 es
precision highp float;
in vec2 vUv;
out vec4 fragColor;

uniform vec2 uResolution;
uniform float uTime;
uniform float uBass;
uniform float uMid;
uniform float uHigh;
uniform float uBeat;
uniform float uAccentMix;

const vec3 kObsidian = vec3(0.067, 0.051, 0.055);
const vec3 kWine     = vec3(0.290, 0.024, 0.071);
const vec3 kBlood    = vec3(0.878, 0.071, 0.184);
const vec3 kBright   = vec3(1.000, 0.208, 0.314);
const vec3 kYMRed    = vec3(1.000, 0.231, 0.122);
const vec3 kYMGold   = vec3(1.000, 0.722, 0.000);

vec3 primaryAccent() { return mix(kBlood, kYMRed, uAccentMix); }
vec3 brightAccent()  { return mix(kBright, kYMGold, uAccentMix); }

vec2 centeredUV() {
    vec2 p = vUv * 2.0 - 1.0;
    p.x *= uResolution.x / max(uResolution.y, 1.0);
    return p;
}

float hash21(vec2 p) {
    p = fract(p * vec2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

float noise2D(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float a = hash21(i);
    float b = hash21(i + vec2(1.0, 0.0));
    float c = hash21(i + vec2(0.0, 1.0));
    float d = hash21(i + vec2(1.0, 1.0));
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

float fbm(vec2 p) {
    float v = 0.0;
    float a = 0.5;
    mat2 rot = mat2(0.8, 0.6, -0.6, 0.8);
    for (int i = 0; i < 4; i++) {
        v += a * noise2D(p);
        p = rot * p * 2.03 + vec2(1.7, 9.2);
        a *= 0.5;
    }
    return v;
}

vec3 finishColor(vec3 col) {
    return col / (1.0 + col * 0.35);
}
"""

        private const val HALO_BODY = """
void main() {
    vec2 p = centeredUV();
    float len = length(p);
    float ang = atan(p.y, p.x);
    float sym = abs(ang) / 3.1415926;
    float wave = 0.08 * sin(sym * 18.0 - uTime * 2.2) * uMid + 0.05 * cos(sym * 36.0 + uTime * 3.1) * uHigh;
    float r = 0.36 + 0.08 * uBass + 0.04 * uBeat + wave;
    float dist = abs(len - r);
    float glow = exp(-dist * 16.0);
    float core = smoothstep(0.02, 0.0, dist);
    float inner = exp(-abs(len - (r * 0.72 + uBeat * 0.04)) * 22.0) * (0.3 + uMid * 0.6);

    vec3 a1 = primaryAccent();
    vec3 a2 = brightAccent();
    vec3 col = kObsidian + mix(kWine, a1, uAccentMix * 0.5) * exp(-len * 2.0) * (0.2 + 0.35 * uBass + 0.2 * uBeat);
    col += mix(a1, a2, clamp(sym * 0.7 + uHigh * 0.4, 0.0, 1.0)) * glow * (0.85 + 0.5 * uHigh);
    col += mix(a2, vec3(1.0), 0.55) * core * 0.9;
    col += a1 * inner;
    fragColor = vec4(finishColor(col), 1.0);
}
"""

        private const val AURORA_BODY = """
void main() {
    vec2 p = centeredUV();
    float t = uTime * 0.35;
    float n1 = fbm(p * 1.6 + vec2(t, -t * 0.4));
    float n2 = fbm(p * 2.3 + vec2(-t * 0.8, n1 * 1.4));
    vec3 a1 = primaryAccent();
    vec3 a2 = brightAccent();
    float band1 = exp(-abs(p.y + 0.25 - (n1 - 0.5) * 1.1) * (4.0 - uBass * 1.2));
    float band2 = exp(-abs(p.y - 0.22 + (n2 - 0.5) * 1.0) * (4.5 - uMid * 1.2));
    vec3 col = kObsidian;
    col += mix(kWine, a1, 0.75) * band1 * (0.65 + 0.55 * uBass);
    col += mix(a1, a2, n2) * band2 * (0.5 + 0.6 * uHigh);
    col += a2 * pow(n1 * n2, 2.0) * (0.4 + uBeat * 0.6);
    fragColor = vec4(finishColor(col), 1.0);
}
"""

        private const val WAVES_BODY = """
void main() {
    vec2 p = centeredUV();
    vec3 a1 = primaryAccent();
    vec3 a2 = brightAccent();
    vec3 col = kObsidian;
    for (int i = 0; i < 4; i++) {
        float fi = float(i);
        float y = sin(p.x * (2.2 + fi * 0.7) + uTime * (1.2 + fi * 0.35)) * (0.14 + 0.14 * uBass + fi * 0.03);
        float d = abs(p.y - y + (fi - 1.5) * 0.14);
        float line = exp(-d * (22.0 - uMid * 6.0));
        col += mix(a1, a2, fi / 3.0) * line * (0.55 + 0.45 * uBeat);
    }
    fragColor = vec4(finishColor(col), 1.0);
}
"""

        private const val PULSAR_BODY = """
void main() {
    vec2 p = centeredUV();
    float len = length(p);
    float ang = atan(p.y, p.x);
    float rays = pow(abs(sin(ang * 6.0 + uTime * 0.9)), 6.0);
    float ripple = exp(-abs(len - fract(uTime * 0.45) * 1.6) * 14.0) * (0.4 + 0.6 * uBeat);
    float core = exp(-len * (5.5 - uBass * 2.0));
    vec3 a1 = primaryAccent();
    vec3 a2 = brightAccent();
    vec3 col = kObsidian + a1 * core * 1.1 + a2 * rays * exp(-len * 1.8) * (0.4 + uHigh * 0.7) + a2 * ripple;
    fragColor = vec4(finishColor(col), 1.0);
}
"""

        private const val NEBULA_BODY = """
void main() {
    vec2 p = centeredUV();
    float t = uTime * 0.25;
    float f = fbm(p * 1.8 + vec2(t, t * 0.5));
    float g = fbm(p * 3.1 - vec2(t * 0.7, -f * 1.5));
    float glow = exp(-length(p) * 1.35) * (0.5 + 0.6 * uBass);
    vec3 a1 = primaryAccent();
    vec3 a2 = brightAccent();
    vec3 col = kObsidian + mix(kWine, a1, f) * glow + a2 * smoothstep(0.45, 0.92, f * g * 1.8) * (0.65 + uHigh * 0.6);
    fragColor = vec4(finishColor(col), 1.0);
}
"""
    }
}

// Windows WASAPI shared-mode speaker output with lock-free stereo f32 44.1 kHz ring buffer.
// Uses AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | SRC_DEFAULT_QUALITY so Windows Audio Engine
// cleanly converts 44.1 kHz stereo float to the device's native mix format (48/96/192 kHz, etc.).
#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include "sound_win.h"

#include <windows.h>
#include <audioclient.h>
#include <avrt.h>
#include <mmdeviceapi.h>
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#ifndef AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM
#define AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM 0x80000000u
#endif
#ifndef AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY
#define AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY 0x08000000u
#endif

#define RATE 44100u
#define FADE 441u      // 10 ms fade for play/pause/flush
#define SWEEP 882u     // 20 ms volume ramp
#define TAIL 220u      // 5 ms tail fade on underrun/end
#define MOMENTS 256u
#define MS_NS 1000000ull
#define APART _Alignas(64)

static const GUID SM_KSDATAFORMAT_SUBTYPE_IEEE_FLOAT = {
    0x00000003u, 0x0000u, 0x0010u, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}
};

static const GUID SM_CLSID_MMDeviceEnumerator = {
    0xbcde0395u, 0xe52fu, 0x467cu, {0x8e, 0x3d, 0xc4, 0x57, 0x92, 0x91, 0x69, 0x2e}
};
static const GUID SM_IID_IMMDeviceEnumerator = {
    0xa95664d2u, 0x9614u, 0x4f35u, {0xa7, 0x46, 0xde, 0x8d, 0xb6, 0x36, 0x17, 0xe6}
};
static const GUID SM_IID_IAudioClient = {
    0x1cb9ad4cu, 0xdbfau, 0x4c32u, {0xb1, 0x78, 0xc2, 0xf5, 0x68, 0xa7, 0x03, 0xb2}
};
static const GUID SM_IID_IAudioRenderClient = {
    0xf294acfcu, 0x3146u, 0x4483u, {0xa7, 0xbf, 0xad, 0xdc, 0xa7, 0xc2, 0x60, 0xe2}
};

static uint64_t now_mono_ns(void) {
    static LARGE_INTEGER freq;
    if (freq.QuadPart == 0) QueryPerformanceFrequency(&freq);
    LARGE_INTEGER c;
    QueryPerformanceCounter(&c);
    uint64_t f = (uint64_t)freq.QuadPart;
    uint64_t q = (uint64_t)c.QuadPart;
    return (q / f) * 1000000000ull + ((q % f) * 1000000000ull) / f;
}

struct moment {
    _Atomic uint64_t stamp; // odd while writing
    _Atomic uint64_t first;
    _Atomic uint64_t count;
    _Atomic uint64_t at;
};

struct sm_speaker {
    float *ring;
    uint64_t mask;
    uint64_t room;

    // Writer side
    APART _Atomic uint64_t written;
    _Atomic uint64_t flushed;
    _Atomic uint64_t last;
    _Atomic bool playing;
    _Atomic bool unplugged;
    _Atomic bool want_stop;
    _Atomic bool want_connect;
    _Atomic bool device_lost;
    _Atomic float volume;
    _Atomic uint64_t floor;
    _Atomic int32_t error;

    // Audio thread side
    APART _Atomic uint64_t read;
    _Atomic uint64_t moment_count;
    _Atomic uint64_t underruns;
    _Atomic uint64_t missing;
    _Atomic uint64_t latency_ns;
    _Atomic uint64_t flush_seen;
    _Atomic bool quiet;

    float fade;
    float level;
    float before[2];
    float tail[2];
    uint32_t tail_left;
    struct moment moments[MOMENTS];

    // Win32 thread & sync
    HANDLE wake_event;
    HANDLE audio_event;
    HANDLE thread;
    bool connected;
};

static uint64_t next_pow2(uint64_t x) {
    uint64_t p = 1024;
    while (p < x && p < (1ull << 30)) p <<= 1;
    return p;
}

static void record_moment(struct sm_speaker *s, uint64_t first, uint64_t count, uint64_t at_ns) {
    uint64_t idx = atomic_load_explicit(&s->moment_count, memory_order_relaxed);
    struct moment *m = &s->moments[idx % MOMENTS];
    uint64_t st = atomic_load_explicit(&m->stamp, memory_order_relaxed);
    atomic_store_explicit(&m->stamp, st + 1, memory_order_release);
    atomic_store_explicit(&m->first, first, memory_order_relaxed);
    atomic_store_explicit(&m->count, count, memory_order_relaxed);
    atomic_store_explicit(&m->at, at_ns, memory_order_relaxed);
    atomic_store_explicit(&m->stamp, st + 2, memory_order_release);
    atomic_store_explicit(&s->moment_count, idx + 1, memory_order_release);
}

static uint64_t compute_heard(struct sm_speaker *s, uint64_t now_ns) {
    uint64_t flush_at = atomic_load_explicit(&s->flushed, memory_order_acquire);
    uint64_t rd = atomic_load_explicit(&s->read, memory_order_acquire);
    uint64_t mc = atomic_load_explicit(&s->moment_count, memory_order_acquire);

    // Immediately after flush, the audio thread may not have caught `rd` up to `flush_at` yet.
    if (rd <= flush_at) {
        atomic_store_explicit(&s->floor, 0, memory_order_relaxed);
        return 0;
    }

    uint64_t best = flush_at;
    uint64_t scan = mc < MOMENTS ? mc : MOMENTS;
    for (uint64_t i = 0; i < scan; i++) {
        uint64_t idx = (mc - 1 - i) % MOMENTS;
        struct moment *m = &s->moments[idx];
        uint64_t s1 = atomic_load_explicit(&m->stamp, memory_order_acquire);
        if (s1 & 1) continue;
        uint64_t first = atomic_load_explicit(&m->first, memory_order_relaxed);
        uint64_t count = atomic_load_explicit(&m->count, memory_order_relaxed);
        uint64_t at = atomic_load_explicit(&m->at, memory_order_relaxed);
        uint64_t s2 = atomic_load_explicit(&m->stamp, memory_order_acquire);
        if (s1 != s2 || count == 0) continue;
        // Ignore stale moments recorded before the latest flush.
        if (first + count <= flush_at) continue;

        if (at <= now_ns) {
            uint64_t elapsed_ns = now_ns - at;
            uint64_t elapsed_frames = (elapsed_ns / 1000000000ull) * RATE + ((elapsed_ns % 1000000000ull) * RATE) / 1000000000ull;
            if (elapsed_frames > count) elapsed_frames = count;
            uint64_t pos = first + elapsed_frames;
            if (pos > best) best = pos;
            break;
        }
    }
    if (best < flush_at) best = flush_at;
    if (best > rd) best = rd;
    uint64_t rel = (best > flush_at) ? (best - flush_at) : 0;
    uint64_t prev = atomic_load_explicit(&s->floor, memory_order_relaxed);
    if (rel < prev && (prev - rel) < 128 && prev <= (rd - flush_at)) {
        rel = prev;
    }
    atomic_store_explicit(&s->floor, rel, memory_order_relaxed);
    return rel;
}

static void pull_frames(struct sm_speaker *s, float *out, size_t frames, uint64_t at_ns) {
    uint64_t fl = atomic_load_explicit(&s->flushed, memory_order_acquire);
    uint64_t fl_seen = atomic_load_explicit(&s->flush_seen, memory_order_relaxed);
    uint64_t rd = atomic_load_explicit(&s->read, memory_order_relaxed);
    uint64_t wr = atomic_load_explicit(&s->written, memory_order_acquire);
    uint64_t last = atomic_load_explicit(&s->last, memory_order_acquire);
    bool want_play = atomic_load_explicit(&s->playing, memory_order_acquire);
    bool unplugged = atomic_load_explicit(&s->unplugged, memory_order_acquire);
    float target_vol = atomic_load_explicit(&s->volume, memory_order_relaxed);

    if (fl != fl_seen) {
        if (rd < fl) rd = fl;
        atomic_store_explicit(&s->flush_seen, fl, memory_order_relaxed);
        atomic_store_explicit(&s->read, rd, memory_order_release);
        s->tail[0] = s->before[0];
        s->tail[1] = s->before[1];
        s->tail_left = (s->fade > 0.001f) ? TAIL : 0u;
    }

    float target_fade = (want_play && !unplugged) ? 1.0f : 0.0f;
    float fade_step = 1.0f / (float)FADE;
    float vol_step = 1.0f / (float)SWEEP;

    uint64_t first_out = rd;
    uint64_t consumed = 0;
    uint64_t missed = 0;
    bool hit_dry = false;

    for (size_t i = 0; i < frames; i++) {
        // Ramp volume
        if (s->level < target_vol) {
            s->level += vol_step;
            if (s->level > target_vol) s->level = target_vol;
        } else if (s->level > target_vol) {
            s->level -= vol_step;
            if (s->level < target_vol) s->level = target_vol;
        }

        // Ramp play/pause fade
        if (s->fade < target_fade) {
            s->fade += fade_step;
            if (s->fade > target_fade) s->fade = target_fade;
        } else if (s->fade > target_fade) {
            s->fade -= fade_step;
            if (s->fade < target_fade) s->fade = target_fade;
        }

        float l = 0.0f, r = 0.0f;
        if (s->fade > 0.0f || target_fade > 0.0f) {
            if (rd < wr) {
                uint64_t slot = (rd & s->mask) * 2u;
                l = s->ring[slot];
                r = s->ring[slot + 1u];
                rd++;
                consumed++;
                s->before[0] = l;
                s->before[1] = r;
            } else {
                // Ring ran dry
                bool finished = (last != 0 && wr <= last && rd >= last);
                if (!finished && target_fade > 0.0f) {
                    missed++;
                    hit_dry = true;
                }
                if (s->tail_left > 0u) {
                    float t = (float)s->tail_left / (float)TAIL;
                    l = s->before[0] * t;
                    r = s->before[1] * t;
                    s->tail_left--;
                }
            }
        } else if (s->tail_left > 0u) {
            float t = (float)s->tail_left / (float)TAIL;
            l = s->tail[0] * t;
            r = s->tail[1] * t;
            s->tail_left--;
        }

        float g = s->fade * s->level;
        out[i * 2u] = l * g;
        out[i * 2u + 1u] = r * g;
    }

    atomic_store_explicit(&s->read, rd, memory_order_release);
    atomic_store_explicit(&s->quiet, s->fade <= 0.0001f && s->tail_left == 0u, memory_order_release);
    if (hit_dry) {
        atomic_fetch_add_explicit(&s->underruns, 1, memory_order_relaxed);
        atomic_fetch_add_explicit(&s->missing, missed, memory_order_relaxed);
    }
    if (consumed > 0) {
        record_moment(s, first_out, consumed, at_ns);
    }
}

static int32_t open_wasapi_default(
    HANDLE audio_event,
    IMMDevice **out_dev,
    IAudioClient **out_client,
    IAudioRenderClient **out_render,
    UINT32 *out_buf_frames,
    uint64_t *out_latency_ns
) {
    *out_dev = NULL;
    *out_client = NULL;
    *out_render = NULL;
    *out_buf_frames = 0;

    IMMDeviceEnumerator *en = NULL;
    HRESULT hr = CoCreateInstance(
        &SM_CLSID_MMDeviceEnumerator, NULL, CLSCTX_ALL,
        &SM_IID_IMMDeviceEnumerator, (void **)&en
    );
    if (FAILED(hr) || !en) return (int32_t)hr;

    IMMDevice *dev = NULL;
    hr = IMMDeviceEnumerator_GetDefaultAudioEndpoint(en, eRender, eConsole, &dev);
    IMMDeviceEnumerator_Release(en);
    if (FAILED(hr) || !dev) return (int32_t)hr;

    IAudioClient *client = NULL;
    hr = IMMDevice_Activate(dev, &SM_IID_IAudioClient, CLSCTX_ALL, NULL, (void **)&client);
    if (FAILED(hr) || !client) {
        IMMDevice_Release(dev);
        return (int32_t)hr;
    }

    WAVEFORMATEXTENSIBLE wfx;
    memset(&wfx, 0, sizeof(wfx));
    wfx.Format.wFormatTag = WAVE_FORMAT_EXTENSIBLE;
    wfx.Format.nChannels = 2;
    wfx.Format.nSamplesPerSec = RATE;
    wfx.Format.wBitsPerSample = 32;
    wfx.Format.nBlockAlign = 8;
    wfx.Format.nAvgBytesPerSec = RATE * 8;
    wfx.Format.cbSize = sizeof(WAVEFORMATEXTENSIBLE) - sizeof(WAVEFORMATEX);
    wfx.Samples.wValidBitsPerSample = 32;
    wfx.dwChannelMask = SPEAKER_FRONT_LEFT | SPEAKER_FRONT_RIGHT;
    wfx.SubFormat = SM_KSDATAFORMAT_SUBTYPE_IEEE_FLOAT;

    DWORD flags = AUDCLNT_STREAMFLAGS_EVENTCALLBACK
                | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM
                | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;
    REFERENCE_TIME dur = 40 * 10000; // 40 ms buffer (100ns units)
    hr = IAudioClient_Initialize(client, AUDCLNT_SHAREMODE_SHARED, flags, dur, 0, (WAVEFORMATEX *)&wfx, NULL);
    if (FAILED(hr)) {
        IAudioClient_Release(client);
        IMMDevice_Release(dev);
        return (int32_t)hr;
    }

    hr = IAudioClient_SetEventHandle(client, audio_event);
    if (FAILED(hr)) {
        IAudioClient_Release(client);
        IMMDevice_Release(dev);
        return (int32_t)hr;
    }

    UINT32 buf_frames = 0;
    hr = IAudioClient_GetBufferSize(client, &buf_frames);
    if (FAILED(hr) || buf_frames == 0) {
        IAudioClient_Release(client);
        IMMDevice_Release(dev);
        return FAILED(hr) ? (int32_t)hr : -1;
    }

    IAudioRenderClient *render = NULL;
    hr = IAudioClient_GetService(client, &SM_IID_IAudioRenderClient, (void **)&render);
    if (FAILED(hr) || !render) {
        IAudioClient_Release(client);
        IMMDevice_Release(dev);
        return (int32_t)hr;
    }

    REFERENCE_TIME lat = 0;
    if (SUCCEEDED(IAudioClient_GetStreamLatency(client, &lat)) && lat > 0) {
        *out_latency_ns = (uint64_t)lat * 100ull;
    } else {
        *out_latency_ns = ((uint64_t)buf_frames * 1000000000ull) / RATE;
    }

    *out_dev = dev;
    *out_client = client;
    *out_render = render;
    *out_buf_frames = buf_frames;
    return 0;
}

static DWORD WINAPI speaker_thread(LPVOID param) {
    struct sm_speaker *s = (struct sm_speaker *)param;
    CoInitializeEx(NULL, COINIT_MULTITHREADED);

    DWORD task_idx = 0;
    HANDLE mmcss = AvSetMmThreadCharacteristicsW(L"Pro Audio", &task_idx);

    IMMDevice *dev = NULL;
    IAudioClient *client = NULL;
    IAudioRenderClient *render = NULL;
    UINT32 buf_frames = 0;
    bool running = false;

    HANDLE waits[2] = { s->wake_event, s->audio_event };

    while (!atomic_load_explicit(&s->want_stop, memory_order_acquire)) {
        bool need_open = atomic_exchange_explicit(&s->want_connect, false, memory_order_acq_rel);
        bool want_play = atomic_load_explicit(&s->playing, memory_order_acquire);
        bool unplugged = atomic_load_explicit(&s->unplugged, memory_order_acquire);

        if ((need_open || (!client && want_play && !unplugged)) && !client) {
            uint64_t lat_ns = 40 * MS_NS;
            int32_t err = open_wasapi_default(s->audio_event, &dev, &client, &render, &buf_frames, &lat_ns);
            atomic_store_explicit(&s->error, err, memory_order_release);
            if (err == 0) {
                atomic_store_explicit(&s->latency_ns, lat_ns, memory_order_release);
                atomic_store_explicit(&s->device_lost, false, memory_order_release);
                // Pre-fill silence so first callback is clean
                BYTE *ptr = NULL;
                if (SUCCEEDED(IAudioRenderClient_GetBuffer(render, buf_frames, &ptr)) && ptr) {
                    memset(ptr, 0, (size_t)buf_frames * 8u);
                    IAudioRenderClient_ReleaseBuffer(render, buf_frames, AUDCLNT_BUFFERFLAGS_SILENT);
                }
                HRESULT hr = IAudioClient_Start(client);
                if (SUCCEEDED(hr)) {
                    running = true;
                } else {
                    atomic_store_explicit(&s->error, (int32_t)hr, memory_order_release);
                    IAudioRenderClient_Release(render); render = NULL;
                    IAudioClient_Release(client); client = NULL;
                    IMMDevice_Release(dev); dev = NULL;
                }
            }
        }

        if (client && running) {
            DWORD r = WaitForMultipleObjects(2, waits, FALSE, 25);
            if (atomic_load_explicit(&s->want_stop, memory_order_acquire)) break;
            if (r == WAIT_OBJECT_0 + 1 || r == WAIT_TIMEOUT) {
                UINT32 padding = 0;
                HRESULT hr = IAudioClient_GetCurrentPadding(client, &padding);
                if (hr == AUDCLNT_E_DEVICE_INVALIDATED || FAILED(hr)) {
                    IAudioClient_Stop(client);
                    IAudioRenderClient_Release(render); render = NULL;
                    IAudioClient_Release(client); client = NULL;
                    IMMDevice_Release(dev); dev = NULL;
                    running = false;
                    atomic_store_explicit(&s->unplugged, true, memory_order_release);
                    atomic_store_explicit(&s->playing, false, memory_order_release);
                    continue;
                }
                UINT32 avail = (padding < buf_frames) ? (buf_frames - padding) : 0u;
                if (avail > 0u) {
                    BYTE *ptr = NULL;
                    hr = IAudioRenderClient_GetBuffer(render, avail, &ptr);
                    if (SUCCEEDED(hr) && ptr) {
                        uint64_t pad_ns = ((uint64_t)padding * 1000000000ull) / RATE;
                        uint64_t lat = atomic_load_explicit(&s->latency_ns, memory_order_relaxed);
                        uint64_t at_ns = now_mono_ns() + pad_ns + (lat > 0 ? lat / 4 : 0);
                        pull_frames(s, (float *)ptr, avail, at_ns);
                        IAudioRenderClient_ReleaseBuffer(render, avail, 0);
                    } else if (hr == AUDCLNT_E_DEVICE_INVALIDATED) {
                        IAudioClient_Stop(client);
                        IAudioRenderClient_Release(render); render = NULL;
                        IAudioClient_Release(client); client = NULL;
                        IMMDevice_Release(dev); dev = NULL;
                        running = false;
                        atomic_store_explicit(&s->unplugged, true, memory_order_release);
                        atomic_store_explicit(&s->playing, false, memory_order_release);
                    }
                }
            }
        } else {
            WaitForSingleObject(s->wake_event, 50);
        }
    }

    if (client) {
        if (running) IAudioClient_Stop(client);
        IAudioRenderClient_Release(render);
        IAudioClient_Release(client);
        IMMDevice_Release(dev);
    }
    if (mmcss) AvRevertMmThreadCharacteristics(mmcss);
    CoUninitialize();
    return 0;
}

struct sm_speaker *sm_speaker_new(uint64_t room) {
    if (room < 1024) room = 1024;
    uint64_t cap = next_pow2(room);
    struct sm_speaker *s = (struct sm_speaker *)calloc(1, sizeof(struct sm_speaker));
    if (!s) return NULL;
    s->ring = (float *)calloc((size_t)cap * 2u, sizeof(float));
    if (!s->ring) {
        free(s);
        return NULL;
    }
    s->mask = cap - 1;
    s->room = room;
    atomic_store_explicit(&s->volume, 1.0f, memory_order_relaxed);
    s->level = 1.0f;
    atomic_store_explicit(&s->quiet, true, memory_order_relaxed);
    s->wake_event = CreateEventW(NULL, FALSE, FALSE, NULL);
    s->audio_event = CreateEventW(NULL, FALSE, FALSE, NULL);
    return s;
}

int32_t sm_speaker_connect(struct sm_speaker *s) {
    if (!s) return -1;
    if (s->connected) return 0;
    s->connected = true;
    atomic_store_explicit(&s->want_connect, true, memory_order_release);
    s->thread = CreateThread(NULL, 0, speaker_thread, s, 0, NULL);
    if (!s->thread) {
        s->connected = false;
        return -1;
    }
    SetEvent(s->wake_event);
    return 0;
}

void sm_speaker_free(struct sm_speaker *s) {
    if (!s) return;
    atomic_store_explicit(&s->want_stop, true, memory_order_release);
    if (s->wake_event) SetEvent(s->wake_event);
    if (s->thread) {
        WaitForSingleObject(s->thread, 3000);
        CloseHandle(s->thread);
    }
    if (s->wake_event) CloseHandle(s->wake_event);
    if (s->audio_event) CloseHandle(s->audio_event);
    free(s->ring);
    free(s);
}

uint64_t sm_speaker_write(struct sm_speaker *s, const float *samples, size_t count) {
    if (!s || !samples || count < 2) return 0;
    size_t frames = count / 2u;
    uint64_t wr = atomic_load_explicit(&s->written, memory_order_relaxed);
    uint64_t rd = atomic_load_explicit(&s->read, memory_order_acquire);
    uint64_t fl = atomic_load_explicit(&s->flushed, memory_order_relaxed);
    if (rd < fl) rd = fl;
    uint64_t used = (wr > rd) ? (wr - rd) : 0;
    uint64_t free_f = (used < s->room) ? (s->room - used) : 0;
    if (frames > free_f) frames = (size_t)free_f;
    if (frames == 0) return 0;

    for (size_t i = 0; i < frames; i++) {
        uint64_t slot = ((wr + i) & s->mask) * 2u;
        s->ring[slot] = samples[i * 2u];
        s->ring[slot + 1u] = samples[i * 2u + 1u];
    }
    atomic_store_explicit(&s->last, 0, memory_order_release);
    atomic_store_explicit(&s->written, wr + frames, memory_order_release);
    return frames;
}

void sm_speaker_play(struct sm_speaker *s, bool on) {
    if (!s) return;
    if (on) {
        atomic_store_explicit(&s->unplugged, false, memory_order_release);
        atomic_store_explicit(&s->want_connect, true, memory_order_release);
    }
    atomic_store_explicit(&s->playing, on, memory_order_release);
    if (s->wake_event) SetEvent(s->wake_event);
}

void sm_speaker_flush(struct sm_speaker *s) {
    if (!s) return;
    uint64_t wr = atomic_load_explicit(&s->written, memory_order_relaxed);
    atomic_store_explicit(&s->flushed, wr, memory_order_release);
    atomic_store_explicit(&s->last, 0, memory_order_release);
    atomic_store_explicit(&s->floor, 0, memory_order_relaxed);
    if (s->wake_event) SetEvent(s->wake_event);
}

void sm_speaker_finish(struct sm_speaker *s) {
    if (!s) return;
    uint64_t wr = atomic_load_explicit(&s->written, memory_order_relaxed);
    atomic_store_explicit(&s->last, wr, memory_order_release);
}

void sm_speaker_volume(struct sm_speaker *s, float volume) {
    if (!s) return;
    if (volume < 0.0f) volume = 0.0f;
    if (volume > 1.0f) volume = 1.0f;
    atomic_store_explicit(&s->volume, volume, memory_order_release);
}

void sm_speaker_state(struct sm_speaker *s, uint64_t now_ns, struct sm_speaker_state *out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));
    if (!s) return;
    if (now_ns == 0) now_ns = now_mono_ns();

    uint64_t wr = atomic_load_explicit(&s->written, memory_order_acquire);
    uint64_t rd = atomic_load_explicit(&s->read, memory_order_acquire);
    uint64_t fl = atomic_load_explicit(&s->flushed, memory_order_acquire);
    if (rd < fl) rd = fl;

    out->heard = compute_heard(s, now_ns);
    out->queued = (wr > rd) ? (wr - rd) : 0;
    out->underruns = atomic_load_explicit(&s->underruns, memory_order_relaxed);
    out->missing = atomic_load_explicit(&s->missing, memory_order_relaxed);
    out->latency_ns = atomic_load_explicit(&s->latency_ns, memory_order_relaxed);
    out->error = atomic_load_explicit(&s->error, memory_order_acquire);
    out->playing = atomic_load_explicit(&s->playing, memory_order_acquire);
    out->unplugged = atomic_load_explicit(&s->unplugged, memory_order_acquire);
}

void sm_speaker_pull(struct sm_speaker *s, float *out, size_t samples, uint64_t at_ns) {
    if (!s || !out || samples < 2) return;
    pull_frames(s, out, samples / 2u, at_ns);
}

void sm_speaker_unplug(struct sm_speaker *s) {
    if (!s) return;
    atomic_store_explicit(&s->unplugged, true, memory_order_release);
    atomic_store_explicit(&s->playing, false, memory_order_release);
}

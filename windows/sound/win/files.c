// Windows Media Foundation local audio file decoder.
// Decodes MP3, M4A, AAC, ALAC, FLAC, WAV, AIFF, WMA to interleaved stereo f32 at 44,100 Hz.
#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include "sound_win.h"

#include <windows.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <propvarutil.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define OUT_RATE 44100.0

struct sm_file {
    IMFSourceReader *reader;
    struct sm_file_info info;
    float *stash;
    size_t stash_cap;
    size_t stash_pos;
    size_t stash_len; // in floats (2 * frames)
    bool eof;
};

static _Atomic bool g_mf_ready = false;

static bool ensure_mf(void) {
    CoInitializeEx(NULL, COINIT_MULTITHREADED);
    if (!atomic_load_explicit(&g_mf_ready, memory_order_acquire)) {
        HRESULT hr = MFStartup(MF_VERSION, MFSTARTUP_FULL);
        if (FAILED(hr)) return false;
        atomic_store_explicit(&g_mf_ready, true, memory_order_release);
    }
    return true;
}

static uint32_t fourcc_from_path(const wchar_t *path) {
    const wchar_t *dot = wcsrchr(path, L'.');
    if (!dot) return 0;
    if (_wcsicmp(dot, L".mp3") == 0) return 0x2E6D7033u; // ".mp3"
    if (_wcsicmp(dot, L".m4a") == 0 || _wcsicmp(dot, L".aac") == 0 || _wcsicmp(dot, L".m4b") == 0)
        return 0x61616320u; // "aac "
    if (_wcsicmp(dot, L".alac") == 0) return 0x616C6163u; // "alac"
    if (_wcsicmp(dot, L".flac") == 0) return 0x666C6163u; // "flac"
    if (_wcsicmp(dot, L".wav") == 0 || _wcsicmp(dot, L".wave") == 0 ||
        _wcsicmp(dot, L".aif") == 0 || _wcsicmp(dot, L".aiff") == 0 ||
        _wcsicmp(dot, L".aifc") == 0)
        return 0x6C70636Du; // "lpcm"
    return 0;
}

static wchar_t *utf8_to_wide(const uint8_t *s, size_t len) {
    int need = MultiByteToWideChar(CP_UTF8, 0, (const char *)s, (int)len, NULL, 0);
    if (need <= 0) return NULL;
    wchar_t *w = (wchar_t *)malloc(((size_t)need + 1u) * sizeof(wchar_t));
    if (!w) return NULL;
    MultiByteToWideChar(CP_UTF8, 0, (const char *)s, (int)len, w, need);
    w[need] = L'\0';
    return w;
}

int32_t sm_file_open(const uint8_t *path, size_t len, struct sm_file_info *info, struct sm_file **out) {
    if (!path || len == 0 || !info || !out) return -1;
    *out = NULL;
    memset(info, 0, sizeof(*info));

    if (!ensure_mf()) return -1;

    wchar_t *wpath = utf8_to_wide(path, len);
    if (!wpath) return -1;

    bool is_url = (_wcsnicmp(wpath, L"http://", 7) == 0 || _wcsnicmp(wpath, L"https://", 8) == 0);
    if (!is_url) {
        DWORD attr = GetFileAttributesW(wpath);
        if (attr == INVALID_FILE_ATTRIBUTES) {
            free(wpath);
            return SM_NO_ENTRY;
        }
    }

    IMFSourceReader *reader = NULL;
    HRESULT hr = MFCreateSourceReaderFromURL(wpath, NULL, &reader);
    if (FAILED(hr) || !reader) {
        free(wpath);
        return (int32_t)(hr ? hr : -1);
    }

    // Read native format info before setting output type
    IMFMediaType *native = NULL;
    double src_rate = OUT_RATE;
    uint32_t src_ch = 2;
    uint32_t src_bits = 0;
    uint32_t src_bitrate = 0;
    uint32_t fmt = fourcc_from_path(wpath);
    free(wpath);

    if (SUCCEEDED(IMFSourceReader_GetNativeMediaType(reader, (DWORD)MF_SOURCE_READER_FIRST_AUDIO_STREAM, 0, &native)) && native) {
        UINT32 v = 0;
        if (SUCCEEDED(IMFMediaType_GetUINT32(native, &MF_MT_AUDIO_SAMPLES_PER_SECOND, &v)) && v > 0)
            src_rate = (double)v;
        if (SUCCEEDED(IMFMediaType_GetUINT32(native, &MF_MT_AUDIO_NUM_CHANNELS, &v)) && v > 0)
            src_ch = v;
        if (SUCCEEDED(IMFMediaType_GetUINT32(native, &MF_MT_AUDIO_BITS_PER_SAMPLE, &v)))
            src_bits = v;
        if (SUCCEEDED(IMFMediaType_GetUINT32(native, &MF_MT_AUDIO_AVG_BYTES_PER_SECOND, &v)) && v > 0)
            src_bitrate = v * 8u;
        GUID sub = {0};
        if (SUCCEEDED(IMFMediaType_GetGUID(native, &MF_MT_SUBTYPE, &sub))) {
            if (IsEqualGUID(&sub, &MFAudioFormat_ALAC)) fmt = 0x616C6163u;
            else if (IsEqualGUID(&sub, &MFAudioFormat_FLAC)) fmt = 0x666C6163u;
            else if (IsEqualGUID(&sub, &MFAudioFormat_MP3)) fmt = 0x2E6D7033u;
            else if (IsEqualGUID(&sub, &MFAudioFormat_AAC)) fmt = 0x61616320u;
            else if (IsEqualGUID(&sub, &MFAudioFormat_PCM) || IsEqualGUID(&sub, &MFAudioFormat_Float)) fmt = 0x6C70636Du;
        }
        IMFMediaType_Release(native);
    }

    // Request decoded IEEE float stereo 44.1 kHz
    IMFMediaType *want = NULL;
    hr = MFCreateMediaType(&want);
    if (FAILED(hr) || !want) {
        IMFSourceReader_Release(reader);
        return (int32_t)hr;
    }
    IMFMediaType_SetGUID(want, &MF_MT_MAJOR_TYPE, &MFMediaType_Audio);
    IMFMediaType_SetGUID(want, &MF_MT_SUBTYPE, &MFAudioFormat_Float);
    IMFMediaType_SetUINT32(want, &MF_MT_AUDIO_NUM_CHANNELS, 2u);
    IMFMediaType_SetUINT32(want, &MF_MT_AUDIO_SAMPLES_PER_SECOND, 44100u);
    IMFMediaType_SetUINT32(want, &MF_MT_AUDIO_BITS_PER_SAMPLE, 32u);
    IMFMediaType_SetUINT32(want, &MF_MT_AUDIO_BLOCK_ALIGNMENT, 8u);
    IMFMediaType_SetUINT32(want, &MF_MT_AUDIO_AVG_BYTES_PER_SECOND, 44100u * 8u);

    hr = IMFSourceReader_SetCurrentMediaType(reader, (DWORD)MF_SOURCE_READER_FIRST_AUDIO_STREAM, NULL, want);
    IMFMediaType_Release(want);
    if (FAILED(hr)) {
        IMFSourceReader_Release(reader);
        return (int32_t)hr;
    }

    // Duration in 100ns units
    uint64_t frames = 0;
    PROPVARIANT var;
    PropVariantInit(&var);
    if (SUCCEEDED(IMFSourceReader_GetPresentationAttribute(reader, (DWORD)MF_SOURCE_READER_MEDIASOURCE, &MF_PD_DURATION, &var))) {
        if (var.vt == VT_UI8) {
            frames = (uint64_t)(((double)var.uhVal.QuadPart / 10000000.0) * OUT_RATE + 0.5);
        } else if (var.vt == VT_I8 && var.hVal.QuadPart > 0) {
            frames = (uint64_t)(((double)var.hVal.QuadPart / 10000000.0) * OUT_RATE + 0.5);
        }
        PropVariantClear(&var);
    }

    struct sm_file *f = (struct sm_file *)calloc(1, sizeof(struct sm_file));
    if (!f) {
        IMFSourceReader_Release(reader);
        return -1;
    }
    f->reader = reader;
    f->info.frames = frames;
    f->info.rate = src_rate;
    f->info.channels = src_ch;
    f->info.format = fmt;
    f->info.bits = src_bits;
    f->info.bit_rate = src_bitrate;
    *info = f->info;
    *out = f;
    return 0;
}

void sm_file_close(struct sm_file *f) {
    if (!f) return;
    if (f->reader) IMFSourceReader_Release(f->reader);
    free(f->stash);
    free(f);
}

static bool stash_ensure(struct sm_file *f, size_t need_floats) {
    if (f->stash_cap >= need_floats) return true;
    size_t nc = f->stash_cap ? f->stash_cap : 16384;
    while (nc < need_floats) nc *= 2;
    float *p = (float *)realloc(f->stash, nc * sizeof(float));
    if (!p) return false;
    f->stash = p;
    f->stash_cap = nc;
    return true;
}

int64_t sm_file_read(struct sm_file *f, float *out, size_t samples) {
    if (!f || !out || samples < 2) return 0;
    size_t want_frames = samples / 2u;
    size_t written_frames = 0;

    while (written_frames < want_frames) {
        size_t avail = f->stash_len - f->stash_pos;
        if (avail >= 2) {
            size_t avail_frames = avail / 2u;
            size_t take = want_frames - written_frames;
            if (take > avail_frames) take = avail_frames;
            memcpy(out + written_frames * 2u, f->stash + f->stash_pos, take * 2u * sizeof(float));
            f->stash_pos += take * 2u;
            written_frames += take;
            if (f->stash_pos >= f->stash_len) {
                f->stash_pos = 0;
                f->stash_len = 0;
            }
            continue;
        }
        if (f->eof) break;

        DWORD stream_idx = 0, flags = 0;
        LONGLONG ts = 0;
        IMFSample *sample = NULL;
        HRESULT hr = IMFSourceReader_ReadSample(
            f->reader,
            (DWORD)MF_SOURCE_READER_FIRST_AUDIO_STREAM,
            0,
            &stream_idx,
            &flags,
            &ts,
            &sample
        );
        if (FAILED(hr)) {
            if (written_frames > 0) break;
            return -(int64_t)(hr & 0x7FFFFFFF);
        }
        if (flags & MF_SOURCE_READERF_ENDOFSTREAM) {
            f->eof = true;
            if (sample) IMFSample_Release(sample);
            break;
        }
        if (!sample) continue;

        IMFMediaBuffer *buf = NULL;
        hr = IMFSample_ConvertToContiguousBuffer(sample, &buf);
        IMFSample_Release(sample);
        if (FAILED(hr) || !buf) continue;

        BYTE *data = NULL;
        DWORD cur_len = 0;
        hr = IMFMediaBuffer_Lock(buf, &data, NULL, &cur_len);
        if (SUCCEEDED(hr) && data && cur_len >= 8u) {
            size_t got_floats = (cur_len / 8u) * 2u;
            if (stash_ensure(f, got_floats)) {
                memcpy(f->stash, data, got_floats * sizeof(float));
                f->stash_pos = 0;
                f->stash_len = got_floats;
            }
            IMFMediaBuffer_Unlock(buf);
        }
        IMFMediaBuffer_Release(buf);
    }

    return (int64_t)written_frames;
}

int32_t sm_file_seek(struct sm_file *f, uint64_t frame) {
    if (!f || !f->reader) return -1;
    if (f->info.frames > 0 && frame > f->info.frames) frame = f->info.frames;
    LONGLONG pos100ns = (LONGLONG)(((double)frame / OUT_RATE) * 10000000.0);
    PROPVARIANT var;
    PropVariantInit(&var);
    var.vt = VT_I8;
    var.hVal.QuadPart = pos100ns;
    HRESULT hr = IMFSourceReader_SetCurrentPosition(f->reader, &GUID_NULL, &var);
    PropVariantClear(&var);
    if (FAILED(hr)) return (int32_t)hr;
    f->stash_pos = 0;
    f->stash_len = 0;
    f->eof = false;
    return 0;
}

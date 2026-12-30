// Windows audio backend C interface matching sound/files and sound/speaker.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define SM_NO_ENTRY 1

struct sm_file;
struct sm_file_info {
    uint64_t frames; // at 44.1 kHz
    double rate;     // source sample rate
    uint32_t channels;
    uint32_t format; // fourcc: '.mp3', 'aac ', 'alac', 'flac', 'lpcm'
    uint32_t bits;   // bits per sample, 0 for lossy
    uint32_t bit_rate;
};

int32_t sm_file_open(const uint8_t *path, size_t len, struct sm_file_info *info, struct sm_file **out);
void sm_file_close(struct sm_file *f);
int64_t sm_file_read(struct sm_file *f, float *out, size_t samples); // frames, 0 at EOF, <0 on error
int32_t sm_file_seek(struct sm_file *f, uint64_t frame);

struct sm_speaker;
struct sm_speaker_state {
    uint64_t heard;
    uint64_t queued;
    uint64_t underruns;
    uint64_t missing;
    uint64_t latency_ns;
    int32_t error;
    bool playing;
    bool unplugged;
};

struct sm_speaker *sm_speaker_new(uint64_t room);
int32_t sm_speaker_connect(struct sm_speaker *s);
void sm_speaker_free(struct sm_speaker *s);
uint64_t sm_speaker_write(struct sm_speaker *s, const float *samples, size_t count);
void sm_speaker_play(struct sm_speaker *s, bool on);
void sm_speaker_flush(struct sm_speaker *s);
void sm_speaker_finish(struct sm_speaker *s);
void sm_speaker_volume(struct sm_speaker *s, float volume);
void sm_speaker_state(struct sm_speaker *s, uint64_t now_ns, struct sm_speaker_state *out);
void sm_speaker_pull(struct sm_speaker *s, float *out, size_t samples, uint64_t at_ns);
void sm_speaker_unplug(struct sm_speaker *s);

#ifndef AUDNEXT_DSP_H
#define AUDNEXT_DSP_H

#include <stdbool.h>
#include <stdint.h>

typedef struct ANDSP ANDSP;

// One instance per AVPlayerItem. Controls and queries use atomics.
// Prepare and dispose outside the render callback.
ANDSP *an_dsp_create(void);
void an_dsp_dispose(ANDSP *processor);
void an_dsp_select(ANDSP *processor, int preset, bool fast);
bool an_dsp_prepare(ANDSP *processor, double rate, int channels, bool floatingPoint);
void an_dsp_unprepare(ANDSP *processor);
bool an_dsp_ready(const ANDSP *processor);
bool an_dsp_quiet(const ANDSP *processor, int64_t positionMs);
void an_dsp_reset(ANDSP *processor);

// Read-only visualization. Returns RMS in [0, 1], or -1 when the tap has
// no sample near the actual playback time. No microphone or PCM history.
void an_dsp_metering(ANDSP *processor, bool enabled);
float an_dsp_level(const ANDSP *processor, int64_t positionMs);

// 1 or 2 channels, float32 or signed int16. For interleaved stereo set
// right to NULL and stride to 2. The tap validates byte capacities.
void an_dsp_render(ANDSP *processor, void *left, void *right, int stride,
                   int64_t frames, int64_t startMs);
#endif

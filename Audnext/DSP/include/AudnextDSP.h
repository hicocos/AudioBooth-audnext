#ifndef AUDNEXT_DSP_H
#define AUDNEXT_DSP_H

#include <stdbool.h>
#include <stdint.h>

typedef struct ANDSP ANDSP;

// One instance per AVPlayerItem. Only select, ready and quiet may run
// concurrently with the tap. Prepare and dispose outside the render callback.
ANDSP *an_dsp_create(void);
void an_dsp_dispose(ANDSP *processor);
void an_dsp_select(ANDSP *processor, int preset, bool fast);
bool an_dsp_prepare(ANDSP *processor, double rate, int channels, bool floatingPoint);
void an_dsp_unprepare(ANDSP *processor);
bool an_dsp_ready(const ANDSP *processor);
bool an_dsp_quiet(const ANDSP *processor, int64_t positionMs);
void an_dsp_reset(ANDSP *processor);

// 1 or 2 channels, float32 or signed int16. For interleaved stereo set
// right to NULL and stride to 2. The tap validates byte capacities.
void an_dsp_render(ANDSP *processor, void *left, void *right, int stride,
                   int64_t frames, int64_t startMs);
#endif

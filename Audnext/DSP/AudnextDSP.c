// Audio processing for Audnext. No allocation, dispatch or locks in render.
#include "include/AudnextDSP.h"
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

enum {
    Dry, Bass, Clear, Level, Quiet, Sleep, Focus, Bright, Warm, Wide,
    Live, Theater, Valley, Suspense, EffectCount
};

typedef struct {
    float b0, b1, b2, a1, a2;
} Coefficients;

typedef struct {
    float z1, z2;
} Memory;

typedef struct {
    Coefficients eq[3];
    int stages;
    float width, wet, feedback;
    int delay[2][4];
    int tapCount;
} Preset;

typedef struct {
    Memory filter[3];
    float *ring;
    int cursor, used;
    float damped;
} Channel;

enum { MeterCapacity = 128, MeterBits = 12, MeterMax = (1 << MeterBits) - 1 };

struct ANDSP {
    atomic_int preset;
    atomic_bool fast;
    atomic_bool ready;
    atomic_bool reset;
    atomic_bool meter, clearMeter;
    _Atomic(uint64_t) measured;
    _Atomic(uint64_t) levels[MeterCapacity];
    _Atomic(int64_t) silentStart;
    _Atomic(int64_t) silentEnd;
    double rate;
    int channels, capacity, effect;
    bool floatingPoint;
    Preset curves[EffectCount];
    Channel channel[2];
    float envelope, gain, mix;
    float relax, attack, recovery, ramp, damping;
    int64_t since, end;
};

static const double Pi = 3.14159265358979323846;

static Coefficients shelf(double rate, double frequency, double lowDB, double highDB) {
    double k = tan(Pi * fmin(rate * 0.38, frequency) / rate);
    double lo = k * pow(10, lowDB / 20), hi = pow(10, highDB / 20);
    return (Coefficients){(lo + hi) / (k + 1), (lo - hi) / (k + 1), 0, (k - 1) / (k + 1), 0};
}

static Coefficients peak(double rate, double frequency, double db) {
    double w = 2 * Pi * fmin(rate * 0.4, frequency) / rate;
    double a = pow(10, db / 40), alpha = sin(w) / 1.6;
    double den = 1 + alpha / a, middle = -2 * cos(w) / den;
    return (Coefficients){(1 + alpha * a) / den, middle, (1 - alpha * a) / den, middle, (1 - alpha / a) / den};
}

static Coefficients highPass(double rate, double frequency) {
    double w = 2 * Pi * frequency / rate;
    double a = sin(w) / sqrt(2), c = cos(w);
    double b = (1 + c) / (2 * (1 + a));
    return (Coefficients){b, -2 * b, b, -2 * c / (1 + a), (1 - a) / (1 + a)};
}

static void room(Preset *p, double rate, float wet, float feedback, int a, int b, int c, int d) {
    p->wet = wet;
    p->feedback = feedback;
    const int delay[] = {a, b, c, d};
    for (int i = 0; i < 4 && delay[i]; ++i) {
        p->delay[0][i] = (int)lround(rate * delay[i] / 1000.0);
        p->delay[1][i] = (int)lround(rate * (delay[i] + 1.7) / 1000.0);
        ++p->tapCount;
    }
}

static void presets(ANDSP *s) {
    double rate = s->rate;
    Preset *p = s->curves;
    memset(p, 0, sizeof(s->curves));
    for (int i = 0; i < EffectCount; ++i) p[i].width = 1;
    p[Bass].eq[0] = shelf(rate, 145, 7, 0);
    p[Bass].stages = 1;
    p[Clear].eq[0] = highPass(rate, 85);
    p[Clear].eq[1] = peak(rate, 290, -2.4);
    p[Clear].eq[2] = peak(rate, 2550, 3.6);
    p[Clear].stages = 3;
    p[Quiet].eq[0] = highPass(rate, 70);
    p[Quiet].stages = 1;
    p[Sleep].eq[0] = shelf(rate, 2400, 0, -9);
    p[Sleep].stages = 1;
    p[Focus].width = 0.26f;
    p[Focus].eq[0] = highPass(rate, 125);
    p[Focus].eq[1] = peak(rate, 1800, 2.6);
    p[Focus].eq[2] = shelf(rate, 5200, 0, -5);
    p[Focus].stages = 3;
    p[Bright].eq[0] = shelf(rate, 3700, 0, 5);
    p[Bright].stages = 1;
    p[Warm].eq[0] = peak(rate, 205, 3.2);
    p[Warm].eq[1] = shelf(rate, 3100, 0, -3.5);
    p[Warm].stages = 2;
    p[Wide].width = 1.5f;
    p[Suspense].eq[0] = shelf(rate, 680, 2, -4);
    p[Suspense].stages = 1;
    room(&p[Wide], rate, .13f, 0, 13, 19, 0, 0);
    room(&p[Live], rate, .25f, .28f, 11, 17, 23, 31);
    room(&p[Theater], rate, .32f, .67f, 37, 43, 53, 61);
    room(&p[Valley], rate, .36f, .42f, 163, 241, 0, 0);
    room(&p[Suspense], rate, .29f, .57f, 73, 127, 181, 0);
}

ANDSP *an_dsp_create(void) {
    ANDSP *s = calloc(1, sizeof(ANDSP));
    if (s) {
        atomic_init(&s->preset, Dry);
        atomic_init(&s->fast, false);
        atomic_init(&s->ready, false);
        atomic_init(&s->reset, false);
        atomic_init(&s->meter, false);
        atomic_init(&s->clearMeter, true);
        atomic_init(&s->measured, 0);
        for (int i = 0; i < MeterCapacity; i++) atomic_init(&s->levels[i], 0);
        atomic_init(&s->silentStart, -1);
        atomic_init(&s->silentEnd, -1);
    }
    return s;
}

void an_dsp_unprepare(ANDSP *s) {
    if (!s) return;
    atomic_store(&s->ready, false);
    atomic_store(&s->measured, 0);
    for (int i = 0; i < 2; ++i) {
        free(s->channel[i].ring);
        s->channel[i].ring = NULL;
    }
    s->channels = 0;
}

void an_dsp_dispose(ANDSP *s) {
    an_dsp_unprepare(s);
    free(s);
}

void an_dsp_select(ANDSP *s, int preset, bool fast) {
    if (!s) return;
    atomic_store(&s->preset, preset >= 0 && preset < EffectCount ? preset : Dry);
    atomic_store(&s->fast, fast);
}

bool an_dsp_ready(const ANDSP *s) { return s && atomic_load(&s->ready); }

void an_dsp_metering(ANDSP *s, bool enabled) {
    if (s && atomic_exchange(&s->meter, enabled) != enabled) atomic_store(&s->clearMeter, true);
}

// Audio taps can render ahead. Store only the item-clock timestamp and
// quantized energy for each buffer. Pack both in one atomic to avoid torn
// reads when playback and a new render callback overlap.
float an_dsp_level(const ANDSP *s, int64_t position) {
    if (!an_dsp_ready(s) || position < 0 || !atomic_load(&s->meter) ||
        atomic_load(&s->reset) || atomic_load(&s->clearMeter)) return -1;
    const uint64_t count = atomic_load(&s->measured);
    for (uint64_t i = 0; i < count && i < MeterCapacity; i++) {
        uint64_t word = atomic_load(&s->levels[(count - 1 - i) % MeterCapacity]);
        int64_t at = (int64_t)(word >> MeterBits);
        if (at > position) continue;
        if (position - at > 350) return -1;
        return (float)(word & MeterMax) / (float)MeterMax;
    }
    return -1;
}

void an_dsp_reset(ANDSP *s) {
    if (s) atomic_store(&s->reset, true);
}

// Reading ahead must not speed up speech playing *before* a quiet region.
// Require at least half a second of contiguous low-level audio on both sides.
bool an_dsp_quiet(const ANDSP *s, int64_t position) {
    if (!an_dsp_ready(s) || !atomic_load(&s->fast) || atomic_load(&s->reset)) return false;
    int64_t end = atomic_load(&s->silentEnd);
    int64_t start = atomic_load(&s->silentStart);
    return start >= 0 && position >= start + 500 && position <= end && end == atomic_load(&s->silentEnd);
}

static void clearEffect(ANDSP *s) {
    for (int i = 0; i < s->channels; ++i) {
        Channel *c = &s->channel[i];
        memset(c->filter, 0, sizeof(c->filter));
        c->used = c->cursor = 0; // Read no old samples after a seek.
        c->damped = 0;
    }
    s->mix = s->envelope = 0;
    s->gain = 1;
}

bool an_dsp_prepare(ANDSP *s, double rate, int channels, bool floatingPoint) {
    if (!s) return false;
    an_dsp_unprepare(s);
    if (!isfinite(rate) || rate < 8000 || rate > 192000 || (channels != 1 && channels != 2)) return false;
    s->rate = rate;
    s->channels = channels;
    s->floatingPoint = floatingPoint;
    s->capacity = (int)ceil(rate * .25) + 1;
    for (int i = 0; i < channels; ++i) {
        s->channel[i].ring = calloc((size_t)s->capacity, sizeof(float));
        if (!s->channel[i].ring) { an_dsp_unprepare(s); return false; }
    }
    presets(s);
    s->relax = exp(-1 / (.12 * rate));
    s->attack = 1 - exp(-1 / (.002 * rate));
    s->recovery = 1 - exp(-1 / (.07 * rate));
    s->ramp = 100 / rate;
    s->damping = 1 - exp(-2 * Pi * 4100 / rate);
    s->since = s->end = -1;
    s->effect = Dry;
    clearEffect(s);
    atomic_store(&s->silentStart, -1);
    atomic_store(&s->silentEnd, -1);
    atomic_store(&s->ready, true);
    return true;
}

static inline float channel(ANDSP *s, const Preset *p, int index, float sample) {
    Channel *c = &s->channel[index];
    for (int i = 0; i < p->stages; ++i) {
        const Coefficients *f = &p->eq[i];
        Memory *m = &c->filter[i];
        float y = f->b0 * sample + m->z1;
        m->z1 = f->b1 * sample - f->a1 * y + m->z2;
        m->z2 = f->b2 * sample - f->a2 * y;
        sample = y;
    }
    if (!p->tapCount) return sample;
    float reflected = 0;
    for (int i = 0; i < p->tapCount; ++i) {
        const int length = p->delay[index][i];
        if (c->used < length) continue;
        int read = c->cursor - length;
        reflected += c->ring[read < 0 ? read + s->capacity : read];
    }
    reflected /= p->tapCount;
    c->damped += (reflected - c->damped) * s->damping;
    c->ring[c->cursor] = sample + p->feedback * c->damped;
    if (++c->cursor == s->capacity) c->cursor = 0;
    if (c->used < s->capacity) ++c->used;
    return (1 - p->wet * .55f) * sample + p->wet * c->damped;
}

static inline float compress(ANDSP *s, float loudest) {
    const int effect = s->effect;
    if (effect != Level && effect != Quiet && effect != Sleep) return 1;
    s->envelope = fmaxf(loudest, s->envelope * s->relax);
    float desired;
    if (effect == Quiet) desired = .2f + .8f * fmaxf(0, fminf(1, (s->envelope - .002f) / .011f));
    else if (effect == Sleep) desired = fminf(.83f, .45f / (.29f + s->envelope));
    else desired = fminf(1.8f, .7f / (.3f + s->envelope));
    const bool fast = effect == Quiet ? desired > s->gain : desired < s->gain;
    s->gain += (desired - s->gain) * (fast ? s->attack : s->recovery);
    return s->gain;
}

static inline float readSample(const void *buffer, int64_t index, bool floating) {
    if (!floating) return ((const int16_t *)buffer)[index] / 32768.0f;
    float value = ((const float *)buffer)[index];
    return isfinite(value) ? fmaxf(-4, fminf(4, value)) : 0;
}

static inline void writeSample(void *buffer, int64_t index, bool floating, float dry, float wet, float mix) {
    const float excess = fabsf(wet) - .84f;
    if (excess > 0) wet = copysignf(.84f + .16f * excess / (.16f + excess), wet);
    const float value = fmaxf(-1, fminf(1, dry + mix * (wet - dry)));
    if (floating) ((float *)buffer)[index] = value;
    else ((int16_t *)buffer)[index] = (int16_t)lrintf(fminf(32767, value * 32768));
}

void an_dsp_render(ANDSP *s, void *left, void *right, int stride, int64_t frames, int64_t startMs) {
    if (!an_dsp_ready(s) || !left || frames <= 0 || frames > INT32_MAX ||
        (s->channels == 1 && stride != 1) || (s->channels == 2 && stride != (right ? 1 : 2))) return;
    const int preset = atomic_load(&s->preset);
    const bool detect = atomic_load(&s->fast) && startMs >= 0 && startMs < INT64_MAX / 2;
    const bool meter = atomic_load(&s->meter) && startMs >= 0 && (uint64_t)startMs <= (UINT64_MAX >> MeterBits);
    const bool reset = atomic_exchange(&s->reset, false);
    if (atomic_exchange(&s->clearMeter, false) || reset) atomic_store(&s->measured, 0);
    if (reset || (detect && s->end >= 0 && llabs(startMs - s->end) > 3)) {
        s->since = -1;
        clearEffect(s);
        s->effect = Dry;
    }
    if (!detect) s->since = -1;
    if (preset == Dry && s->effect == Dry && !detect && !meter) {
        atomic_store(&s->silentEnd, -1);
        return; // Keep original samples bit-for-bit intact.
    }
    const bool floating = s->floatingPoint;
    const bool stereo = s->channels == 2;
    const int extra = right ? 0 : 1;
    void *other = right ? right : left;
    double energy = 0;
    int64_t lastLoud = -1;
    for (int64_t i = 0; i < frames; ++i) {
        int64_t at = i * stride;
        float l = readSample(left, at, floating);
        float r = stereo ? readSample(other, at + extra, floating) : l;
        if (meter) energy += (double)(l * l + r * r);
        if (detect && fmaxf(fabsf(l), fabsf(r)) > .0035f) lastLoud = i;
        if (s->effect != preset && s->mix <= s->ramp) {
            clearEffect(s);
            s->effect = preset;
        }
        if (s->effect == Dry) continue;
        s->mix = s->effect == preset ? fminf(1, s->mix + s->ramp) : fmaxf(0, s->mix - s->ramp);
        const Preset *p = &s->curves[s->effect];
        float side = (l - r) * .5f * (p->width - 1);
        float first = channel(s, p, 0, l + side);
        float second = stereo ? channel(s, p, 1, r - side) : first;
        float gain = compress(s, fmaxf(fabsf(first), fabsf(second)));
        writeSample(left, at, floating, l, first * gain, s->mix);
        if (stereo) writeSample(other, at + extra, floating, r, second * gain, s->mix);
    }
    if (meter) {
        const double rms = sqrt(energy / (2.0 * (double)frames));
        const uint64_t value = (uint64_t)lround(fmin(rms, 1.0) * (double)MeterMax);
        const uint64_t count = atomic_load(&s->measured);
        atomic_store(&s->levels[count % MeterCapacity], ((uint64_t)startMs << MeterBits) | value);
        atomic_store(&s->measured, count + 1);
    }
    if (detect) {
        if (s->since < 0 || lastLoud >= 0) s->since = startMs + (int64_t)((lastLoud + 1) * 1000.0 / s->rate);
        s->end = startMs + (int64_t)lround(frames * 1000.0 / s->rate);
    } else { s->end = -1; }
    atomic_store(&s->silentEnd, -1);
    atomic_store(&s->silentStart, s->since);
    atomic_store(&s->silentEnd, s->end);
}

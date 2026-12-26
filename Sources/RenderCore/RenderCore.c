#include "RenderCore.h"
#include <Block.h>
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

enum { kHistory = 16384 }; // a power of two, and twice what may be read, so the reader is never overtaken

/// Second-order filter, with the memory of both channels.
typedef struct { double b0, b1, b2, a1, a2, z1[2], z2[2]; } Filter;

struct FRRenderer {
    _Atomic float target;
    _Atomic float inPeak;
    _Atomic float outPeak;
    _Atomic uint64_t cycles;
    _Atomic uint64_t captured;
    _Atomic float history[kHistory];
    // Audio thread only.
    float current;
    float smoothing;
    float duck, release; // the limiter's gain, and how fast it comes back
    uint32_t left, right;
    // Equalizer.
    _Atomic float bandTarget[FR_BANDS];
    float bandCurrent[FR_BANDS]; // audio thread only, as is everything below
    double bandSmoothing;
    double cosine[FR_BANDS], alpha[FR_BANDS]; // fixed; alpha is 0 for a band that is not available
    Filter filters[FR_BANDS];
};

FRRenderer *fr_create(double sampleRate, float targetGain, uint32_t left, uint32_t right) {
    FRRenderer *r = calloc(1, sizeof(*r));
    if (!r) return NULL;
    if (!(sampleRate > 0)) sampleRate = 48000;
    r->smoothing = (float)(1.0 - exp(-1.0 / (0.008 * sampleRate))); // 8 ms time constant
    r->duck = 1;
    r->release = (float)(1.0 - exp(-1.0 / (0.2 * sampleRate)));
    // The outer two are shelves, placed so that the labelled 60 Hz and 12 kHz get nearly the full change.
    static const double frequency[FR_BANDS] = { 100, 250, 1000, 4000, 8000 };
    for (int b = 0; b < FR_BANDS; b++) {
        if (frequency[b] > 0.45 * sampleRate) continue;
        const double w = 2 * M_PI * frequency[b] / sampleRate;
        r->cosine[b] = cos(w);
        r->alpha[b] = sin(w) / (2 * (b == 0 || b == FR_BANDS - 1 ? M_SQRT1_2 : 0.8));
    }
    r->bandSmoothing = 1.0 - exp(-1.0 / (0.03 * sampleRate));
    r->left = left;
    r->right = right;
    fr_set_gain(r, targetGain);
    return r;
}

void fr_destroy(FRRenderer *r) { free(r); }

void fr_set_gain(FRRenderer *r, float gain) {
    if (!(gain >= 0)) gain = 0; // also catches NaN
    if (gain > 4) gain = 4;
    atomic_store_explicit(&r->target, gain, memory_order_relaxed);
}

void fr_set_band(FRRenderer *r, uint32_t band, float decibels) {
    if (band >= FR_BANDS || r->alpha[band] == 0) return;
    if (!(decibels >= -12)) decibels = decibels < -12 ? -12 : 0; // also catches NaN
    if (decibels > 12) decibels = 12;
    atomic_store_explicit(&r->bandTarget[band], decibels, memory_order_relaxed);
}

/// Formulas from the Audio EQ Cookbook by Robert Bristow-Johnson.
static void tune(FRRenderer *r, int band) {
    const double a = pow(10, r->bandCurrent[band] / 40), c = r->cosine[band], alpha = r->alpha[band];
    double b0, b1, b2, a0, a1, a2;
    if (band > 0 && band < FR_BANDS - 1) {
        b0 = 1 + alpha * a; b1 = -2 * c; b2 = 1 - alpha * a;
        a0 = 1 + alpha / a; a1 = -2 * c; a2 = 1 - alpha / a;
    } else {
        const double s = band == 0 ? 1 : -1, root = 2 * sqrt(a) * alpha; // low shelf, or its mirror image
        b0 = a * ((a + 1) - s * (a - 1) * c + root);
        b1 = s * 2 * a * ((a - 1) - s * (a + 1) * c);
        b2 = a * ((a + 1) - s * (a - 1) * c - root);
        a0 = (a + 1) + s * (a - 1) * c + root;
        a1 = -s * 2 * ((a - 1) + s * (a + 1) * c);
        a2 = (a + 1) + s * (a - 1) * c - root;
    }
    Filter *f = &r->filters[band];
    f->b0 = b0 / a0; f->b1 = b1 / a0; f->b2 = b2 / a0; f->a1 = a1 / a0; f->a2 = a2 / a0;
}

void fr_reset_fade(FRRenderer *r) {
    r->current = 0;
    r->duck = 1;
    for (int b = 0; b < FR_BANDS; b++) {
        if (r->alpha[b] == 0) continue;
        r->bandCurrent[b] = atomic_load_explicit(&r->bandTarget[b], memory_order_relaxed);
        tune(r, b);
        memset(r->filters[b].z1, 0, sizeof(double) * 4);
    }
}

/// Moves each band one frame towards its target; in larger steps it would tick. Returns whether any band is in use.
static int move_bands(FRRenderer *r) {
    int active = 0;
    for (int b = 0; b < FR_BANDS; b++) {
        const float target = atomic_load_explicit(&r->bandTarget[b], memory_order_relaxed), old = r->bandCurrent[b];
        if (old != target) {
            float next = old + (target - old) * (float)r->bandSmoothing;
            if (fabsf(target - next) < 0.01f) next = target;
            r->bandCurrent[b] = next;
            tune(r, b);
        }
        if (r->bandCurrent[b] != 0) active = 1;
        else memset(r->filters[b].z1, 0, sizeof(double) * 4); // at 0 dB it passes sound through unchanged
    }
    return active;
}

static inline float filter_sample(FRRenderer *r, int channel, float sample) {
    double x = sample;
    for (int b = 0; b < FR_BANDS; b++) {
        if (r->bandCurrent[b] == 0) continue;
        Filter *f = &r->filters[b];
        const double y = f->b0 * x + f->z1[channel];
        f->z1[channel] = f->b1 * x - f->a1 * y + f->z2[channel];
        f->z2[channel] = f->b2 * x - f->a2 * y;
        x = y;
    }
    return (float)x;
}

/// One bad sample from an app would otherwise stay in the filters for good. Tiny leftovers are slow to compute with.
static void clean_filters(FRRenderer *r) {
    for (int b = 0; b < FR_BANDS; b++)
        for (int c = 0; c < 2; c++) {
            Filter *f = &r->filters[b];
            const double size = fabs(f->z1[c]) + fabs(f->z2[c]);
            if (!(size < 1e6) || size < 1e-15) f->z1[c] = f->z2[c] = 0;
        }
}

float fr_take_input_peak(FRRenderer *r) { return atomic_exchange_explicit(&r->inPeak, 0, memory_order_relaxed); }
float fr_take_output_peak(FRRenderer *r) { return atomic_exchange_explicit(&r->outPeak, 0, memory_order_relaxed); }
uint64_t fr_cycle_count(FRRenderer *r) { return atomic_load_explicit(&r->cycles, memory_order_relaxed); }

uint64_t fr_copy_recent(FRRenderer *r, float *samples, uint32_t count) {
    const uint64_t end = atomic_load_explicit(&r->captured, memory_order_acquire);
    if (count > kHistory / 2) count = kHistory / 2;
    // Before enough has arrived this wraps into slots that are still zero.
    for (uint32_t i = 0; i < count; i++)
        samples[i] = atomic_load_explicit(&r->history[(end - count + i) & (kHistory - 1)], memory_order_relaxed);
    return end;
}

static void raise_peak(_Atomic float *slot, float v) {
    if (v > atomic_load_explicit(slot, memory_order_relaxed)) atomic_store_explicit(slot, v, memory_order_relaxed);
}

typedef struct { float *data; UInt32 stride; UInt32 frames; } Channel;

static Channel find_channel(AudioBufferList *list, UInt32 wanted) {
    for (UInt32 b = 0; b < list->mNumberBuffers; b++) {
        AudioBuffer *buf = &list->mBuffers[b];
        if (wanted < buf->mNumberChannels) {
            Channel c = { NULL, buf->mNumberChannels, 0 };
            if (buf->mData) {
                c.data = (float *)buf->mData + wanted;
                c.frames = buf->mDataByteSize / (UInt32)(sizeof(float) * buf->mNumberChannels);
            }
            return c;
        }
        wanted -= buf->mNumberChannels;
    }
    return (Channel){ NULL, 0, 0 };
}

void fr_render(FRRenderer *r, const AudioBufferList *input, AudioBufferList *output) {
    atomic_fetch_add_explicit(&r->cycles, 1, memory_order_relaxed);
    if (!output) return;
    for (UInt32 b = 0; b < output->mNumberBuffers; b++)
        if (output->mBuffers[b].mData) memset(output->mBuffers[b].mData, 0, output->mBuffers[b].mDataByteSize);
    if (!input || input->mNumberBuffers == 0) return;

    // The aggregate lists its sub-device inputs first and the tap last.
    const AudioBuffer *tap = &input->mBuffers[input->mNumberBuffers - 1];
    if (!tap->mData || tap->mNumberChannels == 0) return;
    const float *src = tap->mData;
    const UInt32 srcChannels = tap->mNumberChannels;
    UInt32 frames = tap->mDataByteSize / (UInt32)(sizeof(float) * srcChannels);

    Channel left = find_channel(output, r->left), right = find_channel(output, r->right);
    if (left.data && left.frames < frames) frames = left.frames;
    if (right.data && right.frames < frames) frames = right.frames;
    const int mono = right.data == NULL || right.data == left.data;

    const float target = atomic_load_explicit(&r->target, memory_order_relaxed);
    const float k = r->smoothing;
    float g = r->current, inPeak = 0, outPeak = 0;
    float duck = r->duck;
    int equalize = 0;
    const uint64_t captured = atomic_load_explicit(&r->captured, memory_order_relaxed);

    for (UInt32 i = 0; i < frames; i++) {
        equalize = move_bands(r);
        float l = src[i * srcChannels];
        float rr = srcChannels > 1 ? src[i * srcChannels + 1] : l;
        inPeak = fmaxf(inPeak, fmaxf(fabsf(l), fabsf(rr)));
        atomic_store_explicit(&r->history[(captured + i) & (kHistory - 1)], 0.5f * (l + rr), memory_order_relaxed);
        g += (target - g) * k;
        if (mono) l = rr = 0.5f * (l + rr);
        if (equalize) { l = filter_sample(r, 0, l); rr = filter_sample(r, 1, rr); }
        l *= g;
        rr *= g;
        // Turns the whole sound down just enough at a peak and lets it back up slowly, which distorts far less than
        // bending the peak itself. Does nothing to sound that fits.
        const float peak = fmaxf(fabsf(l), fabsf(rr));
        duck += (1 - duck) * r->release;
        if (peak * duck > 0.999f) duck = 0.999f / peak;
        l *= duck;
        rr *= duck;
        outPeak = fmaxf(outPeak, fmaxf(fabsf(l), fabsf(rr)));
        if (left.data) left.data[i * left.stride] = l;
        if (right.data) right.data[i * right.stride] = rr;
    }
    if (equalize) clean_filters(r);
    if (fabsf(target - g) < 1e-5f) g = target;
    r->current = g;
    r->duck = duck;
    atomic_store_explicit(&r->captured, captured + frames, memory_order_release);
    raise_peak(&r->inPeak, inPeak);
    raise_peak(&r->outPeak, outPeak);
}

OSStatus fr_ioproc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input,
                   const AudioTimeStamp *inputTime, AudioBufferList *output, const AudioTimeStamp *outputTime,
                   void *client) {
    (void)device; (void)now; (void)inputTime; (void)outputTime;
    fr_render(client, input, output);
    return noErr;
}

void *fr_listener_add(AudioObjectID object, AudioObjectPropertyAddress address, dispatch_queue_t queue, void (^handler)(void)) {
    AudioObjectPropertyListenerBlock block = Block_copy(^(UInt32 count, const AudioObjectPropertyAddress *addresses) {
        (void)count; (void)addresses;
        handler();
    });
    if (AudioObjectAddPropertyListenerBlock(object, &address, queue, block) == noErr) return (void *)block;
    Block_release(block);
    return NULL;
}

void fr_listener_remove(AudioObjectID object, AudioObjectPropertyAddress address, dispatch_queue_t queue, void *token) {
    if (!token) return;
    // Fails harmlessly when the object is already gone.
    AudioObjectRemovePropertyListenerBlock(object, &address, queue, (AudioObjectPropertyListenerBlock)token);
    Block_release((AudioObjectPropertyListenerBlock)token);
}

#ifndef RENDER_CORE_H
#define RENDER_CORE_H

#include <CoreAudio/CoreAudio.h>
#include <stdint.h>

/// State shared between the control thread and one realtime IOProc.
typedef struct FRRenderer FRRenderer;

/// `left` and `right` are zero-based output channels.
FRRenderer *_Nullable fr_create(double sampleRate, float targetGain, uint32_t left, uint32_t right);
/// Only call once the IOProc has been destroyed.
void fr_destroy(FRRenderer *_Nullable r);

void fr_set_gain(FRRenderer *_Nonnull r, float gain);

/// Equalizer bands, from low to high: a shelf, three bells and a shelf.
#define FR_BANDS 5
/// Boost or cut of one band in dB, within ±12. A band this sample rate cannot hold does nothing.
void fr_set_band(FRRenderer *_Nonnull r, uint32_t band, float decibels);

/// Restart the fade-in from silence, with the equalizer already in place. Only call while IO is stopped.
void fr_reset_fade(FRRenderer *_Nonnull r);

/// Highest sample magnitude since the last call; reading clears it.
float fr_take_input_peak(FRRenderer *_Nonnull r);
float fr_take_output_peak(FRRenderer *_Nonnull r);
uint64_t fr_cycle_count(FRRenderer *_Nonnull r);

/// Copies the latest `count` captured samples, mixed to mono, oldest first; at most 8192. Returns how many samples have
/// been captured in all, so the caller can tell whether anything new arrived.
uint64_t fr_copy_recent(FRRenderer *_Nonnull r, float *_Nonnull samples, uint32_t count);

/// Mixes the last input buffer (the tap) into the left and right output channels.
void fr_render(FRRenderer *_Nonnull r, const AudioBufferList *_Nullable input, AudioBufferList *_Nullable output);

/// AudioDeviceIOProc; client data is an FRRenderer.
OSStatus fr_ioproc(AudioObjectID device, const AudioTimeStamp *_Nonnull now,
                   const AudioBufferList *_Nonnull input, const AudioTimeStamp *_Nonnull inputTime,
                   AudioBufferList *_Nonnull output, const AudioTimeStamp *_Nonnull outputTime,
                   void *_Nullable client);

/// Adds a property listener and returns a token for removing it. Swift makes a new block each time it passes a closure
/// to C, so Core Audio would never recognise the one to remove; here the same block is used for both.
void *_Nullable fr_listener_add(AudioObjectID object, AudioObjectPropertyAddress address, dispatch_queue_t _Nonnull queue,
                                void (^_Nonnull handler)(void));
void fr_listener_remove(AudioObjectID object, AudioObjectPropertyAddress address, dispatch_queue_t _Nonnull queue,
                        void *_Nullable token);

#endif

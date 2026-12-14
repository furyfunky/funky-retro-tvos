#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Low-latency CoreAudio RemoteIO output backed by a lock-free SPSC ring buffer
/// with linear resampling from any libretro core sample rate to 48 kHz stereo.
@interface RetroAudioEngine : NSObject

@property (nonatomic, assign) BOOL muted;
@property (nonatomic, assign) double sourceSampleRate;
@property (nonatomic, assign) double playbackRateMultiplier; // 1.0 normal, 2.0 fast-forward

- (instancetype)initWithSourceSampleRate:(double)sampleRate;
- (BOOL)start;
- (void)stop;
- (void)clearBuffer;

/// Push interleaved stereo int16 PCM frames from the emulation thread.
- (void)enqueueSamples:(const int16_t *)samples frameCount:(size_t)frameCount;

/// Current fill ratio [0.0, 1.0] for pacing / dynamic rate control.
- (double)bufferFillRatio;

@end

NS_ASSUME_NONNULL_END

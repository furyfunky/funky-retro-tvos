#import "RetroAudioEngine.h"
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <atomic>
#import <cmath>
#import <cstring>

static constexpr double kOutputSampleRate = 48000.0;
// Power-of-two stereo frame capacity (~170 ms at 48 kHz, plenty for 60Hz jitter)
static constexpr size_t kRingCapacityFrames = 8192;
static constexpr size_t kRingMask = kRingCapacityFrames - 1;

@implementation RetroAudioEngine {
    AudioComponentInstance _audioUnit;
    BOOL _started;

    // Interleaved stereo int16 ring buffer (L, R per frame)
    int16_t _ring[kRingCapacityFrames * 2];
    std::atomic<size_t> _readIdx;
    std::atomic<size_t> _writeIdx;
    std::atomic<bool> _mutedAtomic;
    std::atomic<double> _sourceRateAtomic;
    std::atomic<double> _rateMultAtomic;

    // Resampler fractional phase in source frames
    double _resamplePos;
    int16_t _lastL;
    int16_t _lastR;
}

- (instancetype)initWithSourceSampleRate:(double)sampleRate {
    self = [super init];
    if (self) {
        double sr = (sampleRate >= 8000.0 && sampleRate <= 192000.0) ? sampleRate : 44100.0;
        _sourceSampleRate = sr;
        _playbackRateMultiplier = 1.0;
        _sourceRateAtomic.store(sr, std::memory_order_relaxed);
        _rateMultAtomic.store(1.0, std::memory_order_relaxed);
        _mutedAtomic.store(false, std::memory_order_relaxed);
        _readIdx.store(0, std::memory_order_relaxed);
        _writeIdx.store(0, std::memory_order_relaxed);
        _resamplePos = 0.0;
        _lastL = 0;
        _lastR = 0;
        memset(_ring, 0, sizeof(_ring));
    }
    return self;
}

- (void)dealloc {
    [self stop];
}

- (void)setMuted:(BOOL)muted {
    _muted = muted;
    _mutedAtomic.store(muted ? true : false, std::memory_order_relaxed);
}

- (void)setSourceSampleRate:(double)sourceSampleRate {
    double sr = (sourceSampleRate >= 8000.0 && sourceSampleRate <= 192000.0) ? sourceSampleRate : 44100.0;
    _sourceSampleRate = sr;
    _sourceRateAtomic.store(sr, std::memory_order_relaxed);
}

- (void)setPlaybackRateMultiplier:(double)playbackRateMultiplier {
    double m = fmax(0.5, fmin(4.0, playbackRateMultiplier));
    _playbackRateMultiplier = m;
    _rateMultAtomic.store(m, std::memory_order_relaxed);
}

- (void)clearBuffer {
    size_t w = _writeIdx.load(std::memory_order_acquire);
    _readIdx.store(w, std::memory_order_release);
    _lastL = 0;
    _lastR = 0;
    _resamplePos = 0.0;
}

- (double)bufferFillRatio {
    size_t w = _writeIdx.load(std::memory_order_acquire);
    size_t r = _readIdx.load(std::memory_order_acquire);
    size_t avail = w - r;
    if (avail > kRingCapacityFrames) avail = kRingCapacityFrames;
    return (double)avail / (double)kRingCapacityFrames;
}

- (void)enqueueSamples:(const int16_t *)samples frameCount:(size_t)frameCount {
    if (!samples || frameCount == 0) return;

    double srcRate = _sourceRateAtomic.load(std::memory_order_relaxed);
    double mult = _rateMultAtomic.load(std::memory_order_relaxed);
    // Subtle dynamic rate control (±0.4%) around 45% fill to prevent drift/crackles
    size_t w = _writeIdx.load(std::memory_order_relaxed);
    size_t r = _readIdx.load(std::memory_order_acquire);
    size_t used = w - r;
    double fill = (double)used / (double)kRingCapacityFrames;
    double drc = 1.0 + (fill - 0.35) * 0.012;
    if (drc < 0.994) drc = 0.994;
    if (drc > 1.006) drc = 1.006;

    double step = (srcRate * mult * drc) / kOutputSampleRate;
    if (step <= 0.05) step = 1.0;

    double pos = _resamplePos;
    size_t freeSpace = (used < kRingCapacityFrames) ? (kRingCapacityFrames - 1 - used) : 0;
    if (freeSpace == 0) {
        // Buffer full (e.g., fast-forward): advance phase cleanly and drop oldest excess
        _resamplePos = 0.0;
        _lastL = samples[(frameCount - 1) * 2];
        _lastR = samples[(frameCount - 1) * 2 + 1];
        return;
    }

    size_t written = 0;
    while (pos < (double)frameCount && written < freeSpace) {
        int64_t idx0 = (int64_t)floor(pos);
        double frac = pos - (double)idx0;
        int16_t l0 = (idx0 < 0) ? _lastL : samples[idx0 * 2];
        int16_t r0 = (idx0 < 0) ? _lastR : samples[idx0 * 2 + 1];
        size_t idx1 = (idx0 + 1 < (int64_t)frameCount) ? (size_t)(idx0 + 1) : (frameCount - 1);
        int16_t l1 = samples[idx1 * 2];
        int16_t r1 = samples[idx1 * 2 + 1];

        int16_t outL = (int16_t)(l0 + (double)(l1 - l0) * frac);
        int16_t outR = (int16_t)(r0 + (double)(r1 - r0) * frac);

        size_t slot = (w & kRingMask) * 2;
        _ring[slot] = outL;
        _ring[slot + 1] = outR;
        w++;
        written++;
        pos += step;
    }

    _writeIdx.store(w, std::memory_order_release);
    _lastL = samples[(frameCount - 1) * 2];
    _lastR = samples[(frameCount - 1) * 2 + 1];
    _resamplePos = pos - (double)frameCount;
    if (_resamplePos < -1.0 || _resamplePos > 2.0) {
        _resamplePos = 0.0;
    }
}

static OSStatus RetroAudioRenderCallback(
    void *inRefCon,
    AudioUnitRenderActionFlags *ioActionFlags,
    const AudioTimeStamp *inTimeStamp,
    UInt32 inBusNumber,
    UInt32 inNumberFrames,
    AudioBufferList *ioData
) {
    (void)ioActionFlags;
    (void)inTimeStamp;
    (void)inBusNumber;

    RetroAudioEngine *engine = (__bridge RetroAudioEngine *)inRefCon;
    if (!ioData || ioData->mNumberBuffers == 0 || !ioData->mBuffers[0].mData) {
        return noErr;
    }
    int16_t *out = (int16_t *)ioData->mBuffers[0].mData;
    size_t frames = (size_t)inNumberFrames;

    if (!engine || engine->_mutedAtomic.load(std::memory_order_relaxed)) {
        memset(out, 0, frames * 2 * sizeof(int16_t));
        return noErr;
    }

    size_t r = engine->_readIdx.load(std::memory_order_relaxed);
    size_t w = engine->_writeIdx.load(std::memory_order_acquire);
    size_t avail = w - r;
    size_t toRead = (avail < frames) ? avail : frames;

    for (size_t i = 0; i < toRead; i++) {
        size_t slot = ((r + i) & kRingMask) * 2;
        out[i * 2] = engine->_ring[slot];
        out[i * 2 + 1] = engine->_ring[slot + 1];
    }
    engine->_readIdx.store(r + toRead, std::memory_order_release);

    if (toRead < frames) {
        // Gentle fade-to-zero on brief underrun to avoid hard click
        int16_t fadeL = (toRead > 0) ? out[(toRead - 1) * 2] : 0;
        int16_t fadeR = (toRead > 0) ? out[(toRead - 1) * 2 + 1] : 0;
        size_t rem = frames - toRead;
        for (size_t i = 0; i < rem; i++) {
            float decay = (i < 16) ? (1.0f - (float)(i + 1) / 16.0f) : 0.0f;
            out[(toRead + i) * 2] = (int16_t)(fadeL * decay);
            out[(toRead + i) * 2 + 1] = (int16_t)(fadeR * decay);
        }
    }

    return noErr;
}

- (BOOL)start {
    if (_started) return YES;

    NSError *err = nil;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    [session setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault options:0 error:&err];
    [session setPreferredSampleRate:kOutputSampleRate error:nil];
    [session setPreferredIOBufferDuration:0.008 error:nil];
    [session setActive:YES error:&err];

    AudioComponentDescription desc = {};
    desc.componentType = kAudioUnitType_Output;
    desc.componentSubType = kAudioUnitSubType_RemoteIO;
    desc.componentManufacturer = kAudioUnitManufacturer_Apple;

    AudioComponent comp = AudioComponentFindNext(NULL, &desc);
    if (!comp) return NO;

    if (AudioComponentInstanceNew(comp, &_audioUnit) != noErr || !_audioUnit) {
        return NO;
    }

    AudioStreamBasicDescription asbd = {};
    asbd.mSampleRate = kOutputSampleRate;
    asbd.mFormatID = kAudioFormatLinearPCM;
    asbd.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
    asbd.mFramesPerPacket = 1;
    asbd.mChannelsPerFrame = 2;
    asbd.mBitsPerChannel = 16;
    asbd.mBytesPerPacket = 4;
    asbd.mBytesPerFrame = 4;

    AudioUnitSetProperty(_audioUnit,
                         kAudioUnitProperty_StreamFormat,
                         kAudioUnitScope_Input,
                         0,
                         &asbd,
                         sizeof(asbd));

    AURenderCallbackStruct cb = {};
    cb.inputProc = RetroAudioRenderCallback;
    cb.inputProcRefCon = (__bridge void *)self;
    AudioUnitSetProperty(_audioUnit,
                         kAudioUnitProperty_SetRenderCallback,
                         kAudioUnitScope_Input,
                         0,
                         &cb,
                         sizeof(cb));

    if (AudioUnitInitialize(_audioUnit) != noErr) {
        AudioComponentInstanceDispose(_audioUnit);
        _audioUnit = NULL;
        return NO;
    }

    if (AudioOutputUnitStart(_audioUnit) != noErr) {
        AudioUnitUninitialize(_audioUnit);
        AudioComponentInstanceDispose(_audioUnit);
        _audioUnit = NULL;
        return NO;
    }

    _started = YES;
    return YES;
}

- (void)stop {
    if (!_started && !_audioUnit) return;
    _started = NO;
    if (_audioUnit) {
        AudioOutputUnitStop(_audioUnit);
        AudioUnitUninitialize(_audioUnit);
        AudioComponentInstanceDispose(_audioUnit);
        _audioUnit = NULL;
    }
    [self clearBuffer];
}

@end

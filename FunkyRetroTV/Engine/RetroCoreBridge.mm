#import "RetroCoreBridge.h"
#import "RetroAudioEngine.h"
#import "RetroGLESView.h"
#include "libretro.h"

#import <dlfcn.h>
#import <mach/mach_time.h>
#import <os/log.h>
#import <os/lock.h>
#import <atomic>
#import <cmath>
#import <cstdarg>
#import <cstring>
#import <deque>
#import <functional>
#import <mutex>
#import <string>
#import <unordered_map>
#import <vector>

// MARK: - Libretro function pointer table

typedef void (*fn_retro_init)(void);
typedef void (*fn_retro_deinit)(void);
typedef unsigned (*fn_retro_api_version)(void);
typedef void (*fn_retro_get_system_info)(struct retro_system_info *);
typedef void (*fn_retro_get_system_av_info)(struct retro_system_av_info *);
typedef void (*fn_retro_set_environment)(retro_environment_t);
typedef void (*fn_retro_set_video_refresh)(retro_video_refresh_t);
typedef void (*fn_retro_set_audio_sample)(retro_audio_sample_t);
typedef void (*fn_retro_set_audio_sample_batch)(retro_audio_sample_batch_t);
typedef void (*fn_retro_set_input_poll)(retro_input_poll_t);
typedef void (*fn_retro_set_input_state)(retro_input_state_t);
typedef void (*fn_retro_set_controller_port_device)(unsigned, unsigned);
typedef void (*fn_retro_reset)(void);
typedef void (*fn_retro_run)(void);
typedef size_t (*fn_retro_serialize_size)(void);
typedef bool (*fn_retro_serialize)(void *, size_t);
typedef bool (*fn_retro_unserialize)(const void *, size_t);
typedef void (*fn_retro_cheat_reset)(void);
typedef void (*fn_retro_cheat_set)(unsigned, bool, const char *);
typedef bool (*fn_retro_load_game)(const struct retro_game_info *);
typedef void (*fn_retro_unload_game)(void);
typedef void *(*fn_retro_get_memory_data)(unsigned);
typedef size_t (*fn_retro_get_memory_size)(unsigned);

struct CoreSymbols {
    void *handle = nullptr;
    fn_retro_init retro_init = nullptr;
    fn_retro_deinit retro_deinit = nullptr;
    fn_retro_api_version retro_api_version = nullptr;
    fn_retro_get_system_info retro_get_system_info = nullptr;
    fn_retro_get_system_av_info retro_get_system_av_info = nullptr;
    fn_retro_set_environment retro_set_environment = nullptr;
    fn_retro_set_video_refresh retro_set_video_refresh = nullptr;
    fn_retro_set_audio_sample retro_set_audio_sample = nullptr;
    fn_retro_set_audio_sample_batch retro_set_audio_sample_batch = nullptr;
    fn_retro_set_input_poll retro_set_input_poll = nullptr;
    fn_retro_set_input_state retro_set_input_state = nullptr;
    fn_retro_set_controller_port_device retro_set_controller_port_device = nullptr;
    fn_retro_reset retro_reset = nullptr;
    fn_retro_run retro_run = nullptr;
    fn_retro_serialize_size retro_serialize_size = nullptr;
    fn_retro_serialize retro_serialize = nullptr;
    fn_retro_unserialize retro_unserialize = nullptr;
    fn_retro_cheat_reset retro_cheat_reset = nullptr;
    fn_retro_cheat_set retro_cheat_set = nullptr;
    fn_retro_load_game retro_load_game = nullptr;
    fn_retro_unload_game retro_unload_game = nullptr;
    fn_retro_get_memory_data retro_get_memory_data = nullptr;
    fn_retro_get_memory_size retro_get_memory_size = nullptr;
};

struct InputState {
    uint16_t joypad[4] = {0, 0, 0, 0};
    uint16_t latched[4] = {0, 0, 0, 0};
    int16_t analog[4][2][2] = {{{0}}}; // [port][0=L,1=R][0=X,1=Y]
    int16_t pointerX = 0;
    int16_t pointerY = 0;
    bool pointerPressed = false;
};

struct CoreCommand {
    std::function<void()> work;
    dispatch_semaphore_t done;
};

static RetroCoreBridge * __unsafe_unretained gActiveBridge = nil;
static os_log_t gRetroLog = nil;

static uint64_t NowNanoseconds(void) {
    static mach_timebase_info_data_t tb = {0, 0};
    if (tb.denom == 0) mach_timebase_info(&tb);
    return (mach_absolute_time() * tb.numer) / tb.denom;
}

static void RetroCoreLogCallback(enum retro_log_level level, const char *fmt, ...) {
    if (!gRetroLog) gRetroLog = os_log_create("com.funkyretro.tvos", "libretro");
    char buf[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    size_t len = strlen(buf);
    while (len > 0 && (buf[len - 1] == '\n' || buf[len - 1] == '\r')) buf[--len] = '\0';
    if (level >= RETRO_LOG_ERROR) {
        os_log_error(gRetroLog, "%{public}s", buf);
    } else if (level == RETRO_LOG_WARN) {
        os_log_info(gRetroLog, "[WARN] %{public}s", buf);
    } else if (level == RETRO_LOG_INFO) {
        os_log_debug(gRetroLog, "%{public}s", buf);
    }
}

@interface RetroCoreBridge ()
- (bool)handleEnvironment:(unsigned)cmd data:(void *)data;
- (void)handleVideoRefresh:(const void *)data width:(unsigned)width height:(unsigned)height pitch:(size_t)pitch;
- (void)handleAudioSampleLeft:(int16_t)left right:(int16_t)right;
- (size_t)handleAudioBatch:(const int16_t *)data frames:(size_t)frames;
- (void)handleInputPoll;
- (int16_t)handleInputStatePort:(unsigned)port device:(unsigned)device index:(unsigned)index id:(unsigned)btnId;
- (bool)handleRumblePort:(unsigned)port effect:(enum retro_rumble_effect)effect strength:(uint16_t)strength;
- (uintptr_t)handleGetCurrentFramebuffer;
@end

// MARK: - C Trampolines

static bool TrampolineEnvironment(unsigned cmd, void *data) {
    RetroCoreBridge *b = gActiveBridge;
    return b ? [b handleEnvironment:cmd data:data] : false;
}

static void TrampolineVideoRefresh(const void *data, unsigned width, unsigned height, size_t pitch) {
    RetroCoreBridge *b = gActiveBridge;
    if (b) [b handleVideoRefresh:data width:width height:height pitch:pitch];
}

static void TrampolineAudioSample(int16_t left, int16_t right) {
    RetroCoreBridge *b = gActiveBridge;
    if (b) [b handleAudioSampleLeft:left right:right];
}

static size_t TrampolineAudioBatch(const int16_t *data, size_t frames) {
    RetroCoreBridge *b = gActiveBridge;
    return b ? [b handleAudioBatch:data frames:frames] : frames;
}

static void TrampolineInputPoll(void) {
    RetroCoreBridge *b = gActiveBridge;
    if (b) [b handleInputPoll];
}

static int16_t TrampolineInputState(unsigned port, unsigned device, unsigned index, unsigned btnId) {
    RetroCoreBridge *b = gActiveBridge;
    return b ? [b handleInputStatePort:port device:device index:index id:btnId] : 0;
}

static bool TrampolineSetRumble(unsigned port, enum retro_rumble_effect effect, uint16_t strength) {
    RetroCoreBridge *b = gActiveBridge;
    return b ? [b handleRumblePort:port effect:effect strength:strength] : false;
}

static uintptr_t TrampolineGetCurrentFramebuffer(void) {
    RetroCoreBridge *b = gActiveBridge;
    return b ? [b handleGetCurrentFramebuffer] : 0;
}

static retro_proc_address_t TrampolineGetProcAddress(const char *sym) {
    if (!sym) return nullptr;
    return (retro_proc_address_t)dlsym(RTLD_DEFAULT, sym);
}

// MARK: - Implementation

@implementation RetroCoreBridge {
    CoreSymbols _sym;
    NSThread *_emuThread;
    RetroAudioEngine *_audio;
    RetroGLESView *_glesView;

    // Config strings (owned across core lifetime so const char* stays valid)
    std::string _corePath;
    std::string _gamePath;
    std::string _systemDir;
    std::string _savesDir;
    std::unordered_map<std::string, std::string> _options;
    std::unordered_map<std::string, std::string> _explicitOptions;
    NSData *_initialSRAM;

    // Core state
    struct retro_system_info _sysInfo;
    struct retro_system_av_info _avInfo;
    enum retro_pixel_format _pixelFormat;
    uint32_t _rotation;
    BOOL _gameLoaded;
    BOOL _coreInitialized;
    BOOL _bootedNotified;
    BOOL _variablesDirty;

    // HW render
    BOOL _usesHWRender;
    struct retro_hw_render_callback _hwRender;

    // Disk control
    BOOL _hasDiskExt;
    BOOL _hasDiskLegacy;
    struct retro_disk_control_ext_callback _diskExt;
    struct retro_disk_control_callback _diskLegacy;

    // Video conversion buffer (BGRA8888) for software cores + screenshots
    std::vector<uint8_t> _bgraBuffer;
    uint32_t _lastVideoWidth;
    uint32_t _lastVideoHeight;
    std::mutex _frameBufferMutex;

    // Audio single-sample batcher
    int16_t _singleAudioBuf[256];
    size_t _singleAudioCount;

    // Rumble tracking
    uint16_t _rumbleStrong[4];
    uint16_t _rumbleWeak[4];

    // Thread synchronization & lifecycle
    std::atomic<bool> _running;
    std::atomic<bool> _stopRequested;
    std::atomic<bool> _paused;
    std::atomic<double> _fastForward;
    std::atomic<double> _fpsAtomic;
    dispatch_semaphore_t _stoppedSem;

    // Input lock + state
    os_unfair_lock _inputLock;
    InputState _liveInput;
    InputState _polledInput;

    // Command queue for emulation thread
    std::mutex _cmdMutex;
    std::deque<CoreCommand> _cmdQueue;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _pixelFormat = RETRO_PIXEL_FORMAT_0RGB1555;
        _rotation = 0;
        _running.store(false);
        _stopRequested.store(false);
        _paused.store(false);
        _fastForward.store(1.0);
        _fpsAtomic.store(0.0);
        _inputLock = OS_UNFAIR_LOCK_INIT;
        memset(&_sysInfo, 0, sizeof(_sysInfo));
        memset(&_avInfo, 0, sizeof(_avInfo));
        memset(&_hwRender, 0, sizeof(_hwRender));
        memset(&_diskExt, 0, sizeof(_diskExt));
        memset(&_diskLegacy, 0, sizeof(_diskLegacy));
        memset(_rumbleStrong, 0, sizeof(_rumbleStrong));
        memset(_rumbleWeak, 0, sizeof(_rumbleWeak));
    }
    return self;
}

- (void)dealloc {
    [self stopSync];
}

- (BOOL)isRunning { return _running.load(std::memory_order_acquire); }
- (BOOL)isPaused { return _paused.load(std::memory_order_acquire); }
- (BOOL)usesHWRender { return _usesHWRender; }
- (double)currentFPS { return _fpsAtomic.load(std::memory_order_relaxed); }

- (double)fastForwardMultiplier {
    return _fastForward.load(std::memory_order_relaxed);
}

- (void)setFastForwardMultiplier:(double)fastForwardMultiplier {
    double m = fmax(1.0, fmin(4.0, fastForwardMultiplier));
    _fastForward.store(m, std::memory_order_relaxed);
    _audio.playbackRateMultiplier = m;
}

- (BOOL)audioMuted {
    return _audio.muted;
}

- (void)setAudioMuted:(BOOL)audioMuted {
    _audio.muted = audioMuted;
}

- (void)setPaused:(BOOL)paused {
    _paused.store(paused ? true : false, std::memory_order_release);
    if (paused) {
        _audio.muted = YES;
        [_audio clearBuffer];
    } else {
        _audio.muted = NO;
    }
}

// MARK: - Start & Stop

- (void)startWithCorePath:(NSString *)corePath
                 gamePath:(NSString *)gamePath
          systemDirectory:(NSString *)systemDirectory
           savesDirectory:(NSString *)savesDirectory
                  options:(NSDictionary<NSString *, NSString *> *)options
              initialSRAM:(nullable NSData *)initialSRAM
                 glesView:(nullable RetroGLESView *)glesView {
    [self stopSync];

    _corePath = corePath.UTF8String ?: "";
    _gamePath = gamePath.UTF8String ?: "";
    _systemDir = systemDirectory.UTF8String ?: "";
    _savesDir = savesDirectory.UTF8String ?: "";
    _initialSRAM = [initialSRAM copy];
    _glesView = glesView;

    _options.clear();
    _explicitOptions.clear();
    for (NSString *k in options) {
        NSString *v = options[k];
        if (k.UTF8String && v.UTF8String) {
            _options[k.UTF8String] = v.UTF8String;
            _explicitOptions[k.UTF8String] = v.UTF8String;
        }
    }

    _pixelFormat = RETRO_PIXEL_FORMAT_0RGB1555;
    _rotation = 0;
    _gameLoaded = NO;
    _coreInitialized = NO;
    _bootedNotified = NO;
    _usesHWRender = NO;
    _hasDiskExt = NO;
    _hasDiskLegacy = NO;
    _lastVideoWidth = 0;
    _lastVideoHeight = 0;
    _singleAudioCount = 0;
    _stopRequested.store(false, std::memory_order_release);
    _paused.store(false, std::memory_order_release);
    _running.store(true, std::memory_order_release);
    _stoppedSem = dispatch_semaphore_create(0);

    _emuThread = [[NSThread alloc] initWithTarget:self selector:@selector(emulationThreadMain) object:nil];
    _emuThread.name = @"FunkyRetro.Emulation";
    _emuThread.qualityOfService = NSQualityOfServiceUserInteractive;
    // Many cores (snes9x, fbneo, mame2003_plus, ppsspp) need > 512 KB stack
    _emuThread.stackSize = 4 * 1024 * 1024;
    [_emuThread start];
}

- (void)stopSync {
    if (!_running.load(std::memory_order_acquire) && !_emuThread) {
        return;
    }
    _stopRequested.store(true, std::memory_order_release);
    _paused.store(false, std::memory_order_release);

    if (_stoppedSem && ![NSThread.currentThread isEqual:_emuThread]) {
        dispatch_semaphore_wait(_stoppedSem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8.0 * NSEC_PER_SEC)));
    }
    _emuThread = nil;
    _stoppedSem = nil;
    _running.store(false, std::memory_order_release);
}

// MARK: - Emulation Thread Main

- (void)failWithMessage:(NSString *)msg {
    id<RetroCoreDelegate> del = self.delegate;
    dispatch_async(dispatch_get_main_queue(), ^{
        [del retroCoreDidFailWithMessage:msg];
    });
}

- (BOOL)loadSymbols {
    void *h = dlopen(_corePath.c_str(), RTLD_NOW | RTLD_LOCAL);
    if (!h) {
        const char *err = dlerror();
        [self failWithMessage:[NSString stringWithFormat:@"Không nạp được core (%s)", err ? err : "unknown"]];
        return NO;
    }

    _sym = CoreSymbols{};
    _sym.handle = h;
    #define LOAD_SYM(name) _sym.name = (fn_##name)dlsym(h, #name)
    LOAD_SYM(retro_init);
    LOAD_SYM(retro_deinit);
    LOAD_SYM(retro_api_version);
    LOAD_SYM(retro_get_system_info);
    LOAD_SYM(retro_get_system_av_info);
    LOAD_SYM(retro_set_environment);
    LOAD_SYM(retro_set_video_refresh);
    LOAD_SYM(retro_set_audio_sample);
    LOAD_SYM(retro_set_audio_sample_batch);
    LOAD_SYM(retro_set_input_poll);
    LOAD_SYM(retro_set_input_state);
    LOAD_SYM(retro_set_controller_port_device);
    LOAD_SYM(retro_reset);
    LOAD_SYM(retro_run);
    LOAD_SYM(retro_serialize_size);
    LOAD_SYM(retro_serialize);
    LOAD_SYM(retro_unserialize);
    LOAD_SYM(retro_cheat_reset);
    LOAD_SYM(retro_cheat_set);
    LOAD_SYM(retro_load_game);
    LOAD_SYM(retro_unload_game);
    LOAD_SYM(retro_get_memory_data);
    LOAD_SYM(retro_get_memory_size);
    #undef LOAD_SYM

    if (!_sym.retro_init || !_sym.retro_deinit || !_sym.retro_run || !_sym.retro_load_game || !_sym.retro_set_environment) {
        dlclose(h);
        _sym.handle = nullptr;
        [self failWithMessage:@"Core libretro thiếu hàm giao tiếp bắt buộc."];
        return NO;
    }
    return YES;
}

- (void)emulationThreadMain {
    @autoreleasepool {
        gActiveBridge = self;

        if (![self loadSymbols]) {
            [self cleanupCore];
            return;
        }

        _sym.retro_set_environment(TrampolineEnvironment);
        _sym.retro_set_video_refresh(TrampolineVideoRefresh);
        _sym.retro_set_audio_sample(TrampolineAudioSample);
        _sym.retro_set_audio_sample_batch(TrampolineAudioBatch);
        _sym.retro_set_input_poll(TrampolineInputPoll);
        _sym.retro_set_input_state(TrampolineInputState);

        _sym.retro_init();
        _coreInitialized = YES;

        memset(&_sysInfo, 0, sizeof(_sysInfo));
        if (_sym.retro_get_system_info) {
            _sym.retro_get_system_info(&_sysInfo);
        }

        struct retro_game_info gameInfo = {};
        gameInfo.path = _gamePath.c_str();
        NSData *romData = nil;
        if (!_sysInfo.need_fullpath) {
            NSString *pathStr = [NSString stringWithUTF8String:_gamePath.c_str()];
            romData = [NSData dataWithContentsOfFile:pathStr options:NSDataReadingMappedIfSafe error:nil];
            if (!romData) {
                [self failWithMessage:@"Không đọc được file ROM từ bộ đệm."];
                [self cleanupCore];
                return;
            }
            gameInfo.data = romData.bytes;
            gameInfo.size = romData.length;
        }

        bool loaded = _sym.retro_load_game(&gameInfo);
        romData = nil;
        if (!loaded) {
            [self failWithMessage:@"Trình giả lập không mở được file ROM này."];
            [self cleanupCore];
            return;
        }
        _gameLoaded = YES;

        memset(&_avInfo, 0, sizeof(_avInfo));
        if (_sym.retro_get_system_av_info) {
            _sym.retro_get_system_av_info(&_avInfo);
        }
        double targetFPS = (_avInfo.timing.fps >= 20.0 && _avInfo.timing.fps <= 120.0) ? _avInfo.timing.fps : 60.0;
        double sampleRate = (_avInfo.timing.sample_rate >= 8000.0 && _avInfo.timing.sample_rate <= 192000.0) ? _avInfo.timing.sample_rate : 44100.0;

        // Plug RetroPad into all 4 ports right after loading (fceumm & others require this!)
        if (_sym.retro_set_controller_port_device) {
            for (unsigned p = 0; p < 4; p++) {
                _sym.retro_set_controller_port_device(p, RETRO_DEVICE_JOYPAD);
            }
        }

        // Load initial SRAM from NAS if sizes match (never corrupt mismatched SRAM!)
        if (_initialSRAM && _initialSRAM.length > 0 && _sym.retro_get_memory_data && _sym.retro_get_memory_size) {
            void *sramPtr = _sym.retro_get_memory_data(RETRO_MEMORY_SAVE_RAM);
            size_t sramSize = _sym.retro_get_memory_size(RETRO_MEMORY_SAVE_RAM);
            if (sramPtr && sramSize > 0 && _initialSRAM.length == sramSize) {
                memcpy(sramPtr, _initialSRAM.bytes, sramSize);
            }
        }
        _initialSRAM = nil;

        // Initialize OpenGL ES 3.0 HW render context if requested by core (N64, PSP)
        if (_usesHWRender) {
            if (!_glesView || ![_glesView setupContextWithDepth:_hwRender.depth
                                                        stencil:_hwRender.stencil
                                               bottomLeftOrigin:_hwRender.bottom_left_origin
                                                       maxWidth:_avInfo.geometry.max_width
                                                      maxHeight:_avInfo.geometry.max_height]) {
                [self failWithMessage:@"Không khởi tạo được ngữ cảnh OpenGL ES 3.0 cho hệ máy 3D này."];
                [self cleanupCore];
                return;
            }
            if (_hwRender.context_reset) {
                _hwRender.context_reset();
            }
        }

        // Start low-latency CoreAudio output
        _audio = [[RetroAudioEngine alloc] initWithSourceSampleRate:sampleRate];
        [_audio start];

        // Main paced emulation loop
        uint64_t nextFrameNs = NowNanoseconds();
        uint64_t fpsWindowStart = nextFrameNs;
        uint64_t fpsFrameCount = 0;

        while (!_stopRequested.load(std::memory_order_acquire)) {
            [self drainCommands];

            if (_paused.load(std::memory_order_acquire)) {
                [NSThread sleepForTimeInterval:0.012];
                nextFrameNs = NowNanoseconds();
                fpsWindowStart = nextFrameNs;
                fpsFrameCount = 0;
                continue;
            }

            if (_usesHWRender && _glesView) {
                [_glesView makeCurrent];
            }

            _sym.retro_run();

            // Flush any leftover single-sample audio frames
            if (_singleAudioCount > 0) {
                [_audio enqueueSamples:_singleAudioBuf frameCount:_singleAudioCount];
                _singleAudioCount = 0;
            }

            // Clear one-shot latched presses after core polled them
            os_unfair_lock_lock(&_inputLock);
            for (int p = 0; p < 4; p++) _liveInput.latched[p] = 0;
            os_unfair_lock_unlock(&_inputLock);

            // Notify delegate on first rendered frame
            if (!_bootedNotified) {
                _bootedNotified = YES;
                BOOL hw = _usesHWRender;
                id<RetroCoreDelegate> del = self.delegate;
                dispatch_async(dispatch_get_main_queue(), ^{
                    [del retroCoreDidBoot:hw];
                });
            }

            fpsFrameCount++;
            uint64_t now = NowNanoseconds();
            uint64_t elapsed = now - fpsWindowStart;
            if (elapsed >= 1000000000ULL) {
                _fpsAtomic.store((double)fpsFrameCount * 1e9 / (double)elapsed, std::memory_order_relaxed);
                fpsWindowStart = now;
                fpsFrameCount = 0;
            }

            double mult = _fastForward.load(std::memory_order_relaxed);
            double curFps = (_avInfo.timing.fps >= 20.0 && _avInfo.timing.fps <= 120.0) ? _avInfo.timing.fps : targetFPS;
            uint64_t frameDurNs = (uint64_t)(1e9 / (curFps * mult));
            nextFrameNs += frameDurNs;

            if (now < nextFrameNs) {
                uint64_t waitNs = nextFrameNs - now;
                if (waitNs > 1500000ULL) {
                    struct timespec ts;
                    uint64_t sleepNs = waitNs - 600000ULL;
                    ts.tv_sec = (time_t)(sleepNs / 1000000000ULL);
                    ts.tv_nsec = (long)(sleepNs % 1000000000ULL);
                    nanosleep(&ts, nullptr);
                }
                while (NowNanoseconds() < nextFrameNs && !_stopRequested.load(std::memory_order_relaxed)) {
                    // Short sub-ms spin for rock-steady 60 Hz pacing
                }
            } else if (now - nextFrameNs > frameDurNs * 4) {
                // Fell behind (e.g. menu return / heavy frame): resync cleanly
                nextFrameNs = now;
            }
        }

        [self drainCommands];
        [self cleanupCore];
    }
}

- (void)cleanupCore {
    [_audio stop];
    _audio = nil;

    // Stop any active controller rumble
    id<RetroCoreDelegate> del = self.delegate;
    for (uint32_t p = 0; p < 4; p++) {
        if (_rumbleStrong[p] || _rumbleWeak[p]) {
            _rumbleStrong[p] = 0;
            _rumbleWeak[p] = 0;
            [del retroCoreRumbleForPort:p strong:0 weak:0];
        }
    }

    if (_usesHWRender && _glesView) {
        [_glesView makeCurrent];
        if (_hwRender.context_destroy) {
            _hwRender.context_destroy();
        }
    }

    if (_gameLoaded && _sym.retro_unload_game) {
        _sym.retro_unload_game();
        _gameLoaded = NO;
    }
    if (_coreInitialized && _sym.retro_deinit) {
        _sym.retro_deinit();
        _coreInitialized = NO;
    }
    if (_glesView) {
        [_glesView destroyContext];
        _glesView = nil;
    }
    if (_sym.handle) {
        dlclose(_sym.handle);
        _sym.handle = nullptr;
    }

    // Drain any waiting commands so callers never deadlock
    {
        std::lock_guard<std::mutex> lock(_cmdMutex);
        while (!_cmdQueue.empty()) {
            dispatch_semaphore_signal(_cmdQueue.front().done);
            _cmdQueue.pop_front();
        }
    }

    if (gActiveBridge == self) {
        gActiveBridge = nil;
    }
    _running.store(false, std::memory_order_release);
    if (_stoppedSem) {
        dispatch_semaphore_signal(_stoppedSem);
    }
}

// MARK: - Command Queue

- (void)runOnEmuThreadSync:(std::function<void()>)work {
    if (!_running.load(std::memory_order_acquire) || _stopRequested.load(std::memory_order_acquire)) {
        return;
    }
    if ([NSThread.currentThread isEqual:_emuThread]) {
        work();
        return;
    }
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    {
        std::lock_guard<std::mutex> lock(_cmdMutex);
        _cmdQueue.push_back(CoreCommand{std::move(work), sem});
    }
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10.0 * NSEC_PER_SEC)));
}

- (void)drainCommands {
    std::deque<CoreCommand> pending;
    {
        std::lock_guard<std::mutex> lock(_cmdMutex);
        pending.swap(_cmdQueue);
    }
    for (auto &cmd : pending) {
        if (_usesHWRender && _glesView) {
            [_glesView makeCurrent];
        }
        cmd.work();
        dispatch_semaphore_signal(cmd.done);
    }
}

// MARK: - Libretro Callbacks

- (void)registerDefaultOptionKey:(const char *)key value:(const char *)value {
    if (!key || !value) return;
    std::string k(key);
    if (_explicitOptions.find(k) == _explicitOptions.end() && _options.find(k) == _options.end()) {
        _options[k] = value;
    }
}

- (bool)handleEnvironment:(unsigned)cmd data:(void *)data {
    switch (cmd) {
        case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT: {
            if (!data) return false;
            enum retro_pixel_format fmt = *(const enum retro_pixel_format *)data;
            if (fmt == RETRO_PIXEL_FORMAT_0RGB1555 || fmt == RETRO_PIXEL_FORMAT_XRGB8888 || fmt == RETRO_PIXEL_FORMAT_RGB565) {
                _pixelFormat = fmt;
                return true;
            }
            return false;
        }
        case RETRO_ENVIRONMENT_SET_ROTATION: {
            if (!data) return false;
            _rotation = (*(const unsigned *)data) & 3;
            return true;
        }
        case RETRO_ENVIRONMENT_GET_CAN_DUPE: {
            if (data) *(bool *)data = true;
            return true;
        }
        case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY: {
            if (data) *(const char **)data = _systemDir.c_str();
            return true;
        }
        case RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY: {
            if (data) *(const char **)data = _savesDir.c_str();
            return true;
        }
        case RETRO_ENVIRONMENT_GET_CORE_ASSETS_DIRECTORY: {
            if (data) *(const char **)data = _systemDir.c_str();
            return true;
        }
        case RETRO_ENVIRONMENT_GET_LIBRETRO_PATH: {
            if (data) *(const char **)data = _corePath.c_str();
            return true;
        }
        case RETRO_ENVIRONMENT_GET_VARIABLE: {
            if (!data) return false;
            struct retro_variable *var = (struct retro_variable *)data;
            if (!var->key) return false;
            auto it = _options.find(var->key);
            if (it != _options.end()) {
                var->value = it->second.c_str();
                return true;
            }
            var->value = nullptr;
            return false;
        }
        case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE: {
            if (data) *(bool *)data = _variablesDirty ? true : false;
            _variablesDirty = NO;
            return true;
        }
        case RETRO_ENVIRONMENT_SET_VARIABLES: {
            if (!data) return true;
            const struct retro_variable *vars = (const struct retro_variable *)data;
            while (vars->key && vars->value) {
                const char *semi = strchr(vars->value, ';');
                if (semi) {
                    const char *start = semi + 1;
                    while (*start == ' ') start++;
                    const char *pipe = strchr(start, '|');
                    std::string defVal = pipe ? std::string(start, (size_t)(pipe - start)) : std::string(start);
                    [self registerDefaultOptionKey:vars->key value:defVal.c_str()];
                }
                vars++;
            }
            return true;
        }
        case RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION: {
            if (data) *(unsigned *)data = 2;
            return true;
        }
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS: {
            if (!data) return true;
            const struct retro_core_option_definition *defs = (const struct retro_core_option_definition *)data;
            while (defs->key) {
                const char *defVal = defs->default_value ? defs->default_value : defs->values[0].value;
                [self registerDefaultOptionKey:defs->key value:defVal];
                defs++;
            }
            return true;
        }
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_INTL: {
            if (!data) return true;
            const struct retro_core_options_intl *intl = (const struct retro_core_options_intl *)data;
            if (intl->us) [self handleEnvironment:RETRO_ENVIRONMENT_SET_CORE_OPTIONS data:(void *)intl->us];
            return true;
        }
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2: {
            if (!data) return true;
            const struct retro_core_options_v2 *v2 = (const struct retro_core_options_v2 *)data;
            if (v2->definitions) {
                const struct retro_core_option_v2_definition *defs = v2->definitions;
                while (defs->key) {
                    const char *defVal = defs->default_value ? defs->default_value : defs->values[0].value;
                    [self registerDefaultOptionKey:defs->key value:defVal];
                    defs++;
                }
            }
            return true;
        }
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2_INTL: {
            if (!data) return true;
            const struct retro_core_options_v2_intl *intl = (const struct retro_core_options_v2_intl *)data;
            if (intl->us) [self handleEnvironment:RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2 data:(void *)intl->us];
            return true;
        }
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_DISPLAY:
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_UPDATE_DISPLAY_CALLBACK:
        case RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS:
        case RETRO_ENVIRONMENT_SET_CONTROLLER_INFO:
        case RETRO_ENVIRONMENT_SET_MEMORY_MAPS:
        case RETRO_ENVIRONMENT_SET_SUPPORT_ACHIEVEMENTS:
        case RETRO_ENVIRONMENT_SET_SERIALIZATION_QUIRKS:
        case RETRO_ENVIRONMENT_SET_PERFORMANCE_LEVEL:
        case RETRO_ENVIRONMENT_SET_SUBSYSTEM_INFO:
        case RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME:
            return true;

        case RETRO_ENVIRONMENT_SET_GEOMETRY: {
            if (!data) return false;
            const struct retro_game_geometry *geom = (const struct retro_game_geometry *)data;
            _avInfo.geometry = *geom;
            return true;
        }
        case RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO: {
            if (!data) return false;
            const struct retro_system_av_info *info = (const struct retro_system_av_info *)data;
            _avInfo = *info;
            if (info->timing.sample_rate >= 8000.0 && info->timing.sample_rate <= 192000.0) {
                _audio.sourceSampleRate = info->timing.sample_rate;
            }
            return true;
        }
        case RETRO_ENVIRONMENT_GET_INPUT_BITMASKS: {
            if (data) *(bool *)data = true;
            return true;
        }
        case RETRO_ENVIRONMENT_GET_INPUT_DEVICE_CAPABILITIES: {
            if (data) {
                *(uint64_t *)data = (1ULL << RETRO_DEVICE_JOYPAD)
                                  | (1ULL << RETRO_DEVICE_ANALOG)
                                  | (1ULL << RETRO_DEVICE_POINTER);
            }
            return true;
        }
        case RETRO_ENVIRONMENT_GET_RUMBLE_INTERFACE: {
            if (!data) return false;
            struct retro_rumble_interface *rumble = (struct retro_rumble_interface *)data;
            rumble->set_rumble_state = TrampolineSetRumble;
            return true;
        }
        case RETRO_ENVIRONMENT_SET_DISK_CONTROL_INTERFACE: {
            if (!data) return false;
            _diskLegacy = *(const struct retro_disk_control_callback *)data;
            _hasDiskLegacy = YES;
            return true;
        }
        case RETRO_ENVIRONMENT_SET_DISK_CONTROL_EXT_INTERFACE: {
            if (!data) return false;
            _diskExt = *(const struct retro_disk_control_ext_callback *)data;
            _hasDiskExt = YES;
            return true;
        }
        case RETRO_ENVIRONMENT_SET_HW_RENDER: {
            if (!data) return false;
            struct retro_hw_render_callback *hw = (struct retro_hw_render_callback *)data;
            if (hw->context_type == RETRO_HW_CONTEXT_OPENGLES3 ||
                hw->context_type == RETRO_HW_CONTEXT_OPENGLES2 ||
                hw->context_type == RETRO_HW_CONTEXT_OPENGLES_VERSION) {
                hw->get_current_framebuffer = TrampolineGetCurrentFramebuffer;
                hw->get_proc_address = TrampolineGetProcAddress;
                _hwRender = *hw;
                _usesHWRender = YES;
                return true;
            }
            return false;
        }
        case RETRO_ENVIRONMENT_GET_PREFERRED_HW_RENDER: {
            if (data) *(unsigned *)data = RETRO_HW_CONTEXT_OPENGLES3;
            return true;
        }
        case RETRO_ENVIRONMENT_GET_LOG_INTERFACE: {
            if (!data) return false;
            struct retro_log_callback *cb = (struct retro_log_callback *)data;
            cb->log = RetroCoreLogCallback;
            return true;
        }
        case RETRO_ENVIRONMENT_GET_LANGUAGE: {
            if (data) *(unsigned *)data = RETRO_LANGUAGE_ENGLISH;
            return true;
        }
        case RETRO_ENVIRONMENT_GET_FASTFORWARDING: {
            if (data) *(bool *)data = (_fastForward.load(std::memory_order_relaxed) > 1.05);
            return true;
        }
        case RETRO_ENVIRONMENT_GET_AUDIO_VIDEO_ENABLE: {
            if (data) *(int *)data = 3; // bit 0: video, bit 1: audio
            return true;
        }
        case RETRO_ENVIRONMENT_GET_MESSAGE_INTERFACE_VERSION: {
            if (data) *(unsigned *)data = 0;
            return true;
        }
        case RETRO_ENVIRONMENT_SET_MESSAGE:
        case RETRO_ENVIRONMENT_SET_MESSAGE_EXT:
            return true;
        case RETRO_ENVIRONMENT_SHUTDOWN:
            _stopRequested.store(true, std::memory_order_release);
            return true;
        default:
            return false;
    }
}

- (float)resolvedAspectRatioForWidth:(unsigned)width height:(unsigned)height {
    float ar = _avInfo.geometry.aspect_ratio;
    if (ar <= 0.1f && height > 0) {
        ar = (float)width / (float)height;
    }
    if (_rotation == 1 || _rotation == 3) {
        if (ar > 0.1f) ar = 1.0f / ar;
    }
    return ar;
}

- (void)handleVideoRefresh:(const void *)data width:(unsigned)width height:(unsigned)height pitch:(size_t)pitch {
    if (!data || width == 0 || height == 0) return;

    float ar = [self resolvedAspectRatioForWidth:width height:height];
    if (data == RETRO_HW_FRAME_BUFFER_VALID) {
        [_glesView presentFrameWithWidth:width height:height aspectRatio:ar];
        return;
    }

    size_t needed = (size_t)width * (size_t)height * 4;
    {
        std::lock_guard<std::mutex> lock(_frameBufferMutex);
        if (_bgraBuffer.size() < needed) {
            _bgraBuffer.resize(needed);
        }
        _lastVideoWidth = width;
        _lastVideoHeight = height;

        uint32_t *dst = (uint32_t *)_bgraBuffer.data();
        const uint8_t *srcBytes = (const uint8_t *)data;

        if (_pixelFormat == RETRO_PIXEL_FORMAT_XRGB8888) {
            for (unsigned y = 0; y < height; y++) {
                const uint32_t *src = (const uint32_t *)(srcBytes + y * pitch);
                uint32_t *rowDst = dst + (size_t)y * width;
                for (unsigned x = 0; x < width; x++) {
                    rowDst[x] = src[x] | 0xFF000000U;
                }
            }
        } else if (_pixelFormat == RETRO_PIXEL_FORMAT_RGB565) {
            for (unsigned y = 0; y < height; y++) {
                const uint16_t *src = (const uint16_t *)(srcBytes + y * pitch);
                uint32_t *rowDst = dst + (size_t)y * width;
                for (unsigned x = 0; x < width; x++) {
                    uint16_t p = src[x];
                    uint32_t r = (p >> 11) & 0x1F;
                    uint32_t g = (p >> 5) & 0x3F;
                    uint32_t b = p & 0x1F;
                    r = (r << 3) | (r >> 2);
                    g = (g << 2) | (g >> 4);
                    b = (b << 3) | (b >> 2);
                    rowDst[x] = 0xFF000000U | (r << 16) | (g << 8) | b;
                }
            }
        } else {
            // 0RGB1555
            for (unsigned y = 0; y < height; y++) {
                const uint16_t *src = (const uint16_t *)(srcBytes + y * pitch);
                uint32_t *rowDst = dst + (size_t)y * width;
                for (unsigned x = 0; x < width; x++) {
                    uint16_t p = src[x];
                    uint32_t r = (p >> 10) & 0x1F;
                    uint32_t g = (p >> 5) & 0x1F;
                    uint32_t b = p & 0x1F;
                    r = (r << 3) | (r >> 2);
                    g = (g << 3) | (g >> 2);
                    b = (b << 3) | (b >> 2);
                    rowDst[x] = 0xFF000000U | (r << 16) | (g << 8) | b;
                }
            }
        }

        [self.delegate retroCoreDidRenderFrameBGRA:_bgraBuffer.data()
                                             width:width
                                            height:height
                                       aspectRatio:ar
                                          rotation:_rotation];
    }
}

- (void)handleAudioSampleLeft:(int16_t)left right:(int16_t)right {
    _singleAudioBuf[_singleAudioCount * 2] = left;
    _singleAudioBuf[_singleAudioCount * 2 + 1] = right;
    _singleAudioCount++;
    if (_singleAudioCount >= 128) {
        [_audio enqueueSamples:_singleAudioBuf frameCount:_singleAudioCount];
        _singleAudioCount = 0;
    }
}

- (size_t)handleAudioBatch:(const int16_t *)data frames:(size_t)frames {
    if (data && frames > 0) {
        [_audio enqueueSamples:data frameCount:frames];
    }
    return frames;
}

- (void)handleInputPoll {
    os_unfair_lock_lock(&_inputLock);
    _polledInput = _liveInput;
    for (int p = 0; p < 4; p++) {
        _polledInput.joypad[p] |= _liveInput.latched[p];
    }
    os_unfair_lock_unlock(&_inputLock);
}

- (int16_t)handleInputStatePort:(unsigned)port device:(unsigned)device index:(unsigned)index id:(unsigned)btnId {
    if (port >= 4) return 0;
    unsigned baseDevice = device & RETRO_DEVICE_MASK;
    if (baseDevice == RETRO_DEVICE_JOYPAD) {
        if (btnId == RETRO_DEVICE_ID_JOYPAD_MASK) {
            return (int16_t)_polledInput.joypad[port];
        }
        if (btnId < 16) {
            return (_polledInput.joypad[port] & (1U << btnId)) ? 1 : 0;
        }
        return 0;
    }
    if (baseDevice == RETRO_DEVICE_ANALOG) {
        if (index < 2 && btnId < 2) {
            return _polledInput.analog[port][index][btnId];
        }
        return 0;
    }
    if (baseDevice == RETRO_DEVICE_POINTER && port == 0) {
        if (btnId == RETRO_DEVICE_ID_POINTER_X) return _polledInput.pointerX;
        if (btnId == RETRO_DEVICE_ID_POINTER_Y) return _polledInput.pointerY;
        if (btnId == RETRO_DEVICE_ID_POINTER_PRESSED) return _polledInput.pointerPressed ? 1 : 0;
        return 0;
    }
    return 0;
}

- (bool)handleRumblePort:(unsigned)port effect:(enum retro_rumble_effect)effect strength:(uint16_t)strength {
    if (port >= 4) return false;
    if (effect == RETRO_RUMBLE_STRONG) {
        _rumbleStrong[port] = strength;
    } else if (effect == RETRO_RUMBLE_WEAK) {
        _rumbleWeak[port] = strength;
    }
    [self.delegate retroCoreRumbleForPort:port strong:_rumbleStrong[port] weak:_rumbleWeak[port]];
    return true;
}

- (uintptr_t)handleGetCurrentFramebuffer {
    return _glesView ? [_glesView currentFramebufferID] : 0;
}

// MARK: - Public Thread-Safe Input

- (void)setButton:(RetroButtonID)button pressed:(BOOL)pressed forPort:(uint32_t)port {
    if (port >= 4 || button < 0 || button > 15) return;
    uint16_t bit = (uint16_t)(1U << button);
    os_unfair_lock_lock(&_inputLock);
    if (pressed) {
        _liveInput.joypad[port] |= bit;
        _liveInput.latched[port] |= bit;
    } else {
        _liveInput.joypad[port] &= (uint16_t)~bit;
    }
    os_unfair_lock_unlock(&_inputLock);
}

- (void)setAnalogX:(int16_t)x y:(int16_t)y rightStick:(BOOL)rightStick forPort:(uint32_t)port {
    if (port >= 4) return;
    int idx = rightStick ? 1 : 0;
    os_unfair_lock_lock(&_inputLock);
    _liveInput.analog[port][idx][0] = x;
    _liveInput.analog[port][idx][1] = y;
    os_unfair_lock_unlock(&_inputLock);
}

- (void)setPointerX:(int16_t)x y:(int16_t)y pressed:(BOOL)pressed {
    os_unfair_lock_lock(&_inputLock);
    _liveInput.pointerX = x;
    _liveInput.pointerY = y;
    _liveInput.pointerPressed = pressed ? true : false;
    os_unfair_lock_unlock(&_inputLock);
}

- (void)releaseAllInputs {
    os_unfair_lock_lock(&_inputLock);
    memset(&_liveInput, 0, sizeof(_liveInput));
    os_unfair_lock_unlock(&_inputLock);
}

// MARK: - Public Synchronous Core Operations

- (nullable NSData *)serializeSRAM {
    __block NSData *result = nil;
    [self runOnEmuThreadSync:^{
        if (!_gameLoaded || !_sym.retro_get_memory_data || !_sym.retro_get_memory_size) return;
        size_t sz = _sym.retro_get_memory_size(RETRO_MEMORY_SAVE_RAM);
        void *ptr = _sym.retro_get_memory_data(RETRO_MEMORY_SAVE_RAM);
        if (ptr && sz > 0) {
            result = [NSData dataWithBytes:ptr length:sz];
        }
    }];
    return result;
}

- (BOOL)unserializeSRAM:(NSData *)sramData {
    if (!sramData || sramData.length == 0) return NO;
    __block BOOL ok = NO;
    [self runOnEmuThreadSync:^{
        if (!_gameLoaded || !_sym.retro_get_memory_data || !_sym.retro_get_memory_size) return;
        size_t sz = _sym.retro_get_memory_size(RETRO_MEMORY_SAVE_RAM);
        void *ptr = _sym.retro_get_memory_data(RETRO_MEMORY_SAVE_RAM);
        if (ptr && sz > 0 && sz == sramData.length) {
            memcpy(ptr, sramData.bytes, sz);
            ok = YES;
        }
    }];
    return ok;
}

- (nullable NSData *)serializeState {
    __block NSData *result = nil;
    [self runOnEmuThreadSync:^{
        if (!_gameLoaded || !_sym.retro_serialize_size || !_sym.retro_serialize) return;
        size_t sz = _sym.retro_serialize_size();
        if (sz == 0) return;
        NSMutableData *buf = [NSMutableData dataWithLength:sz];
        if (_sym.retro_serialize(buf.mutableBytes, sz)) {
            result = buf;
        }
    }];
    return result;
}

- (BOOL)unserializeState:(NSData *)stateData {
    if (!stateData || stateData.length == 0) return NO;
    __block BOOL ok = NO;
    [self runOnEmuThreadSync:^{
        if (!_gameLoaded || !_sym.retro_unserialize) return;
        ok = _sym.retro_unserialize(stateData.bytes, stateData.length) ? YES : NO;
    }];
    return ok;
}

- (void)resetGame {
    [self runOnEmuThreadSync:^{
        if (_gameLoaded && _sym.retro_reset) {
            _sym.retro_reset();
        }
    }];
}

- (void)resetCheats {
    [self runOnEmuThreadSync:^{
        if (_gameLoaded && _sym.retro_cheat_reset) {
            _sym.retro_cheat_reset();
        }
    }];
}

- (void)setCheatAtIndex:(uint32_t)index enabled:(BOOL)enabled code:(NSString *)code {
    NSString *copy = [code copy];
    [self runOnEmuThreadSync:^{
        if (_gameLoaded && _sym.retro_cheat_set && copy.UTF8String) {
            _sym.retro_cheat_set(index, enabled ? true : false, copy.UTF8String);
        }
    }];
}

- (NSInteger)availableDiskCount {
    __block NSInteger count = 0;
    [self runOnEmuThreadSync:^{
        if (_hasDiskExt && _diskExt.get_num_images) count = (NSInteger)_diskExt.get_num_images();
        else if (_hasDiskLegacy && _diskLegacy.get_num_images) count = (NSInteger)_diskLegacy.get_num_images();
    }];
    return count;
}

- (NSInteger)currentDiskIndex {
    __block NSInteger idx = 0;
    [self runOnEmuThreadSync:^{
        if (_hasDiskExt && _diskExt.get_image_index) idx = (NSInteger)_diskExt.get_image_index();
        else if (_hasDiskLegacy && _diskLegacy.get_image_index) idx = (NSInteger)_diskLegacy.get_image_index();
    }];
    return idx;
}

- (BOOL)changeToDiskIndex:(NSInteger)index {
    __block BOOL ok = NO;
    [self runOnEmuThreadSync:^{
        if (_hasDiskExt && _diskExt.set_eject_state && _diskExt.set_image_index) {
            _diskExt.set_eject_state(true);
            ok = _diskExt.set_image_index((unsigned)index) ? YES : NO;
            _diskExt.set_eject_state(false);
        } else if (_hasDiskLegacy && _diskLegacy.set_eject_state && _diskLegacy.set_image_index) {
            _diskLegacy.set_eject_state(true);
            ok = _diskLegacy.set_image_index((unsigned)index) ? YES : NO;
            _diskLegacy.set_eject_state(false);
        }
    }];
    return ok;
}

- (nullable NSData *)captureScreenshotJPEGWithMaxWidth:(NSInteger)maxWidth quality:(CGFloat)quality {
    if (_usesHWRender && _glesView) {
        __block NSData *jpeg = nil;
        [self runOnEmuThreadSync:^{
            jpeg = [_glesView captureJPEGWithMaxWidth:maxWidth quality:quality];
        }];
        return jpeg;
    }

    std::vector<uint8_t> copy;
    uint32_t w = 0, h = 0;
    {
        std::lock_guard<std::mutex> lock(_frameBufferMutex);
        w = _lastVideoWidth;
        h = _lastVideoHeight;
        if (w == 0 || h == 0 || _bgraBuffer.size() < (size_t)w * h * 4) return nil;
        copy.assign(_bgraBuffer.begin(), _bgraBuffer.begin() + (size_t)w * h * 4);
    }

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(copy.data(), w, h, 8, w * 4, cs,
                                             kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGImageRef cgImg = ctx ? CGBitmapContextCreateImage(ctx) : NULL;
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    if (!cgImg) return nil;

    UIImage *img = [UIImage imageWithCGImage:cgImg];
    CGImageRelease(cgImg);

    if (maxWidth > 0 && img.size.width > (CGFloat)maxWidth) {
        CGFloat scale = (CGFloat)maxWidth / img.size.width;
        CGSize targetSize = CGSizeMake((CGFloat)maxWidth, round(img.size.height * scale));
        UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
        fmt.scale = 1.0;
        fmt.opaque = YES;
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:targetSize format:fmt];
        img = [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull ctx) {
            (void)ctx;
            [img drawInRect:CGRectMake(0, 0, targetSize.width, targetSize.height)];
        }];
    }
    return UIImageJPEGRepresentation(img, quality);
}

@end

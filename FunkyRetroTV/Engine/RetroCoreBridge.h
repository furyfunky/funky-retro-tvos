#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@class RetroGLESView;

NS_ASSUME_NONNULL_BEGIN

/// Libretro RetroPad button IDs (matching libretro.h RETRO_DEVICE_ID_JOYPAD_*).
typedef NS_ENUM(NSInteger, RetroButtonID) {
    RetroButtonB      NS_SWIFT_NAME(b)      = 0,
    RetroButtonY      NS_SWIFT_NAME(y)      = 1,
    RetroButtonSelect NS_SWIFT_NAME(select) = 2,
    RetroButtonStart  NS_SWIFT_NAME(start)  = 3,
    RetroButtonUp     NS_SWIFT_NAME(up)     = 4,
    RetroButtonDown   NS_SWIFT_NAME(down)   = 5,
    RetroButtonLeft   NS_SWIFT_NAME(left)   = 6,
    RetroButtonRight  NS_SWIFT_NAME(right)  = 7,
    RetroButtonA      NS_SWIFT_NAME(a)      = 8,
    RetroButtonX      NS_SWIFT_NAME(x)      = 9,
    RetroButtonL      NS_SWIFT_NAME(l)      = 10,
    RetroButtonR      NS_SWIFT_NAME(r)      = 11,
    RetroButtonL2     NS_SWIFT_NAME(l2)     = 12,
    RetroButtonR2     NS_SWIFT_NAME(r2)     = 13,
    RetroButtonL3     NS_SWIFT_NAME(l3)     = 14,
    RetroButtonR3     NS_SWIFT_NAME(r3)     = 15,
};

@protocol RetroCoreDelegate <NSObject>

/// Delivered on the emulation thread with BGRA8888 tightly packed pixel data (4 bytes/px).
- (void)retroCoreDidRenderFrameBGRA:(const uint8_t *)bgraData
                              width:(uint32_t)width
                             height:(uint32_t)height
                        aspectRatio:(float)aspectRatio
                           rotation:(uint32_t)rotation
    NS_SWIFT_NAME(retroCoreDidRenderFrameBGRA(_:width:height:aspectRatio:rotation:));

/// Called on main thread after the first frame renders.
- (void)retroCoreDidBoot:(BOOL)usesHWRender
    NS_SWIFT_NAME(retroCoreDidBoot(usesHWRender:));

/// Called on main thread if the core fails to load or initialize.
- (void)retroCoreDidFailWithMessage:(NSString *)message
    NS_SWIFT_NAME(retroCoreDidFail(message:));

/// Called from emulation thread when core requests controller rumble.
- (void)retroCoreRumbleForPort:(uint32_t)port
                        strong:(uint16_t)strongStrength
                          weak:(uint16_t)weakStrength
    NS_SWIFT_NAME(retroCoreRumble(port:strong:weak:));

@end

@interface RetroCoreBridge : NSObject

@property (nonatomic, weak, nullable) id<RetroCoreDelegate> delegate;
@property (nonatomic, readonly) BOOL isRunning;
@property (nonatomic, readonly) BOOL isPaused;
@property (nonatomic, readonly) BOOL usesHWRender;
@property (nonatomic, readonly) double currentFPS;
@property (nonatomic, assign) double fastForwardMultiplier; // 1.0, 2.0, 3.0
@property (nonatomic, assign) BOOL audioMuted;

/// Start a libretro core framework with the given ROM path, system/saves directories,
/// core options, optional initial SRAM bytes, and a pre-attached RetroGLESView (for HW cores).
- (void)startWithCorePath:(NSString *)corePath
                 gamePath:(NSString *)gamePath
          systemDirectory:(NSString *)systemDirectory
           savesDirectory:(NSString *)savesDirectory
                  options:(NSDictionary<NSString *, NSString *> *)options
              initialSRAM:(nullable NSData *)initialSRAM
                 glesView:(nullable RetroGLESView *)glesView
    NS_SWIFT_NAME(start(corePath:gamePath:systemDirectory:savesDirectory:options:initialSRAM:glesView:));

/// Pause or resume `retro_run()` while keeping core + GL context alive for save states.
- (void)setPaused:(BOOL)paused;

/// Cleanly unload the game, destroy GL context, deinit core, stop audio, and dlclose.
- (void)stopSync;

// MARK: - Input (thread-safe, callable from main/GCController queues)

- (void)setButton:(RetroButtonID)button pressed:(BOOL)pressed forPort:(uint32_t)port
    NS_SWIFT_NAME(setButton(_:pressed:forPort:));
- (void)setAnalogX:(int16_t)x y:(int16_t)y rightStick:(BOOL)rightStick forPort:(uint32_t)port
    NS_SWIFT_NAME(setAnalog(x:y:rightStick:forPort:));
- (void)setPointerX:(int16_t)x y:(int16_t)y pressed:(BOOL)pressed
    NS_SWIFT_NAME(setPointer(x:y:pressed:));
- (void)releaseAllInputs;

// MARK: - Core Operations (thread-safe, synchronously dispatched to emulation thread)

- (nullable NSData *)serializeSRAM;
- (BOOL)unserializeSRAM:(NSData *)sramData;
- (nullable NSData *)serializeState;
- (BOOL)unserializeState:(NSData *)stateData;
- (void)resetGame;
- (void)resetCheats;
- (void)setCheatAtIndex:(uint32_t)index enabled:(BOOL)enabled code:(NSString *)code
    NS_SWIFT_NAME(setCheat(index:enabled:code:));

// Multi-disc control (PS1 .m3u)
- (NSInteger)availableDiskCount;
- (NSInteger)currentDiskIndex;
- (BOOL)changeToDiskIndex:(NSInteger)index
    NS_SWIFT_NAME(changeDisk(index:));

/// Capture current video frame (Metal BGRA buffer or GLES FBO) as JPEG.
- (nullable NSData *)captureScreenshotJPEGWithMaxWidth:(NSInteger)maxWidth quality:(CGFloat)quality
    NS_SWIFT_NAME(captureScreenshotJPEG(maxWidth:quality:));

@end

NS_ASSUME_NONNULL_END

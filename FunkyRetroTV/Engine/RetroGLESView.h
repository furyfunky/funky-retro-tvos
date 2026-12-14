#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// OpenGL ES 3.0 hardware-render host view for libretro HW cores on tvOS
/// (e.g. mupen64plus_next for N64 and ppsspp for PSP).
@interface RetroGLESView : UIView

/// Aspect ratio mode: 0 = Native/Core DAR, 1 = Fill 16:9, 2 = Integer Scale.
@property (nonatomic, assign) NSInteger aspectMode;
/// Smooth/Linear (YES) vs Crisp Nearest (NO) when presenting the HW FBO.
@property (nonatomic, assign) BOOL smoothFilter;

/// Called on the emulation thread to initialize EAGLContext + offscreen FBO.
- (BOOL)setupContextWithDepth:(BOOL)depth
                      stencil:(BOOL)stencil
             bottomLeftOrigin:(BOOL)bottomLeftOrigin
                     maxWidth:(unsigned)maxWidth
                    maxHeight:(unsigned)maxHeight;

/// Ensure the EAGLContext is bound on the current (emulation) thread.
- (BOOL)makeCurrent;

/// Current offscreen framebuffer ID returned to libretro `get_current_framebuffer`.
- (uintptr_t)currentFramebufferID;

/// Present the offscreen HW FBO color texture to the CAEAGLLayer.
- (void)presentFrameWithWidth:(unsigned)width
                       height:(unsigned)height
                  aspectRatio:(float)aspectRatio;

/// Capture current FBO contents as JPEG data (must be called on emulation thread).
- (nullable NSData *)captureJPEGWithMaxWidth:(NSInteger)maxWidth quality:(CGFloat)quality;

/// Tear down OpenGL ES resources on the emulation thread.
- (void)destroyContext;

@end

NS_ASSUME_NONNULL_END

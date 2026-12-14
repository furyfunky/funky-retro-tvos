#import "RetroGLESView.h"

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

#import <OpenGLES/EAGL.h>
#import <OpenGLES/ES3/gl.h>
#import <OpenGLES/ES3/glext.h>
#import <QuartzCore/QuartzCore.h>
#import <mutex>
#import <vector>

static const char *kBlitVertSrc = R"(#version 300 es
layout(location = 0) in vec2 aPos;
layout(location = 1) in vec2 aUV;
out vec2 vUV;
void main() {
    gl_Position = vec4(aPos, 0.0, 1.0);
    vUV = aUV;
}
)";

static const char *kBlitFragSrc = R"(#version 300 es
precision highp float;
in vec2 vUV;
out vec4 fragColor;
uniform sampler2D uTex;
void main() {
    fragColor = vec4(texture(uTex, vUV).rgb, 1.0);
}
)";

@implementation RetroGLESView {
    EAGLContext *_glContext;

    // Display framebuffer attached to CAEAGLLayer
    GLuint _displayFBO;
    GLuint _displayColorRB;
    GLint _displayWidth;
    GLint _displayHeight;
    BOOL _needsDrawableResize;

    // Offscreen framebuffer rendered into by the libretro core
    GLuint _coreFBO;
    GLuint _coreColorTex;
    GLuint _coreDepthStencilRB;
    unsigned _coreFBOWidth;
    unsigned _coreFBOHeight;
    BOOL _useDepth;
    BOOL _useStencil;
    BOOL _bottomLeftOrigin;

    // Blit pipeline
    GLuint _program;
    GLuint _vao;
    GLuint _vbo;
    GLint _uTexLoc;

    unsigned _lastWidth;
    unsigned _lastHeight;
    CAEAGLLayer *_cachedLayer;
    std::mutex _layoutMutex;
}

+ (Class)layerClass {
    return [CAEAGLLayer class];
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor blackColor];
        self.opaque = YES;
        self.userInteractionEnabled = NO;
        _smoothFilter = YES;
        _aspectMode = 0;

        CAEAGLLayer *eaglLayer = (CAEAGLLayer *)self.layer;
        _cachedLayer = eaglLayer;
        eaglLayer.opaque = YES;
        eaglLayer.contentsScale = UIScreen.mainScreen.scale;
        eaglLayer.drawableProperties = @{
            kEAGLDrawablePropertyRetainedBacking: @NO,
            kEAGLDrawablePropertyColorFormat: kEAGLColorFormatRGBA8
        };
        _needsDrawableResize = YES;
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    std::lock_guard<std::mutex> lock(_layoutMutex);
    _needsDrawableResize = YES;
}

- (BOOL)makeCurrent {
    if (!_glContext) return NO;
    if ([EAGLContext currentContext] == _glContext) return YES;
    return [EAGLContext setCurrentContext:_glContext];
}

- (GLuint)compileShader:(GLenum)type source:(const char *)src {
    GLuint s = glCreateShader(type);
    glShaderSource(s, 1, &src, NULL);
    glCompileShader(s);
    GLint ok = 0;
    glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        glDeleteShader(s);
        return 0;
    }
    return s;
}

- (BOOL)setupContextWithDepth:(BOOL)depth
                      stencil:(BOOL)stencil
             bottomLeftOrigin:(BOOL)bottomLeftOrigin
                     maxWidth:(unsigned)maxWidth
                    maxHeight:(unsigned)maxHeight {
    _useDepth = depth;
    _useStencil = stencil;
    _bottomLeftOrigin = bottomLeftOrigin;

    _glContext = [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES3];
    if (!_glContext) {
        _glContext = [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES2];
    }
    if (!_glContext || ![EAGLContext setCurrentContext:_glContext]) {
        return NO;
    }

    // Create display FBO + color renderbuffer
    glGenFramebuffers(1, &_displayFBO);
    glGenRenderbuffers(1, &_displayColorRB);
    [self updateDrawableStorageIfNeeded];

    // Create offscreen core FBO sized cleanly (capped to 2048x2048 for TV VRAM safety)
    unsigned w = (maxWidth > 0 && maxWidth <= 2048) ? maxWidth : 1024;
    unsigned h = (maxHeight > 0 && maxHeight <= 2048) ? maxHeight : 1024;
    if (w < 640) w = 640;
    if (h < 480) h = 480;
    if (![self createCoreFBOWithWidth:w height:h]) {
        return NO;
    }

    // Build blit shader program
    GLuint vs = [self compileShader:GL_VERTEX_SHADER source:kBlitVertSrc];
    GLuint fs = [self compileShader:GL_FRAGMENT_SHADER source:kBlitFragSrc];
    if (!vs || !fs) return NO;

    _program = glCreateProgram();
    glAttachShader(_program, vs);
    glAttachShader(_program, fs);
    glLinkProgram(_program);
    glDeleteShader(vs);
    glDeleteShader(fs);

    GLint linked = 0;
    glGetProgramiv(_program, GL_LINK_STATUS, &linked);
    if (!linked) {
        glDeleteProgram(_program);
        _program = 0;
        return NO;
    }
    _uTexLoc = glGetUniformLocation(_program, "uTex");

    glGenVertexArrays(1, &_vao);
    glGenBuffers(1, &_vbo);
    glBindVertexArray(_vao);
    glBindBuffer(GL_ARRAY_BUFFER, _vbo);
    glBufferData(GL_ARRAY_BUFFER, sizeof(float) * 16, NULL, GL_DYNAMIC_DRAW);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 4 * sizeof(float), (const void *)0);
    glEnableVertexAttribArray(1);
    glVertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, 4 * sizeof(float), (const void *)(2 * sizeof(float)));
    glBindVertexArray(0);

    glBindFramebuffer(GL_FRAMEBUFFER, _coreFBO);
    return YES;
}

- (BOOL)createCoreFBOWithWidth:(unsigned)width height:(unsigned)height {
    if (_coreDepthStencilRB) { glDeleteRenderbuffers(1, &_coreDepthStencilRB); _coreDepthStencilRB = 0; }
    if (_coreColorTex) { glDeleteTextures(1, &_coreColorTex); _coreColorTex = 0; }
    if (_coreFBO) { glDeleteFramebuffers(1, &_coreFBO); _coreFBO = 0; }

    _coreFBOWidth = width;
    _coreFBOHeight = height;

    glGenFramebuffers(1, &_coreFBO);
    glBindFramebuffer(GL_FRAMEBUFFER, _coreFBO);

    glGenTextures(1, &_coreColorTex);
    glBindTexture(GL_TEXTURE_2D, _coreColorTex);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, (GLsizei)width, (GLsizei)height, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, _coreColorTex, 0);

    if (_useDepth || _useStencil) {
        glGenRenderbuffers(1, &_coreDepthStencilRB);
        glBindRenderbuffer(GL_RENDERBUFFER, _coreDepthStencilRB);
        if (_useStencil) {
            glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH24_STENCIL8, (GLsizei)width, (GLsizei)height);
            glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT, GL_RENDERBUFFER, _coreDepthStencilRB);
        } else {
            glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH_COMPONENT24, (GLsizei)width, (GLsizei)height);
            glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, _coreDepthStencilRB);
        }
    }

    GLenum status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
    glBindTexture(GL_TEXTURE_2D, 0);
    return status == GL_FRAMEBUFFER_COMPLETE;
}

- (void)updateDrawableStorageIfNeeded {
    BOOL needResize = NO;
    {
        std::lock_guard<std::mutex> lock(_layoutMutex);
        needResize = _needsDrawableResize;
        _needsDrawableResize = NO;
    }
    if (!needResize || !_glContext) return;

    CAEAGLLayer *layer = _cachedLayer;
    if (!layer) return;

    glBindFramebuffer(GL_FRAMEBUFFER, _displayFBO);
    glBindRenderbuffer(GL_RENDERBUFFER, _displayColorRB);
    [_glContext renderbufferStorage:GL_RENDERBUFFER fromDrawable:layer];
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, _displayColorRB);
    glGetRenderbufferParameteriv(GL_RENDERBUFFER, GL_RENDERBUFFER_WIDTH, &_displayWidth);
    glGetRenderbufferParameteriv(GL_RENDERBUFFER, GL_RENDERBUFFER_HEIGHT, &_displayHeight);
}

- (uintptr_t)currentFramebufferID {
    return (uintptr_t)_coreFBO;
}

- (void)presentFrameWithWidth:(unsigned)width
                       height:(unsigned)height
                  aspectRatio:(float)aspectRatio {
    if (![self makeCurrent] || !_program || !_coreColorTex) return;
    if (width == 0 || height == 0) return;

    // Grow core FBO if the core increased internal resolution dynamically
    if (width > _coreFBOWidth || height > _coreFBOHeight) {
        unsigned newW = MAX(width, _coreFBOWidth);
        unsigned newH = MAX(height, _coreFBOHeight);
        if (newW <= 2048 && newH <= 2048) {
            [self createCoreFBOWithWidth:newW height:newH];
        }
    }

    _lastWidth = width;
    _lastHeight = height;

    [self updateDrawableStorageIfNeeded];
    if (_displayWidth <= 0 || _displayHeight <= 0) return;

    // Save GL state that the core expects to stay untouched between frames
    GLint prevFBO = 0, prevProg = 0, prevVAO = 0, prevTex = 0, prevActiveTex = 0;
    GLint prevViewport[4] = {0};
    GLboolean prevBlend = glIsEnabled(GL_BLEND);
    GLboolean prevDepth = glIsEnabled(GL_DEPTH_TEST);
    GLboolean prevScissor = glIsEnabled(GL_SCISSOR_TEST);
    GLboolean prevCull = glIsEnabled(GL_CULL_FACE);

    glGetIntegerv(GL_FRAMEBUFFER_BINDING, &prevFBO);
    glGetIntegerv(GL_CURRENT_PROGRAM, &prevProg);
    glGetIntegerv(GL_VERTEX_ARRAY_BINDING, &prevVAO);
    glGetIntegerv(GL_ACTIVE_TEXTURE, &prevActiveTex);
    glActiveTexture(GL_TEXTURE0);
    glGetIntegerv(GL_TEXTURE_BINDING_2D, &prevTex);
    glGetIntegerv(GL_VIEWPORT, prevViewport);

    glBindFramebuffer(GL_FRAMEBUFFER, _displayFBO);
    glViewport(0, 0, _displayWidth, _displayHeight);
    glDisable(GL_BLEND);
    glDisable(GL_DEPTH_TEST);
    glDisable(GL_SCISSOR_TEST);
    glDisable(GL_CULL_FACE);
    glClearColor(0.0f, 0.0f, 0.0f, 1.0f);
    glClear(GL_COLOR_BUFFER_BIT);

    // Compute aspect-fit quad in NDC
    float screenAR = (float)_displayWidth / (float)_displayHeight;
    float targetAR = (aspectRatio > 0.1f) ? aspectRatio : ((float)width / (float)height);
    float sx = 1.0f, sy = 1.0f;
    if (_aspectMode == 0) {
        if (targetAR > screenAR) {
            sy = screenAR / targetAR;
        } else {
            sx = targetAR / screenAR;
        }
    } else if (_aspectMode == 2) {
        float scale = floorf(MIN((float)_displayWidth / (float)width, (float)_displayHeight / (float)height));
        if (scale >= 1.0f) {
            sx = (width * scale) / (float)_displayWidth;
            sy = (height * scale) / (float)_displayHeight;
        } else if (targetAR > screenAR) {
            sy = screenAR / targetAR;
        } else {
            sx = targetAR / screenAR;
        }
    }

    float uMax = MIN(1.0f, (float)width / (float)_coreFBOWidth);
    float vMax = MIN(1.0f, (float)height / (float)_coreFBOHeight);
    float vBottom = _bottomLeftOrigin ? 0.0f : vMax;
    float vTop = _bottomLeftOrigin ? vMax : 0.0f;

    float verts[16] = {
        -sx, -sy, 0.0f, vBottom,
         sx, -sy, uMax, vBottom,
        -sx,  sy, 0.0f, vTop,
         sx,  sy, uMax, vTop
    };

    glUseProgram(_program);
    glBindTexture(GL_TEXTURE_2D, _coreColorTex);
    GLenum filt = _smoothFilter ? GL_LINEAR : GL_NEAREST;
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, filt);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, filt);
    glUniform1i(_uTexLoc, 0);

    glBindVertexArray(_vao);
    glBindBuffer(GL_ARRAY_BUFFER, _vbo);
    glBufferSubData(GL_ARRAY_BUFFER, 0, sizeof(verts), verts);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);

    glBindRenderbuffer(GL_RENDERBUFFER, _displayColorRB);
    [_glContext presentRenderbuffer:GL_RENDERBUFFER];

    // Restore core GL state
    glBindVertexArray((GLuint)prevVAO);
    glBindTexture(GL_TEXTURE_2D, (GLuint)prevTex);
    glActiveTexture((GLenum)prevActiveTex);
    glUseProgram((GLuint)prevProg);
    glBindFramebuffer(GL_FRAMEBUFFER, (GLuint)prevFBO);
    glViewport(prevViewport[0], prevViewport[1], prevViewport[2], prevViewport[3]);
    if (prevBlend) glEnable(GL_BLEND);
    if (prevDepth) glEnable(GL_DEPTH_TEST);
    if (prevScissor) glEnable(GL_SCISSOR_TEST);
    if (prevCull) glEnable(GL_CULL_FACE);
}

- (nullable NSData *)captureJPEGWithMaxWidth:(NSInteger)maxWidth quality:(CGFloat)quality {
    if (![self makeCurrent] || !_coreFBO || _lastWidth == 0 || _lastHeight == 0) return nil;

    unsigned w = MIN(_lastWidth, _coreFBOWidth);
    unsigned h = MIN(_lastHeight, _coreFBOHeight);
    std::vector<uint8_t> pixels(w * h * 4);

    GLint prevFBO = 0;
    glGetIntegerv(GL_FRAMEBUFFER_BINDING, &prevFBO);
    glBindFramebuffer(GL_FRAMEBUFFER, _coreFBO);
    glPixelStorei(GL_PACK_ALIGNMENT, 1);
    glReadPixels(0, 0, (GLsizei)w, (GLsizei)h, GL_RGBA, GL_UNSIGNED_BYTE, pixels.data());
    glBindFramebuffer(GL_FRAMEBUFFER, (GLuint)prevFBO);

    // Flip vertically when origin is bottom-left (standard OpenGL FBO)
    if (_bottomLeftOrigin) {
        size_t rowBytes = w * 4;
        std::vector<uint8_t> tmp(rowBytes);
        for (unsigned y = 0; y < h / 2; y++) {
            uint8_t *top = pixels.data() + y * rowBytes;
            uint8_t *bot = pixels.data() + (h - 1 - y) * rowBytes;
            memcpy(tmp.data(), top, rowBytes);
            memcpy(top, bot, rowBytes);
            memcpy(bot, tmp.data(), rowBytes);
        }
    }

    // Force opaque alpha
    for (size_t i = 3; i < pixels.size(); i += 4) {
        pixels[i] = 255;
    }

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(pixels.data(), w, h, 8, w * 4, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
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

- (void)destroyContext {
    if (!_glContext) return;
    [EAGLContext setCurrentContext:_glContext];

    if (_vao) { glDeleteVertexArrays(1, &_vao); _vao = 0; }
    if (_vbo) { glDeleteBuffers(1, &_vbo); _vbo = 0; }
    if (_program) { glDeleteProgram(_program); _program = 0; }
    if (_coreDepthStencilRB) { glDeleteRenderbuffers(1, &_coreDepthStencilRB); _coreDepthStencilRB = 0; }
    if (_coreColorTex) { glDeleteTextures(1, &_coreColorTex); _coreColorTex = 0; }
    if (_coreFBO) { glDeleteFramebuffers(1, &_coreFBO); _coreFBO = 0; }
    if (_displayColorRB) { glDeleteRenderbuffers(1, &_displayColorRB); _displayColorRB = 0; }
    if (_displayFBO) { glDeleteFramebuffers(1, &_displayFBO); _displayFBO = 0; }

    [EAGLContext setCurrentContext:nil];
    _glContext = nil;
}

@end

#pragma clang diagnostic pop

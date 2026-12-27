#ifndef VICE_METAL_RENDERER_H
#define VICE_METAL_RENDERER_H

#ifndef VICE_METAL_TEST
#include "vice.h"
#endif

#ifdef __OBJC__
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#include <stdint.h>
#ifdef VICE_LIBRA
#define LIBRA_RUNTIME_METAL
#include <librashader.h>
#endif
#include "crt_shader_constants.h"

typedef struct {
    const unsigned char *pixels;
    unsigned int width, height;
    float scaleX, scaleY;
    int flipX, flipY, rotate;
    float background;
    uint64_t sequence;
    uint64_t presentID;
    double completed, planned, target;
    double nominal;
    unsigned int queued, dropped;
    char kind;
#ifdef VICE_LIBRA
    int display;
    int bezel;
#endif
    int crt;
    int field;
    crt_shader_constants_t shader;
} ViceMetalFrame;

@interface ViceMetalSubmission : NSObject {
@public
    id<MTLCommandBuffer> command;
    NSCondition *condition;
    BOOL gpuDone;
    BOOL gpuSucceeded;
    double gpuTime, submitted, presented, returned, started;
    BOOL presentationDone, unavailable;
    ViceMetalFrame frame;
}
@property(readonly) BOOL commandSucceeded;
- (void)wait;
- (double)presentedTime;
@end

@interface ViceMetalRenderer : NSObject {
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    id<MTLRenderPipelineState> rgbaPipeline, bgraPipeline;
    ViceMetalSubmission *inflight;
    unsigned int unavailable;
    id<MTLRenderPipelineState> crtAfterglow, crtGlowH, crtGlowV, crtScreenRGBA, crtScreenBGRA;
    id<MTLTexture> crtHistory[2], crtGlow[2], crtPrevious, crtFieldTexture;
    int crtField;
    unsigned int crtCurrent;
    uint64_t crtSequence;
    BOOL crtActive;
    id<MTLRenderPipelineState> beamPipeline, beamPipelineHDR, hdrBlitPipeline;
    id<MTLTexture> beamTexture[2];
    unsigned int beamCurrent;
    BOOL beamHavePrevious;
    int beamPreviousSubframes;
    BOOL beamFailed;
#ifdef VICE_LIBRA
    libra_mtl_filter_chain_t kokoChain;
    id<MTLTexture> kokoOutput;
    int kokoPreset;
    int kokoBezel;
    BOOL kokoFailed;
#endif
}
@property(readonly) unsigned int unavailable;
- (id)initWithDevice:(id<MTLDevice>)device shaderPath:(NSString *)path error:(NSError **)error;
- (id<MTLTexture>)offscreenWidth:(unsigned int)width height:(unsigned int)height;
- (BOOL)loadCRTFromDirectory:(NSString *)directory error:(NSError **)error;
- (ViceMetalSubmission *)drawFrame:(ViceMetalFrame)frame texture:(id<MTLTexture>)texture
    drawable:(id<CAMetalDrawable>)drawable target:(double)target;
- (ViceMetalSubmission *)presentFrame:(ViceMetalFrame)frame layer:(CAMetalLayer *)layer target:(double)target;
- (BOOL)prepareBeamWidth:(unsigned int)width height:(unsigned int)height;
- (void)renderBeamSource:(ViceMetalFrame)frame;
- (ViceMetalSubmission *)presentBeamSubframe:(int)subframe of:(int)subframes
    persistence:(int)persistence decay:(int)decay rect:(const float[4])rect
    headroom:(float)headroom hdr:(BOOL)hdr
    frame:(ViceMetalFrame)frame layer:(CAMetalLayer *)layer target:(double)target;
- (ViceMetalSubmission *)presentHDRBlitHeadroom:(float)headroom
    frame:(ViceMetalFrame)frame layer:(CAMetalLayer *)layer target:(double)target;
- (void)finishBeamFrame:(int)subframes;
- (void)resetBeamHistory;
@end
#endif

#ifndef VICE_METAL_TEST
#include "videoarch.h"
extern vice_renderer_backend_t vice_metal_backend;
unsigned int vice_metal_frame_width(video_canvas_t *canvas);
#endif
#endif

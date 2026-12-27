#import "metal_renderer.h"
#ifdef VICE_LIBRA
#include "koko_presets.h"
#endif
#ifndef VICE_METAL_TEST
#include "opengl_renderer.h"
#endif
#import <Cocoa/Cocoa.h>

static double metal_now(void)
{
    struct timespec time;
    clock_gettime(CLOCK_UPTIME_RAW, &time);
    return time.tv_sec * 1000.0 + time.tv_nsec / 1000000.0;
}

@implementation ViceMetalSubmission
- (id)init
{
    self = [super init];
    if (self) condition = [[NSCondition alloc] init];
    return self;
}
- (void)wait
{
    [condition lock];
    while (!gpuDone) [condition wait];
    [condition unlock];
}
- (BOOL)commandSucceeded
{
    [self wait];
    return gpuSucceeded;
}
- (double)presentedTime
{
    [condition lock];
    double result = presented;
    [condition unlock];
    return result;
}
- (void)dealloc
{
    [command release];
    [condition release];
    [super dealloc];
}
@end

@implementation ViceMetalRenderer
@synthesize unavailable;
- (id)initWithDevice:(id<MTLDevice>)givenDevice shaderPath:(NSString *)path error:(NSError **)error
{
    self = [super init];
    if (!self) return nil;
    if (@available(macOS 10.15.4, *)) {
    } else {
        if (error) *error = [NSError errorWithDomain:@"VICE Metal" code:3
            userInfo:@{NSLocalizedDescriptionKey: @"Metal presentation timestamps require macOS 10.15.4 or newer"}];
        [self release];
        return nil;
    }
#ifdef VICE_RENDERER_TEST
    const char *failure = getenv("VICE_METAL_INIT_FAILURE");
    if (failure && strcmp(failure, "device") == 0) givenDevice = nil;
#endif
    device = [givenDevice retain];
#ifdef VICE_RENDERER_TEST
    if (!failure || strcmp(failure, "queue") != 0)
#endif
    queue = [device newCommandQueue];
    if (!device || !queue) {
        if (error) *error = [NSError errorWithDomain:@"VICE Metal" code:1
            userInfo:@{NSLocalizedDescriptionKey: device ? @"Metal command queue unavailable" : @"Metal device unavailable"}];
        [self release];
        return nil;
    }
    BOOL prebuilt = [path.pathExtension isEqualToString:@"metallib"];
    NSString *source = prebuilt ? nil : [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:error];
#ifdef VICE_RENDERER_TEST
    if (failure && strcmp(failure, "shader") == 0) {
        source = @"invalid Metal shader";
        prebuilt = NO;
    }
#endif
    id<MTLLibrary> library = prebuilt ? [device newLibraryWithURL:[NSURL fileURLWithPath:path] error:error] :
        source ? [device newLibraryWithSource:source options:nil error:error] : nil;
    id<MTLFunction> vertex = [library newFunctionWithName:@"vice_vertex"];
    id<MTLFunction> fragment = [library newFunctionWithName:@"vice_nearest"];
    MTLRenderPipelineDescriptor *descriptor = [[MTLRenderPipelineDescriptor alloc] init];
    descriptor.vertexFunction = vertex;
    descriptor.fragmentFunction = fragment;
    BOOL buildPipeline = vertex && fragment;
#ifdef VICE_RENDERER_TEST
    if (failure && strcmp(failure, "pipeline") == 0) buildPipeline = NO;
#endif
    if (buildPipeline) {
        descriptor.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        rgbaPipeline = [device newRenderPipelineStateWithDescriptor:descriptor error:error];
        descriptor.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        bgraPipeline = [device newRenderPipelineStateWithDescriptor:descriptor error:error];
    }
    [descriptor release];
    [vertex release];
    [fragment release];
    BOOL crtReady = !prebuilt || [self loadCRTLibrary:library error:error];
    [library release];
    if (!rgbaPipeline || !bgraPipeline || !crtReady) {
        if (error && !*error) *error = [NSError errorWithDomain:@"VICE Metal" code:2
            userInfo:@{NSLocalizedDescriptionKey: @"Bundled Metal shader functions or pipelines are unavailable"}];
        [self release];
        return nil;
    }
    return self;
}
- (BOOL)loadCRTFromDirectory:(NSString *)directory error:(NSError **)error
{
    return [self loadCRTFunctions:^id<MTLFunction>(NSString *entry) {
        NSString *path = [[directory stringByAppendingPathComponent:@"generated"]
            stringByAppendingPathComponent:[entry stringByAppendingString:@".metal"]];
        NSString *source = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:error];
        id<MTLLibrary> library = source ? [device newLibraryWithSource:source options:nil error:error] : nil;
        id<MTLFunction> function = [library newFunctionWithName:[@"vice_crt_" stringByAppendingString:entry]];
        [library release];
        return function;
    } error:error];
}
- (BOOL)loadCRTLibrary:(id<MTLLibrary>)library error:(NSError **)error
{
    return [self loadCRTFunctions:^id<MTLFunction>(NSString *entry) {
        return [library newFunctionWithName:[@"vice_crt_" stringByAppendingString:entry]];
    } error:error];
}
- (BOOL)loadCRTFunctions:(id<MTLFunction> (^)(NSString *entry))load error:(NSError **)error
{
    NSString *entries[] = {@"vs_main", @"ps_afterglow", @"ps_glow_h", @"ps_glow_v", @"ps_screen"};
    id<MTLFunction> functions[5] = {nil};
    for (int i = 0; i < 5 && (i == 0 || functions[i - 1]); i++) functions[i] = load(entries[i]);
    BOOL success = [self createCRTPipelines:functions error:error];
    for (int i = 0; i < 5; i++) [functions[i] release];
    return success;
}
- (BOOL)createCRTPipelines:(id<MTLFunction> *)functions error:(NSError **)error
{
    for (int i = 0; i < 5; i++) if (!functions[i]) return NO;
    MTLRenderPipelineDescriptor *descriptor = [[MTLRenderPipelineDescriptor alloc] init];
    descriptor.vertexFunction = functions[0];
    id<MTLRenderPipelineState> *pipelines[] = {&crtAfterglow, &crtGlowH, &crtGlowV, &crtScreenRGBA, &crtScreenBGRA};
    BOOL success = YES;
    for (int i = 0; i < 5; i++) {
        descriptor.fragmentFunction = functions[i < 3 ? i + 1 : 4];
        descriptor.colorAttachments[0].pixelFormat = i < 3 ? MTLPixelFormatRGBA16Float :
            i == 3 ? MTLPixelFormatRGBA8Unorm : MTLPixelFormatBGRA8Unorm;
        *pipelines[i] = [device newRenderPipelineStateWithDescriptor:descriptor error:error];
        if (!*pipelines[i]) success = NO;
    }
    [descriptor release];
    return success;
}
- (void)crtPass:(id<MTLRenderPipelineState>)pipeline command:(id<MTLCommandBuffer>)command
    output:(id<MTLTexture>)output constants:(crt_shader_constants_t)constants
    frame:(id<MTLTexture>)input previous:(id<MTLTexture>)previous
    history:(id<MTLTexture>)history glow:(id<MTLTexture>)glow
{
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = output;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> encoder = [command renderCommandEncoderWithDescriptor:pass];
    [encoder setRenderPipelineState:pipeline];
    [encoder setFragmentBytes:&constants length:sizeof(constants) atIndex:0];
    [encoder setFragmentTexture:input atIndex:0];
    [encoder setFragmentTexture:previous atIndex:1];
    [encoder setFragmentTexture:history atIndex:2];
    [encoder setFragmentTexture:glow atIndex:3];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];
}
- (void)drawCRT:(ViceMetalFrame)frame upload:(id<MTLTexture>)upload
    output:(id<MTLTexture>)output command:(id<MTLCommandBuffer>)command
{
    BOOL reset = !crtActive || crtHistory[0].width != frame.width || crtHistory[0].height != frame.height;
    if (reset) {
        for (int i = 0; i < 4; i++) {
            id<MTLTexture> *texture = i < 2 ? &crtHistory[i] : &crtGlow[i - 2];
            [*texture release];
            MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:
                MTLPixelFormatRGBA16Float width:frame.width height:frame.height mipmapped:NO];
            descriptor.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            *texture = [device newTextureWithDescriptor:descriptor];
            MTLRenderPassDescriptor *clear = [MTLRenderPassDescriptor renderPassDescriptor];
            clear.colorAttachments[0].texture = *texture;
            clear.colorAttachments[0].loadAction = MTLLoadActionClear;
            clear.colorAttachments[0].storeAction = MTLStoreActionStore;
            clear.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
            [[command renderCommandEncoderWithDescriptor:clear] endEncoding];
        }
        [crtPrevious release];
        crtPrevious = nil;
        [crtFieldTexture release];
        crtFieldTexture = nil;
        crtCurrent = 0;
    }
    crtActive = YES;
    crt_shader_constants_t constants = frame.shader;
    constants.frame[0] = frame.width;
    constants.frame[1] = frame.height;
    if (reset || frame.sequence != crtSequence) {
        if (reset || frame.field != crtField) {
            [crtPrevious release];
            crtPrevious = crtFieldTexture;
            crtFieldTexture = nil;
        }
        [crtFieldTexture release];
        crtFieldTexture = [upload retain];
        crtField = frame.field;
        unsigned int next = crtCurrent ^ 1;
        [self crtPass:crtAfterglow command:command output:crtHistory[next] constants:constants
            frame:upload previous:crtPrevious ?: upload history:crtHistory[crtCurrent] glow:nil];
        crtCurrent = next;
        crtSequence = frame.sequence;
    }
    if (constants.halation > 0) {
        [self crtPass:crtGlowH command:command output:crtGlow[0] constants:constants
            frame:nil previous:nil history:crtHistory[crtCurrent] glow:nil];
        [self crtPass:crtGlowV command:command output:crtGlow[1] constants:constants
            frame:nil previous:nil history:nil glow:crtGlow[0]];
    }
    [self crtPass:output.pixelFormat == MTLPixelFormatRGBA8Unorm ? crtScreenRGBA : crtScreenBGRA
        command:command output:output constants:constants frame:nil previous:nil
        history:crtHistory[crtCurrent] glow:crtGlow[1]];
}
- (id<MTLTexture>)offscreenWidth:(unsigned int)width height:(unsigned int)height
{
    MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:
        MTLPixelFormatRGBA8Unorm width:width height:height mipmapped:NO];
    descriptor.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    descriptor.storageMode = MTLStorageModeShared;
    return [[device newTextureWithDescriptor:descriptor] autorelease];
}
#ifdef VICE_LIBRA
static BOOL kokoError(libra_error_t error)
{
    if (!error) return NO;
    libra_error_print(error);
    libra_error_free(&error);
    return YES;
}

/* The previous submission has completed. Keep the chain and its temporal
   textures on this renderer, and let VICE composite the result as usual. */
- (BOOL)drawKoko:(ViceMetalFrame)frame upload:(id<MTLTexture>)upload
    output:(id<MTLTexture>)output command:(id<MTLCommandBuffer>)command
{
    const char *envPath = getenv("VICE_KOKO_PRESET");
    if (!envPath || !*envPath || !frame.display) return NO;
    /* Whole-pixel margins, equal on both sides: a picture of odd width centred
       in an even drawable (or the reverse) would sit half a pixel off, and the
       nearest sampling would drop and double columns of the phosphor mask. */
    unsigned width = (unsigned)(output.width - 2 * lround(output.width * (1 - frame.scaleX) * 0.5));
    unsigned height = (unsigned)(output.height - 2 * lround(output.height * (1 - frame.scaleY) * 0.5));
    if (width < 32 || height < 32) return NO;
    if (kokoPreset != frame.display) {
        if (kokoChain) {
            kokoError(libra_mtl_filter_chain_free(&kokoChain));
            kokoChain = NULL;
        }
        kokoPreset = frame.display;
        kokoBezel = -1;
        kokoFailed = NO;
    }
    if (kokoFailed) return NO;
    if (!kokoChain) {
        char presetPath[4096];
        if (!vice_koko_resolve_preset_path(envPath, frame.display, presetPath, sizeof(presetPath))) {
            goto failed;
        }
        libra_shader_preset_t preset = NULL;
        if (kokoError(libra_preset_create(presetPath, &preset)) ||
            kokoError(libra_mtl_filter_chain_create(&preset, queue, NULL, &kokoChain))) {
            goto failed;
        }
        NSLog(@"VICE koko-aio loaded %s, input %ux%u", presetPath, frame.width, frame.height);
    }
    if (kokoBezel != frame.bezel) {
        /* Presets shrink the tube to fit the cabinet when bezel is on. Disable
           that transform with the artwork so the tube fills the viewport. */
        float on = frame.bezel ? 1.0f : 0.0f;
        for (size_t i = 0; i < sizeof(vice_koko_artwork_params) / sizeof(vice_koko_artwork_params[0]); i++) {
            if (kokoError(libra_mtl_filter_chain_set_param(&kokoChain, vice_koko_artwork_params[i], on))) {
                goto failed;
            }
        }
        /* Only the 1084S preset ships a room/wall background image. */
        if (kokoError(libra_mtl_filter_chain_set_param(&kokoChain,
                "DO_BG_IMAGE", (frame.bezel && frame.display == 1) ? 1.0f : 0.0f))) {
            goto failed;
        }
        kokoBezel = frame.bezel;
    }
    if (kokoOutput.width != width || kokoOutput.height != height) {
        [kokoOutput release];
        kokoOutput = [[self offscreenWidth:width height:height] retain];
    }
    if (!kokoOutput || kokoError(libra_mtl_filter_chain_frame(&kokoChain, command,
            frame.sequence, upload, kokoOutput, NULL, NULL, NULL))) {
        goto failed;
    }
    return YES;
failed:
    NSLog(@"VICE koko-aio failed for preset %d, using native CRT", frame.display);
    kokoFailed = YES;
    return NO;
}
#endif
- (ViceMetalSubmission *)drawFrame:(ViceMetalFrame)frame texture:(id<MTLTexture>)output
    drawable:(id<CAMetalDrawable>)drawable target:(double)target
{
    [inflight wait];
    [inflight release];
    inflight = nil;
    double started = metal_now();
    id<MTLTexture> upload = [self offscreenWidth:frame.width height:frame.height];
    [upload replaceRegion:MTLRegionMake2D(0, 0, frame.width, frame.height) mipmapLevel:0
        withBytes:frame.pixels bytesPerRow:frame.width * 4];
    ViceMetalSubmission *submission = [[[ViceMetalSubmission alloc] init] autorelease];
    submission->frame = frame;
    submission->frame.pixels = NULL;
    submission->started = started;
    submission->command = [[queue commandBuffer] retain];
    BOOL nativeCRT = frame.crt && !frame.rotate;
#ifdef VICE_LIBRA
    if (nativeCRT && [self drawKoko:frame upload:upload output:output command:submission->command]) {
        upload = kokoOutput;
        nativeCRT = NO;
        /* composite exactly one texel per pixel */
        frame.scaleX = (float)kokoOutput.width / output.width;
        frame.scaleY = (float)kokoOutput.height / output.height;
    }
#endif
    if (nativeCRT) {
        [self drawCRT:frame upload:upload output:output command:submission->command];
    } else {
        crtActive = NO;
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = output;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.colorAttachments[0].clearColor = MTLClearColorMake(frame.background, frame.background, frame.background, 1);
        float vertices[4][4] = {{-1, 1, 0, 0}, {1, 1, 1, 0}, {-1, -1, 0, 1}, {1, -1, 1, 1}};
        for (int i = 0; i < 4; i++) {
            if (frame.flipX) vertices[i][2] = 1 - vertices[i][2];
            if (frame.flipY) vertices[i][3] = 1 - vertices[i][3];
            float x = vertices[i][0] * frame.scaleX;
            float y = vertices[i][1] * frame.scaleY;
            vertices[i][0] = frame.rotate ? y : x;
            vertices[i][1] = frame.rotate ? -x : y;
        }
        id<MTLRenderCommandEncoder> encoder = [submission->command renderCommandEncoderWithDescriptor:pass];
        [encoder setRenderPipelineState:output.pixelFormat == MTLPixelFormatRGBA8Unorm ? rgbaPipeline : bgraPipeline];
        [encoder setVertexBytes:vertices length:sizeof(vertices) atIndex:0];
        [encoder setFragmentTexture:upload atIndex:0];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        [encoder endEncoding];
    }
    [submission->command addCompletedHandler:^(id<MTLCommandBuffer> completed) {
        [submission->condition lock];
        submission->gpuTime = metal_now();
        submission->gpuSucceeded = completed.status == MTLCommandBufferStatusCompleted;
        submission->gpuDone = YES;
        [submission->condition broadcast];
        [submission->condition unlock];
    }];
    submission->submitted = metal_now();
    if (drawable) {
        [drawable addPresentedHandler:^(id<MTLDrawable> shown) {
            [submission->condition lock];
            submission->presented = shown.presentedTime * 1000.0;
            submission->presentationDone = YES;
            [submission->condition broadcast];
            [submission->condition unlock];
        }];
        if (target > 0) [submission->command presentDrawable:drawable atTime:target / 1000.0];
        else [submission->command presentDrawable:drawable];
    }
    [submission->command commit];
    submission->returned = metal_now();
    inflight = [submission retain];
    return submission;
}
- (ViceMetalSubmission *)presentFrame:(ViceMetalFrame)frame layer:(CAMetalLayer *)layer target:(double)target
{
    [inflight wait];
    id<CAMetalDrawable> drawable = [layer nextDrawable];
    if (!drawable) {
        unavailable++;
        return nil;
    }
    return [self drawFrame:frame texture:drawable.texture drawable:drawable target:target];
}

typedef struct {
    float rect[4];
    float subframe;
    float subframes;
    float gamma;
    float persistence;
    float decay;
    float have_previous;
    float headroom;
    float linear_out;
} metal_beam_constants_t;

static NSString *const metalBeamShaderSource = @
    "#include <metal_stdlib>\n"
    "using namespace metal;\n"
    "struct BeamConstants {\n"
    "    float4 rect;\n"
    "    float subframe;\n"
    "    float subframes;\n"
    "    float gamma;\n"
    "    float persistence;\n"
    "    float decay;\n"
    "    float have_previous;\n"
    "    float headroom;\n"
    "    float linear_out;\n"
    "};\n"
    "struct BeamOut { float4 position [[position]]; };\n"
    "vertex BeamOut vice_beam_vs(uint vid [[vertex_id]]) {\n"
    "    float2 uv = float2(float((vid << 1) & 2), float(vid & 2));\n"
    "    BeamOut o;\n"
    "    o.position = float4(uv * 2.0 - 1.0, 0.0, 1.0);\n"
    "    return o;\n"
    "}\n"
    "static float3 srgb_to_linear(float3 c) {\n"
    "    c = clamp(c, 0.0, 1.0);\n"
    "    return select(pow((c + 0.055) / 1.055, float3(2.4)), c / 12.92, c <= 0.04045);\n"
    "}\n"
    "static float3 emitted(float3 t, float3 a, float3 h, float decay) {\n"
    "    return a * (min(t, h) + decay * (1.0 - exp(-max(t - h, 0.0) / decay)));\n"
    "}\n"
    "static float3 pulse(float3 c, float since, constant BeamConstants &u) {\n"
    "    float peak = max(u.headroom, 1.0);\n"
    "    float boost = u.linear_out > 0.5 ? min(peak, 2.5) : 1.0;\n"
    "    float3 energy = srgb_to_linear(c) * boost * u.subframes;\n"
    "    float3 h = float3(u.persistence);\n"
    "    float3 full = emitted(float3(u.subframes), float3(peak), h, u.decay);\n"
    "    float3 a = clamp(energy / max(full, float3(1e-6)), 0.0, peak);\n"
    "    float3 lo = h;\n"
    "    float3 hi = float3(u.subframes);\n"
    "    for (int i = 0; i < 14; i++) {\n"
    "        float3 mid = (lo + hi) * 0.5;\n"
    "        float3 more = step(emitted(float3(u.subframes), float3(peak), mid, u.decay), energy);\n"
    "        lo = mix(lo, mid, more);\n"
    "        hi = mix(mid, hi, more);\n"
    "    }\n"
    "    h = mix(h, (lo + hi) * 0.5, step(full, energy));\n"
    "    return emitted(float3(clamp(since + 1.0, 0.0, u.subframes)), a, h, u.decay)\n"
    "         - emitted(float3(clamp(since, 0.0, u.subframes)), a, h, u.decay);\n"
    "}\n"
    "fragment float4 vice_beam_fs(BeamOut in [[stage_in]],\n"
    "                             constant BeamConstants &u [[buffer(0)]],\n"
    "                             texture2d<float> source [[texture(0)]],\n"
    "                             texture2d<float> previous [[texture(1)]]) {\n"
    "    uint2 xy = uint2(in.position.xy);\n"
    "    float4 c = source.read(xy);\n"
    "    if (in.position.x < u.rect.x || in.position.x >= u.rect.z\n"
    "        || in.position.y < u.rect.y || in.position.y >= u.rect.w) {\n"
    "        if (u.linear_out > 0.5) return float4(srgb_to_linear(c.rgb), 1.0);\n"
    "        return c;\n"
    "    }\n"
    "    float3 p = u.have_previous > 0.5 ? previous.read(xy).rgb : c.rgb;\n"
    "    float beam = clamp((in.position.y - u.rect.y) / max(u.rect.w - u.rect.y, 1.0), 0.0, 1.0) * u.subframes;\n"
    "    float3 lit = pulse(c.rgb, u.subframe - beam, u) + pulse(p, u.subframe - beam + u.subframes, u);\n"
    "    if (u.linear_out > 0.5) return float4(clamp(lit, 0.0, max(u.headroom, 1.0)), 1.0);\n"
    "    return float4(pow(clamp(lit, 0.0, 1.0), float3(1.0 / u.gamma)), 1.0);\n"
    "}\n"
    "fragment float4 vice_hdr_blit_fs(BeamOut in [[stage_in]],\n"
    "                                 constant BeamConstants &u [[buffer(0)]],\n"
    "                                 texture2d<float> source [[texture(0)]]) {\n"
    "    float4 c = source.read(uint2(in.position.xy));\n"
    "    float3 lin = srgb_to_linear(c.rgb);\n"
    "    float boost = min(max(u.headroom, 1.0), 3.0);\n"
    "    return float4(lin * boost, 1.0);\n"
    "}\n";

- (BOOL)prepareBeamWidth:(unsigned int)width height:(unsigned int)height
{
    if (beamFailed || width == 0 || height == 0) return NO;
    if (!beamPipeline) {
        NSError *error = nil;
        id<MTLLibrary> lib = [device newLibraryWithSource:metalBeamShaderSource options:nil error:&error];
        id<MTLFunction> vs = [lib newFunctionWithName:@"vice_beam_vs"];
        id<MTLFunction> fs = [lib newFunctionWithName:@"vice_beam_fs"];
        id<MTLFunction> hfs = [lib newFunctionWithName:@"vice_hdr_blit_fs"];
        MTLRenderPipelineDescriptor *desc = [[MTLRenderPipelineDescriptor alloc] init];
        desc.vertexFunction = vs;
        desc.fragmentFunction = fs;
        desc.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        if (vs && fs) {
            beamPipeline = [device newRenderPipelineStateWithDescriptor:desc error:&error];
            desc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
            beamPipelineHDR = [device newRenderPipelineStateWithDescriptor:desc error:&error];
        }
        if (vs && hfs) {
            desc.fragmentFunction = hfs;
            desc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
            hdrBlitPipeline = [device newRenderPipelineStateWithDescriptor:desc error:&error];
        }
        [desc release];
        [vs release];
        [fs release];
        [hfs release];
        [lib release];
        if (!beamPipeline || !beamPipelineHDR || !hdrBlitPipeline) {
            NSLog(@"VICE Metal: CRT beam/HDR shader failed: %@", error);
            beamFailed = YES;
            return NO;
        }
    }
    if (!beamTexture[0] || beamTexture[0].width != width || beamTexture[0].height != height) {
        for (int i = 0; i < 2; i++) {
            [beamTexture[i] release];
            MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:
                MTLPixelFormatBGRA8Unorm width:width height:height mipmapped:NO];
            desc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            desc.storageMode = MTLStorageModePrivate;
            beamTexture[i] = [device newTextureWithDescriptor:desc];
            if (!beamTexture[i]) {
                beamFailed = YES;
                return NO;
            }
        }
        beamHavePrevious = NO;
    }
    return YES;
}

- (void)renderBeamSource:(ViceMetalFrame)frame
{
    ViceMetalSubmission *sub = [self drawFrame:frame texture:beamTexture[beamCurrent] drawable:nil target:0];
    [sub wait];
}

- (ViceMetalSubmission *)presentBeamSubframe:(int)subframe of:(int)subframes
    persistence:(int)persistence decay:(int)decay rect:(const float[4])rect
    headroom:(float)headroom hdr:(BOOL)hdr
    frame:(ViceMetalFrame)frame layer:(CAMetalLayer *)layer target:(double)target
{
    [inflight wait];
    [inflight release];
    inflight = nil;
    id<CAMetalDrawable> drawable = [layer nextDrawable];
    if (!drawable) {
        unavailable++;
        return nil;
    }
    double started = metal_now();
    ViceMetalSubmission *submission = [[[ViceMetalSubmission alloc] init] autorelease];
    submission->frame = frame;
    submission->frame.pixels = NULL;
    submission->started = started;
    submission->command = [[queue commandBuffer] retain];

    metal_beam_constants_t u;
    memcpy(u.rect, rect, sizeof(u.rect));
    u.subframe = (float)subframe;
    u.subframes = (float)subframes;
    u.gamma = 2.2f;
    u.persistence = (float)subframes * (float)persistence / 100.0f;
    u.decay = fmaxf((float)subframes * (float)decay / 100.0f, 0.001f);
    u.have_previous = (beamHavePrevious && beamPreviousSubframes == subframes) ? 1.0f : 0.0f;
    u.headroom = hdr ? fmaxf(headroom, 1.0f) : 1.0f;
    u.linear_out = hdr ? 1.0f : 0.0f;

    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = drawable.texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> encoder = [submission->command renderCommandEncoderWithDescriptor:pass];
    [encoder setRenderPipelineState:hdr ? beamPipelineHDR : beamPipeline];
    [encoder setFragmentBytes:&u length:sizeof(u) atIndex:0];
    [encoder setFragmentTexture:beamTexture[beamCurrent] atIndex:0];
    [encoder setFragmentTexture:beamTexture[beamCurrent ^ 1] atIndex:1];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];

    [submission->command addCompletedHandler:^(id<MTLCommandBuffer> completed) {
        [submission->condition lock];
        submission->gpuTime = metal_now();
        submission->gpuSucceeded = completed.status == MTLCommandBufferStatusCompleted;
        submission->gpuDone = YES;
        [submission->condition broadcast];
        [submission->condition unlock];
    }];
    submission->submitted = metal_now();
    [drawable addPresentedHandler:^(id<MTLDrawable> shown) {
        [submission->condition lock];
        submission->presented = shown.presentedTime * 1000.0;
        submission->presentationDone = YES;
        [submission->condition broadcast];
        [submission->condition unlock];
    }];
    if (target > 0) [submission->command presentDrawable:drawable atTime:target / 1000.0];
    else [submission->command presentDrawable:drawable];
    [submission->command commit];
    submission->returned = metal_now();
    inflight = [submission retain];
    return submission;
}

- (ViceMetalSubmission *)presentHDRBlitHeadroom:(float)headroom
    frame:(ViceMetalFrame)frame layer:(CAMetalLayer *)layer target:(double)target
{
    [inflight wait];
    [inflight release];
    inflight = nil;
    id<CAMetalDrawable> drawable = [layer nextDrawable];
    if (!drawable) {
        unavailable++;
        return nil;
    }
    double started = metal_now();
    ViceMetalSubmission *submission = [[[ViceMetalSubmission alloc] init] autorelease];
    submission->frame = frame;
    submission->frame.pixels = NULL;
    submission->started = started;
    submission->command = [[queue commandBuffer] retain];

    metal_beam_constants_t u;
    memset(&u, 0, sizeof(u));
    u.gamma = 2.2f;
    u.headroom = fmaxf(headroom, 1.0f);
    u.linear_out = 1.0f;

    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = drawable.texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> encoder = [submission->command renderCommandEncoderWithDescriptor:pass];
    [encoder setRenderPipelineState:hdrBlitPipeline];
    [encoder setFragmentBytes:&u length:sizeof(u) atIndex:0];
    [encoder setFragmentTexture:beamTexture[beamCurrent] atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];

    [submission->command addCompletedHandler:^(id<MTLCommandBuffer> completed) {
        [submission->condition lock];
        submission->gpuTime = metal_now();
        submission->gpuSucceeded = completed.status == MTLCommandBufferStatusCompleted;
        submission->gpuDone = YES;
        [submission->condition broadcast];
        [submission->condition unlock];
    }];
    submission->submitted = metal_now();
    [drawable addPresentedHandler:^(id<MTLDrawable> shown) {
        [submission->condition lock];
        submission->presented = shown.presentedTime * 1000.0;
        submission->presentationDone = YES;
        [submission->condition broadcast];
        [submission->condition unlock];
    }];
    if (target > 0) [submission->command presentDrawable:drawable atTime:target / 1000.0];
    else [submission->command presentDrawable:drawable];
    [submission->command commit];
    submission->returned = metal_now();
    inflight = [submission retain];
    return submission;
}

- (void)finishBeamFrame:(int)subframes
{
    beamCurrent ^= 1;
    beamHavePrevious = YES;
    beamPreviousSubframes = subframes;
}

- (void)resetBeamHistory
{
    beamHavePrevious = NO;
}
- (void)dealloc
{
    [inflight wait];
    [inflight release];
#ifdef VICE_LIBRA
    if (kokoChain) kokoError(libra_mtl_filter_chain_free(&kokoChain));
    [kokoOutput release];
#endif
    [rgbaPipeline release];
    [bgraPipeline release];
    [crtAfterglow release];
    [crtGlowH release];
    [crtGlowV release];
    [crtScreenRGBA release];
    [crtScreenBGRA release];
    for (int i = 0; i < 2; i++) {
        [crtHistory[i] release];
        [crtGlow[i] release];
        [beamTexture[i] release];
    }
    [beamPipeline release];
    [beamPipelineHDR release];
    [hdrBlitPipeline release];
    [crtPrevious release];
    [crtFieldTexture release];
    [queue release];
    [device release];
    [super dealloc];
}
@end

#ifndef VICE_METAL_TEST
#include <gdk/gdkquartz.h>
#include "lib.h"
#include "log.h"
#include "machine.h"
#include "mainlock.h"
#include "monitor.h"
#include "palette.h"
#include "render_queue.h"
#include "render_thread.h"
#include "screenshot.h"
#include "opengl_pacing.h"
#include "crt_shader_params.h"
#include "sysfile.h"
#include "ui.h"
#include "uistatusbar.h"
#include "vsync.h"
#include "vsyncapi.h"

NSView *gdk_quartz_window_get_nsview(GdkWindow *window);

typedef enum {
    METAL_CAPTURE_IDLE,
    METAL_CAPTURE_REQUESTED,
    METAL_CAPTURE_DONE,
    METAL_CAPTURE_FAILED
} metal_capture_state;

typedef struct {
    video_canvas_t *canvas;
    ViceMetalRenderer *renderer;
    NSView *view;
    CAMetalLayer *layer;
    render_thread_t thread;
    void *queue;
    opengl_pacing_t pacing;
    ViceMetalSubmission *feedback;
    NSMutableArray *pending;
    FILE *stats;
    unsigned int width, height, dropped;
    unsigned int emulated_width, emulated_height;
    unsigned int frame_width;
    int hscale;
    uint64_t present_id;
    float aspect;
    float background;
    BOOL stopping, redraw;
    backbuffer_t *last;
    pthread_mutex_t capture_lock;
    pthread_cond_t capture_cond;
    metal_capture_state capture_state;
    unsigned int capture_width, capture_height;
    uint8_t *capture_rgb;
    BOOL hdr_active;
} metal_context;

static BOOL metal_capture_frame(metal_context *context, ViceMetalFrame frame,
    unsigned int width, unsigned int height, uint8_t *rgb)
{
    if (!frame.crt || frame.rotate || !width || !height) return NO;
    float aspect = (frame.shader.rect[2] - frame.shader.rect[0]) /
        (frame.shader.rect[3] - frame.shader.rect[1]);
    float pic_w = fminf(width, height * aspect);
    float pic_h = pic_w / aspect;
    frame.scaleX = pic_w / width;
    frame.scaleY = pic_h / height;
    frame.background = 0;
    frame.shader.rect[0] = (width - pic_w) * 0.5f;
    frame.shader.rect[1] = (height - pic_h) * 0.5f;
    frame.shader.rect[2] = frame.shader.rect[0] + pic_w;
    frame.shader.rect[3] = frame.shader.rect[1] + pic_h;
    memset(frame.shader.bg, 0, sizeof(frame.shader.bg));
    frame.shader.bg[3] = 1;
    frame.shader.sharpness = fmaxf(1, pic_w / frame.width * 0.5f);
    pthread_mutex_lock(&context->canvas->lock);
    video_render_config_t *config = context->canvas->videoconfig;
    int size = config->crt_shader_mask_size;
    if (size != 2 && size != 3 && size != 4 && size != 6) size = 3;
    crt_shader_mask_t mask;
    crt_shader_mask_params(frame.shader.mono ? 0 : config->crt_shader_mask_type,
        config->crt_shader_mask, size, config->crt_shader_bloom, pic_h, &mask);
    frame.shader.mask_bend = (float)config->crt_shader_mask_bend;
    pthread_mutex_unlock(&context->canvas->lock);
    frame.shader.mask_type = mask.type; frame.shader.mask_size = mask.size;
    frame.shader.mask_dark = mask.dark; frame.shader.mask_light = mask.light; frame.shader.mask_spill = mask.spill;
    id<MTLTexture> output = [context->renderer offscreenWidth:width height:height];
    ViceMetalSubmission *submission = [context->renderer drawFrame:frame texture:output drawable:nil target:0];
    if (!submission.commandSucceeded) return NO;
    unsigned char *pixels = lib_malloc((size_t)width * height * 4);
    [output getBytes:pixels bytesPerRow:width * 4 fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0];
    for (size_t i = 0; i < (size_t)width * height; i++) memcpy(rgb + i * 3, pixels + i * 4, 3);
    lib_free(pixels);
    return YES;
}

static void metal_flush_stats(metal_context *context, BOOL final)
{
    double deadline = metal_now() + (final ? 500 : 0);
    do {
        while (context->pending.count) {
            ViceMetalSubmission *record = [context->pending objectAtIndex:0];
            [record->condition lock];
            BOOL resolved = record->gpuDone && record->presentationDone;
            BOOL gpuFailed = record->gpuDone && !record->gpuSucceeded && !record->unavailable;
            double presented = record->presented;
            double gpu = record->gpuTime;
            [record->condition unlock];
            if (!resolved && (final ? metal_now() < deadline : metal_now() < record->submitted + 500)) break;
            ViceMetalFrame f = record->frame;
            fprintf(context->stats, "%c,%.6f,%.6f,%.6f,%.6f,%u,%u,%.6f,%llu,%.6f,%.6f,%s,%llu\n",
                f.kind, f.completed, f.target, record->submitted, record->returned,
                f.queued, f.dropped, 1000 / f.nominal, (unsigned long long)f.sequence,
                gpu, presented, gpuFailed ? "gpu_error" : record->unavailable ? "unavailable" :
                    resolved ? (presented > 0 ? "presented" : "unpresented") : "unresolved",
                (unsigned long long)f.presentID);
            [context->pending removeObjectAtIndex:0];
        }
        if (!final || !context->pending.count) break;
        [NSThread sleepForTimeInterval:0.001];
    } while (YES);
    if (context->stats) fflush(context->stats);
}

static ViceMetalSubmission *metal_submit(metal_context *context, ViceMetalFrame frame,
                                         CAMetalLayer *layer)
{
    ViceMetalSubmission *record = [context->renderer presentFrame:frame layer:layer target:frame.target];
    ViceMetalSubmission *submitted = record;
    if (!record && context->stats) {
        record = [[[ViceMetalSubmission alloc] init] autorelease];
        record->frame = frame;
        record->frame.pixels = NULL;
        record->submitted = record->returned = metal_now();
        record->gpuDone = record->presentationDone = record->unavailable = YES;
    }
    if (record && context->stats) [context->pending addObject:record];
    return submitted;
}

static void metal_worker(void *job_data, void *pool_data)
{
    metal_context *context = pool_data;
    video_canvas_t *canvas = context->canvas;
    render_job_t job = (render_job_t)vice_ptr_to_int(job_data);
    @autoreleasepool {
        if (job == render_thread_init) {
            archdep_thread_init();
            return;
        }
        if (context->feedback) {
            ViceMetalSubmission *previous = context->feedback;
            [previous wait];
            if (previous->frame.planned > 0) {
                opengl_pacing_ready(&context->pacing, previous->frame.planned,
                    previous->frame.completed, previous->gpuTime - previous->started);
            }
            [previous release];
            context->feedback = nil;
        }
        metal_flush_stats(context, job == render_thread_shutdown);
        if (job == render_thread_shutdown) {
            archdep_thread_shutdown();
            return;
        }
        pthread_mutex_lock(&canvas->lock);
        if (context->stopping) {
            pthread_mutex_unlock(&canvas->lock);
            return;
        }
        backbuffer_t *buffer = render_queue_dequeue_for_display(context->queue);
        BOOL is_new = buffer != NULL;
        if (buffer) {
            if (context->last) render_queue_return_to_pool(context->queue, context->last);
            context->last = buffer;
        } else {
            context->redraw = NO;
            buffer = context->last;
        }
        if (!buffer || !context->layer || context->width == 0 || context->height == 0) {
            pthread_mutex_unlock(&canvas->lock);
            return;
        }
        ViceMetalFrame frame = {.pixels = buffer->pixel_data, .width = buffer->width,
            .height = buffer->height, .scaleX = 1, .scaleY = 1,
            .flipX = canvas->videoconfig->flipx, .flipY = canvas->videoconfig->flipy,
            .rotate = canvas->videoconfig->rotate, .sequence = buffer->sequence,
            .field = buffer->interlace_field,
            .presentID = ++context->present_id,
            .background = context->background,
            .completed = buffer->completed_time_ms, .kind = is_new ? 'N' : 'D',
            .queued = render_queue_length(context->queue), .dropped = context->dropped};
        context->frame_width = buffer->width;
        double refresh = vsync_get_refresh_frequency();
        frame.nominal = refresh > 1 ? 1000 / refresh : 20;
        BOOL paced = canvas->videoconfig->vsync && canvas->videoconfig->frame_pacing
                     && !vsync_get_warp_mode();
        int doubling = canvas->videoconfig->frame_doubling;
        int beam_sim = canvas->videoconfig->crt_beam_sim;
        int beam_when = canvas->videoconfig->crt_beam_sim_when;
        int beam_persistence = canvas->videoconfig->crt_beam_persistence;
        int beam_decay = canvas->videoconfig->crt_beam_decay;
        BOOL beam_fullscreen = canvas->videoconfig->fullscreen_enabled != 0;
        BOOL want_hdr = canvas->videoconfig->crt_shader_hdr != 0;
        float vw = context->width, vh = context->height;
        if (canvas->videoconfig->aspect_mode != VIDEO_ASPECT_MODE_NONE && vw > 0 && vh > 0) {
            float viewport = frame.rotate ? vh / vw : vw / vh;
            float aspect = (float)buffer->width / buffer->hscale / buffer->height;
            aspect *= canvas->videoconfig->aspect_mode == VIDEO_ASPECT_MODE_TRUE ?
                buffer->pixel_aspect_ratio : canvas->videoconfig->aspect_ratio;
            if (aspect < viewport) frame.scaleX = aspect / viewport;
            else frame.scaleY = viewport / aspect;
        }
        canvas->screen_display_w = vw * (frame.rotate ? frame.scaleY : frame.scaleX);
        canvas->screen_display_h = vh * (frame.rotate ? frame.scaleX : frame.scaleY);
        canvas->screen_origin_x = (vw - canvas->screen_display_w) / 2;
        canvas->screen_origin_y = (vh - canvas->screen_display_h) / 2;
        frame.crt = canvas->videoconfig->filter == VIDEO_FILTER_GPU;
        if (frame.crt) {
            video_render_config_t *config = canvas->videoconfig;
            crt_shader_constants_t *p = &frame.shader;
            float width = context->layer.drawableSize.width;
            float height = context->layer.drawableSize.height;
            p->rect[0] = width * (1 - frame.scaleX) * 0.5f;
            p->rect[1] = height * (1 - frame.scaleY) * 0.5f;
            p->rect[2] = width - p->rect[0];
            p->rect[3] = height - p->rect[1];
            p->bg[0] = p->bg[1] = p->bg[2] = frame.background;
            p->bg[3] = 1;
            p->flip[0] = frame.flipX != 0;
            p->flip[1] = frame.flipY != 0;
            p->gamma = 2.2f;
            p->interlaced = buffer->interlaced;
            p->mono = crt_shader_monitor_tint(config->crt_shader_monitor, p->tint);
            float decay[3];
            crt_shader_afterglow_decay(config->crt_shader_afterglow,
                p->mono ? 0 : config->crt_shader_afterglow_colour, frame.nominal, decay);
            p->decay = decay[0]; p->decay_g = decay[1]; p->decay_b = decay[2];
            p->curvature = config->crt_shader_curved ? config->crt_shader_curvature * 0.0012f : 0;
            p->corner = config->crt_shader_corner * 0.0012f;
            p->edge_bow = config->crt_shader_curved ? config->crt_shader_edge_bow * 0.0012f : 0;
            p->scanlines = config->crt_shader_scanlines * 0.01f;
            p->sharpness = fmaxf(1, width * frame.scaleX / frame.width * 0.5f);
            crt_shader_beam_sigmas(config->crt_shader_beam_width, config->crt_shader_beam_grow,
                &p->beam_dark, &p->beam_bright);
            crt_shader_mask_t mask;
            crt_shader_mask_params(p->mono ? 0 : config->crt_shader_mask_type, config->crt_shader_mask,
                config->crt_shader_mask_size, config->crt_shader_bloom, height * frame.scaleY, &mask);
            p->mask_type = mask.type; p->mask_size = mask.size;
            p->mask_dark = mask.dark; p->mask_light = mask.light; p->mask_spill = mask.spill;
            p->mask_bend = (float)config->crt_shader_mask_bend;
            p->halation = config->crt_shader_halation * 0.005f;
            p->vignette = config->crt_shader_vignette * 0.01f;
#ifdef VICE_LIBRA
            frame.display = config->crt_shader_display;
            frame.bezel = config->crt_shader_bezel;
#endif
            p->hscale = buffer->hscale;
            p->convergence = p->mono ? 0 : config->crt_shader_convergence * 0.01f;
        }
        CAMetalLayer *layer = [context->layer retain];
        pthread_mutex_unlock(&canvas->lock);
        if (is_new && paced) {
            frame.target = opengl_pacing_schedule(&context->pacing, frame.completed,
                frame.queued, metal_now(), frame.nominal, RENDER_QUEUE_MAX_BACKBUFFERS);
            frame.planned = context->pacing.planned_ms;
        } else {
            opengl_pacing_stop(&context->pacing);
        }
        unsigned int drawable_count = opengl_pacing_metal_drawable_count(
            &context->pacing, doubling, is_new && paced);
        int beam_subframes = 0;
        if (is_new && paced && beam_sim && (beam_when == 0 || beam_fullscreen)) {
            int display_hz = context->pacing.display_hz;
            if (display_hz > 1 && frame.nominal > 0) {
                int sf = (int)floor(display_hz * frame.nominal / (1000.0 * 1.1));
                if (sf > 8) sf = 8;
                if (sf >= 2) beam_subframes = sf;
            }
        }
        unsigned int dw = (unsigned int)layer.drawableSize.width;
        unsigned int dh = (unsigned int)layer.drawableSize.height;
        BOOL use_hdr = want_hdr && [context->renderer prepareBeamWidth:dw height:dh];
        if (use_hdr != context->hdr_active) {
            if (use_hdr) {
                layer.pixelFormat = MTLPixelFormatRGBA16Float;
                layer.wantsExtendedDynamicRangeContent = YES;
                CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearSRGB);
                layer.colorspace = cs;
                CGColorSpaceRelease(cs);
            } else {
                layer.wantsExtendedDynamicRangeContent = NO;
                layer.colorspace = nil;
                layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
            }
            context->hdr_active = use_hdr;
        }
        float headroom = 1.0f;
        if (use_hdr) {
            __block float detected = 1.0f;
            if ([NSThread isMainThread]) {
                NSScreen *scr = context->view.window.screen ?: [NSScreen mainScreen];
                if (scr) {
                    detected = (float)fmax(1.0, scr.maximumExtendedDynamicRangeColorComponentValue);
                }
            } else {
                dispatch_sync(dispatch_get_main_queue(), ^{
                    NSScreen *scr = context->view.window.screen ?: [NSScreen mainScreen];
                    if (scr) {
                        detected = (float)fmax(1.0, scr.maximumExtendedDynamicRangeColorComponentValue);
                    }
                });
            }
            headroom = detected;
        }
        if (beam_subframes >= 2 && [context->renderer prepareBeamWidth:dw height:dh]) {
            if (layer.maximumDrawableCount != 3) {
                layer.maximumDrawableCount = 3;
            }
            [context->renderer renderBeamSource:frame];
            float pic_w = (float)dw * frame.scaleX;
            float pic_h = (float)dh * frame.scaleY;
            float rect[4] = {
                ((float)dw - pic_w) * 0.5f,
                ((float)dh - pic_h) * 0.5f,
                ((float)dw + pic_w) * 0.5f,
                ((float)dh + pic_h) * 0.5f
            };
            double base_target = frame.target;
            for (int sf = 0; sf < beam_subframes; sf++) {
                ViceMetalFrame sf_frame = frame;
                sf_frame.kind = sf == 0 ? 'N' : 'R';
                sf_frame.target = base_target + sf * context->pacing.period_ms / beam_subframes;
                sf_frame.planned = sf == 0 ? frame.planned : 0;
                sf_frame.presentID = sf == 0 ? frame.presentID : ++context->present_id;
                ViceMetalSubmission *record = [context->renderer presentBeamSubframe:sf
                    of:beam_subframes persistence:beam_persistence decay:beam_decay
                    rect:rect headroom:headroom hdr:use_hdr
                    frame:sf_frame layer:layer target:sf_frame.target];
                if (sf == 0 && record) {
                    [context->feedback release];
                    context->feedback = [record retain];
                }
            }
            [context->renderer finishBeamFrame:beam_subframes];
        } else if (use_hdr) {
            [context->renderer resetBeamHistory];
            if (layer.maximumDrawableCount != drawable_count) {
                layer.maximumDrawableCount = drawable_count;
            }
            [context->renderer renderBeamSource:frame];
            ViceMetalSubmission *record = [context->renderer presentHDRBlitHeadroom:headroom
                frame:frame layer:layer target:frame.target];
            if (record) {
                [context->feedback release];
                context->feedback = [record retain];
            }
        } else {
            [context->renderer resetBeamHistory];
            if (layer.maximumDrawableCount != drawable_count) {
                layer.maximumDrawableCount = drawable_count;
            }
            ViceMetalSubmission *record = metal_submit(context, frame, layer);
            context->feedback = [record retain];
            if (drawable_count == 3) {
                frame.kind = 'R';
                frame.target += context->pacing.period_ms * 0.5;
                frame.planned = 0;
                if (metal_now() < frame.target) {
                    frame.presentID = ++context->present_id;
                    metal_submit(context, frame, layer);
                }
            }
        }
        pthread_mutex_lock(&context->capture_lock);
        if (context->capture_state == METAL_CAPTURE_REQUESTED) {
            context->capture_state = metal_capture_frame(context, frame, context->capture_width,
                context->capture_height, context->capture_rgb) ? METAL_CAPTURE_DONE : METAL_CAPTURE_FAILED;
            pthread_cond_signal(&context->capture_cond);
        }
        pthread_mutex_unlock(&context->capture_lock);
        if (is_new && frame.crt && screenshot_shader_stream_active()) {
            uint8_t *slot = screenshot_shader_stream_slot();
            if (slot) {
                if (metal_capture_frame(context, frame, SCREENSHOT_SHADER_WIDTH, SCREENSHOT_SHADER_HEIGHT, slot))
                    screenshot_shader_stream_commit(slot, buffer->frame_tag);
                else screenshot_shader_stream_cancel(slot);
            }
        }
        [layer release];
    }
}

static void metal_layout(GtkWidget *widget, GtkAllocation *allocation, gpointer data)
{
    video_canvas_t *canvas = data;
    metal_context *context = canvas->renderer_context;
    GtkAllocation area;
    gtk_widget_get_allocation(canvas->event_box, &area);
    GdkWindow *window = gtk_widget_get_window(canvas->event_box);
    if (!window || !context->view) return;
    NSView *parent = gdk_quartz_window_get_nsview(window);
    if (!parent || !context->view) return;
    NSRect rect = NSMakeRect(area.x, area.y, area.width, area.height);
    if (!parent.isFlipped) rect.origin.y = parent.frame.size.height - area.y - area.height;
    [context->view setFrame:rect];
    NSSize backing = [context->view convertSizeToBacking:rect.size];
    pthread_mutex_lock(&canvas->lock);
    context->width = area.width;
    context->height = area.height;
    context->background = ui_is_fullscreen_from_canvas(canvas) ? 0 : 0.5f;
    context->layer.contentsScale = context->view.window.backingScaleFactor;
    context->layer.drawableSize = backing;
    pthread_mutex_unlock(&canvas->lock);
}

static void metal_realize(GtkWidget *widget, gpointer data)
{
    video_canvas_t *canvas = data;
    metal_context *context = canvas->renderer_context;
    NSView *parent = gdk_quartz_window_get_nsview(gtk_widget_get_window(widget));
    context->view = [[NSView alloc] initWithFrame:NSZeroRect];
    context->layer = [[CAMetalLayer alloc] init];
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    context->layer.device = device;
    [device release];
    context->layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    context->layer.framebufferOnly = YES;
    context->layer.maximumDrawableCount = 2;
    CGColorSpaceRef colorspace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    context->layer.colorspace = colorspace;
    CGColorSpaceRelease(colorspace);
    context->view.wantsLayer = YES;
    context->view.layer = context->layer;
    [parent addSubview:context->view];
    metal_layout(widget, NULL, canvas);
    context->thread = render_thread_create(metal_worker, context);
    g_signal_connect_unlocked(gtk_widget_get_toplevel(widget), "size-allocate", G_CALLBACK(metal_layout), canvas);
}

static void metal_unrealize(GtkWidget *widget, gpointer data)
{
    video_canvas_t *canvas = data;
    metal_context *context = canvas->renderer_context;
    g_signal_handlers_disconnect_by_func(gtk_widget_get_toplevel(widget), G_CALLBACK(metal_layout), canvas);
    pthread_mutex_lock(&canvas->lock);
    context->stopping = YES;
    pthread_mutex_unlock(&canvas->lock);
    if (context->thread) {
        render_thread_initiate_shutdown(context->thread);
        render_thread_join(context->thread);
        context->thread = NULL;
    }
    [context->view removeFromSuperview];
    [context->view release];
    context->view = nil;
    [context->layer release];
    context->layer = nil;
}

static void metal_initialise(video_canvas_t *canvas)
{
    metal_context *context = lib_calloc(1, sizeof(*context));
    char *path = NULL;
    FILE *shader = sysfile_open("vice.metallib", "Metal", &path, "rb");
    if (!shader) shader = sysfile_open("nearest.metal", "Metal", &path, "rb");
    if (shader) fclose(shader);
    NSError *error = nil;
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    NSString *shaderPath = path ? @(path) : @"";
    context->renderer = [[ViceMetalRenderer alloc] initWithDevice:device
        shaderPath:shaderPath error:&error];
    if (context->renderer && ![shaderPath.pathExtension isEqualToString:@"metallib"] &&
        ![context->renderer loadCRTFromDirectory:shaderPath.stringByDeletingLastPathComponent error:&error]) {
        [context->renderer release];
        context->renderer = nil;
        if (!error) error = [NSError errorWithDomain:@"VICE Metal" code:2
            userInfo:@{NSLocalizedDescriptionKey: @"Metal CRT shader sources are unavailable"}];
    }
    [device release];
    lib_free(path);
    if (!context->renderer) {
        NSString *reason = [[error.localizedDescription componentsSeparatedByCharactersInSet:
            NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
        log_message(LOG_DEFAULT, "Metal initialization failed: %s; using OpenGL",
            reason.UTF8String);
        lib_free(context);
        canvas->renderer_backend = &vice_opengl_backend;
        vice_opengl_backend.initialise(canvas);
        return;
    }
    context->canvas = canvas;
    pthread_mutex_init(&context->capture_lock, NULL);
    pthread_cond_init(&context->capture_cond, NULL);
    context->queue = render_queue_create();
    context->pending = [[NSMutableArray alloc] init];
    opengl_pacing_init(&context->pacing);
    const char *stats = getenv("VICE_PRESENT_STATS");
    if (stats && *stats) {
        char *filename = g_strdup_printf("%s.canvas%d.csv", stats, canvas->window_index);
        context->stats = fopen(filename, "w");
        if (context->stats) fprintf(context->stats,
            "kind,completed_ms,target_ms,ready_ms,done_ms,queued,dropped,emulated_hz,frame_id,gpu_ms,presented_ms,status,present_id\n");
        else log_error(LOG_DEFAULT, "Metal: cannot write present stats to %s", filename);
        g_free(filename);
    }
    canvas->renderer_context = context;
    g_signal_connect(canvas->event_box, "realize", G_CALLBACK(metal_realize), canvas);
    g_signal_connect(canvas->event_box, "unrealize", G_CALLBACK(metal_unrealize), canvas);
    g_signal_connect_unlocked(canvas->event_box, "size-allocate", G_CALLBACK(metal_layout), canvas);
}

static void metal_update(video_canvas_t *canvas, unsigned int width, unsigned int height)
{
    pthread_mutex_lock(&canvas->lock);
    metal_context *context = canvas->renderer_context;
    context->frame_width = width;
    context->emulated_width = width;
    context->emulated_height = height;
    context->hscale = video_half_pixel_scale(canvas->videoconfig);
    context->aspect = canvas->geometry->pixel_aspect_ratio;
    pthread_mutex_unlock(&canvas->lock);
}

static void metal_refresh(video_canvas_t *canvas, unsigned int xs, unsigned int ys,
    unsigned int xi, unsigned int yi, unsigned int width, unsigned int height)
{
    pthread_mutex_lock(&canvas->lock);
    metal_context *context = canvas->renderer_context;
    if (!context || context->stopping || !context->thread) {
        pthread_mutex_unlock(&canvas->lock);
        return;
    }
    unsigned int w = context->emulated_width;
    unsigned int h = context->emulated_height;
    backbuffer_t *buffer = render_queue_get_from_pool(context->queue, w * h * 4);
    if (!buffer) {
        context->dropped++;
        pthread_mutex_unlock(&canvas->lock);
        return;
    }
    buffer->width = w;
    buffer->height = h;
    buffer->pixel_aspect_ratio = context->aspect;
    buffer->hscale = context->hscale;
    buffer->interlaced = canvas->videoconfig->interlaced;
    buffer->interlace_field = canvas->videoconfig->interlace_field;
    buffer->frame_tag = screenshot_frame_counter();
    video_canvas_render(canvas, buffer->pixel_data, width, height, xs, ys, xi, yi, w * 4);
    buffer->completed_time_ms = metal_now();
    render_queue_enqueue_for_display(context->queue, buffer);
    render_thread_push_job(context->thread, render_thread_render);
    pthread_mutex_unlock(&canvas->lock);
}

static void metal_redraw(GdkFrameClock *clock, video_canvas_t *canvas)
{
    ui_update_statusbars();
    pthread_mutex_lock(&canvas->lock);
    metal_context *context = canvas->renderer_context;
    if (context && context->layer) context->layer.displaySyncEnabled = canvas->videoconfig->vsync && !vsync_get_warp_mode();
    if (@available(macOS 12.0, *)) {
        if (context && context->view.window.screen) {
            context->pacing.display_hz = (int)context->view.window.screen.maximumFramesPerSecond;
        }
    }
    if (context && context->thread && !context->stopping && !context->redraw &&
        (ui_pause_active() || monitor_is_inside_monitor() || machine_is_jammed())) {
        context->redraw = YES;
        render_thread_push_job(context->thread, render_thread_render);
    }
    pthread_mutex_unlock(&canvas->lock);
}

static void metal_destroy(video_canvas_t *canvas)
{
    metal_context *context = canvas->renderer_context;
    if (context->view) metal_unrealize(canvas->event_box, canvas);
    if (context->last) render_queue_return_to_pool(context->queue, context->last);
    render_queue_destroy(context->queue);
    [context->renderer release];
    [context->pending release];
    if (context->stats) fclose(context->stats);
    pthread_mutex_destroy(&context->capture_lock);
    pthread_cond_destroy(&context->capture_cond);
    lib_free(context);
    canvas->renderer_context = NULL;
}

static void metal_palette(video_canvas_t *canvas)
{
    if (!canvas->palette) return;
    video_render_color_tables_t *tables = &canvas->videoconfig->color_tables;
    for (unsigned int i = 0; i < canvas->palette->num_entries; i++) {
        palette_entry_t color = canvas->palette->entries[i];
        uint32_t rgba = color.red | (color.green << 8) | (color.blue << 16) | (0xffU << 24);
        video_render_setphysicalcolor(canvas->videoconfig, i, rgba, 32);
    }
    for (int i = 0; i < 256; i++) video_render_setrawrgb(tables, i, i, i << 8, i << 16);
    video_render_setrawalpha(tables, 0xffU << 24);
    video_render_initraw(canvas->videoconfig);
}

unsigned int vice_metal_frame_width(video_canvas_t *canvas)
{
    metal_context *context = canvas->renderer_context;
    return context->frame_width;
}

static int metal_capture_shader(video_canvas_t *canvas, unsigned int width,
    unsigned int height, uint8_t *rgb)
{
    metal_context *context = canvas->renderer_context;
    if (!context || canvas->videoconfig->filter != VIDEO_FILTER_GPU) return -1;
    pthread_mutex_lock(&context->capture_lock);
    context->capture_width = width;
    context->capture_height = height;
    context->capture_rgb = rgb;
    context->capture_state = METAL_CAPTURE_REQUESTED;
    pthread_mutex_lock(&canvas->lock);
    if (context->thread) render_thread_push_job(context->thread, render_thread_render);
    pthread_mutex_unlock(&canvas->lock);
    struct timespec deadline;
    clock_gettime(CLOCK_REALTIME, &deadline);
    deadline.tv_sec += 2;
    while (context->capture_state == METAL_CAPTURE_REQUESTED) {
        if (pthread_cond_timedwait(&context->capture_cond, &context->capture_lock, &deadline) != 0) break;
    }
    int result = context->capture_state == METAL_CAPTURE_DONE ? 0 : -1;
    context->capture_state = METAL_CAPTURE_IDLE;
    context->capture_rgb = NULL;
    pthread_mutex_unlock(&context->capture_lock);
    return result;
}

vice_renderer_backend_t vice_metal_backend = {
    metal_initialise, metal_update, metal_destroy, metal_refresh, metal_redraw, metal_palette, metal_capture_shader
};
#endif

// The native sky: see sky.h. Phase 1 (6b695): the layer under the web view,
// the display link on a render thread, the frame-pacing stats.
#import "sky.h"
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreVideo/CoreVideo.h>
#include <mach/mach_time.h>
#include <algorithm>
#include <atomic>
#include <mutex>
#include <vector>
#include "sky_msl.hpp"

using namespace concorde::mac;

static NSString* S_MSL() { return [NSString stringWithUTF8String:SKY_MSL]; }

static double now_s() {
  static mach_timebase_info_data_t tb;
  if (!tb.denom) mach_timebase_info(&tb);
  return (double)mach_absolute_time() * tb.numer / tb.denom * 1e-9;
}

// ---------------------------------------------------------------- the view

@interface CCSkyView : NSView
@end
@implementation CCSkyView
- (instancetype)initWithFrame:(NSRect)f {
  if ((self = [super initWithFrame:f])) self.wantsLayer = YES;
  return self;
}
- (CALayer*)makeBackingLayer {
  return [CAMetalLayer layer];
}
- (BOOL)wantsUpdateLayer {
  return YES;
}
// never takes a click: every event goes to the web view above it
- (NSView*)hitTest:(NSPoint)p {
  return nil;
}
- (BOOL)acceptsFirstResponder {
  return NO;
}
- (BOOL)mouseDownCanMoveWindow {
  return NO;
}
@end

// ----------------------------------------------------------------- stats

namespace {
struct Series {
  std::vector<double> v;
  void add(double x) {
    if (v.size() < 20000) v.push_back(x);
  }
  NSDictionary* summary(double lateAbove) const {
    if (v.empty()) return @{@"n" : @0};
    std::vector<double> s = v;
    std::sort(s.begin(), s.end());
    auto pc = [&](double p) { return s[std::min(s.size() - 1, (size_t)(p * s.size()))]; };
    double sum = 0;
    int late = 0;
    for (double x : s) {
      sum += x;
      if (lateAbove > 0 && x > lateAbove) late++;
    }
    return @{@"n" : @(s.size()), @"mean" : @(sum / s.size()), @"p50" : @(pc(.5)), @"p95" : @(pc(.95)),
             @"p99" : @(pc(.99)), @"max" : @(s.back()), @"late" : @(late)};
  }
};
}  // namespace

// ------------------------------------------------------------------- sky

@interface CCSky () {
  id<MTLDevice> _dev;
  id<MTLCommandQueue> _q;
  id<MTLRenderPipelineState> _pPattern;
  CCSkyView* _view;
  CAMetalLayer* _layer;
  NSThread* _thread;
  CADisplayLink* _link API_AVAILABLE(macos(14.0));
  CVDisplayLinkRef _cvlink;
  std::atomic<bool> _run;
  std::mutex _mu;
  Series _tick, _present, _cpu, _gpu;
  double _lastTick, _lastPresent, _t0;
  double _period;       // the display link's own frame period, s
  uint64_t _frames, _presentCalls, _presentZero;
  float _renderScale;
}
@end

@implementation CCSky

- (instancetype)initInView:(NSView*)box below:(NSView*)web error:(NSString**)error {
  if ((self = [super init])) {
    _dev = MTLCreateSystemDefaultDevice();
    if (!_dev) {
      if (error) *error = @"no Metal device";
      return nil;
    }
    _q = [_dev newCommandQueue];
    NSError* e = nil;
    MTLCompileOptions* co = [MTLCompileOptions new];
    id<MTLLibrary> lib = [_dev newLibraryWithSource:S_MSL() options:co error:&e];
    if (!lib) {
      if (error) *error = [NSString stringWithFormat:@"shader: %@", e.localizedDescription];
      return nil;
    }
    MTLRenderPipelineDescriptor* d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [lib newFunctionWithName:@"sky_vs"];
    d.fragmentFunction = [lib newFunctionWithName:@"pattern_fs"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    _pPattern = [_dev newRenderPipelineStateWithDescriptor:d error:&e];
    if (!_pPattern) {
      if (error) *error = [NSString stringWithFormat:@"pipeline: %@", e.localizedDescription];
      return nil;
    }
    _view = [[CCSkyView alloc] initWithFrame:box.bounds];
    _view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _layer = (CAMetalLayer*)_view.layer;
    _layer.device = _dev;
    _layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    _layer.opaque = YES;                  // the sky is the bottom of the stack: no blending in the compositor
    _layer.framebufferOnly = NO;          // readable, for stills
    _layer.maximumDrawableCount = 3;
    _layer.magnificationFilter = kCAFilterLinear;
    _layer.contentsGravity = kCAGravityResize;
    _scene = @"pattern";
    _renderScale = 1.0f;
    [box addSubview:_view positioned:NSWindowBelow relativeTo:web];
    [self sizeDrawable];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(frameChanged:)
                                                 name:NSViewFrameDidChangeNotification object:_view];
    _view.postsFrameChangedNotifications = YES;
  }
  return self;
}

- (NSView*)view { return _view; }
- (NSString*)gpuName { return _dev.name; }

- (void)frameChanged:(NSNotification*)n { [self sizeDrawable]; }

// the page renders its sky at one pixel per CSS pixel (Full: 1.5), upscaled
// by the compositor; the native sky does the same, which is most of its cost
- (void)sizeDrawable {
  CGFloat back = _view.window ? _view.window.backingScaleFactor : (NSScreen.mainScreen ? NSScreen.mainScreen.backingScaleFactor : 2.0);
  CGFloat s = std::min<CGFloat>(back, _renderScale);
  NSSize b = _view.bounds.size;
  _layer.contentsScale = back;
  _layer.drawableSize = CGSizeMake(std::max<CGFloat>(2, round(b.width * s)), std::max<CGFloat>(2, round(b.height * s)));
}

- (void)applyState:(NSDictionary*)st {}

- (void)start {
  if (_run.exchange(true)) return;
  [self resetStats];
  _thread = [[NSThread alloc] initWithTarget:self selector:@selector(renderMain) object:nil];
  _thread.name = @"concorde.sky";
  _thread.qualityOfService = NSQualityOfServiceUserInteractive;
  if (@available(macOS 14.0, *)) {
    _link = [_view displayLinkWithTarget:self selector:@selector(tick:)];
    // the full range: the system picks the screen's own rate (120 on ProMotion)
    _link.preferredFrameRateRange = CAFrameRateRangeMake(60, 120, 120);
  }
  else {
    // before macOS 14 there is no view display link: the CoreVideo one, same job
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CVDisplayLinkCreateWithActiveCGDisplays(&_cvlink);
    CVDisplayLinkSetOutputHandler(_cvlink, ^CVReturn(CVDisplayLinkRef, const CVTimeStamp* now, const CVTimeStamp* out, CVOptionFlags, CVOptionFlags*) {
      double per = (double)out->videoRefreshPeriod / out->videoTimeScale;
      double ts = (double)out->hostTime;
      static mach_timebase_info_data_t tb;
      if (!tb.denom) mach_timebase_info(&tb);
      ts = ts * tb.numer / tb.denom * 1e-9;
      if (_run) [self drawAt:ts link:(double)now->hostTime * tb.numer / tb.denom * 1e-9 period:per];
      return kCVReturnSuccess;
    });
    CVDisplayLinkStart(_cvlink);
#pragma clang diagnostic pop
  }
  [_thread start];
}

- (void)renderMain {
  @autoreleasepool {
    NSRunLoop* rl = NSRunLoop.currentRunLoop;
    if (@available(macOS 14.0, *)) {
      [_link addToRunLoop:rl forMode:NSRunLoopCommonModes];
    }
    [rl addPort:[NSMachPort port] forMode:NSDefaultRunLoopMode];  // keeps the loop alive on <14
    while (_run && [rl runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.25]]) {
    }
  }
}

- (void)stop {
  if (!_run.exchange(false)) return;
  if (@available(macOS 14.0, *)) {
    [_link invalidate];
    _link = nil;
  } else if (_cvlink) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CVDisplayLinkStop(_cvlink);
    CVDisplayLinkRelease(_cvlink);
#pragma clang diagnostic pop
    _cvlink = nullptr;
  }
}

- (void)resetStats {
  std::lock_guard<std::mutex> g(_mu);
  _tick = _present = _cpu = _gpu = Series();
  _lastTick = _lastPresent = 0;
  _frames = _presentCalls = _presentZero = 0;
}

- (NSDictionary*)stats {
  std::lock_guard<std::mutex> g(_mu);
  double p = _period > 0 ? _period : 1.0 / 60;
  return @{@"periodMs" : @(p * 1000),
           @"tickMs" : [_tick.summary(p * 1.5 * 1000) copy],
           @"presentMs" : [_present.summary(p * 1.5 * 1000) copy],
           @"cpuMs" : [_cpu.summary(0) copy],
           @"gpuMs" : [_gpu.summary(0) copy],
           @"frames" : @(_frames), @"presentCalls" : @(_presentCalls), @"presentZero" : @(_presentZero)};
}

- (void)tick:(CADisplayLink*)link API_AVAILABLE(macos(14.0)) {
  if (!_run) return;
  if (!self.ignoreOcclusion && _view.window && !(_view.window.occlusionState & NSWindowOcclusionStateVisible)) return;
  double ts = link.targetTimestamp;  // when this frame will be on the glass
  [self drawAt:ts link:link.timestamp period:link.duration];
}

- (void)drawAt:(double)ts link:(double)lts period:(double)period {
  @autoreleasepool {
    double c0 = now_s();
    {
      std::lock_guard<std::mutex> g(_mu);
      if (period > 0) _period = period;
      if (_lastTick > 0) _tick.add((lts - _lastTick) * 1000);
      _lastTick = lts;
      if (_t0 == 0) _t0 = ts;
    }
    id<CAMetalDrawable> dr = [_layer nextDrawable];
    if (!dr) return;
    id<MTLCommandBuffer> cb = [_q commandBuffer];
    MTLRenderPassDescriptor* rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = dr.texture;
    rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> en = [cb renderCommandEncoderWithDescriptor:rp];
    [self encode:en size:dr.texture t:ts - _t0];
    [en endEncoding];
    [dr addPresentedHandler:^(id<MTLDrawable> d) {
      std::lock_guard<std::mutex> g(_mu);
      _presentCalls++;
      if (d.presentedTime <= 0) {
        _presentZero++;   // dropped, or never composited (a window nobody can see)
        return;
      }
      if (_lastPresent > 0) _present.add((d.presentedTime - _lastPresent) * 1000);
      _lastPresent = d.presentedTime;
    }];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> b) {
      std::lock_guard<std::mutex> g(_mu);
      if (b.GPUEndTime > 0) _gpu.add((b.GPUEndTime - b.GPUStartTime) * 1000);
    }];
    [cb presentDrawable:dr];
    [cb commit];
    {
      std::lock_guard<std::mutex> g(_mu);
      _cpu.add((now_s() - c0) * 1000);
      _frames++;
    }
  }
}

- (void)encode:(id<MTLRenderCommandEncoder>)en size:(id<MTLTexture>)tex t:(double)t {
  struct { float res[2]; float t; float pad; } u = {{(float)tex.width, (float)tex.height}, (float)t, 0};
  [en setRenderPipelineState:_pPattern];
  [en setFragmentBytes:&u length:sizeof u atIndex:0];
  [en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
}

- (NSData*)stillAtTime:(double)t hour:(double)hour width:(int)w height:(int)h {
  MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                 width:w height:h mipmapped:NO];
  td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
  td.storageMode = MTLStorageModeShared;
  id<MTLTexture> tex = [_dev newTextureWithDescriptor:td];
  id<MTLCommandBuffer> cb = [_q commandBuffer];
  MTLRenderPassDescriptor* rp = [MTLRenderPassDescriptor renderPassDescriptor];
  rp.colorAttachments[0].texture = tex;
  rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
  rp.colorAttachments[0].storeAction = MTLStoreActionStore;
  id<MTLRenderCommandEncoder> en = [cb renderCommandEncoderWithDescriptor:rp];
  [self encode:en size:tex t:t];
  [en endEncoding];
  [cb commit];
  [cb waitUntilCompleted];
  NSMutableData* out = [NSMutableData dataWithLength:(size_t)w * h * 4];
  [tex getBytes:out.mutableBytes bytesPerRow:(size_t)w * 4 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
  return out;
}

@end

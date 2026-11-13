// The native sky: see sky.h. Phase 1 (6b695): the layer under the web view,
// the display link on a render thread, the frame-pacing stats.
#import "sky.h"
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreVideo/CoreVideo.h>
#include <mach/mach_time.h>
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstddef>
#include <simd/simd.h>
#include <cmath>
#include <cstddef>
#include <simd/simd.h>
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

// ---------------------------------------------------- the shaders' uniforms
// Mirrors of sky_msl.hpp's ShowU and AurU, field for field (the page's packet
// names them; float4 carries a vec3 in xyz).
struct ShowU {
  simd_float4 vmap, mrect, mw0, mw1, marr;
  simd_float4 skyTop, skyMid, skyLow, gS, gM, gH, gx, wv;
  simd_float2 px, res, mpos, ctw, cam, mup;
  float mon, time, boost, expo, moon, mrad, dscale, foot, rise, calm, fw, tw, twist, arc, starB, glint, wa, ww, vg,
      hiT, hmix, lim, starsOn, dbl, blim, pad0;
};
struct AurU {
  simd_float4 grt;
  float time, asp, neon, c2, rich, cool, acx, awd, tph, tam, spl, lt, hb, rch, flo, wam, ft, fa, tws, sgx, sga, pad0, pad1, pad2;
};
static_assert(sizeof(ShowU) == 368, "ShowU must match sky_msl.hpp");
static_assert(sizeof(AurU) == 112, "AurU must match sky_msl.hpp");

struct Fld {
  const char* name;
  size_t off;
  int n;
};
#define SF(t, f, n) {#f, offsetof(t, f), n}
static const Fld SHOW_F[] = {
    SF(ShowU, vmap, 4), SF(ShowU, mrect, 4), SF(ShowU, mw0, 4), SF(ShowU, mw1, 4), SF(ShowU, marr, 4),
    SF(ShowU, skyTop, 3), SF(ShowU, skyMid, 3), SF(ShowU, skyLow, 3), SF(ShowU, gS, 3), SF(ShowU, gM, 3),
    SF(ShowU, gH, 3), SF(ShowU, gx, 3), SF(ShowU, wv, 3), SF(ShowU, px, 2), SF(ShowU, res, 2),
    SF(ShowU, mpos, 2), SF(ShowU, ctw, 2), SF(ShowU, cam, 2), SF(ShowU, mup, 2),
    SF(ShowU, mon, 1), SF(ShowU, time, 1), SF(ShowU, boost, 1), SF(ShowU, expo, 1), SF(ShowU, moon, 1),
    SF(ShowU, mrad, 1), SF(ShowU, dscale, 1), SF(ShowU, foot, 1), SF(ShowU, rise, 1), SF(ShowU, calm, 1),
    SF(ShowU, fw, 1), SF(ShowU, tw, 1), SF(ShowU, twist, 1), SF(ShowU, arc, 1), SF(ShowU, starB, 1),
    SF(ShowU, glint, 1), SF(ShowU, wa, 1), SF(ShowU, ww, 1), SF(ShowU, vg, 1), SF(ShowU, hiT, 1),
    SF(ShowU, hmix, 1), SF(ShowU, lim, 1), SF(ShowU, starsOn, 1), SF(ShowU, dbl, 1), SF(ShowU, blim, 1)};
static const Fld AUR_F[] = {
    SF(AurU, grt, 4), SF(AurU, time, 1), SF(AurU, asp, 1), SF(AurU, neon, 1), SF(AurU, c2, 1), SF(AurU, rich, 1),
    SF(AurU, cool, 1), SF(AurU, acx, 1), SF(AurU, awd, 1), SF(AurU, tph, 1), SF(AurU, tam, 1), SF(AurU, spl, 1),
    SF(AurU, lt, 1), SF(AurU, hb, 1), SF(AurU, rch, 1), SF(AurU, flo, 1), SF(AurU, wam, 1), SF(AurU, ft, 1),
    SF(AurU, fa, 1), SF(AurU, tws, 1), SF(AurU, sgx, 1), SF(AurU, sga, 1)};

// {name: number | [numbers]} onto a struct; unknown names are ignored (a newer
// page may send more), and only finite numbers are taken
template <size_t N>
static void fill(void* base, const Fld (&tab)[N], NSDictionary* d) {
  if (![d isKindOfClass:NSDictionary.class]) return;
  for (const Fld& f : tab) {
    id v = d[@(f.name)];
    float* p = (float*)((char*)base + f.off);
    if ([v isKindOfClass:NSNumber.class]) {
      double x = [v doubleValue];
      if (std::isfinite(x)) p[0] = (float)x;
    } else if ([v isKindOfClass:NSArray.class]) {
      NSArray* a = v;
      for (int i = 0; i < f.n && i < (int)a.count; i++)
        if ([a[i] isKindOfClass:NSNumber.class] && std::isfinite([a[i] doubleValue])) p[i] = (float)[a[i] doubleValue];
    }
  }
}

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
  id<MTLRenderPipelineState> _pAur, _pShow;
  id<MTLTexture> _tBlack, _tClear, _tAur, _tStars;
  ShowU _show;
  AurU _aur;
  NSDictionary* _rates;        // per second, added past the packet to the clock fields ("show.time", "aur.ft", ...)
  double _packetAt;            // the display-link time the packet was taken
  double _lastNeon;
  std::mutex _stMu;            // the render thread reads what the main thread's bridge writes
}
@end

@implementation CCSky

static id<MTLTexture> solid(id<MTLDevice> dev, uint8_t r, uint8_t g, uint8_t b, uint8_t a) {
  MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                 width:1 height:1 mipmapped:NO];
  id<MTLTexture> t = [dev newTextureWithDescriptor:td];
  uint8_t px[4] = {r, g, b, a};
  [t replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:px bytesPerRow:4];
  return t;
}

- (instancetype)initOffscreen:(NSString**)error {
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
    auto pipe = [&](NSString* fs, MTLPixelFormat fmt) -> id<MTLRenderPipelineState> {
      MTLRenderPipelineDescriptor* d = [MTLRenderPipelineDescriptor new];
      d.vertexFunction = [lib newFunctionWithName:@"sky_vs"];
      d.fragmentFunction = [lib newFunctionWithName:fs];
      d.colorAttachments[0].pixelFormat = fmt;
      NSError* pe = nil;
      id<MTLRenderPipelineState> p = [_dev newRenderPipelineStateWithDescriptor:d error:&pe];
      if (!p && error) *error = [NSString stringWithFormat:@"pipeline %@: %@", fs, pe.localizedDescription];
      return p;
    };
    _pPattern = pipe(@"pattern_fs", MTLPixelFormatBGRA8Unorm);
    _pShow = pipe(@"show_fs", MTLPixelFormatBGRA8Unorm);
    _pAur = pipe(@"aur_fs", MTLPixelFormatRGBA8Unorm);
    if (!_pPattern || !_pShow || !_pAur) return nil;
    _tBlack = solid(_dev, 0, 0, 0, 255);   // the footage, the trails, the held frame: none yet (phase 5)
    _tClear = solid(_dev, 0, 0, 0, 0);
    _tStars = _tClear;                     // the real stars: sent by the page (phase 3)
    _scene = @"sky";
    _renderScale = 1.0f;
    memset(&_show, 0, sizeof _show);
    memset(&_aur, 0, sizeof _aur);
    [self restState];
  }
  return self;
}

// a Balanced night at rest: what the sky draws before the page has said anything
- (void)restState {
  _show.vmap = {1, 1, 0, 0};
  _show.skyTop = {3 / 255.f, 3 / 255.f, 5 / 255.f, 0};
  _show.skyMid = {4 / 255.f, 4 / 255.f, 6 / 255.f, 0};
  _show.skyLow = {7 / 255.f, 7 / 255.f, 10 / 255.f, 0};
  _show.gS = {6 / 255.f, 6 / 255.f, 8 / 255.f, 0};
  _show.gM = {62 / 255.f, 63 / 255.f, 78 / 255.f, 0};
  _show.gH = {232 / 255.f, 234 / 255.f, 240 / 255.f, 0};
  _show.gx = {.64f, 1.45f, 0, 0};
  _show.ctw = {800, 100};
  _show.res = {1600, 1000};
  _show.px = {1 / 1600.f, 1 / 1000.f};
  _show.mpos = {1.08f * 1600, -120};
  _show.mrad = 1440;
  _show.dscale = 1;
  _show.moon = .39f;
  _show.rise = .56f;
  _show.hiT = .36f;
  _show.calm = 1;
  _show.fw = .85f;
  _show.tw = 1;
  _show.starB = 1;
  _show.ww = 7;
  _show.hmix = 1;
  _show.dbl = .65f;
  _show.expo = .83f;
  _show.blim = .9f;
  _aur.asp = 1.6f;
  _aur.neon = .1f;
  _aur.acx = .5f;
  _aur.awd = .3f;
  _aur.tam = .225f;
  _aur.hb = 1;
  _aur.flo = .2f;
  _aur.wam = .5f;
  _aur.fa = .6f;
  _aur.sgx = .5f;
}

- (instancetype)initInView:(NSView*)box below:(NSView*)web error:(NSString**)error {
  if (!(self = [self initOffscreen:error])) return nil;
  _scene = @"pattern";
  _view = [[CCSkyView alloc] initWithFrame:box.bounds];
  _view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  _layer = (CAMetalLayer*)_view.layer;
  _layer.device = _dev;
  _layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
  // the page's canvas is sRGB; the layer says so, and the compositor converts to the display as it does the canvas
  CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  _layer.colorspace = srgb;
  CGColorSpaceRelease(srgb);
  _layer.opaque = YES;                  // the sky is the bottom of the stack: no blending in the compositor
  _layer.framebufferOnly = YES;
  _layer.maximumDrawableCount = 3;
  _layer.magnificationFilter = kCAFilterLinear;
  _layer.contentsGravity = kCAGravityResize;
  [box addSubview:_view positioned:NSWindowBelow relativeTo:web];
  [self sizeDrawable];
  _view.postsFrameChangedNotifications = YES;
  [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(frameChanged:)
                                               name:NSViewFrameDidChangeNotification object:_view];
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

- (void)setRenderScale:(float)s {
  _renderScale = s;
  if (_view) [self sizeDrawable];
}

// {"scene": "sky"|"pattern", "show": {...}, "aur": {...}, "rates": {"show.time": 1, ...}, "scale": 1}
- (void)applyState:(NSDictionary*)st {
  if (![st isKindOfClass:NSDictionary.class]) return;
  std::lock_guard<std::mutex> g(_stMu);
  fill(&_show, SHOW_F, st[@"show"]);
  fill(&_aur, AUR_F, st[@"aur"]);
  if ([st[@"rates"] isKindOfClass:NSDictionary.class]) {
    _rates = st[@"rates"];
    _packetAt = -1;   // taken at the next frame's clock
  }
  if ([st[@"scene"] isKindOfClass:NSString.class]) _scene = st[@"scene"];
  if ([st[@"scale"] isKindOfClass:NSNumber.class]) [self setRenderScale:[st[@"scale"] floatValue]];
}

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
  } else {
    // before macOS 14 there is no view display link: the CoreVideo one, same job
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CVDisplayLinkCreateWithActiveCGDisplays(&_cvlink);
    CVDisplayLinkSetOutputHandler(_cvlink, ^CVReturn(CVDisplayLinkRef, const CVTimeStamp* now, const CVTimeStamp* out, CVOptionFlags, CVOptionFlags*) {
      double per = (double)out->videoRefreshPeriod / out->videoTimeScale;
      static mach_timebase_info_data_t tb;
      if (!tb.denom) mach_timebase_info(&tb);
      double ts = (double)out->hostTime * tb.numer / tb.denom * 1e-9;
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
    [rl addPort:[NSMachPort port] forMode:NSDefaultRunLoopMode];  // keeps the loop alive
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
  [self drawAt:link.targetTimestamp link:link.timestamp period:link.duration];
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
    [self encodeFrame:cb target:dr.texture t:ts - _t0 at:ts];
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

// the aurora at half the sky's resolution, then the sky over the whole target
- (void)encodeFrame:(id<MTLCommandBuffer>)cb target:(id<MTLTexture>)tex t:(double)t at:(double)ts {
  if ([_scene isEqualToString:@"pattern"]) {
    MTLRenderPassDescriptor* rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = tex;
    rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> en = [cb renderCommandEncoderWithDescriptor:rp];
    struct { float res[2]; float t; float pad; } u = {{(float)tex.width, (float)tex.height}, (float)t, 0};
    [en setRenderPipelineState:_pPattern];
    [en setFragmentBytes:&u length:sizeof u atIndex:0];
    [en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [en endEncoding];
    return;
  }
  ShowU su;
  AurU au;
  {
    std::lock_guard<std::mutex> g(_stMu);
    su = _show;
    au = _aur;
    if (_rates) {
      if (_packetAt < 0) _packetAt = ts;
      float dt = (float)std::min(ts - _packetAt, 10.0 * 60);
      for (NSString* k in _rates) {
        float r = [_rates[k] floatValue] * dt;
        if ([k isEqualToString:@"show.time"]) su.time += r;
        else if ([k isEqualToString:@"aur.time"]) au.time += r;
        else if ([k isEqualToString:@"aur.ft"]) au.ft += r;
        else if ([k isEqualToString:@"aur.lt"]) au.lt += r;
        else if ([k isEqualToString:@"aur.tph"]) au.tph += r;
      }
    }
  }
  int W = (int)tex.width, H = (int)tex.height;
  su.res = {(float)W, (float)H};
  su.px = {1.f / W, 1.f / H};
  au.asp = (float)W / H;
  int aw = std::max(2, W >> 1), ah = std::max(2, H >> 1);
  if (!_tAur || (int)_tAur.width != aw || (int)_tAur.height != ah) {
    MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                   width:aw height:ah mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModePrivate;
    _tAur = [_dev newTextureWithDescriptor:td];
    _lastNeon = 1;   // clear it once
  }
  bool aurOn = au.neon > .002f || _lastNeon > .002f;   // as the page: the pass runs while the curtain is lit or fading
  _lastNeon = au.neon;
  MTLRenderPassDescriptor* rp = [MTLRenderPassDescriptor renderPassDescriptor];
  if (aurOn) {
    rp.colorAttachments[0].texture = _tAur;
    rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> en = [cb renderCommandEncoderWithDescriptor:rp];
    [en setRenderPipelineState:_pAur];
    [en setFragmentBytes:&au length:sizeof au atIndex:0];
    [en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [en endEncoding];
  }
  rp = [MTLRenderPassDescriptor renderPassDescriptor];
  rp.colorAttachments[0].texture = tex;
  rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
  rp.colorAttachments[0].storeAction = MTLStoreActionStore;
  id<MTLRenderCommandEncoder> en = [cb renderCommandEncoderWithDescriptor:rp];
  [en setRenderPipelineState:_pShow];
  [en setFragmentBytes:&su length:sizeof su atIndex:0];
  id<MTLTexture> texs[8] = {_tBlack, _tClear, _tClear, _tClear, _tClear, aurOn ? _tAur : _tClear, _tBlack, _tStars};
  for (int i = 0; i < 8; i++) [en setFragmentTexture:texs[i] atIndex:i];
  [en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
  [en endEncoding];
}

- (NSData*)stillWithState:(NSDictionary*)st width:(int)w height:(int)h {
  [self applyState:st];
  MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                 width:w height:h mipmapped:NO];
  td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
  td.storageMode = MTLStorageModeShared;
  id<MTLTexture> tex = [_dev newTextureWithDescriptor:td];
  id<MTLCommandBuffer> cb = [_q commandBuffer];
  _packetAt = -1;
  [self encodeFrame:cb target:tex t:0 at:0];
  [cb commit];
  [cb waitUntilCompleted];
  NSMutableData* out = [NSMutableData dataWithLength:(size_t)w * h * 4];
  [tex getBytes:out.mutableBytes bytesPerRow:(size_t)w * 4 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
  return out;
}

- (NSDictionary*)benchWithState:(NSDictionary*)st width:(int)w height:(int)h frames:(int)n {
  // GPU time per frame with no display: the sky into an offscreen target, one frame at a time
  [self applyState:st];
  MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                 width:w height:h mipmapped:NO];
  td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
  td.storageMode = MTLStorageModePrivate;
  id<MTLTexture> tex = [_dev newTextureWithDescriptor:td];
  Series gpu;
  for (int i = 0; i < n; i++) {
    id<MTLCommandBuffer> cb = [_q commandBuffer];
    [self encodeFrame:cb target:tex t:i / 120.0 at:i / 120.0];
    [cb commit];
    [cb waitUntilCompleted];
    if (i >= 20) gpu.add((cb.GPUEndTime - cb.GPUStartTime) * 1000);
  }
  return [gpu.summary(0) copy];
}

@end

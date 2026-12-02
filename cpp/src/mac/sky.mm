// The native sky: see sky.h. Phase 1 (6b695): the layer under the web view,
// the display link on a render thread, the frame-pacing stats.
#import "sky.h"
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreVideo/CoreVideo.h>
#import <ImageIO/ImageIO.h>
#import <AVFoundation/AVFoundation.h>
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
  simd_float4 orb, orb2;   // the orbital sunrise
  simd_float4 pcam, pcm2, film, pan;   // the film moment (6b730)
  simd_float4 dvc;   // the dive (6b776)
  simd_float4 utr, utr2;   // the level change (6b769)
  simd_float4 cps, liv, lv2;   // the cloud pass, the living ripple, the conversation's edges (6b769)
  simd_float2 px, res, mpos, ctw, cam, mup;
  float mon, time, boost, expo, moon, mrad, dscale, foot, rise, calm, fw, tw, twist, arc, starB, glint, wa, ww, vg,
      hiT, hmix, lim, starsOn, dbl, blim, nx, nxm, nxp1, nxp2;
};
struct AurU {
  simd_float4 grt;
  simd_float4 arv;   // the night arrival (6b769)
  float time, asp, neon, c2, rich, cool, acx, awd, tph, tam, spl, lt, hb, rch, flo, wam, ft, fa, tws, sgx, sga, c3, c4, pad2;
};
struct FeedU {
  simd_float4 vmap;
  simd_float2 vpx, tpx;
  float decay, edecay, hiT, atk;
};
struct BlurU {
  simd_float2 stp, pad;
};
static_assert(sizeof(FeedU) == 48 && sizeof(BlurU) == 16, "FeedU/BlurU must match sky_msl.hpp");
static_assert(sizeof(ShowU) == 576, "ShowU must match sky_msl.hpp");
static_assert(sizeof(AurU) == 128, "AurU must match sky_msl.hpp");

struct Fld {
  const char* name;
  size_t off;
  int n;
};
#define SF(t, f, n) {#f, offsetof(t, f), n}
static const Fld SHOW_F[] = {
    SF(ShowU, vmap, 4), SF(ShowU, mrect, 4), SF(ShowU, mw0, 4), SF(ShowU, mw1, 4), SF(ShowU, marr, 4),
    SF(ShowU, skyTop, 3), SF(ShowU, skyMid, 3), SF(ShowU, skyLow, 3), SF(ShowU, gS, 3), SF(ShowU, gM, 3),
    SF(ShowU, gH, 3), SF(ShowU, gx, 3), SF(ShowU, wv, 3), SF(ShowU, orb, 4), SF(ShowU, orb2, 4), SF(ShowU, pcam, 4), SF(ShowU, pcm2, 4), SF(ShowU, film, 4),
    SF(ShowU, pan, 4), SF(ShowU, dvc, 4), SF(ShowU, utr, 4), SF(ShowU, utr2, 4), SF(ShowU, cps, 4), SF(ShowU, liv, 4), SF(ShowU, lv2, 4), SF(ShowU, px, 2), SF(ShowU, res, 2),
    SF(ShowU, mpos, 2), SF(ShowU, ctw, 2), SF(ShowU, cam, 2), SF(ShowU, mup, 2),
    SF(ShowU, mon, 1), SF(ShowU, time, 1), SF(ShowU, boost, 1), SF(ShowU, expo, 1), SF(ShowU, moon, 1),
    SF(ShowU, mrad, 1), SF(ShowU, dscale, 1), SF(ShowU, foot, 1), SF(ShowU, rise, 1), SF(ShowU, calm, 1),
    SF(ShowU, fw, 1), SF(ShowU, tw, 1), SF(ShowU, twist, 1), SF(ShowU, arc, 1), SF(ShowU, starB, 1),
    SF(ShowU, glint, 1), SF(ShowU, wa, 1), SF(ShowU, ww, 1), SF(ShowU, vg, 1), SF(ShowU, hiT, 1),
    SF(ShowU, hmix, 1), SF(ShowU, lim, 1), SF(ShowU, starsOn, 1), SF(ShowU, dbl, 1), SF(ShowU, blim, 1)};
static const Fld AUR_F[] = {
    SF(AurU, grt, 4), SF(AurU, arv, 4), SF(AurU, time, 1), SF(AurU, asp, 1), SF(AurU, neon, 1), SF(AurU, c2, 1), SF(AurU, rich, 1),
    SF(AurU, cool, 1), SF(AurU, acx, 1), SF(AurU, awd, 1), SF(AurU, tph, 1), SF(AurU, tam, 1), SF(AurU, spl, 1),
    SF(AurU, lt, 1), SF(AurU, hb, 1), SF(AurU, rch, 1), SF(AurU, flo, 1), SF(AurU, wam, 1), SF(AurU, ft, 1),
    SF(AurU, fa, 1), SF(AurU, tws, 1), SF(AurU, sgx, 1), SF(AurU, sga, 1), SF(AurU, c3, 1), SF(AurU, c4, 1)};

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

static ShowU lerpS(const ShowU& a, const ShowU& b, float k) {
  ShowU o;
  const float* x = (const float*)&a; const float* y = (const float*)&b; float* r = (float*)&o;
  for (size_t i = 0; i < sizeof(ShowU) / 4; i++) r[i] = x[i] + (y[i] - x[i]) * k;
  return o;
}
static AurU lerpA(const AurU& a, const AurU& b, float k) {
  AurU o;
  const float* x = (const float*)&a; const float* y = (const float*)&b; float* r = (float*)&o;
  for (size_t i = 0; i < sizeof(AurU) / 4; i++) r[i] = x[i] + (y[i] - x[i]) * k;
  return o;
}

static NSData* b64(NSString* s);
static void expandParticles(std::vector<float>& out, const float* st, size_t nst, const float* ln, size_t nln);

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
  id<MTLRenderPipelineState> _pAur, _pShow, _pFeed, _pBlur;
  id<MTLTexture> _tA, _tB, _tH1, _tV1, _tH2, _tV2, _tSk, _tVid, _tHold;   // the trails (ping-pong A/B), the bloom's chain, the footage
  bool _feedOn, _blurOn;
  AVPlayer* _player;
  AVPlayerItemVideoOutput* _vout;
  CVMetalTextureCacheRef _tcache;
  CVMetalTextureRef _cvTex[3];     // the last three decoded frames stay alive while the GPU may still read them
  int _cvIdx;
  std::atomic<bool> _ready;
  double _restartAt;               // the loop seam: the held frame dissolves into the new start over 1.4 s
  bool _hold;
  id<MTLTexture> _tSnap;   // the level change (6b769): the frame kept when the page asks (a new utr2.x), blitted from the target
  float _snapId;
  id<MTLRenderPipelineState> _pPfx, _pShowE, _pPfxE;   // the same two for an EDR (rgba16Float) target
  BOOL _edr;                      // EDR highlights (6b731, behind SKY_EDR=1): the layer is float16 and may exceed 1 where the sun, the glints and the city peaks are
  float _edrMax, _edrK;
  double _edrAt;
  std::vector<float> _pv;              // the particle vertices (nine floats each), from the latest packet
  // packet interpolation: what was on screen at the packet's arrival eases to the packet over about one packet interval
  ShowU _fromShow, _toShow;
  AurU _fromAur, _toAur;
  double _pktAt, _pktDur;
  bool _havePkt;
  simd_float2 _css;
  float _clipRate;
  bool _readyFired;
  double _dtOverride, _lastTs;
  int _stillFrames;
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
    _pShowE = pipe(@"show_fs", MTLPixelFormatRGBA16Float);
    _pAur = pipe(@"aur_fs", MTLPixelFormatRGBA8Unorm);
    _pFeed = pipe(@"feed_fs", MTLPixelFormatRGBA8Unorm);
    _pBlur = pipe(@"blur_fs", MTLPixelFormatRGBA8Unorm);
    {
      MTLRenderPipelineDescriptor* d = [MTLRenderPipelineDescriptor new];
      d.vertexFunction = [lib newFunctionWithName:@"pfx_vs"];
      d.fragmentFunction = [lib newFunctionWithName:@"pfx_fs"];
      d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
      d.colorAttachments[0].blendingEnabled = YES;       // additive (the sky's: ONE, ONE)
      d.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorOne;
      d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOne;
      d.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
      d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOne;
      NSError* pe = nil;
      _pPfx = [_dev newRenderPipelineStateWithDescriptor:d error:&pe];
      d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
      _pPfxE = [_dev newRenderPipelineStateWithDescriptor:d error:&pe];
      if (!_pPfx && error) *error = [NSString stringWithFormat:@"pipeline pfx: %@", pe.localizedDescription];
    }
    if (!_pPfx || !_pPattern || !_pShow || !_pAur || !_pFeed || !_pBlur) return nil;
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
  _show.orb = {0, 0, 0, 0};   // no Earth until the page asks
  _show.orb2 = {0, 0, 0, 0};
  _show.pcam = {1, 1, 1, 1};   // the camera at rest (6b730)
  _show.pcm2 = {0, 0, 0, 1};
  _show.cps = {0, 0, 0, 0};   // no cloud pass until the page asks (6b769)
  _show.liv = {0, 0, 0, 1};   // no ripple
  _show.lv2 = {0, 0, 0, 0};   // no conversation's edges
  _show.utr = {1, 1, 0, 0};   // no level change running
  _show.utr2 = {0, 0, 0, 0};
  _show.dvc = {0, 0, .625f, 0};   // the dive at rest: level, at the clip's own height (1/1.6), off
  _aur.arv = {0, 0, 0, 0};   // the curtain at rest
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
  _edr = getenv("SKY_EDR") && atoi(getenv("SKY_EDR")) == 1;
  _edrMax = 1.f; _edrK = 0.f; _edrAt = 0;
  if (_edr) {   // EDR: a float16 layer in extended sRGB; values above 1 show brighter than white on an XDR display (6b731, off by default)
    _layer.pixelFormat = MTLPixelFormatRGBA16Float;
    _layer.wantsExtendedDynamicRangeContent = YES;
    if (@available(macOS 10.15, *)) { NSScreen* sc = NSScreen.mainScreen; _edrMax = sc ? (float)sc.maximumExtendedDynamicRangeColorComponentValue : 1.f; }
  } else {
    _layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
  }
  // the page's canvas is sRGB; the layer says so, and the compositor converts to the display as it does the canvas
  CGColorSpaceRef srgb = CGColorSpaceCreateWithName(_edr ? kCGColorSpaceExtendedSRGB : kCGColorSpaceSRGB);
  _layer.colorspace = srgb;
  CGColorSpaceRelease(srgb);
  _layer.opaque = YES;                  // the sky is the bottom of the stack: no blending in the compositor
  _layer.framebufferOnly = NO;   // the level change blits the last frame into _tSnap (6b769)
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

// a still image as the footage (the harness's stand-in for a decoded frame): RGBA8, row 0 on top
- (id<MTLTexture>)textureFromImage:(NSString*)path {
  NSURL* u = [NSURL fileURLWithPath:path];
  CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)u, nullptr);
  if (!src) return nil;
  CGImageRef img = CGImageSourceCreateImageAtIndex(src, 0, nullptr);
  CFRelease(src);
  if (!img) return nil;
  size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
  std::vector<uint8_t> px(w * h * 4);
  CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef cx = CGBitmapContextCreate(px.data(), w, h, 8, w * 4, cs, kCGImageAlphaPremultipliedLast);
  CGContextDrawImage(cx, CGRectMake(0, 0, w, h), img);
  CGContextRelease(cx);
  CGColorSpaceRelease(cs);
  CGImageRelease(img);
  MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                 width:w height:h mipmapped:NO];
  id<MTLTexture> t = [_dev newTextureWithDescriptor:td];
  [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:px.data() bytesPerRow:w * 4];
  return t;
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
  if ([st[@"st"] isKindOfClass:NSString.class] || [st[@"ln"] isKindOfClass:NSString.class]) {   // particles, as a packet's
    NSData* sd = b64(st[@"st"]);
    NSData* ld = b64(st[@"ln"]);
    expandParticles(_pv, (const float*)sd.bytes, sd.length / 4, (const float*)ld.bytes, ld.length / 4);
    if ([st[@"css"] isKindOfClass:NSArray.class] && [st[@"css"] count] == 2) _css = {[st[@"css"][0] floatValue], [st[@"css"][1] floatValue]};
  }
  if ([st[@"stars"] isKindOfClass:NSString.class]) {   // the catalogue's stars, a data: URL (as a packet's)
    NSString* u = st[@"stars"];
    NSRange r = [u rangeOfString:@"base64,"];
    NSData* png = r.location == NSNotFound ? nil : b64([u substringFromIndex:NSMaxRange(r)]);
    if (png) _tStars = [self textureFromData:png];
  }
  if ([st[@"pv"] isKindOfClass:NSString.class]) {   // already-expanded vertices (nine floats each), the harness's capture of the page's own
    NSData* d = b64(st[@"pv"]);
    _pv.assign((const float*)d.bytes, (const float*)d.bytes + d.length / 4);
    if ([st[@"css"] isKindOfClass:NSArray.class] && [st[@"css"] count] == 2) _css = {[st[@"css"][0] floatValue], [st[@"css"][1] floatValue]};
  }
  if ([st[@"scene"] isKindOfClass:NSString.class]) _scene = st[@"scene"];
  if ([st[@"feed"] isKindOfClass:NSNumber.class]) _feedOn = [st[@"feed"] boolValue];
  if ([st[@"blur"] isKindOfClass:NSNumber.class]) _blurOn = [st[@"blur"] boolValue];
  if ([st[@"dt"] isKindOfClass:NSNumber.class]) _dtOverride = [st[@"dt"] doubleValue];
  if ([st[@"frames"] isKindOfClass:NSNumber.class]) _stillFrames = [st[@"frames"] intValue];
  if ([st[@"vidImage"] isKindOfClass:NSString.class]) _tVid = [self textureFromImage:st[@"vidImage"]];
  if ([st[@"snapImage"] isKindOfClass:NSString.class]) { _tSnap = [self textureFromImage:st[@"snapImage"]]; _snapId = _show.utr2.x; }   // the harness: the kept frame of a level change
  if ([st[@"scale"] isKindOfClass:NSNumber.class]) [self setRenderScale:[st[@"scale"] floatValue]];
}

- (BOOL)footageReady { return _ready; }

- (void)playClip:(NSURL*)url cookies:(NSArray<NSHTTPCookie*>*)cookies rate:(float)rate {
  _clipRate = rate > 0 ? rate : 1;
  dispatch_async(dispatch_get_main_queue(), ^{
    if (self->_player) {
      [NSNotificationCenter.defaultCenter removeObserver:self name:AVPlayerItemDidPlayToEndTimeNotification object:self->_player.currentItem];
      [self->_player pause];
      self->_player = nil;
    }
    if (!url) { self->_vout = nil; self->_ready = false; return; }
    NSDictionary* o = cookies.count ? @{AVURLAssetHTTPCookiesKey : cookies} : @{};
    AVURLAsset* a = [AVURLAsset URLAssetWithURL:url options:o];
    AVPlayerItem* it = [AVPlayerItem playerItemWithAsset:a];
    self->_vout = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:@{
      (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_64RGBAHalf),   // half-float RGB (6b769): the decoder's YUV to RGB is not rounded to 8 bits before the grade lifts it
      (id)kCVPixelBufferMetalCompatibilityKey : @YES}];
    [it addOutput:self->_vout];
    self->_player = [AVPlayer playerWithPlayerItem:it];
    self->_player.muted = YES;
    self->_player.actionAtItemEnd = AVPlayerActionAtItemEndNone;
    self->_ready = false;
    if (self->_hold) self->_restartAt = now_s();   // dissolve from the held last frame
    [NSNotificationCenter.defaultCenter addObserverForName:AVPlayerItemDidPlayToEndTimeNotification object:it queue:nil
                                                usingBlock:^(NSNotification*) {
                                                  // the loop: the held last frame dissolves into the new start (the page's seam)
                                                  if (self->_hold) self->_restartAt = now_s();
                                                  [self->_player seekToTime:kCMTimeZero toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
                                                  self->_player.rate = self->_clipRate;
                                                  if (self.onEnded) self.onEnded();
                                                }];
    self->_readyFired = false;
    [self->_player play];
    self->_player.rate = self->_clipRate;   // the clip's own rate, as the page's playbackRate
  });
}

// the newest decoded frame as a Metal texture (render thread), if there is a new one
- (void)pullFootage:(id<MTLCommandBuffer>)cb {
  AVPlayerItemVideoOutput* vo = _vout;
  if (!vo) return;
  CMTime t = [vo itemTimeForHostTime:CACurrentMediaTime()];
  if (![vo hasNewPixelBufferForItemTime:t]) return;
  CVPixelBufferRef pb = [vo copyPixelBufferForItemTime:t itemTimeForDisplay:nil];
  if (!pb) return;
  if (!_tcache) CVMetalTextureCacheCreate(kCFAllocatorDefault, nullptr, _dev, nullptr, &_tcache);
  CVMetalTextureRef ct = nullptr;
  const MTLPixelFormat vf = CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_64RGBAHalf ? MTLPixelFormatRGBA16Float : MTLPixelFormatBGRA8Unorm;
  if (CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, _tcache, pb, nullptr, vf,
        CVPixelBufferGetWidth(pb), CVPixelBufferGetHeight(pb), 0, &ct) == kCVReturnSuccess && ct) {
    _cvIdx = (_cvIdx + 1) % 3;
    if (_cvTex[_cvIdx]) CFRelease(_cvTex[_cvIdx]);
    _cvTex[_cvIdx] = ct;
    _tVid = CVMetalTextureGetTexture(ct);
    _ready = true;
    if (!_readyFired) { _readyFired = true; if (self.onReady) self.onReady(); }
    // through the clip's last second the newest frame is kept (the seam's held frame)
    AVPlayerItem* it = _player.currentItem;
    double dur = CMTimeGetSeconds(it.duration), cur = CMTimeGetSeconds(t);
    if (dur > 0 && dur - cur < 1.0) {
      if (!_tHold || _tHold.width != _tVid.width || _tHold.height != _tVid.height || _tHold.pixelFormat != _tVid.pixelFormat) {
        MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:_tVid.pixelFormat
                                                                                       width:_tVid.width height:_tVid.height mipmapped:NO];
        td.usage = MTLTextureUsageShaderRead;
        td.storageMode = MTLStorageModePrivate;
        _tHold = [_dev newTextureWithDescriptor:td];
      }
      id<MTLBlitCommandEncoder> bl = [cb blitCommandEncoder];
      [bl copyFromTexture:_tVid toTexture:_tHold];
      [bl endEncoding];
      _hold = true;
    }
  }
  CVPixelBufferRelease(pb);
}

static NSData* b64(NSString* s) { return s.length ? [[NSData alloc] initWithBase64EncodedString:s options:0] : nil; }

// the star signs, the field, the wave and the rest, as the page's star()/line() calls, expanded to vertices here
static void expandParticles(std::vector<float>& out, const float* st, size_t nst, const float* ln, size_t nln) {
  out.clear();
  auto v = [&](float x, float y, float r, float g, float b, float a, float lx, float ly, float k) {
    if (out.size() >= 9600 * 9) return;
    out.insert(out.end(), {x, y, r, g, b, a, lx, ly, k});
  };
  static const float P[6][2] = {{-1, -1}, {1, -1}, {1, 1}, {-1, -1}, {1, 1}, {-1, 1}};
  for (size_t i = 0; i + 8 <= nst; i += 8) {
    float x = st[i], y = st[i + 1], s = st[i + 2], a = st[i + 6], rot = st[i + 7];
    float c = cosf(rot) * s, si = sinf(rot) * s;
    for (auto& p : P) v(x + p[0] * c - p[1] * si, y + p[0] * si + p[1] * c, st[i + 3], st[i + 4], st[i + 5], a, p[0], p[1], 1);
  }
  for (size_t i = 0; i + 10 <= nln; i += 10) {
    float x0 = ln[i], y0 = ln[i + 1], x1 = ln[i + 2], y1 = ln[i + 3], wd = ln[i + 4], a0 = ln[i + 8], a1 = ln[i + 9];
    float dx = x1 - x0, dy = y1 - y0, L = hypotf(dx, dy);
    if (L == 0) L = 1;
    float h = wd / 2 + 1, nx = -dy / L * h, ny = dx / L * h;
    float Q[6][4] = {{x0 + nx, y0 + ny, a0, 1}, {x0 - nx, y0 - ny, a0, -1}, {x1 - nx, y1 - ny, a1, -1},
                     {x0 + nx, y0 + ny, a0, 1}, {x1 - nx, y1 - ny, a1, -1}, {x1 + nx, y1 + ny, a1, 1}};
    for (auto& q : Q) v(q[0], q[1], ln[i + 5], ln[i + 6], ln[i + 7], q[2], 0, q[3] * h / (wd / 2 + .5), 0);
  }
}

// ONE FRAME OF THE PAGE'S STATE (the bridge's `sky` op, at the page's rate): the shaders' uniforms by name, the
// flags for the trail and bloom passes, the particles as packed float32 (base64), the real stars as a PNG.
- (void)applyPacket:(NSDictionary*)p {
  if (![p isKindOfClass:NSDictionary.class]) return;
  ShowU ns;
  AurU na;
  {
    std::lock_guard<std::mutex> g(_stMu);
    ns = _show;   // fields the packet leaves out stay as they were
    na = _aur;
  }
  fill(&ns, SHOW_F, p[@"show"]);
  fill(&na, AUR_F, p[@"aur"]);
  NSData* sd = b64(p[@"st"]);
  NSData* ld = b64(p[@"ln"]);
  std::vector<float> pv;
  expandParticles(pv, (const float*)sd.bytes, sd.length / 4, (const float*)ld.bytes, ld.length / 4);
  id<MTLTexture> stars = nil;
  if ([p[@"stars"] isKindOfClass:NSString.class]) {   // a data: URL of a PNG, when the catalogue's stars changed
    NSString* u = p[@"stars"];
    NSRange r = [u rangeOfString:@"base64,"];
    NSData* png = r.location == NSNotFound ? nil : b64([u substringFromIndex:NSMaxRange(r)]);
    if (png) stars = [self textureFromData:png];
  }
  double now = now_s();
  std::lock_guard<std::mutex> g(_stMu);
  if (_havePkt) {
    double dtp = now - _pktAt;
    if (dtp > .004 && dtp < .25) _pktDur = _pktDur * .8 + dtp * .2;
    // from what is on screen now, so a late or early packet never jumps
    float k = (float)std::min(1.0, (now - _pktAt) / std::max(.008, _pktDur));
    _fromShow = lerpS(_fromShow, _toShow, k);
    _fromAur = lerpA(_fromAur, _toAur, k);
  } else {
    _fromShow = ns;
    _fromAur = na;
    _pktDur = 1.0 / 60;
  }
  _toShow = ns;
  _toAur = na;
  _pktAt = now;
  _havePkt = true;
  _pv = std::move(pv);
  if (stars) _tStars = stars;
  if ([p[@"feed"] isKindOfClass:NSNumber.class]) _feedOn = [p[@"feed"] boolValue];
  if ([p[@"blur"] isKindOfClass:NSNumber.class]) _blurOn = [p[@"blur"] boolValue];
  if ([p[@"scale"] isKindOfClass:NSNumber.class]) {
    float sc = [p[@"scale"] floatValue];
    if (sc > .25f && sc <= 2.f && fabsf(sc - _renderScale) > .01f) dispatch_async(dispatch_get_main_queue(), ^{ [self setRenderScale:sc]; });
  }
  if ([p[@"css"] isKindOfClass:NSArray.class] && [p[@"css"] count] == 2) _css = {[p[@"css"][0] floatValue], [p[@"css"][1] floatValue]};
  _scene = @"sky";
}

- (id<MTLTexture>)textureFromData:(NSData*)d {
  CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)d, nullptr);
  if (!src) return nil;
  CGImageRef img = CGImageSourceCreateImageAtIndex(src, 0, nullptr);
  CFRelease(src);
  if (!img) return nil;
  size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
  std::vector<uint8_t> px(w * h * 4);
  CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef cx = CGBitmapContextCreate(px.data(), w, h, 8, w * 4, cs, kCGImageAlphaPremultipliedLast);
  CGContextClearRect(cx, CGRectMake(0, 0, w, h));
  CGContextDrawImage(cx, CGRectMake(0, 0, w, h), img);
  CGContextRelease(cx);
  CGColorSpaceRelease(cs);
  CGImageRelease(img);
  // the page uploads its canvas straight (not premultiplied) and the shader multiplies by alpha itself
  for (size_t i = 0; i < px.size(); i += 4) {
    uint8_t a = px[i + 3];
    if (a > 0 && a < 255)
      for (int c = 0; c < 3; c++) px[i + c] = (uint8_t)std::min(255, (px[i + c] * 255 + a / 2) / a);
  }
  MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:w height:h mipmapped:NO];
  id<MTLTexture> t = [_dev newTextureWithDescriptor:td];
  [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:px.data() bytesPerRow:w * 4];
  return t;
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
  std::vector<float> pvLocal;
  float snapReq = 0;
  {
    std::lock_guard<std::mutex> g(_stMu);
    su = _show;
    au = _aur;
    if (_havePkt) {   // the page's packets: ease from what was on screen to the newest, over a packet interval
      float k = (float)std::min(1.0, std::max(0.0, (now_s() - _pktAt) / std::max(.008, _pktDur)));
      su = lerpS(_fromShow, _toShow, k);
      au = lerpA(_fromAur, _toAur, k);
    }
    pvLocal = _pv;
    snapReq = _havePkt ? _toShow.utr2.x : _show.utr2.x;   // the page's newest frame id: a new one asks for this frame to be kept
    {static const bool rich = !getenv("SKY_PARITY"); su.nx = rich ? std::min(1.f, std::max(0.f, su.mon)) : 0.f; static const float msk = getenv("SKY_NX_MASK") ? (float)atoi(getenv("SKY_NX_MASK")) : 63.f; su.nxm = msk; if (rich) su.cps.w = 1.f;   // the cloud pass at this sky's quality (6b769): five octaves, the lit gradient, the shadows on the sea; the page's under SKY_PARITY=1
      // the EDR headroom, ramped in over ~.25 s (never a flash): only on a float16 layer, only at Ultra
      if (_edr && su.nx > .5f) { double nw = now_s(); float dtp = (float)std::min(.1, std::max(0., nw - _edrAt)); _edrAt = nw; _edrK += (1.f - _edrK) * (1.f - expf(-dtp / .25f)); }
      else if (_edr) { _edrK *= .9f; }
      su.nxp1 = _edr ? std::max(0.f, _edrMax - 1.f) * _edrK : 0.f;
      if (getenv("SKY_EDR_STILL") && su.nx > .5f) su.nxp1 = 2.f;}   // native only (6b730): the Metal sky's extras at Ultra; SKY_PARITY=1 turns them off for the pixel proof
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
  if (su.cps.w > .5f && (double)W * H > 3.0e6) su.cps.w = 0.f;   // past 3 MP (a big window at Full's 1.5 scale) the page's lighter pass, so the dive stays inside the frame at 120 Hz (6b769)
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
  // the trails: the footage's lights build a long exposure in A/B (ping-pong), then the bloom's chain at a half
  // and a quarter; the page runs the feed in Balanced (unseen) and the bloom in Full and Ultra only
  double dt = _dtOverride > 0 ? _dtOverride : (_lastTs > 0 ? std::min(.1, std::max(.002, ts - _lastTs)) : 1.0 / 60);
  _lastTs = ts;
  auto mk = [&](int w_, int h_) {
    MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                   width:std::max(2, w_) height:std::max(2, h_) mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModePrivate;
    return [_dev newTextureWithDescriptor:td];
  };
  if (!_tA || (int)_tA.width != W || (int)_tA.height != H) {
    _tA = mk(W, H); _tB = mk(W, H);
    _tH1 = mk(W >> 1, H >> 1); _tV1 = mk(W >> 1, H >> 1);
    _tH2 = mk(W >> 2, H >> 2); _tV2 = mk(W >> 2, H >> 2); _tSk = mk(W >> 2, H >> 2);
    for (id<MTLTexture> t0 : {_tA, _tB, _tH1, _tV1, _tH2, _tV2, _tSk}) {   // new targets start at 0, as the page's do
      MTLRenderPassDescriptor* cr = [MTLRenderPassDescriptor renderPassDescriptor];
      cr.colorAttachments[0].texture = t0;
      cr.colorAttachments[0].loadAction = MTLLoadActionClear;
      cr.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
      cr.colorAttachments[0].storeAction = MTLStoreActionStore;
      [[cb renderCommandEncoderWithDescriptor:cr] endEncoding];
    }
  }
  auto pass = [&](id<MTLTexture> dst, id<MTLRenderPipelineState> pso, const void* bytes, size_t len, id<MTLTexture> t0, id<MTLTexture> t1) {
    MTLRenderPassDescriptor* r = [MTLRenderPassDescriptor renderPassDescriptor];
    r.colorAttachments[0].texture = dst;
    r.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    r.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:r];
    [e setRenderPipelineState:pso];
    [e setFragmentBytes:bytes length:len atIndex:0];
    [e setFragmentTexture:t0 atIndex:0];
    if (t1) [e setFragmentTexture:t1 atIndex:1];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
  };
  [self pullFootage:cb];
  id<MTLTexture> vid = _tVid ? _tVid : _tBlack;
  if (_restartAt > 0) {   // the seam: smootherstep over 1.4 s from the held frame into the new start
    double u = std::min(1.0, (now_s() - _restartAt) / 1.4);
    su.hmix = (float)(u * u * u * (u * (u * 6 - 15) + 10));
    if (u >= 1) { _restartAt = 0; _hold = false; }
  }
  if (_feedOn) {
    FeedU fu;
    fu.vmap = su.vmap;
    fu.vpx = {1.2f / (float)vid.width, 1.2f / (float)vid.height};
    fu.tpx = {1.f / W, 1.f / H};
    fu.decay = (float)pow(.955, dt * 60);
    fu.edecay = (float)pow(.86, dt * 60);
    fu.hiT = su.hiT;
    fu.atk = (float)std::min(.1, dt * .8);
    pass(_tB, _pFeed, &fu, sizeof fu, vid, _tA);
    if (_blurOn) {
      auto blur = [&](id<MTLTexture> src, id<MTLTexture> dst, float dx, float dy) {
        BlurU bu = {{dx / (float)src.width, dy / (float)src.height}, {0, 0}};
        pass(dst, _pBlur, &bu, sizeof bu, src, nil);
      };
      blur(_tB, _tH1, 2.4f, 0); blur(_tH1, _tV1, 0, 1.2f); blur(_tV1, _tH2, 2.4f, 0); blur(_tH2, _tV2, 0, 1.6f); blur(_tV2, _tSk, 7, 0);
    }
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
  const BOOL half = tex.pixelFormat == MTLPixelFormatRGBA16Float;
  [en setRenderPipelineState:half ? _pShowE : _pShow];
  [en setFragmentBytes:&su length:sizeof su atIndex:0];
  id<MTLTexture> texs[9] = {vid, _feedOn ? _tB : _tClear, _blurOn ? _tV1 : _tClear, _blurOn ? _tV2 : _tClear, _blurOn ? _tSk : _tClear, aurOn ? _tAur : _tClear, _tHold ? _tHold : vid, _tStars, _tSnap ? _tSnap : _tClear};
  for (int i = 0; i < 9; i++) [en setFragmentTexture:texs[i] atIndex:i];
  [en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
  if (!pvLocal.empty() && _css.x > 0) {   // the particles, additive, over the sky
    [en setRenderPipelineState:half ? _pPfxE : _pPfx];
    [en setVertexBuffer:[_dev newBufferWithBytes:pvLocal.data() length:pvLocal.size() * 4 options:MTLResourceStorageModeShared] offset:0 atIndex:0];   // up to 9600 vertices: past setVertexBytes's 4 KB
    float res[4] = {_css.x, _css.y, 0, 0};
    [en setVertexBytes:res length:sizeof res atIndex:1];
    [en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:pvLocal.size() / 9];
  }
  [en endEncoding];
  if (snapReq != _snapId) {   // the level change (6b769): keep this frame (still the old scene: the page sends the new one only after it asked)
    if (!_tSnap || _tSnap.width != tex.width || _tSnap.height != tex.height || _tSnap.pixelFormat != tex.pixelFormat) {
      MTLTextureDescriptor* sd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:tex.pixelFormat width:tex.width height:tex.height mipmapped:NO];
      sd.usage = MTLTextureUsageShaderRead;
      sd.storageMode = MTLStorageModePrivate;
      _tSnap = [_dev newTextureWithDescriptor:sd];
    }
    id<MTLBlitCommandEncoder> bl = [cb blitCommandEncoder];
    [bl copyFromTexture:tex toTexture:_tSnap];
    [bl endEncoding];
    _snapId = snapReq;
  }
  if (_feedOn) std::swap(_tA, _tB);   // the newest trail becomes the next frame's prev
}

- (NSData*)stillWithState:(NSDictionary*)st width:(int)w height:(int)h {
  [self applyState:st];
  const BOOL edrStill = getenv("SKY_EDR_STILL") != nullptr;   // the harness: a float16 frame (raw half floats), headroom 3, to prove the EDR path without a screen
  MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:edrStill ? MTLPixelFormatRGBA16Float : MTLPixelFormatBGRA8Unorm
                                                                                 width:w height:h mipmapped:NO];
  td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
  td.storageMode = MTLStorageModeShared;
  id<MTLTexture> tex = [_dev newTextureWithDescriptor:td];
  _packetAt = -1;
  _lastTs = 0;
  for (int i = 0, n = std::max(1, _stillFrames); i < n; i++) {   // the trails need their frames to build
    id<MTLCommandBuffer> cb = [_q commandBuffer];
    [self encodeFrame:cb target:tex t:0 at:i / 60.0];
    [cb commit];
    [cb waitUntilCompleted];
  }
  const size_t bpp = edrStill ? 8 : 4;
  NSMutableData* out = [NSMutableData dataWithLength:(size_t)w * h * bpp];
  [tex getBytes:out.mutableBytes bytesPerRow:(size_t)w * bpp fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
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

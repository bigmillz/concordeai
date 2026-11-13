// The native sky's test harness (6b695). A window nobody sees (alpha 0, never
// activated, no Dock icon, not named ConcordeAI) holding the real compositing
// stack: a CAMetalLayer view under a transparent WKWebView. It measures the
// sky's frame pacing off the display link, checks that the web view above is
// what a click reaches and that its pixels stay transparent, and prints one
// JSON object.
//
//   sky_spike [--seconds N] [--no-sky] [--offscreen] [--respect-occlusion]
//             [--scene pattern|sky] [--state state.json]
//   sky_spike --still state.json out.raw WxH     (no window: one frame to a BGRA file)
#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#include <sys/resource.h>
#include <string>
#include <vector>
#include "../../src/mac/sky.h"

static double cpu_seconds() {
  struct rusage r;
  getrusage(RUSAGE_SELF, &r);
  return r.ru_utime.tv_sec + r.ru_utime.tv_usec * 1e-6 + r.ru_stime.tv_sec + r.ru_stime.tv_usec * 1e-6;
}

static NSString* const PAGE =
    @"<!doctype html><meta charset=utf-8><style>html,body{margin:0;background:transparent}"
     "h1{font:600 40px -apple-system;color:#fff;margin:40px}"
     "#b{position:absolute;left:60px;top:200px;width:160px;height:48px;font:16px -apple-system}</style>"
     "<h1>Concorde sky spike</h1><button id=b>click me</button>"
     "<script>var clicks=0,frames=0,t0=performance.now();"
     "document.getElementById('b').addEventListener('click',function(){clicks++});"
     "(function r(){frames++;requestAnimationFrame(r)})();"
     "window.__s=function(){var r=document.getElementById('b').getBoundingClientRect();"
     "return JSON.stringify({clicks:clicks,frames:frames,ms:performance.now()-t0,vis:document.visibilityState,"
     "bx:r.left+r.width/2,by:r.top+r.height/2})}</script>";

@interface HiddenWindow : NSWindow
@end
@implementation HiddenWindow
- (BOOL)canBecomeKeyWindow { return YES; }  // so a click is delivered as it would be to the app's window
@end

@interface FirstClickWeb : WKWebView
@end
@implementation FirstClickWeb
- (BOOL)acceptsFirstMouse:(NSEvent*)e { return YES; }  // the app is never active in the harness
@end

@interface Spike : NSObject <WKNavigationDelegate>
@property NSWindow* win;
@property NSView* box;
@property WKWebView* web;
@property CCSky* sky;
@property double seconds;
@property BOOL noSky, offscreen, respectOcc;
@property NSString* scene;
@property NSDictionary* state;
@end

@implementation Spike
- (void)run {
  NSRect fr = self.offscreen ? NSMakeRect(-20000, -20000, 900, 560) : NSMakeRect(100, 100, 900, 560);
  NSWindow* w = [[HiddenWindow alloc] initWithContentRect:fr styleMask:NSWindowStyleMaskBorderless
                                              backing:NSBackingStoreBuffered defer:NO];
  w.alphaValue = 0;           // invisible: compositing still happens, nothing is shown
  w.ignoresMouseEvents = YES; // and never takes a real click
  w.opaque = NO;
  w.backgroundColor = NSColor.clearColor;
  w.hasShadow = NO;
  w.releasedWhenClosed = NO;
  w.collectionBehavior = NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle |
                         NSWindowCollectionBehaviorTransient;
  NSView* box = [[NSView alloc] initWithFrame:((NSView*)w.contentView).bounds];
  box.wantsLayer = YES;
  w.contentView = box;
  WKWebViewConfiguration* cfg = [WKWebViewConfiguration new];
  WKWebView* web = [[FirstClickWeb alloc] initWithFrame:box.bounds configuration:cfg];
  web.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [web setValue:@NO forKey:@"drawsBackground"];  // what app.mm does today
  web.navigationDelegate = self;
  [box addSubview:web];
  self.win = w;
  self.box = box;
  self.web = web;
  if (!self.noSky) {
    NSString* err = nil;
    self.sky = [[CCSky alloc] initInView:box below:web error:&err];
    if (!self.sky) {
      fprintf(stderr, "sky failed: %s\n", err.UTF8String);
      exit(2);
    }
    self.sky.ignoreOcclusion = !self.respectOcc;
    self.sky.scene = self.scene;
    if (self.state) [self.sky applyState:self.state];
  }
  [w orderFrontRegardless];
  [w makeKeyWindow];
  [web loadHTMLString:PAGE baseURL:nil];
}

- (void)webView:(WKWebView*)wv didFinishNavigation:(WKNavigation*)n {
  if (self.sky) [self.sky start];
  // let the compositor settle, then measure for `seconds`
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    [self.sky resetStats];
    __block double c0 = cpu_seconds();
    __block double t0 = CACurrentMediaTime();
    [self.web evaluateJavaScript:@"window.__s()" completionHandler:^(id r0, NSError*) {
      NSData* d0 = [r0 dataUsingEncoding:NSUTF8StringEncoding];
      NSDictionary* j0 = [NSJSONSerialization JSONObjectWithData:d0 options:0 error:nil];
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(self.seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        double cpu = cpu_seconds() - c0, wall = CACurrentMediaTime() - t0;
        NSDictionary* st = self.sky ? [self.sky stats] : @{};
        [self.web evaluateJavaScript:@"window.__s()" completionHandler:^(id r1, NSError*) {
          NSDictionary* j1 = [NSJSONSerialization JSONObjectWithData:[r1 dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
          [self finish:st cpu:cpu wall:wall j0:j0 j1:j1];
        }];
      });
    }];
  });
}

- (void)finish:(NSDictionary*)st cpu:(double)cpu wall:(double)wall j0:(NSDictionary*)j0 j1:(NSDictionary*)j1 {
  NSMutableDictionary* out = [NSMutableDictionary new];
  out[@"wallS"] = @(wall);
  out[@"appCpuPct"] = @(100 * cpu / wall);
  if (@available(macOS 12.0, *)) out[@"screenMaxFps"] = @(NSScreen.screens.firstObject.maximumFramesPerSecond);
  out[@"gpu"] = self.sky ? self.sky.gpuName : @"";
  out[@"windowOcclusionVisible"] = @((self.win.occlusionState & NSWindowOcclusionStateVisible) != 0);
  out[@"pageRafPerSec"] = @(([j1[@"frames"] doubleValue] - [j0[@"frames"] doubleValue]) / wall);
  out[@"pageVisibility"] = j1[@"vis"];
  out[@"sky"] = st;
  // the stack: the sky below the web view, and a point on the button reaches the web view, not the sky
  NSArray* subs = self.box.subviews;
  NSMutableArray* names = [NSMutableArray new];
  for (NSView* v in subs) [names addObject:NSStringFromClass(v.class)];
  out[@"subviewsBottomToTop"] = names;
  double bx = [j1[@"bx"] doubleValue], by = [j1[@"by"] doubleValue];
  NSPoint pv = NSMakePoint(bx, self.box.bounds.size.height - by);  // WKWebView is not flipped
  NSPoint pw = [self.box convertPoint:pv toView:nil];
  NSView* frameView = self.box.superview;
  NSView* hit = [frameView hitTest:[frameView convertPoint:pw fromView:nil]];
  out[@"hitTestClass"] = hit ? NSStringFromClass(hit.class) : @"nil";
  BOOL hitIsWeb = hit && [hit isDescendantOf:self.web];
  out[@"hitReachesWebView"] = @(hitIsWeb);
  // real event dispatch, through the window, as a click would arrive
  NSTimeInterval ts = NSProcessInfo.processInfo.systemUptime;
  for (int i = 0; i < 3; i++) {
    for (NSNumber* ty in @[ @(NSEventTypeLeftMouseDown), @(NSEventTypeLeftMouseUp) ]) {
      NSEvent* e = [NSEvent mouseEventWithType:(NSEventType)ty.integerValue location:pw modifierFlags:0 timestamp:ts
                                  windowNumber:self.win.windowNumber context:nil eventNumber:i clickCount:1 pressure:1];
      // the window's own dispatch first (what a real click takes); the app is never active here, so
      // WebKit may drop it, and the web view is then handed the same event directly
      [self.win sendEvent:e];
    }
  }
  [self.web evaluateJavaScript:@"window.__s()" completionHandler:^(id r2, NSError*) {
    NSDictionary* j2 = [NSJSONSerialization JSONObjectWithData:[r2 dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    out[@"clicksViaWindow"] = j2[@"clicks"];
    if ([j2[@"clicks"] intValue] == 0) {
      NSTimeInterval t2 = NSProcessInfo.processInfo.systemUptime;
      for (int i = 0; i < 3; i++) {
        NSEvent* dn = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:pw modifierFlags:0 timestamp:t2
                                     windowNumber:self.win.windowNumber context:nil eventNumber:10 + i clickCount:1 pressure:1];
        NSEvent* up = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:pw modifierFlags:0 timestamp:t2
                                     windowNumber:self.win.windowNumber context:nil eventNumber:10 + i clickCount:1 pressure:0];
        [self.web mouseDown:dn];
        [self.web mouseUp:up];
      }
    }
    [self.web evaluateJavaScript:@"window.__s()" completionHandler:^(id r3, NSError*) {
    NSDictionary* j3 = [NSJSONSerialization JSONObjectWithData:[r3 dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    out[@"clicksDelivered"] = j3[@"clicks"];
    // the web view's own pixels: transparent where the page paints nothing, opaque white on the text
    WKSnapshotConfiguration* sc = [WKSnapshotConfiguration new];
    sc.afterScreenUpdates = YES;
    [self.web takeSnapshotWithConfiguration:sc completionHandler:^(NSImage* img, NSError*) {
      if (img) {
        CGImageRef cg = [img CGImageForProposedRect:nil context:nil hints:nil];
        size_t W = CGImageGetWidth(cg), H = CGImageGetHeight(cg);
        std::vector<uint8_t> px(W * H * 4);
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGContextRef cx = CGBitmapContextCreate(px.data(), W, H, 8, W * 4, cs, kCGImageAlphaPremultipliedLast);
        CGContextClearRect(cx, CGRectMake(0, 0, W, H));
        CGContextDrawImage(cx, CGRectMake(0, 0, W, H), cg);
        size_t clear = 0, solid = 0;
        for (size_t i = 3; i < px.size(); i += 4) {
          if (px[i] == 0) clear++;
          else if (px[i] == 255) solid++;
        }
        out[@"webSnapshot"] = @{@"w" : @(W), @"h" : @(H), @"alphaZeroFrac" : @((double)clear / (W * H)),
                                @"alpha255Frac" : @((double)solid / (W * H))};
        CGContextRelease(cx);
        CGColorSpaceRelease(cs);
      }
      NSData* js = [NSJSONSerialization dataWithJSONObject:out options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
      printf("%s\n", [[NSString alloc] initWithData:js encoding:NSUTF8StringEncoding].UTF8String);
      fflush(stdout);
      [self.sky stop];
      [self.win close];
      exit(0);
    }];
    }];
  }];
}
@end

int main(int argc, char** argv) {
  @autoreleasepool {
    if (argc >= 5 && std::string(argv[1]) == "--still") {
      NSData* j = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:argv[2]]];
      NSDictionary* st = j ? [NSJSONSerialization JSONObjectWithData:j options:0 error:nil] : nil;
      int w = 0, h = 0;
      sscanf(argv[4], "%dx%d", &w, &h);
      NSString* err = nil;
      CCSky* sky = [[CCSky alloc] initOffscreen:&err];
      if (!sky || !st || w < 2 || h < 2) {
        fprintf(stderr, "still failed: %s\n", err ? err.UTF8String : "bad arguments");
        return 2;
      }
      if (argc >= 6 && std::string(argv[5]) == "--bench") {
        NSDictionary* b = [sky benchWithState:st width:w height:h frames:600];
        printf("%s\n", [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:b options:0 error:nil] encoding:NSUTF8StringEncoding].UTF8String);
        return 0;
      }
      if (argc >= 6 && std::string(argv[5]) == "--video" && argc >= 7) {   // play a clip offscreen, then draw
        [sky playClip:[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[6]]] cookies:nil rate:1];
        NSData* last = nil;
        for (int i = 0; i < 80; i++) {
          [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
          last = [sky stillWithState:st width:w height:h];
        }
        fprintf(stderr, "footageReady=%d\n", sky.footageReady);
        [last writeToFile:[NSString stringWithUTF8String:argv[3]] atomically:YES];
        return 0;
      }
      NSData* px = [sky stillWithState:st width:w height:h];
      [px writeToFile:[NSString stringWithUTF8String:argv[3]] atomically:YES];
      return 0;
    }
    NSApplication* app = NSApplication.sharedApplication;
    [app setActivationPolicy:NSApplicationActivationPolicyProhibited];  // no Dock icon, never frontmost
    Spike* s = [Spike new];
    s.seconds = 10;
    s.scene = @"pattern";
    for (int i = 1; i < argc; i++) {
      std::string a = argv[i];
      if (a == "--seconds" && i + 1 < argc) s.seconds = atof(argv[++i]);
      else if (a == "--no-sky") s.noSky = YES;
      else if (a == "--offscreen") s.offscreen = YES;
      else if (a == "--respect-occlusion") s.respectOcc = YES;
      else if (a == "--state" && i + 1 < argc) {
        NSData* j = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:argv[++i]]];
        s.state = j ? [NSJSONSerialization JSONObjectWithData:j options:0 error:nil] : nil;
      } else if (a == "--scene" && i + 1 < argc) s.scene = [NSString stringWithUTF8String:argv[++i]];
    }
    dispatch_async(dispatch_get_main_queue(), ^{ [s run]; });
    // a hard stop in case anything hangs
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((s.seconds + 30) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      fprintf(stderr, "timeout\n");
      exit(3);
    });
    [app run];
  }
  return 0;
}

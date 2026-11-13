// THE NATIVE SKY (6b695, per Patrick: "120 Hz smoothness", "maximum").
//
// WKWebView caps a page's rendering near 60 fps; the only switch for that is
// a private WebKit feature (app.mm's allow_full_frame_rate), which the App
// Store build must not use. The public route is this: a CAMetalLayer in a
// view of its own UNDER the transparent web view, drawn from the view's
// CADisplayLink at the screen's own rate (120 Hz on ProMotion), on a render
// thread of its own so the main thread's work (bridge messages, voice, the
// engine panel) never costs it a frame. The page owns the state and sends it
// over the `concorde` bridge (op "sky"); this draws it. No private API.
#pragma once
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

@interface CCSky : NSObject
// Seats the sky view in `box`, directly below `web`. nil when this Mac has no
// Metal device or a shader would not compile (the page then keeps its WebGL
// sky: the fallback). `error` says why.
- (nullable instancetype)initInView:(NSView*)box below:(NSView*)web error:(NSString* _Nullable* _Nullable)error;
@property(nonatomic, readonly) NSView* view;
@property(nonatomic, readonly) NSString* gpuName;
// "pattern": the spike's test pattern (a moving bar, to see pacing); "sky".
@property(nonatomic, copy) NSString* scene;
// Run through occlusion (the headless harness only: its window is invisible)
@property(nonatomic) BOOL ignoreOcclusion;
// the page's state, as the bridge's `sky` op sends it (phase 4)
- (void)applyState:(NSDictionary*)st;
- (void)start;
- (void)stop;
// frame pacing since the last reset: display-link ticks, presented frames,
// CPU encode ms, GPU ms; percentiles and the count of late frames
- (NSDictionary*)stats;
- (void)resetStats;
// stills: one frame at the state given (applyState's dictionary), at a fixed clock, no display link, no
// view (the comparison against the page's WebGL sky); BGRA8, w*4 bytes a row
- (nullable NSData*)stillWithState:(NSDictionary*)st width:(int)w height:(int)h;
- (NSDictionary*)benchWithState:(NSDictionary*)st width:(int)w height:(int)h frames:(int)n;
- (nullable instancetype)initOffscreen:(NSString* _Nullable* _Nullable)error;
@property(nonatomic) float renderScale;
@end

NS_ASSUME_NONNULL_END

// The shell's own dictation code with no window and no microphone (NOTES 6b772).
//
// cpp/src/mac/voice.mm and voice_sa.swift are compiled into this binary
// exactly as the app compiles them (CONCORDE_PROBE on), and driven through
// the same bridge the page uses, -handle:reply: with {act:"warm"|"start"|
// "stop"}. The probe's file input (CONCORDE_VOICE_FILE) stands in for the
// microphone: each clip is read in real time, block by block, into the same
// conversion and recognizer path a tap feeds. Every event the page would get
// (listening, level, partial, final, refined, eof) is stamped on arrival.
// With --door PORT KEY TOKEN the shell's loopback door is a dev copy's, so
// Parakeet's live words and whisper's refinement run as they do in the app.
//
//   probe --mics   (the built-in and the default input by name; nothing is opened)
//   probe CLIPDIR OUT.json [--door PORT KEY TOKEN] [--only id,id] [--tail S]
//         [--idle S] [--boot-warm S] [--no-warm] [--presses N]
//
// --boot-warm S: the page's own boot warm, S seconds before the first press
// (the page warms 1.2 s after load; 0 skips it); --idle S: a pause before
// every press after the first; --presses N: only the first N clips.
// No window, no microphone, nothing leaves the computer.
#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>

#include <chrono>
#include <mutex>
#include <string>
#include <vector>

#import "voice.h"

static std::mutex m;
static std::vector<std::pair<double, NSDictionary*>> evs;

static double now_ms() {
  using namespace std::chrono;
  return duration<double, std::milli>(steady_clock::now().time_since_epoch()).count();
}

@interface CCVoice (ProbeEmit)
- (void)emit:(NSDictionary*)ev;
@end

@interface CCVoiceProbe : CCVoice
@property(copy) void (^onEv)(NSDictionary* ev, double t);
@end
@implementation CCVoiceProbe
- (void)emit:(NSDictionary*)ev {
  // the page gets it on the main thread (evaluateJavaScript); stamped there
  double t0 = now_ms();
  dispatch_async(dispatch_get_main_queue(), ^{
    if (self.onEv) self.onEv(ev, now_ms());
    (void)t0;
  });
}
@end

int main(int argc, char** argv) {
  @autoreleasepool {
    if (argc == 2 && std::string(argv[1]) == "--mics") {   // which microphones dictation would take (nothing opened)
      printf("%s\n", [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:[CCVoice micInfo] options:0 error:nil]
                                           encoding:NSUTF8StringEncoding].UTF8String);
      return 0;
    }
    if (argc < 3) {
      fprintf(stderr, "usage: probe CLIPDIR OUT.json [--door PORT KEY TOKEN] [--only ids] [--tail S] [--idle S] [--boot-warm S] [--no-warm] [--presses N]\n");
      return 2;
    }
    NSString* dir = @(argv[1]);
    NSString* outPath = @(argv[2]);
    __block NSString *port = nil, *key = nil, *tok = nil;
    NSSet* only = nil;
    double tail = 0.4, idle = 0, bootWarm = 1.2;
    bool warm = true;
    long presses = 1 << 30;
    for (int i = 3; i < argc; ++i) {
      std::string a = argv[i];
      if (a == "--door" && i + 3 < argc) { port = @(argv[++i]); key = @(argv[++i]); tok = @(argv[++i]); }
      else if (a == "--only" && i + 1 < argc) only = [NSSet setWithArray:[@(argv[++i]) componentsSeparatedByString:@","]];
      else if (a == "--tail" && i + 1 < argc) tail = atof(argv[++i]);
      else if (a == "--idle" && i + 1 < argc) idle = atof(argv[++i]);
      else if (a == "--boot-warm" && i + 1 < argc) bootWarm = atof(argv[++i]);
      else if (a == "--no-warm") warm = false;
      else if (a == "--presses" && i + 1 < argc) presses = atol(argv[++i]);
    }
    NSData* md = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"manifest.json"]];
    NSArray* man = md ? [NSJSONSerialization JSONObjectWithData:md options:0 error:nil] : nil;
    if (![man isKindOfClass:NSArray.class]) { fprintf(stderr, "no manifest\n"); return 2; }

    double tLaunch = now_ms();
    CCVoiceProbe* v = [[CCVoiceProbe alloc] initWithWeb:(WKWebView* _Nonnull)nil];
    if (port) {
      v.refineAuth = ^NSDictionary* { return @{@"port" : port, @"key" : key, @"token" : tok}; };
    }
    v.onEv = ^(NSDictionary* ev, double t) {
      std::lock_guard<std::mutex> g(m);
      evs.emplace_back(t, ev);
    };
    auto call = ^NSDictionary*(NSDictionary* cmd, double* tReply) {
      dispatch_semaphore_t s = dispatch_semaphore_create(0);
      __block NSDictionary* r = nil;
      dispatch_async(dispatch_get_main_queue(), ^{
        [v handle:cmd reply:^(id o) { r = o; if (tReply) *tReply = now_ms(); dispatch_semaphore_signal(s); }];
      });
      dispatch_semaphore_wait(s, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
      return r;
    };
    // wait for an event of this kind for utterance u (or any u when u == 0)
    auto waitEv = ^double(NSString* kind, long u, double timeoutMs) {
      double t0 = now_ms();
      while (now_ms() - t0 < timeoutMs) {
        {
          std::lock_guard<std::mutex> g(m);
          for (auto& [t, ev] : evs)
            if ([ev[@"ev"] isEqualToString:kind] && (!u || [ev[@"u"] longValue] == u)) return t;
        }
        [NSThread sleepForTimeInterval:0.005];
      }
      return -1;
    };

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSMutableDictionary* out = [NSMutableDictionary new];
      NSMutableArray* clips = [NSMutableArray new];
      if (warm && bootWarm > 0) {
        [NSThread sleepForTimeInterval:bootWarm];
        double tw0 = now_ms(), tw1 = 0;
        NSDictionary* w = call(@{@"act" : @"warm", @"lang" : @""}, &tw1);
        out[@"warm"] = @{@"reply" : w ?: @{}, @"ms" : @(tw1 - tw0), @"since_launch_ms" : @(tw0 - tLaunch)};
        fprintf(stderr, "warm %.0f ms: %s\n", tw1 - tw0, w.description.UTF8String);
        // the page's first press comes a moment later at the earliest
        [NSThread sleepForTimeInterval:1.0];
      }
      long n = 0;
      for (NSDictionary* c in man) {
        NSString* cid = c[@"id"];
        if (only && ![only containsObject:cid]) continue;
        if (n >= presses) break;
        if (n && idle > 0) [NSThread sleepForTimeInterval:idle];
        ++n;
        NSString* wav = [dir stringByAppendingPathComponent:[cid stringByAppendingString:@".wav"]];
        setenv("CONCORDE_VOICE_FILE", wav.fileSystemRepresentation, 1);
        {
          std::lock_guard<std::mutex> g(m);
          evs.clear();
        }
        double tPress = now_ms(), tReply = 0;
        NSDictionary* r = call(@{@"act" : @"start", @"lang" : @""}, &tReply);
        long u = [r[@"u"] longValue];
        if (![r[@"ok"] boolValue]) { fprintf(stderr, "%s start refused %s\n", cid.UTF8String, r.description.UTF8String); continue; }
        double tEof = waitEv(@"eof", u, 60000);
        [NSThread sleepForTimeInterval:tail];
        double tStop = now_ms();
        call(@{@"act" : @"stop", @"u" : @(u)}, nullptr);
        waitEv(@"done", u, 4000);
        waitEv(@"refined", u, 3000);
        [NSThread sleepForTimeInterval:0.05];
        NSMutableArray* rows = [NSMutableArray new];
        {
          std::lock_guard<std::mutex> g(m);
          for (auto& [t, ev] : evs) {
            if ([ev[@"ev"] isEqualToString:@"level"] && rows.count > 40) continue;   // the meter: the first ones are enough
            [rows addObject:@{@"t" : @(t - tPress), @"ev" : ev}];
          }
        }
        [clips addObject:@{@"id" : cid, @"reply_ms" : @(tReply - tPress), @"eof_ms" : @(tEof - tPress),
                           @"stop_ms" : @(tStop - tPress), @"since_launch_ms" : @(tPress - tLaunch), @"events" : rows}];
        NSString* fin = @"";
        for (NSDictionary* row in rows)
          if ([row[@"ev"][@"ev"] isEqualToString:@"final"]) fin = row[@"ev"][@"text"];
        fprintf(stderr, "%s reply %.0f ms | %s\n", cid.UTF8String, tReply - tPress, fin.UTF8String);
      }
      out[@"clips"] = clips;
      NSData* j = [NSJSONSerialization dataWithJSONObject:out options:NSJSONWritingPrettyPrinted error:nil];
      [j writeToFile:outPath atomically:YES];
      dispatch_async(dispatch_get_main_queue(), ^{
        [v shutdown];
        exit(0);
      });
    });
    dispatch_main();
  }
}

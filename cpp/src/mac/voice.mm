// Dictation, native in the C++ shell (NOTES 6b642). See voice.h.
//
// The bridge (the page's side is millenai.py's dictation code):
//   window.pywebview.api.voice({act, lang, u}) -> a promise of the reply
//     warm  {lang}  -> {ok, engine:"analyzer"|"sfspeech"|"none", locale, ready,
//                       module:"dictation"|"speech" (the analyzer's)}
//                      the locale resolved, the model loaded and the next
//                      analyzer prepared; the microphone NOT opened
//     start {lang}  -> {ok:true, u, engine, locale}
//                    | {ok:false, code:"mic-denied"|"speech-denied"|"no-mic"|"no-engine"}
//                      capture starts at once; what is said before the
//                      recognizer is ready is held (the pre-roll)
//     stop  {u, keep} -> {ok:true}; the final follows as an event. keep (ms, 6b772): the
//                      "Keep microphone ready" window, the engine left running with
//                      nothing taken from it so the next start is at once; 0: let go now
//     release {}    -> {ok:true}; a ready microphone let go now (blur, a new chat...)
//     cancel{u}     -> {ok:true}; nothing more for u
//   events, window.__concordeVoice(ev):
//     {ev:"listening",u,ms,engine,locale}  {ev:"level",u,rms} (~20 Hz, capture only)
//     {ev:"partial",u,text} (the WHOLE utterance so far)  {ev:"final",u,text}
//     {ev:"err",u,code,msg}  {ev:"done",u}
//     {ev:"refined",u,text,ms,cleaned}  (6b693; cleaned 6b700: the server's cleanup pass changed it) whisper's text for the whole utterance,
//       only when it came back inside kRefineBudgetMs of the stop and is not
//       empty; the page swaps it in where Apple's words are still on screen
//     and, in a probe build reading CONCORDE_VOICE_FILE, {ev:"eof",u,ms}
//   ms is milliseconds since the start op arrived.
//   Parakeet (6b700): when the server has NVIDIA Parakeet (an optional package and
//   its weights) the captured 16 kHz PCM is posted to its loopback door every ~100 ms
//   and the reply's whole-utterance text becomes the partial events; Apple's partials
//   are held back while it answers, and come back on their own if it stops answering.
//   Apple's final, and whisper's refinement after the stop, are unchanged.
// The handler that calls -handle:reply: is the window's `concorde` handler,
// which answers only the main frame on the app's own origin (app.mm ownFrame).
//
// The language is NEVER detected: the page's choice (Settings), else the
// system's preferred languages in order, the first one the recognizer
// supports, else en-US. A 1-2 s clip with automatic language ID is how
// "What's up, man?" became "Hvittar" (NOTES 6b642).
#import "voice.h"

#import <AVFoundation/AVFoundation.h>
#import <CoreAudio/CoreAudio.h>
#import <IOKit/IOKitLib.h>
#import <Speech/Speech.h>

#include <atomic>
#include <chrono>
#include <cmath>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

#include <mach/mach_time.h>

#include "core/capture_ring.hpp"
#include "core/voice_text.hpp"
#import "voice_sa.h"

namespace {

double now_ms() {
  using namespace std::chrono;
  return duration<double, std::milli>(steady_clock::now().time_since_epoch()).count();
}

// a lang the page sent: BCP-47-ish letters, digits, - and _ only, short
NSString* clean_lang(id v) {
  if (![v isKindOfClass:NSString.class]) return @"";
  NSString* s = (NSString*)v;
  if (s.length > 35) return @"";
  NSCharacterSet* bad =
      [[NSCharacterSet characterSetWithCharactersInString:
                           @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_"] invertedSet];
  return [s rangeOfCharacterFromSet:bad].location == NSNotFound ? s : @"";
}

// a copy the recognizer may hold past the tap's own block, from frame `skip` on
// (6b772: a block the ready microphone began before the press gives only what
// came after it)
AVAudioPCMBuffer* copy_buf(AVAudioPCMBuffer* b, AVAudioFrameCount skip = 0) {
  if (skip >= b.frameLength) return nil;
  AVAudioFrameCount n = b.frameLength - skip;
  AVAudioPCMBuffer* c = [[AVAudioPCMBuffer alloc] initWithPCMFormat:b.format frameCapacity:n];
  if (!c) return nil;
  c.frameLength = n;
  const AudioBufferList* src = b.audioBufferList;
  AudioBufferList* dst = c.mutableAudioBufferList;
  for (UInt32 i = 0; i < src->mNumberBuffers && i < dst->mNumberBuffers; ++i) {
    UInt32 per = src->mBuffers[i].mDataByteSize / std::max<AVAudioFrameCount>(1, b.frameLength);
    UInt32 len = std::min(n * per, dst->mBuffers[i].mDataByteSize);
    memcpy(dst->mBuffers[i].mData, (const char*)src->mBuffers[i].mData + (size_t)skip * per, len);
    dst->mBuffers[i].mDataByteSize = len;
  }
  return c;
}

// The refinement (6b693): at the stop the utterance's 16 kHz PCM goes to the
// server's own loopback door and whisper-large-v3-turbo (MLX) writes it again.
// Past this long after the stop, the answer is dropped and Apple's words stand.
const double kRefineBudgetMs = 1200;
const double kRefineMaxS = 25;   // whisper reads a 30 s window
const double kRefineMinS = 0.4;

bool timing_on() { return getenv("CONCORDE_SHELL_TIMING") != nullptr; }

// ---- WHICH MICROPHONE (6b772, Patrick's call): dictation listens on the Mac's
// own built-in microphone, not the system's default input, which on his Mac is
// a Bluetooth headset: opening a headset's input switches it to its call
// profile (a slow start, and the music on it drops to call quality while it is
// open). The built-in one is found by its transport type and set on the
// engine's own input unit only; the system's default input is never changed,
// so the headset keeps playing as it was. No built-in microphone (a Mac mini,
// a desktop Mac) or the lid closed (clamshell: the Mac cuts that microphone
// off in hardware): the default input, as before. Property reads only: none of
// this opens a device.
bool lid_closed() {
  io_service_t pm = IOServiceGetMatchingService(MACH_PORT_NULL, IOServiceMatching("IOPMrootDomain"));
  if (!pm) return false;
  CFTypeRef v = IORegistryEntryCreateCFProperty(pm, CFSTR("AppleClamshellState"), kCFAllocatorDefault, 0);
  IOObjectRelease(pm);
  bool closed = v && CFGetTypeID(v) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)v);
  if (v) CFRelease(v);
  return closed;
}

template <typename T>
bool ca_get(AudioObjectID o, AudioObjectPropertySelector sel, AudioObjectPropertyScope scope, T* out) {
  AudioObjectPropertyAddress a = {sel, scope, 0};
  UInt32 n = sizeof(T);
  return AudioObjectGetPropertyData(o, &a, 0, nullptr, &n, out) == noErr;
}

bool has_input(AudioObjectID d) {
  AudioObjectPropertyAddress a = {kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput, 0};
  UInt32 n = 0;
  return AudioObjectGetPropertyDataSize(d, &a, 0, nullptr, &n) == noErr && n > 0;
}

AudioObjectID default_input() {
  AudioObjectID d = kAudioObjectUnknown;
  ca_get(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal, &d);
  return d;
}

AudioObjectID builtin_input() {
  if (lid_closed()) return kAudioObjectUnknown;
  AudioObjectPropertyAddress a = {kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, 0};
  UInt32 n = 0;
  if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, nullptr, &n) != noErr || !n) return kAudioObjectUnknown;
  std::vector<AudioObjectID> ids(n / sizeof(AudioObjectID));
  if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, nullptr, &n, ids.data()) != noErr) return kAudioObjectUnknown;
  for (AudioObjectID d : ids) {
    UInt32 t = 0, alive = 0;
    if (!ca_get(d, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, &t) || t != kAudioDeviceTransportTypeBuiltIn) continue;
    if (!has_input(d)) continue;
    if (ca_get(d, kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal, &alive) && !alive) continue;
    return d;
  }
  return kAudioObjectUnknown;
}

NSString* dev_name(AudioObjectID d) {
  if (d == kAudioObjectUnknown) return @"";
  CFStringRef nm = nullptr;
  if (!ca_get(d, kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal, &nm) || !nm) return @"";
  return (__bridge_transfer NSString*)nm;
}

// SFSpeechRecognizer's "nothing was said" is not an error the page should see
bool no_speech(NSError* e) {
  return e && ([e.domain isEqualToString:@"kAFAssistantErrorDomain"] && (e.code == 1110 || e.code == 203));
}

struct Utt {
  concorde::voice::Segments seg;
  std::string sent;  // the last text sent, so a repeat isn't
  bool pk = false;   // Parakeet is answering for this utterance: Apple's partials are held back (6b700)
  concorde::voice::LiveText live;  // Parakeet's readings made steady (6b772)
  double t0 = 0, tCap = 0, tLevel = 0, tPartial = 0, tStop = 0;
  std::string locale;
  bool ended = false;
  SFSpeechAudioBufferRecognitionRequest* sfReq = nil;
  SFSpeechRecognitionTask* sfTask = nil;
};

}  // namespace

@implementation CCVoice {
  __weak WKWebView* _web;
  NSString* _engine;  // analyzer | sfspeech | none
  CCSAEngine* _sa;
  AVAudioEngine* _audio;
  BOOL _tapped;
  std::atomic<long> _live;  // the utterance capturing now, 0: none
  long _u;                  // the last utterance number given out
  std::mutex _m;            // _utts, and the level sums
  std::map<long, Utt> _utts;
  double _sq;
  long _n, _per;
  NSString* _lang;  // the last start's lang (re-warmed after each final)
  // the probe build's file input
  std::atomic<bool> _fileStop;
  std::thread _fileThread;
  // the fallback
  SFSpeechRecognizer* _sfRec;
  NSString* _sfFor;  // the lang _sfRec was resolved for
  // Parakeet's live words (6b700); all of it on _pkQ
  dispatch_queue_t _pkQ;
  std::atomic<bool> _pkReady;  // the server said its Parakeet is loaded
  dispatch_source_t _pkTimer;
  NSString* _pkSid;
  long _pkU;
  NSInteger _pkSent;
  BOOL _pkInflight, _pkStarting;
  int _pkFails;
  std::atomic<bool> _pkPolling;  // a warm asking until Parakeet is loaded (6b772)
  // the microphone kept ready after a dictation (6b772, the "Keep microphone
  // ready" setting, which the page sends with the stop): the engine and its tap
  // stay up for that long, NOTHING is taken from them (the tap drops every
  // block while no utterance is live), and the next start finds them running
  BOOL _warmOpen;
  long _warmGen;
  AVAudioFormat* _tapFmt;
  uint64_t _pressHost;  // the host time of the start: a block begun before it gives nothing from before it
  // the capture (6b772): an AVAudioSinkNode (each I/O cycle's ~10 ms buffer, through
  // a ring the audio thread only copies into, drained here every 5 ms), the tap
  // (100 ms blocks) when the sink can't be had or never delivers
  NSString* _mic;      // "builtin" (the default) | "default": the page's setting
  NSString* _micUsed;  // which one this capture got
  AVAudioSinkNode* _sink;
  std::unique_ptr<concorde::voice::CaptureRing> _ring;
  dispatch_queue_t _capQ;
  dispatch_source_t _drain;
  std::atomic<long> _sinkCalls;
  BOOL _sinkBad;  // the sink failed once in this run: the tap from now on
}

- (instancetype)initWithWeb:(WKWebView*)web {
  if (!(self = [super init])) return nil;
  _web = web;
  _live = 0;
  _pkQ = dispatch_queue_create("concorde.voice.parakeet", DISPATCH_QUEUE_SERIAL);
  _pkReady = false;
  _pkPolling = false;
  _capQ = dispatch_queue_create("concorde.voice.capture", DISPATCH_QUEUE_SERIAL);
  _sinkCalls = 0;
  _mic = @"builtin";
  // the escape hatch: `defaults write <bundle id> ConcordeVoiceCapture tap` keeps the tap
  _sinkBad = [[[NSUserDefaults standardUserDefaults] stringForKey:@"ConcordeVoiceCapture"] isEqualToString:@"tap"];
  _fileStop = false;
  NSString* force = nil;
#ifdef CONCORDE_PROBE
  if (const char* f = getenv("CONCORDE_VOICE_ENGINE")) force = @(f);
#endif
  if ([force isEqualToString:@"sfspeech"]) _engine = @"sfspeech";
  else if ([force isEqualToString:@"none"]) _engine = @"none";
  else if ([CCSAEngine available]) _engine = @"analyzer";
  else if (NSClassFromString(@"SFSpeechRecognizer")) _engine = @"sfspeech";
  else _engine = @"none";
  if ([_engine isEqualToString:@"analyzer"]) _sa = [CCSAEngine new];
  return self;
}

- (NSString*)voiceFile {
#ifdef CONCORDE_PROBE
  if (const char* f = getenv("CONCORDE_VOICE_FILE")) return @(f);
#endif
  return nil;
}

// ------------------------------------------------------------ the bridge

- (void)handle:(NSDictionary*)cmd reply:(void (^)(id _Nullable))reply0 {
  void (^reply)(id) = ^(id o) {
    if ([NSThread isMainThread]) reply0(o);
    else dispatch_async(dispatch_get_main_queue(), ^{ reply0(o); });
  };
  NSString* act = [cmd[@"act"] isKindOfClass:NSString.class] ? cmd[@"act"] : @"";
  NSString* lang = clean_lang(cmd[@"lang"]);
  long u = [cmd[@"u"] isKindOfClass:NSNumber.class] ? [cmd[@"u"] longValue] : 0;
  if ([act isEqualToString:@"warm"]) [self warm:lang reply:reply];
  else if ([act isEqualToString:@"start"]) {
    _mic = [cmd[@"mic"] isEqual:@"default"] ? @"default" : @"builtin";   // the Mac's own unless the page says otherwise (6b772)
    [self start:lang reply:reply];
  }
  else if ([act isEqualToString:@"stop"]) {
    // keep: ms the microphone stays ready after it (the page's "Keep microphone ready"; 0 lets it go now)
    double keep = [cmd[@"keep"] isKindOfClass:NSNumber.class] ? [cmd[@"keep"] doubleValue] : 0;
    [self stop:u keep:std::max(0.0, std::min(60000.0, keep))];
    reply(@{@"ok" : @YES});
  } else if ([act isEqualToString:@"release"]) {  // the page let the microphone go (blur, hidden, a new chat, the setting off)
    if (_live.load() == 0) [self closeMic];
    reply(@{@"ok" : @YES});
  } else if ([act isEqualToString:@"cancel"]) {
    [self cancel:u];
    reply(@{@"ok" : @YES});
  } else reply(@{@"ok" : @NO, @"code" : @"bad-act"});
}

- (void)emit:(NSDictionary*)ev {
  dispatch_async(dispatch_get_main_queue(), ^{
    WKWebView* w = self->_web;
    if (!w) return;
    NSData* j = [NSJSONSerialization dataWithJSONObject:ev options:0 error:nil];
    if (!j) return;
    NSString* js = [NSString stringWithFormat:@"window.__concordeVoice&&window.__concordeVoice(%@)",
                                              [[NSString alloc] initWithData:j encoding:NSUTF8StringEncoding]];
    [w evaluateJavaScript:js completionHandler:nil];
  });
}

// ------------------------------------------------------------ warm

- (NSString*)sfResolve:(NSString*)lang {
  // identifiers compared as ll_RR whichever separator either side uses
  auto key = [](NSString* s) { return [s stringByReplacingOccurrencesOfString:@"-" withString:@"_"]; };
  NSMutableArray<NSString*>* sup = [NSMutableArray new];
  for (NSLocale* l in [SFSpeechRecognizer supportedLocales]) [sup addObject:key(l.localeIdentifier)];
  [sup sortUsingSelector:@selector(compare:)];
  NSMutableArray<NSString*>* asks = [NSMutableArray new];
  if (lang.length) [asks addObject:lang];
  else [asks addObjectsFromArray:NSLocale.preferredLanguages];
  for (NSString* a0 in asks) {
    NSString* a = key(a0);
    for (NSString* l in sup)
      if ([l caseInsensitiveCompare:a] == NSOrderedSame) return l;
    // the language alone: a bare one its home region first (en -> en_US,
    // fr -> fr_FR), else the first ll_* the recognizer has (es-UY -> es_419)
    NSString* base = [a componentsSeparatedByString:@"_"].firstObject;
    if ([a isEqualToString:base]) {
      NSString* home = [base.lowercaseString isEqualToString:@"en"]
                           ? @"en_US"
                           : [NSString stringWithFormat:@"%@_%@", base.lowercaseString, base.uppercaseString];
      for (NSString* l in sup)
        if ([l caseInsensitiveCompare:home] == NSOrderedSame) return l;
    }
    for (NSString* l in sup)
      if ([[l componentsSeparatedByString:@"_"].firstObject caseInsensitiveCompare:base] == NSOrderedSame) return l;
  }
  return @"en_US";
}

- (SFSpeechRecognizer*)sfFor:(NSString*)lang {
  if (_sfRec && [_sfFor isEqualToString:lang]) return _sfRec;
  _sfRec = [[SFSpeechRecognizer alloc] initWithLocale:[NSLocale localeWithLocaleIdentifier:[self sfResolve:lang]]];
  _sfFor = lang;
  return _sfRec;
}

// a POST to the server's own loopback door (port, key and token from the
// window); nil before the server is up. Never leaves this computer.
- (NSMutableURLRequest*)localPost:(NSString*)path body:(NSData*)body {
  NSDictionary* a = self.refineAuth ? self.refineAuth() : nil;
  if (!a) return nil;
  NSURL* url = [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%@%@", a[@"port"], path]];
  if (!url) return nil;
  NSMutableURLRequest* r = [NSMutableURLRequest requestWithURL:url];
  r.HTTPMethod = @"POST";
  r.HTTPBody = body ?: [NSData data];
  [r setValue:@"application/octet-stream" forHTTPHeaderField:@"Content-Type"];
  [r setValue:a[@"token"] forHTTPHeaderField:@"X-Api-Token"];
  [r setValue:[NSString stringWithFormat:@"millen_key_%@=%@", a[@"port"], a[@"key"]] forHTTPHeaderField:@"Cookie"];
  r.HTTPShouldHandleCookies = NO;
  return r;
}

- (NSURLSession*)localSession {
  static NSURLSession* s;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSURLSessionConfiguration* c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    c.connectionProxyDictionary = @{};  // loopback: no proxy, ever
    c.waitsForConnectivity = NO;
    s = [NSURLSession sessionWithConfiguration:c];
  });
  return s;
}

// whisper's weights loaded ahead of a stop (3 s once; the server lets them go
// after ten idle minutes), so the refinement never meets a cold model
- (void)warmRefine {
  NSMutableURLRequest* r = [self localPost:@"/api/dictate/refine?warm=1" body:nil];
  if (!r) return;
  r.timeoutInterval = 10;
  [[[self localSession] dataTaskWithRequest:r] resume];
}

// the stop: the utterance's whole audio to whisper, off the main thread; the
// reply (or nothing, past the budget) becomes one "refined" event
- (void)refine:(long)u pcm:(NSData*)pcm locale:(NSString*)locale tStop:(double)tStop {
  double secs = pcm.length / 32000.0;
  // one "refined" per stop, empty when there is no second reading (the page's voice chat waits on it)
  auto none = ^{ [self emit:@{@"ev" : @"refined", @"u" : @(u), @"text" : @"", @"ms" : @0}]; };
  if (secs < kRefineMinS || secs > kRefineMaxS) return none();
  NSString* path = [@"/api/dictate/refine?lang=" stringByAppendingString:locale ?: @""];
  NSMutableURLRequest* r = [self localPost:path body:pcm];
  if (!r) return none();
  r.timeoutInterval = kRefineBudgetMs / 1000.0;
  __weak CCVoice* me = self;
  NSURLSessionDataTask* t = [[self localSession]
      dataTaskWithRequest:r
        completionHandler:^(NSData* d, NSURLResponse* resp, NSError* e) {
          CCVoice* s = me;
          double ms = now_ms() - tStop;
          if (!s) return;
          if (e || !d || ms > kRefineBudgetMs) return [s emit:@{@"ev" : @"refined", @"u" : @(u), @"text" : @"", @"ms" : @(lround(ms))}];  // too late: Apple's words stand
          NSDictionary* j = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
          NSString* text = ([j isKindOfClass:NSDictionary.class] && [j[@"ok"] boolValue] && [j[@"text"] isKindOfClass:NSString.class])
                               ? j[@"text"] : @"";
          if (![j isKindOfClass:NSDictionary.class]) j = @{};
          if (timing_on())
            fprintf(stderr, "[shell-timing] voice: refine %.1f s of audio, whisper %ld ms, stop->refined %ld ms\n", secs,
                    (long)[j[@"ms"] longValue], (long)lround(ms));
          BOOL cleaned = [j[@"cleaned"] isKindOfClass:NSNumber.class] && [j[@"cleaned"] boolValue];   // 6b700: the ums are out
          [s emit:@{@"ev" : @"refined", @"u" : @(u), @"text" : text, @"ms" : @(lround(ms)), @"cleaned" : @(cleaned)}];
        }];
  [t resume];
  // NSURLSession's timeout is per idle interval; the budget is total
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kRefineBudgetMs * NSEC_PER_MSEC)),
                 dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [t cancel]; });
}

// ---- Parakeet's live words (6b700). The server's door answers {ok,ready} to a warm; with it, each
// start opens a session, the PCM is pumped every ~100 ms (one request in flight, the rest waits and
// goes with the next), and each reply's partial is the utterance so far. Two failures in a row, or
// a refusal, and Apple's partials are the words again. Nothing leaves the computer.
// A warm that finds Parakeet still loading (the first after a launch, or after the
// server let it go at ten idle minutes) ASKS AGAIN every half second until it is in
// (6b772): before, the answer of that one warm ("not yet") stood until the page's
// next warm, a minute or more later, so the presses meanwhile all had Apple's
// slower words. One asker at a time; a start that finds it not ready starts one.
- (void)warmLive {
  if (_pkPolling.exchange(true)) return;
  [self warmLive:0];
}

- (void)warmLive:(int)tries {
  NSMutableURLRequest* r = [self localPost:@"/api/dictate/live/warm" body:nil];
  if (!r) { _pkPolling = false; return; }
  r.timeoutInterval = 10;
  __weak CCVoice* me = self;
  [[[self localSession] dataTaskWithRequest:r
                          completionHandler:^(NSData* d, NSURLResponse*, NSError* e) {
                            NSDictionary* j = (!e && d) ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
                            BOOL isd = [j isKindOfClass:NSDictionary.class];
                            BOOL ok = isd && [j[@"ok"] boolValue] && [j[@"ready"] boolValue];
                            BOOL here = isd && [j[@"here"] boolValue];   // installed, still loading
                            CCVoice* s = me;
                            if (!s) return;
                            s->_pkReady = ok;
                            if (!ok && here && tries < 40) {
                              dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC),
                                             dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                                               CCVoice* s2 = me;
                                               if (s2) [s2 warmLive:tries + 1];
                                             });
                              return;
                            }
                            s->_pkPolling = false;
                          }] resume];
}

- (void)pkBegin:(long)u {
  if (!_sa) return;
  if (!_pkReady.load()) { [self warmLive]; return; }   // in for the next press (6b772)
  dispatch_async(_pkQ, ^{
    if (self->_pkTimer) return;  // one at a time: the previous stop/cancel clears it
    NSMutableURLRequest* r = [self localPost:@"/api/dictate/live/start" body:nil];
    if (!r) return;
    r.timeoutInterval = 1.0;
    self->_pkU = u;
    self->_pkSid = nil;
    self->_pkSent = 0;
    self->_pkInflight = NO;
    self->_pkStarting = YES;
    self->_pkFails = 0;
    self->_pkTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self->_pkQ);
    // NO FIXED PACE (6b772): the pump looks every 20 ms and posts whatever new audio
    // there is (40 ms at least) whenever no reading is in flight, and again the
    // moment a reading comes back; it was a 100 ms tick, so new words waited for it
    dispatch_source_set_timer(self->_pkTimer, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC), 20 * NSEC_PER_MSEC,
                              5 * NSEC_PER_MSEC);
    __weak CCVoice* me = self;
    dispatch_source_set_event_handler(self->_pkTimer, ^{ [me pkPump:u]; });
    dispatch_resume(self->_pkTimer);
    [[[self localSession] dataTaskWithRequest:r
                            completionHandler:^(NSData* d, NSURLResponse*, NSError* e) {
                              CCVoice* s = me;
                              if (!s) return;
                              dispatch_async(s->_pkQ, ^{
                                NSDictionary* j = (!e && d) ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
                                NSString* sid = ([j isKindOfClass:NSDictionary.class] && [j[@"ok"] boolValue]) ? j[@"sid"] : nil;
                                s->_pkStarting = NO;
                                if ([sid isKindOfClass:NSString.class] && s->_pkU == u) {
                                  s->_pkSid = sid;
                                  [s pkPump:u];   // the pre-roll at once
                                } else {
                                  [s pkDrop:u tell:NO apple:YES];
                                  if ([j isKindOfClass:NSDictionary.class] && ![j[@"ok"] boolValue]) {   // cold: let go by the server
                                    s->_pkReady = false;
                                    [s warmLive];
                                  }
                                }
                              });
                            }] resume];
  });
}

// on _pkQ
- (void)pkPump:(long)u {
  if (_pkU != u || !_pkSid || _pkInflight || !_sa) return;
  NSData* d = [_sa peekPCMFrom:_pkSent];
  if (d.length < 1280) return;  // under 40 ms: next tick
  _pkSent += d.length;
  _pkInflight = YES;
  NSString* path = [@"/api/dictate/live/audio?sid=" stringByAppendingString:_pkSid];
  NSMutableURLRequest* r = [self localPost:path body:d];
  if (!r) { _pkInflight = NO; return; }
  r.timeoutInterval = 1.0;
  __weak CCVoice* me = self;
  [[[self localSession]
      dataTaskWithRequest:r
        completionHandler:^(NSData* b, NSURLResponse*, NSError* e) {
          CCVoice* s = me;
          if (!s) return;
          dispatch_async(s->_pkQ, ^{
            if (s->_pkU != u) return;
            s->_pkInflight = NO;
            NSDictionary* j = (!e && b) ? [NSJSONSerialization JSONObjectWithData:b options:0 error:nil] : nil;
            BOOL ok = [j isKindOfClass:NSDictionary.class] && [j[@"ok"] boolValue];
            if (!ok) {
              if (++s->_pkFails >= 2 || (j && ![j[@"ok"] boolValue])) [s pkDrop:u tell:YES apple:YES];  // Apple's words again
              return;
            }
            s->_pkFails = 0;
            NSString* t = [j[@"partial"] isKindOfClass:NSString.class] ? j[@"partial"] : @"";
            if (t.length) [s pkText:t u:u];
            [s pkPump:u];   // the next reading as soon as there is audio for it
          });
        }] resume];
}

// the partial from Parakeet, as the utterance so far (any queue)
- (void)pkText:(NSString*)t u:(long)u {
  std::string text;
  {
    std::lock_guard<std::mutex> g(_m);
    auto it = _utts.find(u);
    if (it == _utts.end() || it->second.ended) return;
    it->second.pk = true;
    text = it->second.live.feed(t.UTF8String ?: "");   // agreed words + one (6b772)
    if (text.empty() || text == it->second.sent) return;
    it->second.sent = text;
    if (!it->second.tPartial) it->second.tPartial = now_ms();
  }
  [self emit:@{@"ev" : @"partial", @"u" : @(u), @"text" : @(text.c_str())}];
}

// on _pkQ: the session over (stop, cancel, or it failed); tell the server
- (void)pkDrop:(long)u tell:(BOOL)tell apple:(BOOL)apple {
  if (_pkU != u) return;
  NSString* sid = _pkSid;
  _pkSid = nil;
  _pkU = 0;
  _pkStarting = NO;
  if (_pkTimer) { dispatch_source_cancel(_pkTimer); _pkTimer = nil; }
  {
    std::lock_guard<std::mutex> g(_m);
    auto it = _utts.find(u);
    if (apple && it != _utts.end()) it->second.pk = false;   // it failed: Apple's partials flow again
  }
  if (sid && tell) {
    NSMutableURLRequest* r = [self localPost:[@"/api/dictate/live/cancel?sid=" stringByAppendingString:sid] body:nil];
    if (r) { r.timeoutInterval = 2; [[[self localSession] dataTaskWithRequest:r] resume]; }
  }
}

- (void)pkEnd:(long)u {
  dispatch_async(_pkQ, ^{ [self pkDrop:u tell:YES apple:NO]; });   // the stop: Parakeet's last words stand until Apple's final
}

- (void)warm:(NSString*)lang reply:(void (^)(id))reply {
  if (!_audio) _audio = [AVAudioEngine new];  // the object only: no input node, no microphone
  if ([_engine isEqualToString:@"analyzer"]) [self warmRefine];
  if ([_engine isEqualToString:@"analyzer"]) [self warmLive];
  if ([_engine isEqualToString:@"analyzer"]) {
    NSString* eng = _engine;
    [_sa warmWithLang:lang
                 done:^(NSString* loc, BOOL ready, NSString* err) {
                   NSMutableDictionary* o =
                       [@{@"ok" : @YES, @"engine" : eng, @"locale" : loc ?: @"", @"ready" : @(ready)} mutableCopy];
                   if (self->_sa.module.length) o[@"module"] = self->_sa.module;  // dictation | speech
                   if (err) o[@"err"] = err;
                   reply(o);
                 }];
  } else if ([_engine isEqualToString:@"sfspeech"]) {
    SFSpeechRecognizer* r = [self sfFor:lang];
    BOOL ready = r && r.isAvailable;
    if (@available(macOS 10.15, *)) ready = ready && r.supportsOnDeviceRecognition;
    reply(@{@"ok" : @YES,
            @"engine" : _engine,
            @"locale" : [r.locale.localeIdentifier stringByReplacingOccurrencesOfString:@"_" withString:@"-"] ?: @"",
            @"ready" : @(ready)});
  } else {
    reply(@{@"ok" : @YES, @"engine" : @"none", @"locale" : @"", @"ready" : @NO});
  }
}

// ------------------------------------------------------------ start

- (void)start:(NSString*)lang reply:(void (^)(id))reply {
  _pressHost = mach_absolute_time();   // nothing from before this moment is ever taken (6b772)
  long prev = _live.load();
  if (prev) [self cancel:prev > 0 ? prev : -prev];  // one microphone: a new start drops the one capturing
  long u = ++_u;
  {
    std::lock_guard<std::mutex> g(_m);
    _utts[u].t0 = now_ms();
  }
  _live = -u;  // claimed, not capturing yet (a cancel during the asks below sees it)
  _lang = lang;
  if ([_engine isEqualToString:@"none"]) {
    [self forget:u];
    reply(@{@"ok" : @NO, @"code" : @"no-engine"});
    return;
  }
  NSString* file = [self voiceFile];
  void (^fail)(NSString*) = ^(NSString* code) {
    [self forget:u];
    reply(@{@"ok" : @NO, @"code" : code});
  };
  void (^go)(void) = ^{
    if (self->_live.load() != -u) {  // cancelled while a prompt was up
      [self forget:u];
      reply(@{@"ok" : @NO, @"code" : @"cancelled"});
      return;
    }
    [self begin:u lang:lang file:file reply:reply fail:fail];
  };
  void (^speech)(void) = ^{
    if (![self->_engine isEqualToString:@"sfspeech"]) return go();
    SFSpeechRecognizerAuthorizationStatus s = [SFSpeechRecognizer authorizationStatus];
    if (s == SFSpeechRecognizerAuthorizationStatusAuthorized) return go();
    if (s != SFSpeechRecognizerAuthorizationStatusNotDetermined) return fail(@"speech-denied");
    [SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus st) {
      dispatch_async(dispatch_get_main_queue(), ^{
        if (st == SFSpeechRecognizerAuthorizationStatusAuthorized) go();
        else fail(@"speech-denied");
      });
    }];
  };
  if (file) return speech();
  AVAuthorizationStatus st = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio];
  if (st == AVAuthorizationStatusAuthorized) return speech();
  if (st != AVAuthorizationStatusNotDetermined) return fail(@"mic-denied");
  [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio
                           completionHandler:^(BOOL granted) {
                             dispatch_async(dispatch_get_main_queue(), ^{
                               if (granted) speech();
                               else fail(@"mic-denied");
                             });
                           }];
}

- (void)forget:(long)u {
  std::lock_guard<std::mutex> g(_m);
  _utts.erase(u);
  long want = -u;
  _live.compare_exchange_strong(want, 0);
}

- (void)begin:(long)u
         lang:(NSString*)lang
         file:(NSString*)file
        reply:(void (^)(id))reply
         fail:(void (^)(NSString*))fail {
  AVAudioFormat* fmt = nil;
  AVAudioFile* af = nil;
  AVAudioInputNode* in = nil;
  BOOL reuse = NO;  // the microphone is still up from the last dictation (the ready window)
  if (file) {
    af = [[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:file] error:nil];
    if (!af) return fail(@"no-mic");
    fmt = af.processingFormat;
  } else {
    if (!_audio) _audio = [AVAudioEngine new];
    in = _audio.inputNode;
    reuse = _warmOpen && (_tapped || _sink) && _audio.running && _tapFmt;
    if (reuse) fmt = _tapFmt;
    else {
      [self closeMic];  // whatever a stopped engine left behind (a device change under a ready window)
      fmt = [self pickMic:in];
    }
  }
  _warmOpen = NO;
  ++_warmGen;  // the ready window's timer has nothing left to close
  if (!fmt || fmt.sampleRate <= 0 || fmt.channelCount == 0) return fail(@"no-mic");
  {
    std::lock_guard<std::mutex> g(_m);
    _sq = 0;
    _n = 0;
    _per = std::max<long>(1, (long)(fmt.sampleRate * 0.05));
  }
  // the reply waits for two things: the capture running and the locale
  // known (at once for the warmed language; a few ms' lookup for another,
  // while the audio is already being held)
  __block NSString* locale = nil;
  __block BOOL captured = NO, replied = NO;
  NSString* eng = _engine;
  void (^answer)(void) = ^{
    if (replied || !captured || !locale) return;
    replied = YES;
    double ms = 0;
    {
      std::lock_guard<std::mutex> g(self->_m);
      auto it = self->_utts.find(u);
      if (it != self->_utts.end()) {
        ms = it->second.tCap - it->second.t0;
        it->second.locale = locale.UTF8String ?: "";
      }
    }
    reply(@{@"ok" : @YES, @"u" : @(u), @"engine" : eng, @"locale" : locale});
    [self emit:@{@"ev" : @"listening", @"u" : @(u), @"ms" : @(lround(ms)), @"engine" : eng, @"locale" : locale,
                 @"mic" : self->_micUsed ?: @"", @"cap" : self->_sink ? @"sink" : (self->_tapped ? @"tap" : @"file")}];
  };
  if (_sa) {
    __weak CCVoice* me = self;
    BOOL ok = [_sa beginWithLang:lang
        input:fmt
        located:^(NSString* loc) {
          dispatch_async(dispatch_get_main_queue(), ^{
            locale = loc ?: @"";
            answer();
          });
        }
        onResult:^(BOOL fin, NSString* text) {
          [me result:u final:fin text:text];
        }
        onEnd:^(NSString* err) {
          [me ended:u err:err];
        }];
    if (!ok) return fail(@"no-engine");
  } else {
    SFSpeechRecognizer* r = [self sfFor:lang];
    if (!r || !r.isAvailable) return fail(@"no-engine");
    SFSpeechAudioBufferRecognitionRequest* req = [SFSpeechAudioBufferRecognitionRequest new];
    req.shouldReportPartialResults = YES;
    req.requiresOnDeviceRecognition = YES;  // never the network
    if (@available(macOS 13.0, *)) req.addsPunctuation = YES;
    __weak CCVoice* me = self;
    SFSpeechRecognitionTask* task =
        [r recognitionTaskWithRequest:req
                        resultHandler:^(SFSpeechRecognitionResult* res, NSError* e) {
                          if (res) [me result:u final:res.isFinal text:res.bestTranscription.formattedString];
                          if ((res && res.isFinal) || e)
                            [me ended:u err:(e && !(res && res.isFinal) && !no_speech(e)) ? e.localizedDescription : nil];
                        }];
    {
      std::lock_guard<std::mutex> g(_m);
      _utts[u].sfReq = req;
      _utts[u].sfTask = task;
    }
    locale = [r.locale.localeIdentifier stringByReplacingOccurrencesOfString:@"_" withString:@"-"];
  }
  _live = u;
  [self pkBegin:u];
  if (file) {
    _fileStop = false;
    if (_fileThread.joinable()) _fileThread.join();
    __weak CCVoice* me = self;
    _fileThread = std::thread([me, af, fmt, u] {
      // real time: each block is delivered when it would have been captured;
      // past the file's end, silence, as a quiet room keeps giving a
      // microphone (so a pause can end a toggle), until the stop
      // a tap's block: 1024 frames, or CONCORDE_VOICE_BLOCK_MS of audio (the bench, NOTES 6b772: a tap
      // on the input node delivers 100 ms blocks whatever it asks for)
      AVAudioFrameCount chunk = 1024;
      if (const char* bm = getenv("CONCORDE_VOICE_BLOCK_MS"))
        if (atof(bm) > 0) chunk = std::max<AVAudioFrameCount>(16, (AVAudioFrameCount)(fmt.sampleRate * atof(bm) / 1000));
      auto t0 = std::chrono::steady_clock::now();
      long frames = 0;
      bool eof = false;
      for (;;) {
        CCVoice* s = me;
        if (!s || s->_fileStop.load()) return;
        AVAudioPCMBuffer* b = [[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt frameCapacity:chunk];
        if (!eof && (![af readIntoBuffer:b error:nil] || b.frameLength == 0)) {
          eof = true;
          double ms = 0;
          {
            std::lock_guard<std::mutex> g(s->_m);
            auto it = s->_utts.find(u);
            if (it != s->_utts.end()) ms = now_ms() - it->second.t0;
          }
          [s emit:@{@"ev" : @"eof", @"u" : @(u), @"ms" : @(lround(ms))}];
        }
        if (eof) {
          b.frameLength = chunk;
          for (AVAudioChannelCount c = 0; c < fmt.channelCount; ++c)
            if (b.floatChannelData) memset(b.floatChannelData[c], 0, chunk * sizeof(float));
        }
        frames += b.frameLength;
        s = nil;
        std::this_thread::sleep_until(t0 + std::chrono::duration<double>(frames / fmt.sampleRate));
        s = me;
        if (!s || s->_fileStop.load()) return;
        [s audio:b u:u];
      }
    });
  } else if (!reuse) {
    // the sink first (small blocks), the tap if it can't be had (6b772)
    if (![self startSink:in format:fmt] && ![self startTap:in format:fmt]) {
      [self stopCapture];
      [self dropRecognizer:u live:YES];
      return fail(@"no-mic");
    }
  }
  {
    std::lock_guard<std::mutex> g(_m);
    _utts[u].tCap = now_ms();
  }
  captured = YES;
  answer();
}

// the microphone this capture listens on, set on the engine's input unit only (never the
// system's default input), and its format; the built-in one unless the page said
// "default" or there is none (or the lid is closed); one that won't give a format: the default
- (AVAudioFormat*)pickMic:(AVAudioInputNode*)in {
  AudioObjectID want = [_mic isEqualToString:@"default"] ? kAudioObjectUnknown : builtin_input();
  AudioObjectID dev = want != kAudioObjectUnknown ? want : default_input();
  _micUsed = want != kAudioObjectUnknown ? @"builtin" : @"default";
  AUAudioUnit* au = in.AUAudioUnit;
  if (dev != kAudioObjectUnknown && au.deviceID != dev) [au setDeviceID:dev error:nil];
  AVAudioFormat* f = [in outputFormatForBus:0];
  if ((!f || f.sampleRate <= 0 || f.channelCount == 0) && want != kAudioObjectUnknown) {
    AudioObjectID d = default_input();
    if (d != kAudioObjectUnknown && [au setDeviceID:d error:nil]) _micUsed = @"default";
    f = [in outputFormatForBus:0];
  }
  return f;
}

// which microphones there are (the probe's --mics; nothing is opened)
+ (NSDictionary*)micInfo {
  AudioObjectID b = builtin_input(), d = default_input();
  return @{@"builtin" : dev_name(b), @"default" : dev_name(d), @"lid_closed" : @(lid_closed())};
}

// THE SINK (6b772): each I/O cycle's own buffer (~10 ms) on the audio thread, which
// only copies it into the ring (allocated here, before the engine starts) unless no
// dictation is live; drained every 5 ms on _capQ into the same path the tap feeds.
// Falls back to the tap: no sink class, a format it can't take (not float, interleaved,
// over two channels), an exception from attach or connect, an engine that won't start,
// or no buffer at all 400 ms after the start (the watchdog moves the live capture to
// the tap and this run keeps the tap).
- (BOOL)startSink:(AVAudioInputNode*)in format:(AVAudioFormat*)fmt {
  using concorde::voice::CaptureRing;
  if (_sinkBad || !NSClassFromString(@"AVAudioSinkNode")) return NO;
  if (fmt.commonFormat != AVAudioPCMFormatFloat32 || fmt.interleaved || fmt.channelCount > CaptureRing::kMaxCh) return NO;
  _ring.reset(new CaptureRing(4096, fmt.channelCount));
  CaptureRing* ring = _ring.get();
  std::atomic<long>* live = &_live;
  std::atomic<long>* calls = &_sinkCalls;
  const double tpf = (double)[AVAudioTime hostTimeForSeconds:1.0] / fmt.sampleRate;
  _sinkCalls = 0;
  AVAudioSinkNode* sink = nil;
  @try {
    sink = [[AVAudioSinkNode alloc] initWithReceiverBlock:^OSStatus(const AudioTimeStamp* ts, AVAudioFrameCount n, const AudioBufferList* abl) {
      // THE AUDIO THREAD: no allocation, no lock, no Objective-C message; a copy into the ring or nothing
      calls->fetch_add(1, std::memory_order_relaxed);
      if (live->load(std::memory_order_relaxed) <= 0 || !abl || !n) return noErr;   // no dictation live: nothing taken
      const float* ch[CaptureRing::kMaxCh] = {nullptr, nullptr};
      UInt32 nc = std::min<UInt32>(abl->mNumberBuffers, CaptureRing::kMaxCh);
      for (UInt32 i = 0; i < nc; ++i) ch[i] = (const float*)abl->mBuffers[i].mData;
      ring->push(ch, nc, n, (ts && (ts->mFlags & kAudioTimeStampHostTimeValid)) ? ts->mHostTime : 0, tpf);
      return noErr;
    }];
    [_audio attachNode:sink];
    [_audio connect:in to:sink format:fmt];
  } @catch (NSException* x) {
    @try {
      if (sink) [_audio detachNode:sink];
    } @catch (NSException*) {
    }
    _ring.reset();
    return NO;
  }
  _sink = sink;
  _tapFmt = fmt;
  [self drainStart];
  [_audio prepare];
  NSError* e = nil;
  if (![_audio startAndReturnError:&e]) {
    [self closeMic];
    _sinkBad = YES;
    return NO;
  }
  __weak CCVoice* me = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    CCVoice* s = me;
    if (s && s->_sink == sink && s->_audio.running && s->_sinkCalls.load() == 0) [s sinkSilent];
  });
  return YES;
}

// the watchdog: a sink that gave nothing in 400 ms; the live capture goes on through the tap
- (void)sinkSilent {
  _sinkBad = YES;
  long u = _live.load();
  [self closeMic];
  if (u <= 0) return;
  AVAudioInputNode* in = _audio.inputNode;
  AVAudioFormat* fmt = [self pickMic:in];
  if (!fmt || fmt.sampleRate <= 0 || fmt.channelCount == 0 || ![self startTap:in format:fmt]) {
    [self ended:u err:@"the microphone gave no sound"];
    return;
  }
  if (timing_on()) fprintf(stderr, "[shell-timing] voice: the sink gave nothing in 400 ms; the tap from now on\n");
}

// THE TAP: 100 ms blocks whatever it asks for; what dictation used before 6b772
- (BOOL)startTap:(AVAudioInputNode*)in format:(AVAudioFormat*)fmt {
  __weak CCVoice* me = self;
  @try {
    [in installTapOnBus:0
             bufferSize:1024
                 format:fmt
                  block:^(AVAudioPCMBuffer* b, AVAudioTime* when) {
                    CCVoice* s = me;
                    if (!s) return;
                    long cur = s->_live.load();
                    if (cur > 0) [s audio:b u:cur when:when];   // no utterance live (the ready window): dropped untouched
                  }];
  } @catch (NSException*) {
    return NO;
  }
  _tapped = YES;
  _tapFmt = fmt;
  [_audio prepare];
  NSError* e = nil;
  if (![_audio startAndReturnError:&e]) {
    [self closeMic];
    return NO;
  }
  return YES;
}

- (void)drainStart {
  if (_drain) return;
  _drain = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _capQ);
  dispatch_source_set_timer(_drain, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_MSEC), 5 * NSEC_PER_MSEC, 1 * NSEC_PER_MSEC);
  __weak CCVoice* me = self;
  dispatch_source_set_event_handler(_drain, ^{ [me drain]; });
  dispatch_resume(_drain);
}

// on _capQ: the ring's blocks into the path a tap's block takes
- (void)drain {
  using concorde::voice::CaptureRing;
  CaptureRing* r = _ring.get();
  AVAudioFormat* f = _tapFmt;
  if (!r || !f) return;
  while (const CaptureRing::Slot* sl = r->front()) {
    long cur = _live.load();
    AVAudioPCMBuffer* b = cur > 0 ? [[AVAudioPCMBuffer alloc] initWithPCMFormat:f frameCapacity:sl->frames] : nil;
    AVAudioTime* when = nil;
    if (b && b.floatChannelData) {
      b.frameLength = sl->frames;
      for (AVAudioChannelCount c = 0; c < f.channelCount && c < sl->channels; ++c)
        memcpy(b.floatChannelData[c], sl->data[c].data(), sl->frames * sizeof(float));
      if (sl->host) when = [AVAudioTime timeWithHostTime:sl->host];
    } else b = nil;
    r->release();
    if (b) [self audio:b u:cur when:when];
  }
}

// one captured block (the audio thread, or the file reader's)
- (void)audio:(AVAudioPCMBuffer*)b u:(long)u {
  [self audio:b u:u when:nil];
}

- (void)audio:(AVAudioPCMBuffer*)b u:(long)u when:(AVAudioTime*)when {
  if (_live.load() != u || b.frameLength == 0) return;
  AVAudioFrameCount skip = 0;
  if (when && when.hostTimeValid && _pressHost && when.hostTime < _pressHost) {   // begun before the press
    double before = [AVAudioTime secondsForHostTime:_pressHost - when.hostTime];
    skip = (AVAudioFrameCount)std::min<double>(b.frameLength, std::ceil(before * b.format.sampleRate));
  }
  AVAudioPCMBuffer* c = copy_buf(b, skip);
  if (!c) return;
  double rms = -1;
  SFSpeechAudioBufferRecognitionRequest* req = nil;
  {
    std::lock_guard<std::mutex> g(_m);
    auto it = _utts.find(u);
    if (it == _utts.end()) return;
    if (const float* d = c.floatChannelData ? c.floatChannelData[0] : nullptr) {
      for (AVAudioFrameCount i = 0; i < c.frameLength; ++i) _sq += (double)d[i] * d[i];
      _n += c.frameLength;
      // the first block's level at once (the meter moves at the press), then every ~50 ms
      if (_n >= _per || !it->second.tLevel) {
        rms = std::sqrt(_sq / _n);
        _sq = 0;
        _n = 0;
        if (!it->second.tLevel) it->second.tLevel = now_ms();
      }
    }
    req = it->second.sfReq;
  }
  if (_sa) [_sa feed:c];
  else [req appendAudioPCMBuffer:c];
  if (rms >= 0)
    [self emit:@{@"ev" : @"level", @"u" : @(u), @"rms" : @(std::round(std::min(1.0, rms) * 10000) / 10000)}];
}

// ------------------------------------------------------------ results

- (void)result:(long)u final:(BOOL)fin text:(NSString*)text {
  std::string whole;
  {
    std::lock_guard<std::mutex> g(_m);
    auto it = _utts.find(u);
    if (it == _utts.end() || it->second.ended) return;
    it->second.seg.result(fin, text.UTF8String ?: "");
    whole = it->second.seg.whole();
    if (it->second.pk) return;   // Parakeet is answering: its words stand (6b700)
    if (whole == it->second.sent) return;
    it->second.sent = whole;
    if (!it->second.tPartial && !whole.empty()) it->second.tPartial = now_ms();
  }
  [self emit:@{@"ev" : @"partial", @"u" : @(u), @"text" : @(whole.c_str())}];
}

- (void)ended:(long)u err:(NSString*)err {
  dispatch_async(dispatch_get_main_queue(), ^{
    std::string whole;
    Utt x;
    {
      std::lock_guard<std::mutex> g(self->_m);
      auto it = self->_utts.find(u);
      if (it == self->_utts.end() || it->second.ended) return;  // cancelled, or already ended
      it->second.ended = true;
      whole = it->second.seg.whole();
      x = it->second;
      self->_utts.erase(it);
    }
    long want = u;
    if (self->_live.compare_exchange_strong(want, 0)) [self stopCapture];  // it ended on its own
    if (err) [self emit:@{@"ev" : @"err", @"u" : @(u), @"code" : @"recognizer", @"msg" : err}];
    [self emit:@{@"ev" : @"final", @"u" : @(u), @"text" : @(whole.c_str())}];
    [self emit:@{@"ev" : @"done", @"u" : @(u)}];
    if (timing_on()) {
      double tf = now_ms();
      auto d = [](double a, double b) { return (a && b) ? (long)lround(a - b) : -1L; };
      fprintf(stderr,
              "[shell-timing] voice: start->capture %ld ms, ->first level %ld ms, ->first partial %ld ms; "
              "stop->final %ld ms; engine %s%s locale %s\n",
              d(x.tCap, x.t0), d(x.tLevel, x.t0), d(x.tPartial, x.t0), d(tf, x.tStop), self->_engine.UTF8String,
              self->_sa ? [@"/" stringByAppendingString:self->_sa.module].UTF8String : "", x.locale.c_str());
    }
    // ready again: the next analyzer prepared for the same language
    if (self->_sa && self->_live.load() == 0) [self->_sa warmWithLang:self->_lang ?: @"" done:^(NSString*, BOOL, NSString*){}];
  });
}

// ------------------------------------------------------------ stop, cancel

- (void)stopCapture {
  [self stopCapture:0];
}

// keepMs > 0 (the stop of a dictation with "Keep microphone ready" on): the
// engine stays up that long with nothing taken from it, then closes; else now
- (void)stopCapture:(double)keepMs {
  _live = 0;
  _fileStop = true;
  if (_fileThread.joinable()) _fileThread.join();
  if (keepMs > 0 && (_tapped || _sink) && _audio.running) {
    _warmOpen = YES;
    long gen = ++_warmGen;
    __weak CCVoice* me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(keepMs * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
      CCVoice* s = me;
      if (s && s->_warmGen == gen && s->_live.load() == 0) [s closeMic];
    });
    return;
  }
  [self closeMic];
}

- (void)closeMic {
  _warmOpen = NO;
  ++_warmGen;
  if (_tapped) {
    [_audio.inputNode removeTapOnBus:0];
    _tapped = NO;
  }
  if (_audio.running) [_audio stop];  // the microphone (and its indicator) off
  if (_sink) {  // the engine is stopped: the audio thread no longer calls it
    @try {
      [_audio disconnectNodeInput:_sink];
      [_audio detachNode:_sink];
    } @catch (NSException*) {
    }
    _sink = nil;
  }
  if (_drain) {
    dispatch_source_cancel(_drain);
    _drain = nil;
    dispatch_sync(_capQ, ^{});  // a drain under way is over before the ring may go
  }
}

- (void)stop:(long)u keep:(double)keepMs {
  if (!u || _live.load() != u) return;  // not capturing (already stopped, or another one)
  [self stopCapture:keepMs];
  SFSpeechAudioBufferRecognitionRequest* req = nil;
  double tStop = 0;
  NSString* locale = @"";
  {
    std::lock_guard<std::mutex> g(_m);
    auto it = _utts.find(u);
    if (it == _utts.end()) return;
    it->second.tStop = tStop = now_ms();
    req = it->second.sfReq;
    locale = @(it->second.locale.c_str());
  }
  [self pkEnd:u];
  if (_sa) {
    [_sa finish];
    // the audio is whole now: whisper starts at once, beside Apple's own final
    [self refine:u pcm:[_sa takePCM] locale:locale tStop:tStop];
  } else {
    [req endAudio];
    [self emit:@{@"ev" : @"refined", @"u" : @(u), @"text" : @"", @"ms" : @0}];  // no second reading on this engine
  }
}

// live: u is the utterance capturing (or claimed), so the analyzer's live
// utterance is its own; a stopped one that is still finishing is only forgotten
- (void)dropRecognizer:(long)u live:(BOOL)live {
  SFSpeechRecognitionTask* task = nil;
  {
    std::lock_guard<std::mutex> g(_m);
    auto it = _utts.find(u);
    if (it != _utts.end()) task = it->second.sfTask;
    _utts.erase(u);
  }
  if (_sa && live) [_sa cancel];
  [self pkEnd:u];
  [task cancel];
}

- (void)cancel:(long)u {
  long l = _live.load();
  BOOL live = u && (l == u || l == -u);
  if (live) [self stopCapture];
  if (u) {
    bool known;
    {
      std::lock_guard<std::mutex> g(_m);
      known = _utts.count(u) > 0;
    }
    if (known) [self dropRecognizer:u live:live];
  }
}

- (void)shutdown {
  long l = _live.load();
  [self stopCapture];
  if (l) [self dropRecognizer:l > 0 ? l : -l live:YES];
}

@end

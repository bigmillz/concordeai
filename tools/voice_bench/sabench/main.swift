// The dictation bench's CLI (NOTES 6b693): feeds each clip in REAL TIME (a
// 1024-frame block every 1024/rate seconds, as a microphone tap delivers) to
// the SAME CCSAEngine the shell compiles (cpp/src/mac/voice_sa.swift), and
// writes every partial with its time. No window, no microphone.
//   sabench CLIPDIR OUT.json [--module dictation|speech] [--vocab FILE] [--tail SECS]
import AVFoundation
import Foundation

var args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 2 else { print("usage: sabench CLIPDIR OUT.json [--module M] [--vocab FILE] [--tail S] [--only id,id]"); exit(2) }
let dir = args.removeFirst(), outPath = args.removeFirst()
var tail = 0.4
var only: Set<String>? = nil
var refinePort = "", refineKey = "", refineTok = ""   // --refine PORT KEY TOKEN: the shell's own post, to a dev copy
while !args.isEmpty {
  let a = args.removeFirst()
  if a == "--module" { CCSAEngine.moduleOverride = args.removeFirst() }
  else if a == "--vocab" {
    let t = (try? String(contentsOfFile: args.removeFirst(), encoding: .utf8)) ?? ""
    CCSAEngine.vocabulary = t.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
  } else if a == "--tail" { tail = Double(args.removeFirst()) ?? 0.4 }
  else if a == "--refine" { refinePort = args.removeFirst(); refineKey = args.removeFirst(); refineTok = args.removeFirst() }
  else if a == "--only" { only = Set(args.removeFirst().split(separator: ",").map(String.init)) }
}
let man = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: dir + "/manifest.json"))) as! [[String: Any]]
func nowMs() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

let eng = CCSAEngine()
let warmSem = DispatchSemaphore(value: 0)
eng.warm(lang: "en-US") { loc, ok, err in
  if !ok { print("warm failed:", err ?? "?"); exit(1) }
  warmSem.signal()
}
warmSem.wait()
Thread.sleep(forTimeInterval: 1.0)
print("module:", eng.module, "locale:", eng.locale, "vocab:", CCSAEngine.vocabulary.count)

var results: [[String: Any]] = []
for m in man {
  let id = m["id"] as! String
  if let o = only, !o.contains(id) { continue }
  let f = try AVAudioFile(forReading: URL(fileURLWithPath: "\(dir)/\(id).wav"))
  let fmt = f.processingFormat
  let lock = NSLock()
  var parts: [[Any]] = []        // [ms since feed start, final, text]
  var t0 = 0.0, tFinish = 0.0, tEnd = 0.0
  let done = DispatchSemaphore(value: 0)
  var committed = ""
  var open = ""
  func join(_ a: String, _ b: String) -> String {
    if a.isEmpty { return b }; if b.isEmpty { return a }
    if a.last!.isWhitespace || b.first!.isWhitespace { return a + b }
    return a + " " + b
  }
  t0 = nowMs()
  let ok = eng.begin(lang: "en-US", input: fmt, located: { _ in }, onResult: { fin, text in
    lock.lock()
    if fin { committed = join(committed, text); open = "" } else { open = text }
    let whole = join(committed, open)
    parts.append([nowMs() - t0, fin, whole])
    lock.unlock()
  }, onEnd: { _ in tEnd = nowMs(); done.signal() })
  if !ok { print("begin failed"); exit(1) }
  let chunk: AVAudioFrameCount = 1024
  var frames = 0.0
  let start = DispatchTime.now()
  func feedBlock(_ b: AVAudioPCMBuffer) {
    frames += Double(b.frameLength)
    let at = start + .nanoseconds(Int(frames / fmt.sampleRate * 1e9))
    // blocks are delivered when they would have been captured
    let wait = Double((at.uptimeNanoseconds &- DispatchTime.now().uptimeNanoseconds)) / 1e9
    if at.uptimeNanoseconds > DispatchTime.now().uptimeNanoseconds { Thread.sleep(forTimeInterval: wait) }
    eng.feed(b)
  }
  while true {
    let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk)!
    if (try? f.read(into: b, frameCount: chunk)) == nil || b.frameLength == 0 { break }
    feedBlock(b)
  }
  var silent = 0.0
  while silent < tail {
    let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk)!
    b.frameLength = chunk
    memset(b.floatChannelData![0], 0, Int(chunk) * 4)
    feedBlock(b); silent += Double(chunk) / fmt.sampleRate
  }
  tFinish = nowMs() - t0
  let tf = nowMs()
  eng.finish()
  // the shell's stop (voice.mm): the utterance's PCM goes to the server at once, beside Apple's own final
  let pcm = eng.takePCM()
  var refined = "", refineMs = -1.0
  var refineThread: Thread? = nil
  let refDone = DispatchSemaphore(value: 0)
  if !refinePort.isEmpty {
    var req = URLRequest(url: URL(string: "http://127.0.0.1:\(refinePort)/api/dictate/refine?lang=en-US")!)
    req.httpMethod = "POST"; req.httpBody = pcm; req.timeoutInterval = 1.2
    req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
    req.setValue(refineTok, forHTTPHeaderField: "X-Api-Token")
    req.setValue("millen_key_\(refinePort)=\(refineKey)", forHTTPHeaderField: "Cookie")
    req.httpShouldHandleCookies = false
    let cfg = URLSessionConfiguration.ephemeral; cfg.connectionProxyDictionary = [:]
    URLSession(configuration: cfg).dataTask(with: req) { d, _, _ in
      refineMs = nowMs() - tf
      if let d, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], (j["ok"] as? Bool) == true { refined = (j["text"] as? String) ?? "" }
      refDone.signal()
    }.resume()
  }
  _ = done.wait(timeout: .now() + 20)
  if !refinePort.isEmpty { _ = refDone.wait(timeout: .now() + 3) }
  lock.lock()
  let finalText = join(committed, open).trimmingCharacters(in: .whitespaces)
  results.append(["id": id, "parts": parts, "final": finalText, "finish_ms": tFinish, "final_ms": tEnd - tf, "pcm_s": Double(pcm.count) / 32000.0, "refined": refined, "refine_ms": refineMs])
  lock.unlock()
  print(id, String(format: "%5.0f ms", tEnd - tf), finalText, refinePort.isEmpty ? "" : String(format: "| %4.0f ms | %@", refineMs, refined))
}
let data = try JSONSerialization.data(withJSONObject: ["module": eng.module, "vocab": CCSAEngine.vocabulary.count, "clips": results], options: [.prettyPrinted])
try data.write(to: URL(fileURLWithPath: outPath))

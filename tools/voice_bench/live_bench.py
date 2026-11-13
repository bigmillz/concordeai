#!/usr/bin/env python3
"""The shell's own Parakeet pump (cpp/src/mac/voice.mm, NOTES 6b700) against a dev copy: the
bench's clips fed in REAL TIME, 100 ms of 16 kHz PCM a post (one in flight, as the shell does),
the same URL, cookie and token; every reply's partial is stamped. Writes a run json score.py reads,
and, with --refine, makes the stop's whisper call too (the 6b693 door).
usage: live_bench.py CLIPDIR OUT.json PORT KEY TOKEN [--refine] [--only id,id]   (stdlib + numpy-free)"""
import http.client, json, sys, time, wave

def post(c, path, body, port, key, tok):
    c.request("POST", path, body or b"", {"Content-Type": "application/octet-stream", "X-Api-Token": tok,
                                          "Cookie": "millen_key_%s=%s" % (port, key)})
    r = c.getresponse()
    return json.loads(r.read() or b"{}")

def main():
    d, out, port, key, tok = sys.argv[1:6]
    refine = "--refine" in sys.argv
    only = set(sys.argv[sys.argv.index("--only") + 1].split(",")) if "--only" in sys.argv else None
    man = json.load(open(d + "/manifest.json"))
    c = http.client.HTTPConnection("127.0.0.1", int(port), timeout=5)
    w = post(c, "/api/dictate/live/warm", b"", port, key, tok)
    for _ in range(60):
        if w.get("ready"): break
        time.sleep(0.5); w = post(c, "/api/dictate/live/warm", b"", port, key, tok)
    print("live warm:", w, flush=True)
    res = []
    for m in man:
        if only and m["id"] not in only: continue
        with wave.open("%s/%s.wav" % (d, m["id"])) as f:
            pcm = f.readframes(f.getnframes())
        pcm += b"\0" * 2 * int(0.4 * 16000)                       # the tail, as sabench
        s = post(c, "/api/dictate/live/start", b"", port, key, tok)
        if not s.get("ok"):
            print(m["id"], "start refused", s); res.append({"id": m["id"], "final": "", "final_ms": 0, "parts": []}); continue
        sid = s["sid"]; parts = []; last = ""
        t0 = time.perf_counter(); fed = 0; blk = 3200            # 100 ms
        while fed < len(pcm):
            end = min(len(pcm), fed + blk)
            due = t0 + end / 32000.0
            if due > time.perf_counter(): time.sleep(due - time.perf_counter())
            r = post(c, "/api/dictate/live/audio?sid=" + sid, pcm[fed:end], port, key, tok)
            fed = end
            t = r.get("partial", "")
            if t and t != last:
                parts.append([(time.perf_counter() - t0) * 1000, False, t]); last = t
        t_stop = time.perf_counter()
        post(c, "/api/dictate/live/end?sid=" + sid, b"", port, key, tok)
        final, fin_ms = last, 0.0
        if refine:
            r = post(c, "/api/dictate/refine?lang=en-US", pcm, port, key, tok)
            if r.get("ok") and r.get("text"): final = r["text"]
            fin_ms = (time.perf_counter() - t_stop) * 1000
        parts.append([(time.perf_counter() - t0) * 1000, True, final])
        res.append({"id": m["id"], "final": final, "final_ms": fin_ms, "parts": parts})
        print(m["id"], "first %5.0f" % ((parts[0][0] - m["lead_s"] * 1000) if len(parts) > 1 else -1), "| %s" % final, flush=True)
    json.dump({"module": "live", "clips": res}, open(out, "w"), indent=1)

main()

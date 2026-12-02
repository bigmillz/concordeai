#!/usr/bin/env python3
"""NVIDIA Parakeet TDT 0.6B v3 (parakeet-mlx) in STREAMING mode over the bench's
clips (NOTES 6b700): each clip is fed in REAL TIME, one chunk every chunk_ms of
audio, the way a capture tap delivers it; every partial is stamped with its wall
time, the same run json sabench writes, so score.py compares it with Apple's.
usage: parakeet_bench.py CLIPDIR OUT.json [--chunk MS] [--left N] [--right N]
       [--depth N] [--tail SECS] [--only id,id] [--repo REPO]
Run with a venv that has parakeet-mlx (never the app's)."""
import json, sys, time, wave
import numpy as np
import mlx.core as mx
from parakeet_mlx import from_pretrained

def load(p):
    with wave.open(p) as w:
        return np.frombuffer(w.readframes(w.getnframes()), np.int16).astype(np.float32) / 32768

def opt(name, default):
    return type(default)(sys.argv[sys.argv.index(name) + 1]) if name in sys.argv else default

def main():
    d, out = sys.argv[1], sys.argv[2]
    chunk_ms = opt("--chunk", 160); left = opt("--left", 256); right = opt("--right", 256)
    depth = opt("--depth", 1); tail = opt("--tail", 0.4)
    repo = opt("--repo", "mlx-community/parakeet-tdt-0.6b-v3")
    only = set(sys.argv[sys.argv.index("--only") + 1].split(",")) if "--only" in sys.argv else None
    man = json.load(open(d + "/manifest.json"))
    t = time.perf_counter(); model = from_pretrained(repo); load_s = time.perf_counter() - t
    print("loaded in %.2fs chunk=%dms ctx=(%d,%d) depth=%d" % (load_s, chunk_ms, left, right, depth), flush=True)
    sr = 16000; n = sr * chunk_ms // 1000
    # warm: the first call compiles kernels
    for _ in range(2):
        with model.transcribe_stream(context_size=(left, right), depth=depth) as s:
            for i in range(6): s.add_audio(mx.array(np.zeros(n, np.float32)))
    mode = opt("--mode", "stream")
    if mode == "redecode":
        from parakeet_mlx.audio import get_logmel
        pc = model.preprocessor_config
        for _ in range(2):
            model.generate(get_logmel(mx.array(np.zeros(8000, np.float32)), pc))
    res = []
    for m in man:
        if only and m["id"] not in only: continue
        if mode == "redecode":
            a = load("%s/%s.wav" % (d, m["id"]))
            a = np.concatenate([a, np.zeros(int(tail * sr), np.float32)])
            parts, last, k, onset = [], "", 0, None
            t0 = time.perf_counter()
            while True:
                now = time.perf_counter() - t0
                avail = min(len(a), int(now * sr) // n * n)       # whole blocks that have been captured
                if avail > k:
                    k = avail
                    # the speech gate: nothing is decoded until a 20 ms frame passes the level (the page's own floor, 0.012)
                    # and what is decoded starts 120 ms before it, so the silence in front can't be heard as words
                    if onset is None:
                        fr = np.sqrt((a[:k - k % 320].reshape(-1, 320) ** 2).mean(axis=1)) if k >= 320 else np.zeros(0)
                        hit = np.nonzero(fr > 0.012)[0]
                        if len(hit): onset = max(0, hit[0] * 320 - 1920)
                    if onset is None:
                        if k >= len(a): break
                        continue
                    mel = get_logmel(mx.array(a[onset:k]), pc)
                    txt = model.generate(mel)[0].text.strip()
                    nowms = (time.perf_counter() - t0) * 1000
                    if txt != last:
                        parts.append([nowms, False, txt]); last = txt
                    if k >= len(a): break
                else:
                    time.sleep(max(0.0, (k + n) / sr - (time.perf_counter() - t0)))
            end_ms = len(a) / sr * 1000
            fm = max(0.0, parts[-1][0] - end_ms) if parts else 0.0
            parts.append([(time.perf_counter() - t0) * 1000, True, last])
            res.append({"id": m["id"], "final": last, "final_ms": fm, "parts": parts})
            print(m["id"], "first %5.0f" % ((parts[0][0] - m["lead_s"] * 1000) if parts else -1), "fin %4.0f" % fm, last, flush=True)
            continue
        a = load("%s/%s.wav" % (d, m["id"]))
        a = np.concatenate([a, np.zeros(int(tail * sr), np.float32)])
        a = np.concatenate([a, np.zeros(-len(a) % n, np.float32)])   # whole blocks only (a stft needs a hop's worth)
        parts = []
        with model.transcribe_stream(context_size=(left, right), depth=depth) as s:
            t0 = time.perf_counter(); last = ""
            k = 0
            while k < len(a):
                blk = a[k:k + n]; k += n
                due = t0 + k / sr                      # the block is complete when the audio is
                wait = due - time.perf_counter()
                if wait > 0: time.sleep(wait)
                s.add_audio(mx.array(blk))
                txt = s.result.text.strip()
                now = (time.perf_counter() - t0) * 1000
                if txt != last:
                    parts.append([now, False, txt]); last = txt
            t_end = time.perf_counter()
            # the stop: flush with the last bit of silence so the draft region is decided
            s.add_audio(mx.array(np.zeros(int(0.5 * sr), np.float32)))
            final = s.result.text.strip()
            fin_ms = (time.perf_counter() - t_end) * 1000
            # what the last chunk had already said counts as the final if the flush adds nothing
        parts.append([(time.perf_counter() - t0) * 1000, True, final])
        # final_ms: end of audio -> text. If the last chunk's text already equals the final, it was ready at once.
        ready = next((p[0] for p in parts if p[2] == final and not p[1]), None)
        end_ms = len(a) / sr * 1000
        fm = max(0.0, ready - end_ms) if ready is not None else fin_ms
        res.append({"id": m["id"], "final": final, "final_ms": fm, "parts": parts})
        print(m["id"], "first %5.0f" % ((parts[0][0] - m["lead_s"] * 1000) if parts else -1), "fin %4.0f" % fm, final, flush=True)
    json.dump({"module": "parakeet-" + mode, "load_s": load_s, "chunk_ms": chunk_ms, "ctx": [left, right], "clips": res}, open(out, "w"), indent=1)

main()

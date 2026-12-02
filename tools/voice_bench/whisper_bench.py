#!/usr/bin/env python3
"""whisper-large-v3-turbo (MLX, cached) over the bench's clips (NOTES 6b693): the
hybrid's second half. Writes a run json score.py reads; ms is the call's wall time.
usage: whisper_bench.py CLIPDIR OUT.json [--prompt VOCABFILE] [--fast]"""
import json, sys, time, wave
import numpy as np
import mlx_whisper

REPO = "mlx-community/whisper-large-v3-turbo"

def load(p):
    with wave.open(p) as w:
        return np.frombuffer(w.readframes(w.getnframes()), np.int16).astype(np.float32) / 32768

def main():
    d, out = sys.argv[1], sys.argv[2]
    prompt = None
    if "--prompt" in sys.argv:
        words = [l.strip() for l in open(sys.argv[sys.argv.index("--prompt") + 1]) if l.strip()]
        prompt = ", ".join(words) + "."
    fast = "--fast" in sys.argv
    kw = dict(path_or_hf_repo=REPO, language="en")
    if prompt: kw["initial_prompt"] = prompt
    if fast: kw.update(temperature=0.0, condition_on_previous_text=False, without_timestamps=True)
    man = json.load(open(d + "/manifest.json"))
    mlx_whisper.transcribe(np.zeros(8000, np.float32), **kw)   # the weights
    mlx_whisper.transcribe(np.zeros(8000, np.float32), **kw)
    res = []
    for m in man:
        a = load("%s/%s.wav" % (d, m["id"]))
        t = time.perf_counter()
        txt = mlx_whisper.transcribe(a, **kw)["text"].strip()
        ms = (time.perf_counter() - t) * 1000
        res.append({"id": m["id"], "final": txt, "final_ms": ms})
        print(m["id"], "%5.0f ms" % ms, txt, flush=True)
    json.dump({"module": "whisper", "clips": res}, open(out, "w"), indent=1)

main()

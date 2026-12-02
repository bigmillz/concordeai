#!/usr/bin/env python3
"""The cleanup pass's bench (NOTES 6b700): the server's own @dictclean region
(extracted from millenai.py, so the bench runs the shipped rules) over 22 messy
transcripts, with a small MLX model in a venv that has mlx-lm.
usage: cleanup_bench.py MILLENAI.py REPO [--cases FILE] [--names]  -> prints a table + JSON on stdout"""
import json, re, statistics, sys, threading, time
src = open(sys.argv[1]).read()
reg = src[src.index("# @dictclean-begin"):src.index("# @dictclean-end")]
g = {"re": re, "threading": threading}
exec(compile(reg, "dictclean", "exec"), g)
repo = sys.argv[2]
cases = json.load(open(sys.argv[sys.argv.index("--cases") + 1] if "--cases" in sys.argv else __file__.rsplit("/", 1)[0] + "/cleanup_cases.json"))
names = ("ConcordeAI", "Concorde", "Ollama", "Qwen", "Gemma", "GPT-OSS", "Funnels", "Ultra", "Llama", "Pro")
t = time.perf_counter(); c = g["DictCleaner"](repo).load(); load_s = time.perf_counter() - t
for _ in range(2): c.generate("um so uh hello there")
def norm(s): return " ".join(g["_clean_words"](s))
rows, lat = [], []
for k in cases:
    t0 = time.perf_counter()
    out = g["dict_clean_text"](k["in"], c.generate, names)
    ms = (time.perf_counter() - t0) * 1000
    needed = g["dict_clean_needed"](k["in"])
    if needed: lat.append(ms)
    rows.append({"in": k["in"], "out": out, "gold": k["gold"], "ms": round(ms), "needed": needed,
                 "exact": out == k["gold"], "words": norm(out) == norm(k["gold"]),
                 "changed": out != k["in"]})
    print("%4d ms %s | %s\n        -> %s\n        gold %s" % (ms, "EXACT" if out == k["gold"] else ("words" if norm(out) == norm(k["gold"]) else "DIFF "), k["in"], out, k["gold"]), flush=True)
print("repo", repo, "load %.1fs" % load_s)
print("exact %d/%d  same words %d/%d  changed %d  model calls %d  ms/call mean %.0f median %.0f max %.0f" % (
    sum(r["exact"] for r in rows), len(rows), sum(r["words"] for r in rows), len(rows),
    sum(r["changed"] for r in rows), len(lat), statistics.mean(lat), statistics.median(lat), max(lat)))
json.dump(rows, open(sys.argv[2].replace("/", "_") + ".json", "w"), indent=1)

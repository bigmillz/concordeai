#!/usr/bin/env python3
"""How the live words flow (NOTES 6b772), from shellprobe runs (the events the page gets).
usage: flow.py CLIPDIR LABEL=run.json [LABEL=run.json ...] [--clips] [--trace ID]

Per run: start (press -> capture running, -> first level), first partial after the speech
starts (median / p95), lag* behind the voice, the cadence of the updates (ms between
them, median / p95), words per update and the share of BURSTS (>= 3 words at once),
REWRITES (an update that changes a word already on screen: "any" counts the last word
shown, "earlier" only the ones before it, which is what reads as a jump), and WER of
the live text at the stop, of the final and of the refined text.
Lag* is score.py's ESTIMATE (each reference word's end spread by letters over the
clip's speech)."""
import json, sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from score import norm, ed   # noqa: E402

def q(xs, p):
    xs = sorted(xs)
    if not xs: return float("nan")
    return xs[min(len(xs) - 1, int(round(p * (len(xs) - 1))))]

def clip_flow(c, m):
    evs = c["events"]
    t_cap = next((r["t"] for r in evs if r["ev"]["ev"] == "listening"), c["reply_ms"])
    t_lvl = next((r["t"] for r in evs if r["ev"]["ev"] == "level"), float("nan"))
    lead = t_cap + m["lead_s"] * 1000
    stop = c["stop_ms"]
    parts = [(r["t"], r["ev"]["text"]) for r in evs if r["ev"]["ev"] == "partial" and r["t"] <= stop + 1]
    final = next((r["ev"]["text"] for r in evs if r["ev"]["ev"] == "final"), "")
    refined = next((r["ev"]["text"] for r in evs if r["ev"]["ev"] == "refined"), "")
    ref = norm(m["ref"])
    lens = [len(w) for w in ref]; tot = sum(lens) or 1
    ends, acc = [], 0
    for L in lens:
        acc += L; ends.append(lead + m["speech_s"] * 1000 * acc / tot)
    out = {"start": t_cap, "level": t_lvl - 0, "first": None, "first_right": None, "lags": [], "gaps": [],
           "adds": [], "upd": 0, "rw_any": 0, "rw_early": 0, "edits": 0}
    prev_w, prev_t, prev_k, prev_raw = [], None, 0, ""
    for t, txt in parts:
        w = norm(txt)
        if not w: continue
        if out["first"] is None: out["first"] = t - lead
        if out["first_right"] is None and ref and w[0] == ref[0]: out["first_right"] = t - lead
        if prev_t is not None:
            out["gaps"].append(t - prev_t)
            out["upd"] += 1
            k = 0
            while k < min(len(prev_w), len(w)) and prev_w[k] == w[k]: k += 1
            if k < len(prev_w): out["rw_any"] += 1
            if k < len(prev_w) - 1: out["rw_early"] += 1
            if not txt.strip().startswith(prev_raw): out["edits"] += 1   # anything shown taken back (a comma, a period, a letter)
            out["adds"].append(max(0, len(w) - len(prev_w)))
        else:
            out["adds"].append(len(w))
        if len(w) > prev_k:
            out["lags"].append(max(0.0, t - ends[min(len(w), len(ref)) - 1]))
            prev_k = len(w)
        prev_w, prev_t, prev_raw = w, t, txt.strip()
    live = parts[-1][1] if parts else ""
    out["wer"] = {k: (ed(ref, norm(v)), len(ref)) for k, v in (("live", live), ("final", final), ("refined", refined or final))}
    out["final"], out["refined"], out["live"] = final, refined, live
    return out

def main():
    clipdir = sys.argv[1]
    man = {m["id"]: m for m in json.load(open(clipdir + "/manifest.json"))}
    runs = [a.split("=", 1) for a in sys.argv[2:] if "=" in a and not a.startswith("--")]
    trace = sys.argv[sys.argv.index("--trace") + 1] if "--trace" in sys.argv else None
    hdr = ("run", "n", "start med/p95", "1st lvl", "1st med/p95", "lag*", "gap med/p95", "w/upd", "burst%",
           "edit%", "rw any%", "jump%", "WER live/fin/ref")
    print("%-22s %3s %13s %7s %13s %6s %13s %6s %7s %6s %8s %6s %18s" % hdr)
    for label, path in runs:
        run = json.load(open(path))
        F = [(c, clip_flow(c, man[c["id"]])) for c in run["clips"] if c["id"] in man]
        st = [f["start"] for _, f in F]
        lv = [f["level"] for _, f in F]
        fp = [f["first"] for _, f in F if f["first"] is not None]
        lags = [x for _, f in F for x in f["lags"]]
        gaps = [x for _, f in F for x in f["gaps"]]
        adds = [x for _, f in F for x in f["adds"]]
        upd = sum(f["upd"] for _, f in F)
        rwa = sum(f["rw_any"] for _, f in F); rwe = sum(f["rw_early"] for _, f in F); edt = sum(f["edits"] for _, f in F)
        def wer(k):
            e = sum(f["wer"][k][0] for _, f in F); n = sum(f["wer"][k][1] for _, f in F)
            return 100.0 * e / max(1, n)
        print("%-22s %3d %6.0f/%-6.0f %7.0f %6.0f/%-6.0f %6.0f %6.0f/%-6.0f %6.2f %5.1f%% %6.1f%% %7.1f%% %5.1f%% %5.1f/%4.1f/%4.1f" % (
            label, len(F), q(st, .5), q(st, .95), q(lv, .5), q(fp, .5), q(fp, .95),
            sum(lags) / max(1, len(lags)), q(gaps, .5), q(gaps, .95), sum(adds) / max(1, len(adds)),
            100.0 * sum(1 for a in adds if a >= 3) / max(1, len(adds)), 100.0 * edt / max(1, upd), 100.0 * rwa / max(1, upd),
            100.0 * rwe / max(1, upd), wer("live"), wer("final"), wer("refined")))
        if "--clips" in sys.argv:
            for c, f in F:
                print("   %s first %5s  upd %2d  jumps %d | %s" % (c["id"], "%.0f" % f["first"] if f["first"] is not None else "-",
                                                            f["upd"], f["rw_early"], f["final"]))
        if trace:
            for c, f in F:
                if c["id"] != trace: continue
                print("  trace %s (%s), ms from the press; speech starts at %.0f" % (label, c["id"], f["start"] + man[c["id"]]["lead_s"] * 1000))
                for r in c["events"]:
                    e = r["ev"]
                    if e["ev"] in ("partial", "final", "refined", "listening", "eof"):
                        print("   %6.0f  %-9s %s" % (r["t"], e["ev"], e.get("text", "")))

if __name__ == "__main__":
    main()

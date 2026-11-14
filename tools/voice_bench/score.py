#!/usr/bin/env python3
"""Scores sabench / whisper runs against the manifest (NOTES 6b693).
usage: score.py CLIPDIR LABEL=run.json [LABEL=run.json ...] [--show]
WER = word edit distance / reference words, after a normaliser (case, punctuation,
digits to words, product names closed up: "Concorde AI" = "ConcordeAI").
Lag* is an ESTIMATE: word end times are the reference words' letters spread evenly
over the clip's speech; a partial's lag is its arrival time minus the time its k-th
word ended."""
import json, re, sys

ONES = "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen".split()
TENS = "x x twenty thirty forty fifty sixty seventy eighty ninety".split()

def num(n):
    if n < 20: return ONES[n]
    if n < 100: return TENS[n // 10] + ("" if n % 10 == 0 else " " + ONES[n % 10])
    if n < 1000: return ONES[n // 100] + " hundred" + ("" if n % 100 == 0 else " " + num(n % 100))
    return str(n)

def norm(s):
    s = s.lower().replace("’", "'")
    s = re.sub(r"\$(\d+)\.(\d\d)", lambda m: "%s dollars and %s cents" % (num(int(m[1])), num(int(m[2]))), s)
    s = re.sub(r"(\d+):(\d\d)", lambda m: num(int(m[1])) + " " + num(int(m[2])), s)
    s = re.sub(r"\b(\d)\.(15|30|45)\b", lambda m: num(int(m[1])) + " " + num(int(m[2])), s)   # 6.30 = six thirty
    s = re.sub(r"(\d+)\.(\d+)", lambda m: num(int(m[1])) + " point " + " ".join(("oh" if c == "0" else num(int(c))) for c in m[2]), s)
    s = re.sub(r"\d{3,}", lambda m: " ".join(ONES[int(c)] for c in m[0]), s)             # 555 1234: digit by digit
    s = re.sub(r"\d+", lambda m: num(int(m[0])), s)
    s = re.sub(r"\bconcorde\s*ai\b", "concordeai", s)
    s = re.sub(r"\bgpt\W*oss\b", "gptoss", s)
    s = re.sub(r"\bo clock\b|o'clock", "oclock", s)
    s = re.sub(r"[^a-z' ]", " ", s.replace("-", " "))
    s = s.replace("'", "")
    s = re.sub(r"\bok(ay)?\b", "okay", s)
    return s.split()

def ed(a, b):
    d = list(range(len(b) + 1))
    for i in range(1, len(a) + 1):
        p, d[0] = d[0], i
        for j in range(1, len(b) + 1):
            p, d[j] = d[j], min(d[j] + 1, d[j - 1] + 1, p + (a[i - 1] != b[j - 1]))
    return d[len(b)]

def main():
    clipdir = sys.argv[1]
    man = {m["id"]: m for m in json.load(open(clipdir + "/manifest.json"))}
    show = "--show" in sys.argv
    runs = [a.split("=", 1) for a in sys.argv[2:] if "=" in a]
    rows = []
    for label, path in runs:
        run = json.load(open(path))
        ew = er = 0
        ewn = ern = nn = nc = 0
        first, lags, fin, exact = [], [], [], 0
        for c in run["clips"]:
            m = man[c["id"]]
            ref = norm(m["ref"]); hyp = norm(c["final"])
            e = ed(ref, hyp)
            ew += e; er += len(ref)
            if m["noise"]: ewn += e; ern += len(ref)
            exact += (e == 0)
            if show and e: print(label, c["id"], "|", m["ref"], "|", c["final"])
            if "parts" in c:
                lead = m["lead_s"] * 1000
                span = m["speech_s"] * 1000
                lens = [len(w) for w in ref]; tot = sum(lens) or 1
                ends, acc = [], 0
                for L in lens:
                    acc += L; ends.append(lead + span * acc / tot)
                prev = 0
                for t, f, txt in c["parts"]:
                    k = len(norm(txt))
                    if k and not first or (k and len(first) < nc + 1 and False):
                        pass
                    if k > prev and k:
                        lags.append(max(0.0, t - ends[min(k, len(ref)) - 1]))
                        prev = k
                fp = next((t for t, f, txt in c["parts"] if norm(txt)), None)
                if fp is not None: first.append(fp - lead)
                fin.append(c["final_ms"])
            nc += 1
        def med(x):
            x = sorted(x); return x[len(x) // 2] if x else float("nan")
        rows.append((label, 100 * ew / er, 100 * ewn / max(1, ern), exact, nc,
                     sum(first) / max(1, len(first)), med(first),
                     sum(lags) / max(1, len(lags)), sum(fin) / max(1, len(fin)), med(fin)))
    print("%-34s %6s %7s %6s %9s %9s %8s %9s" % ("config", "WER%", "noisy%", "exact", "1st(ms)", "1st med", "lag*ms", "final ms"))
    for r in rows:
        print("%-34s %6.1f %7.1f %3d/%-3d %9.0f %9.0f %8.0f %9.0f" % (r[0], r[1], r[2], r[3], r[4], r[5], r[6], r[7], r[8]))

if __name__ == "__main__":
    main()

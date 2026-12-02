#!/usr/bin/env python3
"""The dictation bench's clips (NOTES 6b693): `say` voices and rates, 16 kHz mono
int16 WAVs, 0.3 s of lead silence, a quarter with noise mixed in (pink noise or
voice babble at ~10 dB SNR). Run with the app's venv python (numpy).
usage: gen_clips.py OUTDIR"""
import json, os, subprocess, sys, wave
import numpy as np

PHRASES = [
 "Hey, tell me it's the new version.",
 "What's up, man?",
 "Can you open ConcordeAI and start a new chat?",
 "Let's run Ollama with Qwen three on my laptop.",
 "Is Gemma better than GPT-OSS for coding?",
 "Show me the Funnels tab, please.",
 "Switch the effort to Ultra.",
 "I need to be at the airport by six thirty tomorrow morning.",
 "What's the weather like in Miami this weekend?",
 "Remind me to call my mom at five o'clock.",
 "How many gigabytes of memory does the Pro tier need?",
 "It costs twenty four dollars and ninety nine cents.",
 "Why is the build taking so long today?",
 "Tell me what changed in version seven point oh.",
 "Can you summarize this article in three sentences?",
 "I think we should ship it on Friday.",
 "Where did I put the latest release notes?",
 "Write a short email to Sarah about the meeting.",
 "Hey, tell me it's the new version of ConcordeAI.",
 "Do you know if it's going to rain tonight?",
 "Turn on dark mode and make the text bigger.",
 "My phone number is five five five, one two three four.",
 "What's the difference between Fast and Thinking?",
 "Let's grab dinner at seven, are you free?",
]
VOICES = ["Samantha", "Daniel", "Karen", "Rishi", "Reed (English (US))", "Flo (English (US))", "Eddy (English (US))",
          "Shelley (English (US))", "Sandy (English (US))", "Rocko (English (US))"]
RATES = [150, 175, 200, 225, 130, 185]
RATE_OF = None

def load(p):
    with wave.open(p) as w:
        assert w.getframerate() == 16000 and w.getnchannels() == 1
        return np.frombuffer(w.readframes(w.getnframes()), np.int16).astype(np.float32) / 32768

def save(p, x):
    with wave.open(p, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(16000)
        w.writeframes((np.clip(x, -1, 1) * 32767).astype(np.int16).tobytes())

def trim(x):
    e = np.abs(x)
    idx = np.where(e > 0.01)[0]
    if len(idx) == 0:
        return x
    return x[max(0, idx[0] - 160): idx[-1] + 800]

def pink(n, rng):
    f = np.fft.rfftfreq(n); f[0] = 1
    s = (rng.standard_normal(len(f)) + 1j * rng.standard_normal(len(f))) / np.sqrt(f)
    y = np.fft.irfft(s, n)
    return y / np.sqrt(np.mean(y ** 2))

def main(out):
    os.makedirs(out, exist_ok=True)
    rng = np.random.default_rng(7)
    man, raw = [], {}
    n = 0
    for k in range(2):
        for i, ph in enumerate(PHRASES):
            v = VOICES[(i * 3 + k * 5) % len(VOICES)]
            r = RATES[(i + k * 3) % len(RATES)]
            cid = "c%02d" % n; n += 1
            aiff = os.path.join(out, cid + ".aiff")
            subprocess.run(["say", "-v", v, "-r", str(r), "-o", aiff, ph], check=True)
            wav = os.path.join(out, cid + ".wav")
            subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", aiff, wav], check=True)
            os.remove(aiff)
            x = trim(load(wav))
            raw[cid] = x
            man.append({"id": cid, "ref": ph, "voice": v, "rate": r, "noise": ""})
    ids = list(raw)
    # a quarter noisy: every 4th clip, alternating pink and babble
    for j, m in enumerate(man):
        x = raw[m["id"]]
        if j % 4 == 3:
            kind = "pink" if (j // 4) % 2 == 0 else "babble"
            if kind == "pink":
                nz = pink(len(x), rng)
            else:
                nz = np.zeros(len(x))
                for o in (ids[(j + 7) % len(ids)], ids[(j + 13) % len(ids)], ids[(j + 19) % len(ids)]):
                    y = np.tile(raw[o], 3)[:len(x)]
                    nz += y / (np.sqrt(np.mean(y ** 2)) + 1e-9)
                nz /= np.sqrt(np.mean(nz ** 2)) + 1e-9
            sp = np.sqrt(np.mean(x[np.abs(x) > 0.01] ** 2))
            x = x + nz * sp / (10 ** (10 / 20))   # 10 dB SNR
            m["noise"] = kind
        y = np.concatenate([np.zeros(int(0.3 * 16000), np.float32), x])
        m["lead_s"] = 0.3
        m["speech_s"] = round(len(x) / 16000, 3)
        save(os.path.join(out, m["id"] + ".wav"), y)
    json.dump(man, open(os.path.join(out, "manifest.json"), "w"), indent=1)
    print(len(man), "clips,", sum(1 for m in man if m["noise"]), "noisy")

if __name__ == "__main__":
    main(sys.argv[1])

#!/usr/bin/env python3
"""Longer clips for the flow bench (NOTES 6b772): 8-16 s of speech, the length
of a real dictated message, where the cadence of the live words and how often
they are rewritten show. `say` voices, 16 kHz mono int16 (a Bluetooth headset's
rate), 0.3 s of lead silence, the same manifest gen_clips.py writes.
usage: gen_long.py OUTDIR   (numpy)"""
import json, os, subprocess, sys, wave
import numpy as np

LINES = [
 ("Samantha", 175, "Hey, can you look at the build from this morning and tell me why the tests are failing? I think it's the new dictation code, but I'm not sure."),
 ("Daniel", 165, "Let's plan the trip to Montevideo for next month. We need flights, a hotel near the old town, and maybe a day trip to Colonia."),
 ("Karen", 185, "Write a short note to the team saying the release moves to Friday, because the installer still fails on Windows, and thank them for the extra work."),
 ("Rishi", 170, "I want to compare Qwen three and Gemma four on my laptop. Which one is faster for coding, and how much memory does each of them need?"),
 ("Reed (English (US))", 180, "So the idea is simple. When I press the key, it should start listening right away, and the words should appear while I'm still talking, just like Wispr Flow."),
 ("Flo (English (US))", 160, "Remind me tomorrow at nine thirty to call the bank about the transfer, and then at noon to pick up the package from the post office."),
 ("Eddy (English (US))", 190, "Can you summarize this article in three sentences and then list the two or three most important numbers it mentions at the end?"),
 ("Shelley (English (US))", 170, "What's the difference between the Fast and the Thinking modes, and when should I use Pro or Max instead? Keep the answer short."),
]

def main():
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    man = []
    for i, (voice, rate, text) in enumerate(LINES):
        cid = "L%02d" % i
        aiff = os.path.join(out, cid + ".aiff")
        subprocess.run(["say", "-v", voice, "-r", str(rate), "-o", aiff, text], check=True)
        raw = os.path.join(out, cid + ".raw.wav")
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", aiff, raw], check=True)
        with wave.open(raw) as w:
            x = np.frombuffer(w.readframes(w.getnframes()), np.int16).astype(np.float32) / 32768
        a = np.abs(x) > 0.01
        lo, hi = (np.argmax(a), len(a) - np.argmax(a[::-1])) if a.any() else (0, len(x))
        x = x[max(0, lo - 160):hi + 160]
        x = np.concatenate([np.zeros(int(0.3 * 16000), np.float32), x])
        with wave.open(os.path.join(out, cid + ".wav"), "wb") as w:
            w.setnchannels(1); w.setsampwidth(2); w.setframerate(16000)
            w.writeframes((np.clip(x, -1, 1) * 32767).astype(np.int16).tobytes())
        os.remove(aiff); os.remove(raw)
        man.append({"id": cid, "ref": text, "voice": voice, "rate": rate, "noise": "", "lead_s": 0.3,
                    "speech_s": round(len(x) / 16000 - 0.3, 3)})
        print(cid, man[-1]["speech_s"], "s")
    json.dump(man, open(os.path.join(out, "manifest.json"), "w"), indent=1)

main()

// The segment joining dictation relies on (NOTES 6b642).
#include "core/voice_text.hpp"
#include "core/capture_ring.hpp"

#include <thread>

#include <cstdio>

static int fails = 0;
static void eq(const std::string& got, const std::string& want, const char* what) {
  if (got != want) {
    std::printf("FAIL %s: got [%s] want [%s]\n", what, got.c_str(), want.c_str());
    ++fails;
  }
}

int main() {
  using concorde::voice::Segments;
  using concorde::voice::tidy;
  {  // SpeechTranscriber, measured: two segments, the second with a leading space
    Segments s;
    for (const char* v : {"What", "What'", "What's", "What's up", "What's up?"}) s.result(false, v);
    eq(s.whole(), "What's up?", "volatile replaces");
    s.result(true, "What's up?");
    eq(s.whole(), "What's up?", "first final");
    s.result(false, " Man");
    eq(s.whole(), "What's up? Man", "partial after a final keeps the final");
    s.result(true, " Man.");
    eq(s.whole(), "What's up? Man.", "the whole utterance");
  }
  {  // a segment with no seam space gets one
    Segments s;
    s.result(true, "Hello");
    s.result(true, "world.");
    eq(s.whole(), "Hello world.", "space added at the seam");
  }
  {  // SFSpeechRecognizer: cumulative partials, one final
    Segments s;
    s.result(false, "what");
    s.result(false, "What's up");
    s.result(true, "What's up, man?");
    eq(s.whole(), "What's up, man?", "cumulative fallback");
  }
  {  // nothing heard
    Segments s;
    eq(s.whole(), "", "empty");
    s.result(true, "");
    eq(s.whole(), "", "empty final");
  }
  {  // Parakeet's readings (6b772): agreed words + one, nothing taken back that isn't contradicted
    concorde::voice::LiveText L;
    eq(L.feed("So,"), "So", "the first reading: one word, no mark after it");
    eq(L.feed("So he's not going to be able to do"), "So he's", "a burst of guesses: what agrees, and one more");
    eq(L.feed("So the idea."), "So the", "a word contradicted is replaced");
    eq(L.feed("So the idea"), "So the idea", "agreed");
    eq(L.feed("So the idea is simple."), "So the idea is", "one new word at a time past the agreement");
    eq(L.feed("So the idea is simple. When"), "So the idea is simple. When", "a period inside stays");
    eq(L.feed("So the idea is"), "So the idea is simple. When", "a shorter reading takes nothing back");
    eq(L.feed("So the idea is simple, when I"), "So the idea is simple, When", "a mark changed on an agreed word shows; the word after it stays as shown");
    L.clear();
    eq(L.feed("Hey."), "Hey", "cleared: a new utterance");
    eq(L.feed(""), "Hey", "an empty reading takes nothing back");
  }
  {  // the sink's ring (6b772): in order, split, dropped when full, never waited on
    using concorde::voice::CaptureRing;
    CaptureRing r(4, 1);
    float a[10];
    for (int i = 0; i < 10; ++i) a[i] = (float)i;
    const float* ch[1] = {a};
    r.push(ch, 1, 10, 1000, 2.0);  // 10 frames in slots of 4: 4 + 4 + 2, dated 1000, 1008, 1016
    std::string got;
    while (const CaptureRing::Slot* s = r.front()) {
      got += std::to_string(s->frames) + "@" + std::to_string(s->host) + ":" + std::to_string((int)s->data[0][0]) + " ";
      r.release();
    }
    eq(got, "4@1000:0 4@1008:4 2@1016:8 ", "split in order, dated");
    CaptureRing f(4, 1);
    int ok = 0;
    for (int i = 0; i < 70; ++i) ok += f.push(ch, 1, 4, 0, 1.0);
    eq(std::to_string(ok) + "/" + std::to_string(f.dropped()), "64/24", "a full ring drops, counted");
    CaptureRing m(8, 2);  // a mono source fills both channels
    m.push(ch, 1, 3, 0, 1.0);
    eq(std::to_string((int)m.front()->data[1][2]), "2", "mono into two channels");
    // one producer, one consumer: every frame arrives once, in order
    CaptureRing t(256, 1);
    const int N = 200000;
    std::thread prod([&] {
      std::vector<float> b(160);
      for (int base = 0; base < N;) {
        for (int i = 0; i < 160; ++i) b[i] = (float)(base + i);
        const float* c1[1] = {b.data()};
        if (t.push(c1, 1, 160, 0, 1.0)) base += 160;
        else std::this_thread::yield();
      }
    });
    int next = 0;
    bool order = true;
    while (next < N) {
      if (const CaptureRing::Slot* s = t.front()) {
        for (uint32_t i = 0; i < s->frames; ++i) order = order && (int)s->data[0][i] == next++;
        t.release();
      } else std::this_thread::yield();
    }
    prod.join();
    eq(order ? "ok" : "bad", "ok", "threaded: every frame once, in order");
  }
  eq(tidy("  a \n\t b  "), "a b", "tidy");
  eq(tidy("¿Qué tal?  Bien."), "¿Qué tal? Bien.", "utf-8 untouched");
  std::printf("%s\n", fails ? "voice_text: FAILED" : "voice_text: ok");
  return fails ? 1 : 0;
}

// Dictation's text, segment by segment (NOTES 6b642). SpeechTranscriber
// finalises one utterance in several segments ("What's up?" then " Man."),
// and its volatile results cover only the segment still open; the page
// must always be shown the WHOLE utterance so far. Header-only, no
// platform code, so ctest checks it (tests/voice_text_test.cpp).
#pragma once
#include <algorithm>
#include <cctype>
#include <cstring>
#include <string>
#include <vector>

namespace concorde::voice {

inline bool is_space(char c) { return c == ' ' || c == '\t' || c == '\n' || c == '\r'; }

// a + b with exactly the space the recognizer meant: none added when either
// side already has one at the seam
inline std::string join(const std::string& a, const std::string& b) {
  if (a.empty()) return b;
  if (b.empty()) return a;
  if (is_space(a.back()) || is_space(b.front())) return a + b;
  return a + " " + b;
}

// runs of whitespace become one space; none at the ends
inline std::string tidy(const std::string& s) {
  std::string o;
  o.reserve(s.size());
  bool sp = false;
  for (char c : s) {
    if (is_space(c)) {
      sp = !o.empty();
      continue;
    }
    if (sp) o += ' ';
    sp = false;
    o += c;
  }
  return o;
}

struct Segments {
  std::string committed;  // finalised segments, in order
  std::string open;       // the volatile text of the segment still open
  // one recognizer result: a final closes the open segment, a volatile one
  // replaces it (the SFSpeechRecognizer fallback reports the whole utterance
  // each time and one final at the end; that fits the same rule)
  void result(bool final, const std::string& text) {
    if (final) {
      committed = join(committed, text);
      open.clear();
    } else {
      open = text;
    }
  }
  std::string whole() const { return tidy(join(committed, open)); }
  void clear() { committed.clear(); open.clear(); }
};

// a word as compared between two readings: lower case, letters, digits and
// the apostrophe only ("Simple." = "simple"); bytes past ASCII kept as they are
inline std::string word_key(const std::string& w) {
  std::string k;
  for (unsigned char c : w) {
    if (c >= 0x80 || std::isalnum(c) || c == '\'') k += (char)std::tolower(c);
  }
  return k;
}

inline std::vector<std::string> words(const std::string& s) {
  std::vector<std::string> out;
  std::string cur;
  for (char c : s) {
    if (is_space(c)) {
      if (!cur.empty()) out.push_back(cur), cur.clear();
    } else cur += c;
  }
  if (!cur.empty()) out.push_back(cur);
  return out;
}

// PARAKEET'S LIVE WORDS, STEADY (NOTES 6b772). The server reads the speech so
// far again at every post, so each reading is a whole new guess, and the last
// one or two words of a reading cut mid-word are often a guess at what comes
// next ("to be able to do that" for "to be at the"), gone at the next
// reading: measured on the 56 bench clips, 18% of the updates changed a word
// before the last one. The rule: show what the last two readings AGREE on
// (word by word, case and punctuation aside), plus ONE word more from the
// newest reading, so a new word still shows at once; never take back words
// the newest reading doesn't contradict; and no sentence mark after the last
// word shown (the reading puts a period at the end of the audio so far, then
// takes it away at the next one). Measured: 7% of the updates change an
// earlier word, the words 6-14 ms later behind the voice. A word the speaker
// really said differently is still corrected as soon as two readings agree.
// The final and whisper's refinement after the stop are not touched.
struct LiveText {
  std::vector<std::string> prev;   // the last reading's words, as keys
  std::vector<std::string> shown;  // the words on screen, as written
  bool started = false;
  std::string feed(const std::string& reading) {
    std::vector<std::string> t = words(reading), d;
    std::vector<std::string> kt;
    kt.reserve(t.size());
    for (auto& w : t) kt.push_back(word_key(w));
    size_t a = 0;
    if (started)
      while (a < prev.size() && a < kt.size() && prev[a] == kt[a]) ++a;
    d.assign(t.begin(), t.begin() + std::min(t.size(), a + 1));
    prev = kt;
    started = true;
    if (d.size() < shown.size()) {  // what is shown stays unless this reading says otherwise
      bool same = true;
      for (size_t i = 0; i < d.size() && same; ++i) same = word_key(d[i]) == word_key(shown[i]);
      if (same) d.insert(d.end(), shown.begin() + d.size(), shown.end());
    }
    shown = d;
    std::string out;
    for (size_t i = 0; i < d.size(); ++i) {
      std::string w = d[i];
      if (i + 1 == d.size()) {
        size_t e = w.size();
        while (e > 1 && std::strchr(".,;:!?", w[e - 1])) --e;
        w.resize(e);
      }
      if (i) out += ' ';
      out += w;
    }
    return out;
  }
  void clear() { prev.clear(); shown.clear(); started = false; }
};

}  // namespace concorde::voice

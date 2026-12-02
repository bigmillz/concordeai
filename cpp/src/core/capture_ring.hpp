// The microphone's blocks from the audio thread to dictation's own queue (NOTES 6b772).
//
// A tap on AVAudioEngine's input node delivers 100 ms blocks whatever it asks
// for, so the first sound and every word waited up to 100 ms for its block
// (measured: Apple's first word 61 ms later, 39 ms further behind the voice
// than with 20 ms blocks). An AVAudioSinkNode is handed each I/O cycle's own
// buffer (~10 ms) on the real-time audio thread, where nothing may allocate,
// lock or wait. So the sink's block only copies into this ring, which was
// allocated before the engine started: one producer (the audio thread), one
// consumer (dictation's queue), two atomic counters and memcpy, nothing else.
// A block that finds the ring full is dropped and counted, never waited on;
// one longer than a slot is split across slots. Header-only, no platform
// code, so ctest checks it (tests/voice_text_test.cpp).
#pragma once
#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstring>
#include <vector>

namespace concorde::voice {

class CaptureRing {
 public:
  static constexpr uint32_t kSlots = 64;  // 64 x 4096 frames: over 5 s at 48 kHz before a stalled reader drops anything
  static constexpr uint32_t kMaxCh = 2;

  struct Slot {
    uint32_t frames = 0;
    uint32_t channels = 0;
    uint64_t host = 0;           // the host time of its first frame, 0 when the audio thread had none
    std::vector<float> data[kMaxCh];  // per channel, cap frames each
  };

  CaptureRing(uint32_t cap_frames, uint32_t channels)
      : cap_(std::max<uint32_t>(1, cap_frames)), ch_(std::min<uint32_t>(kMaxCh, std::max<uint32_t>(1, channels))) {
    for (auto& s : slots_)
      for (uint32_t c = 0; c < ch_; ++c) s.data[c].assign(cap_, 0.f);
  }

  uint32_t channels() const { return ch_; }
  uint32_t capacity() const { return cap_; }
  uint64_t dropped() const { return dropped_.load(std::memory_order_relaxed); }

  // the audio thread: one I/O cycle's buffer, non-interleaved float channels.
  // ticks_per_frame dates the pieces of a split block. False when (some of) it
  // was dropped because the reader is behind.
  bool push(const float* const* ch, uint32_t nch, uint32_t frames, uint64_t host, double ticks_per_frame) {
    uint32_t off = 0;
    while (off < frames) {
      uint32_t n = std::min(cap_, frames - off);
      uint32_t h = head_.load(std::memory_order_relaxed);
      if (h - tail_.load(std::memory_order_acquire) >= kSlots) {  // full: never wait on the audio thread
        dropped_.fetch_add(frames - off, std::memory_order_relaxed);
        return false;
      }
      Slot& s = slots_[h % kSlots];
      s.frames = n;
      s.channels = ch_;
      s.host = host ? host + (uint64_t)(off * ticks_per_frame) : 0;
      for (uint32_t c = 0; c < ch_; ++c) {
        const float* src = ch[std::min(c, nch ? nch - 1 : 0)];   // a mono source fills both
        if (src) std::memcpy(s.data[c].data(), src + off, n * sizeof(float));
        else std::memset(s.data[c].data(), 0, n * sizeof(float));
      }
      head_.store(h + 1, std::memory_order_release);
      off += n;
    }
    return true;
  }

  // the reader: the oldest block, or nullptr; release() when done with it
  const Slot* front() const {
    uint32_t t = tail_.load(std::memory_order_relaxed);
    if (t == head_.load(std::memory_order_acquire)) return nullptr;
    return &slots_[t % kSlots];
  }
  void release() { tail_.store(tail_.load(std::memory_order_relaxed) + 1, std::memory_order_release); }

 private:
  uint32_t cap_, ch_;
  Slot slots_[kSlots];
  std::atomic<uint32_t> head_{0}, tail_{0};
  std::atomic<uint64_t> dropped_{0};
};

}  // namespace concorde::voice

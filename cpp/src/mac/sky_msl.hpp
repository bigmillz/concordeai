// The sky's shaders, in Metal Shading Language, compiled at start from this
// text (no offline metal toolchain needed to build). Ported from millenai.py's
// GLSL (the SHOW and AUR programs); comments name the GLSL they carry over.
#pragma once

namespace concorde::mac {

inline const char* const SKY_MSL = R"MSL(
#include <metal_stdlib>
using namespace metal;

struct VOut { float4 pos [[position]]; float2 uv; };

// one triangle over the whole target; uv has (0,0) at the bottom-left, as the
// GLSL's does (the page's quad: uv = p*.5+.5 with p in clip space)
vertex VOut sky_vs(uint vid [[vertex_id]]) {
  float2 p = float2((vid << 1) & 2, vid & 2);          // (0,0) (2,0) (0,2)
  VOut o;
  o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
  o.uv = p;
  return o;
}

// ---------------------------------------------------------------- phase 1

struct PatternU { float2 res; float t; float pad; };

// the spike's test pattern: a dark gradient and one soft vertical bar that
// crosses the width in 2 s, so a late frame is a visible hitch
fragment float4 pattern_fs(VOut in [[stage_in]], constant PatternU& u [[buffer(0)]]) {
  float x = fract(u.t * 0.5);
  float d = abs(in.uv.x - x);
  d = min(d, 1.0 - d);
  float bar = exp(-d * d * 4000.0);
  float3 base = mix(float3(0.012, 0.012, 0.02), float3(0.03, 0.035, 0.06), in.uv.y);
  float3 c = base + float3(0.55, 0.7, 1.0) * bar * 0.6;
  return float4(c, 1.0);
}
)MSL";

}  // namespace concorde::mac

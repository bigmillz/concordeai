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
// ---------------------------------------------------------------- phase 2
// The GLSL's uniforms, as two structs the host fills by name (the page's
// packet is these names). vec3 uniforms ride in a float4 (xyz).

struct ShowU {
  float4 vmap, mrect, mw0, mw1, marr;
  float4 skyTop, skyMid, skyLow, gS, gM, gH, gx, wv;
  float4 orb, orb2;   // the orbital sunrise (the Earth): amount / closeness / the sun's crest / the turn; limb gain / tilt
  float4 pcam, pcm2, film, pan;   // the film moment (6b730): the camera, the haze and roll, the rest's grain, the footage's pan
  float4 dvc;   // 6b776 the dive: pitch, roll (rad), the camera's height over the water, on
  float4 utr, utr2;   // 6b769 the level change: progress, direction (1 into Ultra, -1 out), the knob (css px); the frame's id, on
  float4 cps, liv, lv2;   // 6b769 (lv2: behind a conversation, the reading column's left and right, the share, the edges' breath): the cloud pass (amount, the camera's height in the deck, the sun's shafts, quality: the host sets 1), the living ripple (front y, lift, glow, width)
  float2 px, res, mpos, ctw, cam, mup;
  float mon, time, boost, expo, moon, mrad, dscale, foot, rise, calm, fw, tw, twist, arc, starB, glint, wa, ww, vg,
      hiT, hmix, lim, starsOn, dbl, blim,
      nx, nxm, nxp1, nxp2;   // native only (6b730): how far the Metal sky goes beyond the page's GLSL at Ultra (nx), and which extras (nxm, a bit mask: 1 halo, 2 flare, 4 tone, 8 shafts, 16 deep stars); the host sets them, the page never does
};

struct AurU {
  float4 grt;
  float4 arv;   // 6b769 the night arrival: x the light still to come, z how far along the curtain it has come, w the folds' parallax
  float time, asp, neon, c2, rich, cool, acx, awd, tph, tam, spl, lt, hb, rch, flo, wam, ft, fa, tws, sgx, sga, c3, c4, pad2;   // c3, c4: the third and fourth folds (6b731): independent curtains at other depths, Full at rest and Ultra
};

// GLSL's smoothstep, the page's way round (edge0 may exceed edge1: it runs backwards)
static inline float smth(float a, float b, float x) {
  float t = clamp((x - a) / (b - a), 0.0, 1.0);
  return t * t * (3.0 - 2.0 * t);
}
static inline float sq(float v) { return v * v; }
static inline float2 rot(float a, float2 v) {  // GLSL mat2(c,-s,s,c) * v
  float c = cos(a), s = sin(a);
  return float2(c * v.x + s * v.y, -s * v.x + c * v.y);
}

// ----------------------------------------------------------- the aurora (AUR)

static inline float h1(float n) { return fract(sin(n) * 43758.5453123); }
static inline float nz(float2 x) {
  float2 p = floor(x), f = fract(x);
  f = f * f * (3.0 - 2.0 * f);
  float n = p.x + p.y * 57.0;
  return mix(mix(h1(n), h1(n + 1.0), f.x), mix(h1(n + 57.0), h1(n + 58.0), f.x), f.y);
}
static inline float fbm(float2 p) {
  float v = 0.0, a = 0.5;
  for (int i = 0; i < 5; i++) {
    v += a * nz(p);
    p = p * 2.03 + float2(1.7, 9.2);
    a *= 0.5;
  }
  return v;
}
static inline float3 pal(float t) {
  float3 a = float3(.56, .68, 1.), b = float3(.66, .56, 1.), c = float3(.8, .86, 1.), d = float3(.6, .62, 1.);
  t = fract(t) * 4.0;
  if (t < 1.0) return mix(a, b, smth(0., 1., t));
  if (t < 2.0) return mix(b, c, smth(1., 2., t));
  if (t < 3.0) return mix(c, d, smth(2., 3., t));
  return mix(d, a, smth(3., 4., t));
}

fragment float4 aur_fs(VOut in [[stage_in]], constant AurU& u [[buffer(0)]]) {
  float2 uv = in.uv;
  float2 p = float2(uv.x * u.asp, uv.y);
  float t = u.time;
  float3 col = float3(0.0);
  float rp = u.fa * (1.0 + .4 * min(u.cool, 1.0)), sgv = u.sga * exp(-sq((uv.x - u.sgx) / .12));
  for (int k = 0; k < 4; k++) {
    float cwk = k == 0 ? 1. : k == 1 ? u.c2 : k == 2 ? u.c3 : u.c4;
    if (cwk < .005) continue;
    float fk = float(k);
    float shk = fk < 1.5 ? 0. : (fk < 2.5 ? -.16 : .18) * u.asp;   // the extra folds stand left and right of the first, each on its own phases
    shk += u.arv.w * (fk < .5 ? 0. : fk < 1.5 ? .035 : fk < 2.5 ? -.045 : .04) * u.asp;   // each fold at its own depth (6b769)
    float x = p.x + shk + u.tam * (.12 * sin(p.x * 2.2 - u.tph) + .05 * sin(p.x * 5.1 + u.tph * 1.7 + fk)) +
              u.fa * .06 * sin(p.x * 4. - u.ft * .13 + fk * 1.3);
    x += u.tws * (p.y - .62) * sin(p.x * 2.6 - u.tph * .7 + fk * 1.9);
    float xn = x + u.fa * (.35 * sin(u.ft * .045) + .2 * sin(u.ft * .071 + 1.3 + fk));
    float wave = fbm(float2(xn * .9 + t * .6 + fk * 3.7, t * .2 + fk)) * 2. - 1.;
    float wav = u.wam * (.07 * sin(x * 4.2 + u.lt * 1.2 + fk * 1.7) + .03 * sin(x * 7.3 - u.lt * .35 + fk));
    float reach = u.rch * .08 * smth(.45, .95, nz(float2(x * 1.6 + fk * 3., u.lt * .18)));
    float b0 = .6 + (fk < 1.5 ? .1 * fk : fk < 2.5 ? -.07 : .045) + .035 * wave + .012 * sin(x * 3.1 + t * 2. + fk) + .03 * (nz(float2(x * .8 + fk * 4., u.lt * .7)) - .5) + wav - reach;
    b0 += u.arv.w * (fk < .5 ? 0. : fk < 1.5 ? -.012 : fk < 2.5 ? .016 : -.009);
    float fl = u.flo + .1;
    float hs = clamp(.5 + .5 * (b0 - fl) / .08, 0., 1.), base = mix(fl, b0, hs) + .08 * hs * (1. - hs);
    float d = p.y - base;
    float rays = smth(.25, .95, fbm(float2(xn * (18. + fk * 7.) + wave * 2. + t * (1.2 + fk * .5), d * .9 + t * .2)));
    float body = smth(-(.014 + .085 * rays), 0., d) * smth(u.flo - .01, u.flo + .03, p.y) *
                 exp(-max(d, 0.) * (4. + fk * 2.) * (1.35 - .35 * min(u.cool, 1.)) /
                     (u.hb * mix(1., .7 + .6 * nz(float2(xn * (9. + fk * 3.5), u.ft * .07 + fk * 7.)), u.fa) * (1. + .3 * sgv)));
    float fringe = exp(-abs(d) * 55.);
    float a = (body * (.25 + rays * 1.4) + fringe * rays * .6) * (fk < 1.5 ? .55 - .15 * fk : fk < 2.5 ? .3 : .24) *
              (.7 + .3 * nz(float2(xn * 1.3 + fk * 5., u.lt))) * (.72 + .28 * nz(float2(xn * 16. + fk * 9., d * 5. - u.lt * 1.4))) *
              (1. - .4 * u.fa + .4 * u.fa * (.5 + .5 * sin(x * 3.5 - u.ft * .2 + fk * 2.))) *
              (1. + .35 * rp * (2.67 * pow(.5 + .5 * sin(xn * 9. - u.ft * .35 + fk * 1.7), 2.) - 1.)) * (1. + .6 * sgv);
    float3 c = mix(float3(.62, .78, 1.), mix(float3(.7, .6, 1.), float3(.6, .46, 1.), .6 * min(u.cool, 1.)), smth(0., .3, d));
    float cg = min(u.cool, 1.);   // at Ultra a real northern light, soft and low in saturation: a green core, teal, and a faint violet at the curtain tops (6b731 follow-up 14)
    c = mix(c, mix(float3(.52, .90, .70), mix(float3(.44, .80, .82), float3(.66, .56, .90), smth(.12, .5, d)), smth(0., .2, d)), cg);
    c = mix(c, pal(x * .35 + t * .15 + fk * .3), .18);
    col += c * a * cwk;
  }
  if (u.arv.x > .001) {   // THE REVEAL (6b769): Ultra's light travels out along the curtain from its middle, the tops last; nothing dips
    float rw = smth(u.arv.z, u.arv.z - .28, abs(uv.x - u.acx));
    col *= 1. - u.arv.x * (1. - rw) * (.6 + .4 * smth(.55, .85, uv.y));
  }
  float o = u.spl * .1, env = max(smth(u.awd, u.awd * .3, abs(uv.x - u.acx + o)), smth(u.awd, u.awd * .3, abs(uv.x - u.acx - o)));
  col *= env * smth(0., .05, uv.x) * smth(1., .95, uv.x) * smth(.99, .8, uv.y);
  float lu = dot(col, float3(.299, .587, .114));
  col = max(mix(float3(lu), col, (1. + .45 * u.rich) * mix(.55, 1., min(u.cool, 1.))), float3(0.0));
  float3 bv = mix(float3(.56, .72, 1.), float3(.65, .55, 1.), clamp(smth(.45, .85, uv.y) + .25 * u.cool, 0., 1.));
  float3 lw = float3(.2126, .7152, .0722);
  float l0 = dot(col, lw);
  float3 lean = mix(col, bv * lu, u.cool * .7 * (1. - min(u.cool, 1.)));
  float gc = (u.grt.y + u.grt.w) * .5, gh = (u.grt.w - u.grt.y) * .5;
  float gb = u.grt.z > u.grt.x ? 1. - smth(gh, gh + .22, abs(uv.y - gc)) : 0.;
  float cu = min(u.cool, 1.0);
  col = lean * (l0 * (1. + .2 * cu * (1. - gb)) / max(dot(lean, lw), 1e-4));
  col *= 1. - .3 * gb;
  if (u.arv.y > .001) {   // night at Ultra (6b776): the curtain vivid against a clean dark sky
    float lv = dot(col, lw);
    col = max(lv + (col - lv) * (1. + u.arv.y), 0.) * (1. + .25 * u.arv.y);
  }
  return float4(col * u.neon, 1.0);
}

// ------------------------------------------------------------ the sky (SHOW)

static inline float lum(float3 c) { return dot(c, float3(.299, .587, .114)); }
static inline float hash(float2 p) {
  float3 p3 = fract(float3(p.xyx) * .1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.x + p3.y) * p3.z);
}
static inline float3 spec(float t) {
  t = fract(t) * 4.;
  float3 a = float3(.86, .91, 1.), b = float3(.56, .72, 1.), c = float3(.65, .55, 1.), d = float3(.78, .8, 1.);
  if (t < 1.) return mix(a, b, t);
  if (t < 2.) return mix(b, c, t - 1.);
  if (t < 3.) return mix(c, d, t - 2.);
  return mix(d, a, t - 3.);
}
static inline float starLayer(constant ShowU& u, float2 p, float cell, float keep, float sz, float2 cq) {
  float2 c = floor(p / cell), f = p - c * cell;
  float h = hash(c);
  if (h < keep) return 0.;
  float2 o = (float2(hash(c + 1.7), hash(c + 3.1)) * .8 + .1) * cell;
  float2 rel = f - o;
  float2 r = c * cell + o - cq;
  float rl = max(length(r), 1.);
  float2 td = float2(-r.y, r.x) / rl;
  float along = dot(rel, td), across = dot(rel, float2(-td.y, td.x)), st = 1. + u.arc * min(1.6, rl * .0016);
  float d2 = across * across + along * along / (st * st);
  float twk = 1. - u.tw * .35 * (.5 + .5 * sin(u.time * (1.2 + 2.5 * hash(c + 5.3)) + hash(c + 7.9) * 6.283));
  float core = ((h - keep) / (1. - keep)) * (exp(-d2 / (sz * sz)) + .14 * exp(-d2 / (sz * sz * 10.))) * twk / sqrt(st);
  float gb = (u.glint + .16) * smth(.955, .99, h) * (.55 + .45 * sin(u.time * (.9 + 1.3 * hash(c + 2.2)) + hash(c + 4.4) * 6.283));
  float sx = exp(-abs(across) * 1.7) * exp(-abs(along) / 3.2), sy = exp(-abs(along) * 1.7) * exp(-abs(across) / 3.2);
  // NATIVE ONLY (nx, 6b730): the brightest stars bloom wider, a soft halo that lives under the core (restraint: the top fifth of the
  // layer's stars only, a tenth of the core's light)
  core += (int(u.nxm) & 1) * u.nx * .10 * smth(.9, 1., h) * exp(-d2 / (sz * sz * 70.)) * twk;
  return core + gb * (sx + sy) * .55;
}
// NATIVE ONLY: an anamorphic flare on the very brightest highlight (one star in forty): a long, thin horizontal streak, cool, that
// breathes with the star's own twinkle; none on the others
static inline float flareLayer(constant ShowU& u, float2 p, float cell, float2 cq) {
  float2 c = floor(p / cell), f = p - c * cell;
  float h = hash(c);
  if (h < .975) return 0.;
  float2 o = (float2(hash(c + 1.7), hash(c + 3.1)) * .8 + .1) * cell;
  float2 rel = rot(-(u.time * .002618 + u.twist), f - o);   // the field turns; the streak stays level on the screen
  float tw = .55 + .45 * sin(u.time * (.9 + 1.3 * hash(c + 2.2)) + hash(c + 4.4) * 6.283);
  return ((int(u.nxm) & 2) ? u.nx : 0.) * smth(.975, .995, h) * tw * exp(-abs(rel.x) / (cell * .55)) * exp(-rel.y * rel.y / 1.6) * .32;
}
// THE CAMERA (6b730): where a screen point sits in the layer behind it; see camP in millenai.py's SHOW
static inline float2 camP(constant ShowU& u, float2 p, float z, float k) {
  float2 C = u.res / u.dscale * .5;
  float2 d = p - C - float2(0., u.pcm2.y * k);
  float cr = cos(u.pcm2.x), sr = sin(u.pcm2.x);
  d = float2(cr * d.x + sr * d.y, -sr * d.x + cr * d.y);
  return C + d / z;
}
// (The orbital Earth and its sun were here: Pat rejected the globe on 2026-11-13, 6b731 follow-up 13. orb = (0, the dive's closeness, 0, the high sky's share by day).)

// ------------------------------------------- THE DAY VARIANT: turquoise shallows from a drone (procedural, native)
// By day (orb2.z = the day's share) Ultra opens on a top-down view of shallow tropical water instead of the Earth: depth from pale aqua over a sandy
// bottom to deep teal, layered wave normals, caustics on the sand, two soft dark shapes (rays or cloud shadows) drifting under the surface, and the
// sun's glitter: a sparkle per ~2 px cell, each with its own tilt and its own twinkle (a new pattern every frame, so it shimmers at the screen's rate),
// strongest on the right as in a drone's view toward the sun. The pull-back rises from close (large features) to altitude (small, hazed).
static inline float vnoise(float2 p) {
  float2 i = floor(p), f = fract(p);
  f = f * f * (3. - 2. * f);
  return mix(mix(hash(i), hash(i + float2(1., 0.)), f.x), mix(hash(i + float2(0., 1.)), hash(i + float2(1., 1.)), f.x), f.y);
}
static inline float3 waterLayer(constant ShowU& u, float2 pc, float3 col, thread float3& pk) {
  float2 CS = u.res / u.dscale;
  float e = u.orb.y, k = u.pan.w * u.orb2.z * (1. - u.orb.w);
  float t = u.time;
  float sc = mix(15., 2.4, e);                                   // features per width: many from altitude, few up close
  float2 w = (pc - CS * .5) / CS.x * sc + float2(t * .006, t * .0035);
  float dep = vnoise(w * .55 + 3.1) * .62 + vnoise(w * 1.3 + 9.7) * .28 + vnoise(w * 3.1) * .1;
  float sh = smth(.36, .64, dep);                                // 0 sand and pale shallows, 1 deep (a steeper edge: the shallows read against the deep)
  // waves: the gradient of a few travelling sines
  float2 g = float2(0.);
  for (int i = 0; i < 4; i++) {
    float fi = float(i), an = 1.1 + fi * 1.7;
    float2 dir = float2(cos(an), sin(an));
    float ph = dot(w, dir) * (5. + fi * 3.3) + t * (.55 + fi * .21);
    g += dir * cos(ph) * (.05 / (1. + fi * .7));
  }
  float3 n = normalize(float3(-g * 3., 1.));
  // caustics: the classic iterated-warp light net (four turns), bright threads on the sand, fading with depth
  float cs;
  {
    float2 p = fmod(w * 6.2831853 * 1.4 + float2(vnoise(w * 2.3) , vnoise(w * 2.3 + 5.)) * 5., 6.2831853) - 250.;   // warped, so the net does not tile
    float2 ii = p;
    float cc = 1., inten = .005, tt0 = t * .5 + 23.;
    for (int q = 0; q < 4; q++) {
      float tt = tt0 * (1. - 3.5 / float(q + 1));
      ii = p + float2(cos(tt - ii.x) + sin(tt + ii.y), sin(tt - ii.y) + cos(tt + ii.x));
      cc += 1. / length(float2(p.x / (sin(ii.x + tt) / inten), p.y / (cos(ii.y + tt) / inten)));
    }
    cc /= 4.;
    cs = pow(abs(1.17 - pow(cc, 1.4)), 11.) * (1. - sh);
  }
  float3 pale = float3(.60, .93, .88), mid = float3(.10, .66, .68), deep = float3(.015, .27, .36), sand = float3(.88, .80, .62);
  float3 c = mix(mix(pale, mid, smth(.0, .55, sh)), deep, smth(.5, 1., sh));
  c = mix(c, sand * (.55 + .35 * cs) * float3(.95, .98, .9), (1. - smth(.0, .36, sh)) * .42);
  c += float3(.85, 1., .95) * min(cs, 1.5) * .32;
  // soft dark shapes gliding under the surface
  float2 s1 = (w - float2(sin(t * .013) * 1.8 * sc * .1, cos(t * .011) * 1.2 * sc * .1)) * float2(1., 2.3);
  float2 s2 = (w - float2(-3. + cos(t * .009) * sc * .15, 2. + sin(t * .012) * sc * .1)) * float2(2.1, 1.);
  c *= 1. - .34 * exp(-dot(s1, s1) * .05) - .24 * exp(-dot(s2, s2) * .06);
  // the sky's reflection, a little at grazing angles, and the haze of altitude
  c += float3(.5, .75, .85) * pow(1. - n.z, 2.) * .6;
  c = mix(c, float3(.74, .91, .93), (1. - e) * .22);
  // the glitter: one sparkle per cell, its own tilt and twinkle; strongest to the right, where the sun's reflection runs
  float2 cell = floor(pc / 2.2);
  float h1 = hash(cell), h2 = hash(cell + 7.3), h3 = hash(cell + 13.1);
  float3 ns = normalize(float3(n.xy + (float2(h1, h2) - .5) * .85, 1.));
  float3 H = normalize(float3(.62, -.22, 1.72));
  float spec = pow(max(dot(ns, H), 0.), 900.);
  float tw = pow(.5 + .5 * sin(t * (7. + 11. * h3) + h1 * 50.), 5.);
  float path = smth(.30, .95, pc.x / CS.x) * (.55 + .45 * smth(.1, .9, 1. - pc.y / CS.y));
  float gl = spec * tw * path * (1. - sh * .35);
  c += float3(1., .97, .90) * gl * 3.2;
  pk += float3(1., .97, .90) * gl * 6.;                          // the glints' extra light, for the EDR screens
  return mix(col, c, k);
}


// (The dive's procedural clouds were here: Pat rejected them as paper cutouts on 2026-11-13, 6b731 follow-up 14. The day arrival is a soft sky haze, below.)

static inline float4 moonRamp(float r) {
  return float4(mix(float3(.965, .95, .92), float3(.84, .85, .87), smth(0., .9, r)), .22 * exp(-r * r * 5.5));
}
static inline float3 screenB(float3 a, float3 b) { return 1. - (1. - a) * (1. - b); }
static inline float3 gmap(constant ShowU& u, float l) {
  return l < .5 ? mix(u.gS.xyz, u.gM.xyz, smth(0., .5, l)) : mix(u.gM.xyz, u.gH.xyz, smth(.5, 1., l));
}
static inline float3 gradeF(constant ShowU& u, float3 c) {
  float l = lum(c);
  return mix(gmap(u, l) * smth(0., .18, l), c, u.gx.x);
}
static inline float3 gradeL(constant ShowU& u, float3 c) {
  float l = lum(c);
  float3 m = gmap(u, min(1., .35 + l));
  return mix(m * (l / max(lum(m), .02)), c, u.gx.x);
}

// ------------------------------------------------------- THE CLOUD PASS (6b769): see cloudPass in millenai.py's SHOW
// Decks of soft, domain-warped billows, each at its own height below the camera and drawn through its own perspective, so the nearer decks swell and
// rush outward faster as the camera falls (parallax), go soft and engulfing as they pass and dissolve behind; the far ones lie hazed in the air's blue.
// Lit from the sun's side (quality 1, this sky's: the density's gradient toward the sun; 0, the page's: a thickness ramp), a silver rim on the sunward
// edges, the sun's shafts through the gaps (a march toward the sun over the nearest decks). By night the same decks are a thin aurora-lit mist.
static inline float cfb(float2 p, float n) {
  float v = 0., a = .5, sm = 0.;
  for (int i = 0; i < 6; i++) {
    if (float(i) >= n) break;
    float wg = a * min(1., n - float(i));   // a fractional last octave fades in: the detail never pops as a deck nears
    v += wg * vnoise(p);
    sm += wg;
    p = float2(1.6 * p.x - 1.2 * p.y, 1.2 * p.x + 1.6 * p.y) + float2(3.1, 1.7);
    a *= .5;
  }
  return v / sm;
}
static inline float cDen(float2 X, float i, float n, float t) {
  return cfb(X + (vnoise(X * .9 + float2(i * 7.1, t * .05)) - .5) * float2(.45, -.34), n);   // one warp, along a diagonal
}
// a deck's density (x) and, for the native sky (L), its fall toward the sun over the first four octaves (y), in one walk of the octaves
static inline float2 cDenL(float2 X, float i, float n, float t, float2 e, float L) {
  float2 p = X + (vnoise(X * .9 + float2(i * 7.1, t * .05)) - .5) * float2(.45, -.34), pe = p + e;
  float v = 0., a = .5, sm = 0., lo = 0., le = 0., s3 = 0.;
  for (int o = 0; o < 6; o++) {
    if (float(o) >= n) break;
    float nv = vnoise(p), wg = a * min(1., n - float(o));
    v += wg * nv;
    sm += wg;
    if (o < 4 && L > .5) {
      lo += a * nv;
      le += a * vnoise(pe);
      s3 += a;
    }
    p = float2(1.6 * p.x - 1.2 * p.y, 1.2 * p.x + 1.6 * p.y) + float2(3.1, 1.7);
    pe = float2(1.6 * pe.x - 1.2 * pe.y, 1.2 * pe.x + 1.6 * pe.y) + float2(3.1, 1.7);
    a *= .5;
  }
  return float2(v / sm, L > .5 ? (lo - le) / s3 : 0.);
}
static inline float2 cDeck(float2 uc, float h, float i, float cz, float t) {
  return uc * (h * 7. + .1) + float2(.30, .12) * (cz + .3) * 3. + float2(i * 3.7 + t * .010 * (1. + i * .4), i * 1.9 - t * .006);
}
// THE DIVE (6b776): see diveUV in millenai.py's SHOW. The footage as the water plane under a pitched, banked camera, mirrored past the clip's
// edges, hazed with distance into the sky above the horizon; at rest exactly the clip
static inline float2 diveUV(constant ShowU& u, float2 uv, thread float& dsk, thread float3& dsc, thread float& dsh) {
  float asp = u.res.x / u.res.y, k = 1.6, cp = cos(u.dvc.x), sp = sin(u.dvc.x), cr = cos(u.dvc.y), sr = sin(u.dvc.y);
  float2 q = (uv - .5) * float2(asp, 1.);
  q = float2(cr * q.x - sr * q.y, sr * q.x + cr * q.y) * k;
  float3 r = float3(q.x, q.y * cp + sp, q.y * sp - cp);
  float el = r.z / length(r), t = u.dvc.z / max(-r.z, .02);
  float2 w = .5 + t * r.xy / float2(asp, 1.);
  float2 wa = abs(w - .5) * 2.;
  float far = smth(1.05, 1.9, max(wa.x, wa.y)), hz = smth(-.07, .01, el);   // beyond the clip's own square a luminous aqua sea-haze (the mirror never shows), the horizon's haze
  dsk = max(far, hz);
  dsc = mix(mix(float3(.52, .80, .80), float3(.97, .97, .94), smth(-.35, -.01, el)), mix(float3(.97, .97, .94), float3(.45, .70, .95), smth(0., .3, el)), hz);
  dsh = 1.;
  return 1. - abs(1. - (w - 2. * floor(w / 2.)));   // GLSL's mod (floored), mirrored
}
static inline float3 cloudPass(constant ShowU& u, float2 pc, float3 col, float3 earth) {
  float2 CS = u.res / u.dscale;
  float Q = u.cps.w, A = u.cps.x, cz = u.cps.y, N = 4., no = 4. + 2. * Q, t = u.time, dn = u.orb2.w;
  float2 uc = (pc - CS * .5) / CS.y, S = float2(-.18, -.30) * CS;
  float sd = length(pc - S) / CS.x;
  float3 sea = mix(earth, mix(float3(.58, .80, .95), float3(.38, .62, .84), smth(.3, 1.5, sd)), .62 - .4 * clamp(cz, 0., 1.));   // the sea far below, through the sunlit air's haze
  float2 Ls = normalize(float2(-.62, -.48));
  if (Q > .5) {   // the lowest deck's shadows on the sea, cast away from the sun
    float hb = (N - .5) / N - cz;
    if (hb > 0.) sea *= 1. - .32 * smth(.50, .68, cDen(cDeck(uc, hb, N - 1., cz, t) - Ls * .25, N - 1., 3., t)) * (1. - .78 + .5 * clamp(cz, 0., 1.));
  }
  col = mix(col, sea, A * u.orb.w);
  float3 C = float3(0.);   // front to back: what the nearer decks already hide is never drawn (T, what still shows through)
  float T = 1., LQ = Q * dn;
  for (int k = 0; k < 5; k++) {
    if (float(k) >= N || T < .03) break;
    float i = float(k), h = (i + .5) / N - cz;
    if (h <= 0.) continue;
    float2 X = cDeck(uc, h, i, cz, t);
    float2 dl = cDenL(X, i, no - 2. * (1. - smth(.12, .3, h)) - smth(.7, .9, h), t, Ls * .12, LQ);   // fewer octaves where they cannot show: a deck passing (soft) or far below (small, hazed)
    float d = dl.x, cov = .57 + .05 * sin(i * 2.3 + .7), sf = .06 + .26 * (1. - smth(.04, .45, h));
    float a = smth(cov - sf, cov + sf, d) * smth(0., .16, h) * (1. - smth(.95, 1.4, h));
    if (a < .002) continue;
    float th = smth(cov, cov + .28, d);
    float l = LQ > .5 ? clamp(.74 + dl.y * 3., 0., 1.) * (.9 + .1 * th) : .64 + .36 * th;   // SUNLIT CUMULUS: warm white tops, the shade a soft pale blue, never slate
    float3 lc = mix(float3(.80, .85, .92), float3(1., .975, .93), l) + float3(1., .95, .86) * (1. - th) * l * .12;
    lc += float3(1., .9, .74) * exp(-sd * 2.4) * (.3 - .18 * th) * u.cps.z;   // forward scatter: the thin cloud toward the sun glows warm
    lc = mix(lc, float3(.85, .90, .97), smth(.15, 1.2, h) * .4);
    float3 ln = mix(float3(.012, .016, .026), float3(.07, .16, .14), l) + float3(.16, .36, .30) * (1. - th) * l * .18;   // by night a mist lit by the aurora
    float al = a * A * mix(.5, .96, dn);
    C += T * al * mix(ln, lc, dn);
    T *= 1. - al;
  }
  col = C + T * col;
  if (u.cps.z > .001) {   // THE SUN THROUGH THE GAPS: soft, uneven beams fanning from the sun (off the frame, upper left), cut wherever the nearest deck
    // stands between the point and the sun (its coverage a little way toward it), fading with distance; never a starburst
    float i = clamp(floor(cz * N + .5), 0., N - 1.), h = (i + .5) / N - cz, cv = .57 + .05 * sin(i * 2.3 + .7), oc = 0.;
    if (h > 0.) oc = smth(cv - .1, cv + .1, cDen(cDeck((mix(pc, S, .06) - CS * .5) / CS.y, h, i, cz, t), i, 3., t)) * smth(0., .16, h);
    float ang = atan2(pc.y - S.y, pc.x - S.x);
    float bm = smth(.38, .9, vnoise(float2(ang * 15., t * .03 + 3.))) * .75 + .25 * vnoise(float2(ang * 43., t * .05 + 9.));
    col = screenB(col, float3(1., .92, .78) * (bm * (1. - oc) * exp(-sd * 1.05) * .75 + .12 * exp(-sd * 2.2)) * u.cps.z);
  }
  return col;
}

constexpr sampler SK(filter::linear, address::clamp_to_edge);

// GL texture coordinates (v = 0 at the bottom) onto Metal's (v = 0 at the top)
#define GLT(tex, c) tex.sample(SK, float2((c).x, 1.0 - (c).y))

fragment float4 show_fs(VOut in [[stage_in]], constant ShowU& u [[buffer(0)]],
                        texture2d<float> tVid [[texture(0)]], texture2d<float> tTrail [[texture(1)]],
                        texture2d<float> tBl1 [[texture(2)]], texture2d<float> tBl2 [[texture(3)]],
                        texture2d<float> tStk [[texture(4)]], texture2d<float> tAur [[texture(5)]],
                        texture2d<float> tHold [[texture(6)]], texture2d<float> tStars [[texture(7)]],
                        texture2d<float> tSnap [[texture(8)]]) {
  float2 uv = in.uv;
  float2 pc = float2(uv.x, 1. - uv.y) * u.res / u.dscale + u.cam;
  float em = 1.;   // behind a conversation (lv2.z) only outside the reading column: 1 there, 0 behind the text
  if (u.lv2.z > .001) {
    float ex = pc.x - u.cam.x;
    em = mix(1., 1. - smth(u.lv2.x - 90., u.lv2.x + 30., ex) * (1. - smth(u.lv2.y - 30., u.lv2.y + 90., ex)), u.lv2.z);
  }
  if (u.liv.y > .001) {   // THE LIVING RIPPLE (6b769): one soft band rising from the composer bends the whole scene by a pixel or two
    float ry = pc.y - u.liv.x;
    pc.y += u.liv.y * em * exp(-ry * ry / (u.liv.w * u.liv.w)) * sin(ry * .05);
  }
  float s = 1. - uv.y;
  float3 sky = s < .56 ? mix(u.skyTop.xyz, u.skyMid.xyz, smth(0., .56, s)) : mix(u.skyMid.xyz, u.skyLow.xyz, smth(.56, .72, s));
  // the field turns about a centre above the column (the Ultra twist), handing over to the slow rest turn
  float2 pN = camP(u, pc, u.pcam.x, 1.), pM = camP(u, pc, u.pcam.y, .7), pF = camP(u, pc, u.pcam.z, .45);
  float2 pole = float2(u.res.x / u.dscale * .5, -u.res.y / u.dscale * .9);
  float2 q = rot(u.twist, pN - u.ctw) + u.ctw - pole;
  q = rot(u.time * .002618, q);
  float2 cq = rot(u.time * .002618, u.ctw - pole);
  // the Ultra sweep: one thin horizontal band of light rising from the composer
  float dw = pc.y - u.wv.y;
  float wr = u.wa > 0. ? (exp(-dw * dw / (u.ww * u.ww)) + .22 * exp(-dw * dw / (16. * u.ww * u.ww))) * u.wa : 0.;
  // three depths: near, mid and far, turning at 1, .7 and .45 of the rest speed
  float am = u.time * .002618 * .7, af = u.time * .002618 * .45;
  float2 q0m = rot(u.twist, pM - u.ctw) + u.ctw - pole, q0f = rot(u.twist, pF - u.ctw) + u.ctw - pole;
  float2 qm = rot(am, q0m), qf = rot(af, q0f);
  float st = starLayer(u, q, 46., .84, .8, cq) + starLayer(u, qm + 31., 19., .93, .55, cq + 31.) * .5 +
             starLayer(u, qf + 57., 12., .955, .42, cq + 57.) * .3;
  // NATIVE ONLY: a fourth, deepest layer, dense and tiny, on the far camera's own slower turn (true depth: it moves least)
  if (u.nx > 0. && (int(u.nxm) & 16)) st += starLayer(u, rot(af * .6, q0f) + 83., 7., .965, .34, cq + 83.) * .2 * u.nx;
  float warmStar = step(.985, hash(floor(q / 46.) + 9.));
  float3 flareC = u.nx > 0. ? float3(.55, .72, 1.) * flareLayer(u, q, 46., cq) * smth(.98, .4, s) * u.starB * (1. - .6 * u.pcm2.z) * (1. - .9 * u.pan.w * u.orb2.w) : float3(0.);
  sky += mix(float3(.92, .94, 1.), float3(1., .98, .95), warmStar) * st * smth(.98, .4, s) * u.starB * (1. + 2.5 * wr) * (1. - .6 * u.pcm2.z) * (1. - .9 * u.pan.w * u.orb2.w);
  // the real stars (the catalogue's brightest, placed for this place and hour) over the field
  float2 uM = (pM - u.cam) / (u.res / u.dscale);
  float4 rs = tStars.sample(SK, float2(uM.x, 1. - uM.y));
  sky += rs.rgb * rs.a * u.starsOn * smth(1., .5, s) * u.starB * (1. - u.tw * .3 * (.5 + .5 * sin(u.time * 2.3 + hash(floor(pc / 3.)) * 50.))) * (1. - .6 * u.pcm2.z) * (1. - .9 * u.pan.w * u.orb2.w);
  float r = length(pF - u.mpos) / u.mrad;
  float4 mg = moonRamp(r);
  float an = atan2(pF.y - u.mpos.y, pF.x - u.mpos.x);
  float shafts = (.55 + .45 * sin(an * 17. + u.time * .013) * sin(an * 29. - u.time * .009)) * exp(-r * 1.7) * .08;
  float3 moonL = (mg.rgb * mg.a + float3(.86, .86, .88) * shafts * (1. - u.calm)) * u.moon * mix(1., .75, u.calm);
  float2 pV = camP(u, pc, u.pcam.w, .3) + u.pan.xy;
  float2 uV = float2((pV.x - u.cam.x) / (u.res.x / u.dscale), 1. - (pV.y - u.cam.y) / (u.res.y / u.dscale));
  float dsk = 0., dsh = 1.;
  float3 dsc = float3(0.);
  if (u.dvc.w > .001) uV = diveUV(u, uV, dsk, dsc, dsh);   // the dive (6b776)
  float4 tc = GLT(tTrail, uV);
  // NO FLASHES: the footage's lights may not rise faster than the trails' attack limiter; the loop seam dissolves
  float2 vuv = uV * u.vmap.xy + u.vmap.zw;
  float3 raw = pow(mix(GLT(tHold, vuv).rgb, GLT(tVid, vuv).rgb, u.hmix), float3(1.12)) * u.expo;
  raw += (fract(52.9829189 * fract(dot(floor(uv * u.res) + floor(fract(u.time * 7.) * 64.) * float2(5.588238), float2(.06711056, .00583715)))) - .5) * (1.5 / 255.) * u.expo * u.orb2.x;   // NO POSTERIZING (6b769): the source's steps dissolve before the hero lift
  float rh = smth(u.hiT, u.hiT + .54, lum(raw));
  float3 rawHi = raw * rh;
  rawHi = mix(rawHi, min(rawHi, tc.rgb * 1.15 + .01), u.lim);
  float3 base = gradeF(u, raw * (1. - rh) + rawHi) * u.gx.y;
  float3 g1 = float3(GLT(tBl1, (uV + float2(u.px.x * 5., 0.))).r, GLT(tBl1, uV).g, GLT(tBl1, (uV - float2(u.px.x * 5., 0.))).b);
  float3 g2 = GLT(tBl2, uV).rgb;
  float sk = lum(GLT(tStk, uV).rgb);
  float wf = u.foot * (1. - smth(0., u.rise, uv.y)), wl = min(1., u.foot * 2.4) * (1. - smth(0., u.rise * 1.07, uv.y));
  float ef = mix(smth(0., .08, uv.x) * smth(1., .92, uv.x) * smth(0., .12, uv.y), 1., u.orb2.x);   // orb2.x: full bleed (the shipped day clips at Ultra: no dark frame round the footage)
  float3 earth = (base * wf * u.fw + (gradeL(u, tc.rgb * .42 + g1 * .9 + g2 * 1.1 + float3(.55, .7, 1.) * sk * .45) * u.boost * wl + u.gH.xyz * tc.a * .1 * wl) * (1. - u.calm)) * ef;
  earth = mix(earth, .45 + (earth - .45) / (1. + (earth - .45) * 2.5), step(float3(.45), earth));
  earth.b -= max(earth.b - .5 * (earth.r + earth.g), 0.) * u.dbl;
  // NEVER NAVY: the footage's cool cast folds toward its own grey by blim
  float le = dot(earth, float3(.2126, .7152, .0722)), cw = clamp((max(earth.g, earth.b) - earth.r) / (le + .01), 0., 1.);
  earth = mix(earth, float3(le), u.blim * cw);
  earth *= mix(float3(1.), float3(1.1, 1., .84), u.film.z) * (1. + u.film.w);
  earth = mix(float3(dot(earth, float3(.2126, .7152, .0722))), earth, 1. + .28 * u.orb2.x);   // and clear, saturated water (6b731)   // by day the footage leans warm (6b730)
  earth = mix(earth, min(earth, .82 + .18 * (1. - exp(-max(earth - .82, 0.) / .18))), u.orb2.x);   // a soft shoulder, not a clip: the foam rolls into white (6b769)
  float2 pA = camP(u, pc, u.pcm2.w, .5);
  float2 uA = float2((pA.x - u.cam.x) / (u.res.x / u.dscale), 1. - (pA.y - u.cam.y) / (u.res.y / u.dscale));
  float3 aur = GLT(tAur, uA).rgb * (1. - u.orb.x * (1. - u.orb.y)) * (1. - .85 * u.pan.w * u.orb2.w);   // the sky's own curtain gives way to the Earth's real aurora, and by day to the footage (6b731)
  float3 col = screenB(screenB(screenB(sky * (1. - u.gx.z * wf * u.fw * ef), earth), moonL), aur);
  // THE CLEAN GRADE (6b776): see millenai.py's SHOW. Where the shipped aerial is full-bleed (orb2.x) the scene is the clip itself, graded once
  float3 clean = float3(0.);
  if (u.orb2.x > .001) {
    float2 csz = u.res / u.dscale, ox = float2(14. / csz.x, 0.), oy = float2(0., 14. / csz.y);
    float3 lw7 = float3(.2126, .7152, .0722);
    float3 cv = mix(GLT(tHold, vuv).rgb, GLT(tVid, vuv).rgb, u.hmix);
    float l0 = dot(cv, lw7);
    float lb = .25 * dot(GLT(tVid, (uV + ox) * u.vmap.xy + u.vmap.zw).rgb + GLT(tVid, (uV - ox) * u.vmap.xy + u.vmap.zw).rgb +
                         GLT(tVid, (uV + oy) * u.vmap.xy + u.vmap.zw).rgb + GLT(tVid, (uV - oy) * u.vmap.xy + u.vmap.zw).rgb, lw7);
    float3 x = pow(clamp((cv - .22) / .66, 0., 1.), float3(.75));
    x += (x * x * (3. - 2. * x) - x) * .35;
    x += (l0 - lb) * .45;
    x.g -= .06 * max(x.g - max(x.r, x.b), 0.);
    float lx = dot(x, lw7);
    x = lx + (x - lx) * 1.02;
    x *= 1. + float3(.025, .005, -.03) * clamp((lx - .55) * 2.2, 0., 1.);
    x = min(x, .88 + .12 * (1. - exp(-max(x - .88, 0.) / .12)));
    clean = screenB(clamp(x, 0., 1.), (g1 * .35 + g2 * .5) * .3) * min(1., 2. * u.foot * u.fw);
    clean = mix(clean * mix(1., dsh, u.dvc.w), dsc, dsk * u.dvc.w);   // the dive's cloud shadows, haze and sky   // the footage's own strength (dimmed behind a conversation), without the fade toward the top
  }
  col = mix(col, clean, u.orb2.x);
  if (wr > .001) {
    float3 wc = mix(float3(.98, .99, 1.), mix(float3(.56, .72, 1.), float3(.65, .55, 1.), uv.x), smth(.2 * u.ww, 1.4 * u.ww, abs(dw)));
    col = screenB(col, wc * wr * .6);
  }
  if (u.vg > .001) {
    float2 e = (uv - .5) * 2.;
    float ed = smth(.78, 1., max(abs(e.x), abs(e.y)));
    col = screenB(col, spec(atan2(e.y, e.x) * .159 + u.time * .03) * ed * u.vg);
  }
  col += flareC;
  // NATIVE ONLY: volumetric light shafts: the moon's light marched through the haze (ten steps toward it, a slow drifting density),
  // warm at the source, strongest while the pull-back's haze is up, a hint at rest; never over a flash (it follows the haze)
  if (u.nx > 0. && (int(u.nxm) & 8)) {
    float2 pd = u.mpos - pc;
    float dl = length(pd);
    float acc = 0.;
    for (int i = 1; i <= 10; i++) {
      float2 sp = pc + pd * (float(i) / 11.);
      float dn = .5 + .5 * sin(sp.x * .006 + u.time * .02) * sin(sp.y * .009 - u.time * .015 + sp.x * .002);
      acc += dn * (1. - float(i) / 11.);
    }
    float sh = acc / 10. * exp(-dl / (u.mrad * 1.2)) * u.moon * (.05 + .22 * u.pcm2.z) * u.nx;
    col = screenB(col, float3(1., .86, .66) * sh);
  }
  float3 pk = float3(0.);   // light beyond SDR white (the sun's core, the glints, the city peaks): added only on an EDR layer
  if (u.orb.w > .001) {   // the day arrival opens in a bright high sky (the page's share, orb.w); the clouds sink through it
    float sv = clamp(pc.y / (u.res.y / u.dscale), 0., 1.);
    float3 hz = mix(mix(float3(.34, .56, .90), float3(.80, .89, .98), sv * sv), float3(.93, .96, 1.), .65 * u.orb.y);   // white-blue, gently brightening as the camera sinks
    col = mix(col, hz, u.orb.w);
  }
  if (u.cps.x > .001) col = cloudPass(u, pc, col, mix(earth, clean, u.orb2.x));   // the cloud pass (6b769)
  if (u.pan.w > .001 && u.orb2.z > .001) col = waterLayer(u, pc, col, pk);   // by day with no clip on disk, the procedural shallows
  // NATIVE ONLY: THE SUN'S GLITTER ON REAL WATER (the day Ultra's hero): over the aerial footage, a sparkle per ~1.6 px cell with its own tilt and twinkle (a new
  // pattern every display frame), masked to the sea by the footage's own colour (blue-green over red, and bright enough), strongest on the right where the sun's
  // path runs; the glints' extra light goes to pk for the EDR screens. Land, sand and buildings (red-brown, grey) get none.
  if (u.nx > 0. && u.orb2.w > .001 && (int(u.nxm) & 32)) {
    float el = lum(earth);
    float wm = smth(.015, .10, max(earth.b, earth.g) - earth.r * 1.12) * smth(.2, .45, el);   // the water's highlights only
    if (wm > .001) {
      float2 cg = pc / 2.4, cl = floor(cg);
      float rnd = exp(-dot(fract(cg) - .5, fract(cg) - .5) * 14.);   // a soft round sparkle, not a square pixel
      float h1 = hash(cl + 3.7), h2 = hash(cl + 11.3), h3 = hash(cl + 19.9);
      float3 nsr = normalize(float3((float2(h1, h2) - .5) * 1.1, 1.));
      float3 Hs = normalize(float3(.62, -.22, 1.72));
      float spec = pow(max(dot(nsr, Hs), 0.), 900.);
      float tw = pow(.5 + .5 * sin(u.time * (8. + 13. * h3) + h1 * 70.), 6.);
      float path = smth(.25, .95, pc.x / (u.res.x / u.dscale)) * (.5 + .5 * smth(.05, .8, 1. - pc.y / (u.res.y / u.dscale)));
      float gl = spec * rnd * tw * path * wm * u.orb2.w * u.pan.w * (1. - u.orb.w) * u.pan.z;   // pan.z: the clip's share of glitter (the calm shallows 1, the foam .2)
      col += float3(1., .97, .90) * gl * 9.8;
      pk += float3(1., .97, .90) * gl * 5.6;
    }
  }
  // THE HAZE (6b730): the drone climbing out of mist (see the page's SHOW)
  if (u.pcm2.z > .001) {
    float hz = u.pcm2.z;
    float3 hc = mix(float3(.50, .58, .76), float3(1., .80, .58), u.film.z);
    float ms = .55 + .45 * sin(pc.x * .0042 + u.time * .045 + 1.7 * sin(pc.y * .0065 - u.time * .03));
    col = col * (1. - .2 * hz) + hc * (.03 + .022 * ms) * hz * (.4 + .6 * s);
    col = screenB(col, (g1 * .5 + g2 * .8) * .5 * hz * (1. - u.calm));
  }
  // THE DOT MATRIX (Ultra): a fine LED grid in the band above the composer, with the sweeps and the arrival's wave
  if (u.mon > .001) {
    float2 qq = pc - u.cam;
    if (qq.x > u.mrect.x && qq.x < u.mrect.z && qq.y > u.mrect.y && qq.y < u.mrect.w) {
      float2 gg = (qq - u.mrect.xy) / 11., cell = floor(gg), fo = (fract(gg) - .5) * 11.;
      float led = 1. - smth(.65, 1.15, max(abs(fo.x), abs(fo.y)));
      float2 cc = u.mrect.xy + (cell + .5) * 11.;
      float edg = smth(0., 30., cc.x - u.mrect.x) * smth(0., 30., u.mrect.z - cc.x) * smth(0., 22., cc.y - u.mrect.y) * smth(0., 8., u.mrect.w - cc.y);
      float lw = .04 + .31 * u.mw0.w * exp(-sq((dot(cc, u.mw0.xy) - u.mw0.z) / 52.)) + .31 * u.mw1.w * exp(-sq((dot(cc, u.mw1.xy) - u.mw1.z) / 52.));
      float af2 = abs(cc.x - u.marr.x) + (u.marr.y - cc.y) * 1.6;
      lw += .45 * u.marr.w * exp(-sq((af2 - u.marr.z) / 40.)) + .42 * u.mup.y * exp(-sq((cc.y - u.mup.x) / 34.));
      col = screenB(col, float3(.86, .92, 1.) * led * lw * edg * u.mon);
    }
  }
  // darker and richer: a soft vignette, a gentle toe for the blacks, a fine dither (no banding)
  if (u.liv.z > .0001) {   // the ripple's breath of light (6b769): at most 3 %
    float ry = pc.y - u.liv.x;
    col = screenB(col, mix(float3(.80, .88, 1.), float3(1., .93, .82), u.orb2.w) * u.liv.z * em * exp(-ry * ry / (2. * u.liv.w * u.liv.w)));
  }
  if (u.lv2.w > .0001) {   // the edges breathing while an answer streams (behind a conversation)
    float2 q = uv - .5;
    col = screenB(col, mix(float3(.72, .82, 1.), float3(1., .92, .80), u.orb2.w) * u.lv2.w * em * (.35 + .65 * smth(.15, .75, length(q * float2(1., .8)))));
  }
  float2 d = (uv - float2(.5, .48)) * float2(.9, 1.15);
  col *= mix(clamp(1. - dot(d, d) * 1.25, .16, 1.), 1., u.orb2.x * .85);
  col *= 1. - u.film.y * smth(.28, .95, length(d));
  col *= 1. - .3 * exp(-dot(col, float3(.3, .59, .11)) * 28.);
  float g = fract(52.9829189 * fract(dot(floor(uv * u.res) + floor(fract(u.time * 7.) * 64.) * float2(5.588238, 5.588238), float2(.06711056, .00583715)))) - .5;
  col += g * .012;
  // NATIVE ONLY: one warm key against cool shadow (a split tone: the shadows lean cool, the lights lean warm, at most 5 %)
  if (u.nx > 0. && (int(u.nxm) & 4)) {
    float lk = lum(col);
    col *= mix(float3(.97, .99, 1.04), float3(1.04, 1., .95), smth(.05, .6, lk)) * u.nx + (1. - u.nx);
  }
  // FILM GRAIN (6b730): fine and soft, 24 patterns a second, heavier in the mids; under the page, never on text
  if (u.film.x > .0005) {
    float2 gp = floor(uv * u.res / (1.35 * u.dscale) + .37);
    float fk = fmod(floor(u.time * 24.), 64.);
    float gn = fract(52.9829189 * fract(dot(fmod(gp + fk * float2(5.588238), 256.), float2(.06711056, .00583715)))) - .5;
    float lc = lum(col);
    col += gn * u.film.x * (.35 + .65 * smth(.02, .35, lc)) * (1. - .5 * smth(.6, 1., lc));
  }
  // THE LEVEL CHANGE (6b769): the frame the shell kept gives way to the live scene along a soft, uneven front out of the knob (into Ultra) or back
  // toward it (leaving), a breath of light riding the front; m is the live scene's share
  if (u.utr2.y > .5) {
    float2 CS = u.res / u.dscale, o = u.utr.zw;
    float d = length(pc - u.cam - o) / max(max(length(o), length(o - float2(CS.x, 0.))), max(length(o - float2(0., CS.y)), length(o - CS))), n = vnoise(float2(.866 * pc.x - .5 * pc.y, .5 * pc.x + .866 * pc.y) / 130. + u.utr2.x * 7.3) * .62 + vnoise(float2(.342 * pc.x - .94 * pc.y, .94 * pc.x + .342 * pc.y) / 53. + 3.1) * .38, dd = d + (n - .5) * .22;
    float R = (u.utr.y > 0. ? u.utr.x : 1. - u.utr.x) * 1.52 - .27, m = u.utr.y > 0. ? smth(R + .13, R - .13, dd) : smth(R - .13, R + .13, dd);
    col = mix(GLT(tSnap, uv).rgb, col, m) + mix(float3(.82, .88, 1.), float3(1., .93, .82), u.orb2.w) * (u.utr.y > 0. ? .03 : .015) * exp(-sq((dd - R) / .06)) * sin(3.14159 * u.utr.x);
    pk *= m;
  }
  return float4(min(clamp(col, 0., 1.) + pk * u.nxp1, 1. + u.nxp1), 1.0);   // nxp1: the EDR headroom (0 on an SDR layer)
}

// ----------------------------------------------------- the trails (FEED, BLUR)

struct FeedU { float4 vmap; float2 vpx, tpx; float decay, edecay, hiT, atk; };
struct BlurU { float2 stp; float2 pad; };

// the trails' feed: a light entering the footage ramps in over about 600 ms (the attack limiter), so the long
// exposure still builds and a flash never lands (DESIGN "No flashes")
fragment float4 feed_fs(VOut in [[stage_in]], constant FeedU& u [[buffer(0)]],
                        texture2d<float> tVid [[texture(0)]], texture2d<float> tPrev [[texture(1)]]) {
  float2 uv = in.uv;
  float2 q = uv * u.vmap.xy + u.vmap.zw;
  float3 c = GLT(tVid, q).rgb;
  float l = lum(c);
  float hi = smth(u.hiT, u.hiT + .54, l);
  float tl = lum(GLT(tVid, (q + u.vpx * float2(-1., 1.))).rgb), tc = lum(GLT(tVid, (q + u.vpx * float2(0., 1.))).rgb),
        tr = lum(GLT(tVid, (q + u.vpx * float2(1., 1.))).rgb), ml = lum(GLT(tVid, (q + u.vpx * float2(-1., 0.))).rgb),
        mr = lum(GLT(tVid, (q + u.vpx * float2(1., 0.))).rgb), bl = lum(GLT(tVid, (q + u.vpx * float2(-1., -1.))).rgb),
        bc = lum(GLT(tVid, (q + u.vpx * float2(0., -1.))).rgb), br = lum(GLT(tVid, (q + u.vpx * float2(1., -1.))).rgb);
  float e = smth(.12, .42, length(float2(-tl - 2. * ml - bl + tr + 2. * mr + br, -tl - 2. * tc - tr + bl + 2. * bc + br)));
  float4 p = GLT(tPrev, uv) * .52 + (GLT(tPrev, (uv + float2(u.tpx.x, 0.))) + GLT(tPrev, (uv - float2(u.tpx.x, 0.))) +
                                     GLT(tPrev, (uv + float2(0., u.tpx.y))) + GLT(tPrev, (uv - float2(0., u.tpx.y)))) * .12;
  float3 lit = min(c * hi, p.rgb * u.decay + float3(u.atk));
  return float4(max(lit, p.rgb * u.decay - 1.5 / 255.), max(e, p.a * u.edecay - 2. / 255.));
}

fragment float4 blur_fs(VOut in [[stage_in]], constant BlurU& u [[buffer(0)]], texture2d<float> tSrc [[texture(0)]]) {
  float2 uv = in.uv;
  float4 c = GLT(tSrc, uv);
  c += (GLT(tSrc, (uv + u.stp)) + GLT(tSrc, (uv - u.stp))) * .8825;
  c += (GLT(tSrc, (uv + u.stp * 2.)) + GLT(tSrc, (uv - u.stp * 2.))) * .6065;
  c += (GLT(tSrc, (uv + u.stp * 3.)) + GLT(tSrc, (uv - u.stp * 3.))) * .3247;
  c += (GLT(tSrc, (uv + u.stp * 4.)) + GLT(tSrc, (uv - u.stp * 4.))) * .1353;
  return c / 4.898;
}

// ------------------------------------------------- the particles (HZ_PFX)
// a star: a tiny core and a soft halo with four arms falling off; a line: a soft hairline. Vertices come
// expanded from the page's own star()/line() calls (nine floats each), as the page's GPU path had them.
struct PV { float x, y, r, g, b, a, lx, ly, k; };
struct PfxU { float2 res; float2 pad; };
struct PfxOut { float4 pos [[position]]; float4 c; float3 l; };
vertex PfxOut pfx_vs(uint vid [[vertex_id]], device const PV* v [[buffer(0)]], constant PfxU& u [[buffer(1)]]) {
  PV p = v[vid];
  PfxOut o;
  float2 z = float2(p.x, p.y) / u.res * 2. - 1.;
  o.pos = float4(z.x, -z.y, 0., 1.);
  o.c = float4(p.r, p.g, p.b, p.a);
  o.l = float3(p.lx, p.ly, p.k);
  return o;
}
fragment float4 pfx_fs(PfxOut in [[stage_in]]) {
  float a;
  if (in.l.z < .5) {
    a = smth(1., .15, abs(in.l.y));
  } else {
    float2 q = in.l.xy;
    a = exp(-dot(q, q) * 90.) * 1.3 + exp(-dot(q, q) * 9.) * .16 +
        (exp(-abs(q.x) * 26.) * exp(-abs(q.y) * 3.) + exp(-abs(q.y) * 26.) * exp(-abs(q.x) * 3.)) * .7;
    a *= smth(1., .8, max(abs(q.x), abs(q.y)));
  }
  a *= in.c.a;
  return float4(in.c.rgb * a, a);
}
)MSL";

}  // namespace concorde::mac

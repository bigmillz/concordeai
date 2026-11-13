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
  float2 px, res, mpos, ctw, cam, mup;
  float mon, time, boost, expo, moon, mrad, dscale, foot, rise, calm, fw, tw, twist, arc, starB, glint, wa, ww, vg,
      hiT, hmix, lim, starsOn, dbl, blim,
      nx, nxm, nxp1, nxp2;   // native only (6b730): how far the Metal sky goes beyond the page's GLSL at Ultra (nx), and which extras (nxm, a bit mask: 1 halo, 2 flare, 4 tone, 8 shafts, 16 deep stars); the host sets them, the page never does
};

struct AurU {
  float4 grt;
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
    float x = p.x + shk + u.tam * (.12 * sin(p.x * 2.2 - u.tph) + .05 * sin(p.x * 5.1 + u.tph * 1.7 + fk)) +
              u.fa * .06 * sin(p.x * 4. - u.ft * .13 + fk * 1.3);
    x += u.tws * (p.y - .62) * sin(p.x * 2.6 - u.tph * .7 + fk * 1.9);
    float xn = x + u.fa * (.35 * sin(u.ft * .045) + .2 * sin(u.ft * .071 + 1.3 + fk));
    float wave = fbm(float2(xn * .9 + t * .6 + fk * 3.7, t * .2 + fk)) * 2. - 1.;
    float wav = u.wam * (.07 * sin(x * 4.2 + u.lt * 1.2 + fk * 1.7) + .03 * sin(x * 7.3 - u.lt * .35 + fk));
    float reach = u.rch * .08 * smth(.45, .95, nz(float2(x * 1.6 + fk * 3., u.lt * .18)));
    float b0 = .6 + (fk < 1.5 ? .1 * fk : fk < 2.5 ? -.07 : .045) + .035 * wave + .012 * sin(x * 3.1 + t * 2. + fk) + .03 * (nz(float2(x * .8 + fk * 4., u.lt * .7)) - .5) + wav - reach;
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
    c = mix(c, pal(x * .35 + t * .15 + fk * .3), .18);
    col += c * a * cwk;
  }
  float o = u.spl * .1, env = max(smth(u.awd, u.awd * .3, abs(uv.x - u.acx + o)), smth(u.awd, u.awd * .3, abs(uv.x - u.acx - o)));
  col *= env * smth(0., .05, uv.x) * smth(1., .95, uv.x) * smth(.99, .8, uv.y);
  float lu = dot(col, float3(.299, .587, .114));
  col = max(mix(float3(lu), col, (1. + .45 * u.rich) * mix(.55, 1., min(u.cool, 1.))), float3(0.0));
  float3 bv = mix(float3(.56, .72, 1.), float3(.65, .55, 1.), clamp(smth(.45, .85, uv.y) + .25 * u.cool, 0., 1.));
  float3 lw = float3(.2126, .7152, .0722);
  float l0 = dot(col, lw);
  float3 lean = mix(col, bv * lu, u.cool * .7);
  float gc = (u.grt.y + u.grt.w) * .5, gh = (u.grt.w - u.grt.y) * .5;
  float gb = u.grt.z > u.grt.x ? 1. - smth(gh, gh + .22, abs(uv.y - gc)) : 0.;
  float cu = min(u.cool, 1.0);
  col = lean * (l0 * (1. + .2 * cu * (1. - gb)) / max(dot(lean, lw), 1e-4));
  col *= 1. - .3 * gb;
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
// ------------------------------------------------ THE ORBITAL SUNRISE (Earth, native)
// A lit sphere from NASA's public-domain Blue Marble (the day side) and Black Marble (the city lights), a terminator
// between them, a thin Rayleigh-ish limb, an ocean glint and the sun cresting the limb with a starburst and a soft
// anamorphic streak. orb = (amount, closeness 1 > 0, the sun's crest 0 > 1, the planet's turn), orb2 = (limb gain, tilt).
constexpr sampler SKE(filter::linear, mip_filter::linear, s_address::repeat, t_address::clamp_to_edge);
static inline float3 earthLayer(constant ShowU& u, float2 pc, float3 col, texture2d<float> tDay, texture2d<float> tNight, thread float3& pk) {
  float2 CS = u.res / u.dscale;
  float e = u.orb.y, crest = u.orb.z;
  float Rf = .75 * CS.x;
  float R = Rf * exp(1.3 * e);                               // close: 3.7 times the orbit's radius (the maps are 8K: past that they would be squares)
  // the centre: at orbit down and right of the frame (the planet fills the lower right, its limb arcing across); up close the frame is
  // well inside the disc, a little above the surface
  float2 C = float2(mix(1.05 * CS.x, .60 * CS.x, e), mix(1.30 * CS.y, .5 * CS.y + R * .6, e));
  float2 d = pc - C;
  float rr = length(d) / R;
  float3 S = normalize(float3(-.77, -.64, -.92 + .40 * crest));   // the sun: behind the limb at the start, cresting it
  float3 add = float3(0.);
  float k = u.orb.x;                                            // the page sets the Earth's amount itself: by night Ultra's own ease, by day the dive's: in at the start, gone under the last cloud
  float tpx = (rr - 1.) * R;                                  // px beyond the limb
  if (rr < 1.) {
    float3 n = float3(d.x / R, d.y / R, sqrt(max(0., 1. - rr * rr)));
    float ct = cos(-.6), st = sin(-.6), cp = cos(u.orb.w), sp = sin(u.orb.w);
    float3 p = float3(n.x, ct * n.y - st * n.z, st * n.y + ct * n.z);   // tilt about x
    p = float3(cp * p.x + sp * p.z, p.y, -sp * p.x + cp * p.z);           // the turn about y
    float2 tuv = float2(atan2(p.x, p.z) / 6.2831853 + .5, .5 + asin(clamp(p.y, -1., 1.)) / 3.1415927);
    // the mip level from the geometry, not from derivatives (a derivative jumps across the map's wrap and drew a seam): one pixel is
    // 1/(R n.z) radians of the sphere, the map is 4096 texels round
    float lraw = log2(float(tNight.get_width()) / (6.2831853 * R * max(n.z, .3)));   // negative: a texel covers more than a pixel (magnified)
    float lod = max(0., lraw);
    float lodD = max(0., lod + log2(float(tDay.get_width()) / float(tNight.get_width())));
    float dl = dot(n, S);
    float3 dayc = pow(tDay.sample(SKE, tuv, level(lodD)).rgb, float3(1.1)) * 1.15;
    float3 nc = tNight.sample(SKE, tuv, level(lod)).rgb;
    // up close the lights are magnified past their texels: break the squares with sub-texel grain (the streets' own scatter) and let them
    // bloom like a lens (a wide mip added back, strongest at the closest zoom)
    float mag = clamp(-lraw, 0., 3.) / 3.;
    float2 tg = tuv * float2(tNight.get_width(), tNight.get_height()) * 3.;
    float2 tf = fract(tg), ti = floor(tg);
    float gn = mix(mix(hash(ti), hash(ti + float2(1., 0.)), smth(0., 1., tf.x)), mix(hash(ti + float2(0., 1.)), hash(ti + float2(1., 1.)), smth(0., 1., tf.x)), smth(0., 1., tf.y));
    nc *= mix(1., .45 + 1.1 * gn, mag);
    float3 nbloom = pow(tNight.sample(SKE, tuv, level(lod + 3.)).rgb, float3(.9)) * smth(.25, 1., e);
    float lit = smth(-.04, .30, dl);
    float3 night = (pow(nc, float3(.8)) * 1. + nbloom * .6) * float3(1.45, 1.05, .62) * (1. - smth(-.02, .22, dl));
    pk += float3(1.45, 1.05, .62) * smth(.55, 1., dot(nc, float3(.3333))) * .5 * (1. - smth(-.02, .22, dl)) * k;   // the city-light peaks, for the EDR screens   // the cities: warm, only in the dark
    float3 dark = float3(.004, .006, .012) + float3(.01, .016, .03) * (1. - lit);                  // the unlit sea and land, faintly blue
    float3 surf = dayc * lit * (1. + .5 * smth(0., .14, dl) * (1. - smth(.14, .4, dl)) * float3(.5, .2, -.1)) + night + dark;
    // the ocean's glint near the sun: only where the day map is blue
    float ocean = clamp((dayc.b - dayc.r * 1.3) * 4., 0., 1.);
    float3 hv = normalize(S + float3(0., 0., 1.));
    surf += float3(1., .9, .75) * pow(max(dot(n, hv), 0.), 420.) * lit * ocean * 1.1 * smth(-.2, .4, crest * 2. - .6 + S.z);
    // a thin cloud haze: soft low-frequency drift in the day light (the files carry no cloud layer)
    float cl = smth(.52, .8, .5 + .5 * sin(tuv.x * 38. + 2. * sin(tuv.y * 21.)) * sin(tuv.y * 29. + tuv.x * 7.));
    surf = surf * (1. - cl * .18 * lit) + float3(.9, .93, 1.) * lit * lit * cl * .2;
    // the limb: Fresnel, bluest where the sun lights it
    float fr = pow(1. - n.z, 3.2);
    surf += float3(.30, .55, 1.) * fr * (.18 + 1.1 * smth(-.4, .5, dl));
    float edge = smth(0., 1.6 / R, 1. - rr);                    // a soft edge, about a pixel and a half
    col = mix(col, surf, edge * k);
  }
  // the atmosphere above the limb: a thin blue glow (about 14 px at orbit), brightest on the sunward side
  float sun = smth(-.5, .6, dot(normalize(d + float2(1e-4)), normalize(S.xy)) + .3 * S.z);
  float gl = exp(-max(tpx, 0.) / (10. + .012 * R)) * smth(-3., 0., tpx);
  add += float3(.28, .52, 1.) * gl * (.10 + .9 * sun) * .75;
  // THE REAL AURORA: a thin band hugging the polar limb on the night side, green at the foot to violet higher, rays that drift (a slow
  // sway); it lives only while the Earth is up and the camera is at orbit (the sky's own curtain fades out as the planet comes up)
  {
    float2 dn = normalize(d + float2(1e-4));
    float ang = atan2(dn.y, dn.x);
    float nside = smth(.99, .5, dot(dn, normalize(S.xy))) * smth(-.1, -.45, dn.y);
    float ry = (.35 + .65 * pow(.5 + .5 * sin(ang * 170. + u.time * .30 + 4. * sin(ang * 23. - u.time * .17)), 2.)) * (.55 + .45 * sin(ang * 41. - u.time * .21 + 1.7)) * (.8 + .2 * sin(ang * 260. - u.time * 1.9));   // upright rays tens of pixels apart, a slow sway and a fine shimmer (120 Hz: u.time is the host's own clock)
    float bandp = exp(-sq((tpx - 26.) / 18.)) * smth(-2., 4., tpx) + .45 * exp(-sq((tpx - 56.) / 26.)) * smth(12., 30., tpx);   // rays stand on the limb and thin as they climb
    float3 ac = mix(float3(.22, 1., .55), float3(.62, .42, 1.), smth(8., 52., tpx));
    add += ac * bandp * nside * ry * 3.2 * (1. - u.orb.y);
  }
  // the sun on the limb: a core, a glow, a thin two-spike lens flare and a soft level streak; it rises over 1 s, never a flash
  float2 Sp = C + normalize(S.xy) * R;
  float2 ds = pc - Sp;
  float dist = length(ds), a = atan2(ds.y, ds.x);
  float c = smth(0., 1., crest);
  float core = exp(-dist * dist / (2. * 3.2 * 3.2)) * 1.3 + .35 / (1. + (dist / 16.) * (dist / 16.));
  float spike = 0.;   // six spikes, thin, three lines of unequal weight (one pair dominant) and slightly lopsided, as a real lens draws them
  for (int k = 0; k < 3; k++) {
    float cs = cos(a - (.35 + float(k) * 1.0471976));
    spike += (k == 0 ? 1. : k == 1 ? .34 : .5) * pow(abs(cs), 170.) * (1. + .3 * cs);
  }
  spike *= exp(-dist / (24. + 70. * c));
  float streak = exp(-abs(ds.y) / 4.5) * exp(-abs(ds.x) / (50. + 170. * c)) * .26;
  add += (float3(1., .93, .80) * (core + spike * .62) + float3(.72, .84, 1.) * streak) * c * k * (1. - .5 * smth(0., 1., -S.z)) * (1. - smth(.3, .75, e));   // the sun leaves the frame as the camera dives
  pk += float3(1., .93, .80) * core * c * k * .9;   // the sun's core, for the EDR screens
  return col + add * k;
}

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
  float e = u.orb.y, k = u.pan.w * u.orb2.z * (1. - u.orb.x);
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


// ------------------------------------------------------- THE DIVE'S CLOUDS (the day journey, native): a short raymarch through a 3D density
// The camera falls from above a cloud deck, through it, and out below it, looking down. Each pixel's ray is marched in seven steps through the deck (z 0..1.1)
// over a 3D value-noise FBM density (a billow shape, soft edges, a height profile that thins the deck's top and base). Each step is lit by a single-scattering
// approximation from the sun: two density taps toward it give the transmittance (bright silver-gold where the sun reaches, soft blue-grey in the shadowed
// undersides), a powder term darkens thin edges and lifts thick cores, and a forward-scatter glow gathers toward the sun's side; the light shafts come through the
// gaps (what the deck does not cover). The camera's fall is the parallax: the deck's far parts move slower than its near ones as it rushes up past the view.
// u.orb2.y is the amount (the page ramps it in over the dive's middle and out by 3.4 s: never a flash); the sun-lit tops go to pk for EDR. Marching and lighting
// run only while the amount is up (a second and a half), so the cost is the dive's alone.
static inline float hash3(float3 p) {
  float3 p3 = fract(p * .1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.x + p3.y) * p3.z);
}
static inline float vnoise3(float3 p) {
  float3 i = floor(p), f = fract(p);
  f = f * f * (3. - 2. * f);
  return mix(mix(mix(hash3(i), hash3(i + float3(1, 0, 0)), f.x), mix(hash3(i + float3(0, 1, 0)), hash3(i + float3(1, 1, 0)), f.x), f.y),
             mix(mix(hash3(i + float3(0, 0, 1)), hash3(i + float3(1, 0, 1)), f.x), mix(hash3(i + float3(0, 1, 1)), hash3(i + float3(1, 1, 1)), f.x), f.y), f.z);
}
static inline float cloudDensity(float3 p, float t) {
  float3 q = float3((p.x + t * .012) * 4.2, (p.y + t * .005) * 4.2, p.z * 3.2);   // about four billows across the view from above, tall as they are wide
  float n = vnoise3(q * 1.15) * .6 + vnoise3(q * 2.3 + 5.1) * .28 + vnoise3(q * 4.7 + 9.3) * .12;   // 3 octaves: billows, then their edges
  float prof = smth(-.05, .25, p.z) * (1. - smth(.8, 1.15, p.z));                                      // the deck thins at its base and its top
  n = clamp((n - .5) * 2.4 + .5, 0., 1.);                                                               // the noise sums to a narrow band: stretch it so there are billows and clear gaps
  return smth(.50, .82, n) * prof;
}
static inline float3 cloudLayer(constant ShowU& u, float2 pc, float3 col, thread float3& pk) {
  float2 CS = u.res / u.dscale;
  float e = u.orb.y, amt = u.orb2.y, t = u.time;
  float zc = mix(2.8, -.35, smth(.05, .95, e));                              // the camera's height: above the deck, in it, then below it
  float2 uvc = (pc - CS * .5) / CS.y;
  float3 r = float3(uvc.x * .95, -uvc.y * .95, -1.);                          // looking down (z is up); the ray is not normalised: z falls by 1 per unit of the parameter
  float3 Ls = normalize(float3(-.32, .26, .91));
  float zTop = 1.15, zBot = -.05;
  float z0 = min(zc, zTop);
  float T = 1., dsum = 0.;
  float3 L = float3(0.);
  if (zc > zBot) {
    float dz = (z0 - zBot) / 5.;
    for (int i = 0; i < 5; i++) {
      float z = z0 - (float(i) + .5) * dz;
      float k = zc - z;                                                      // the ray parameter at this depth
      float3 p = float3(u.cam.x * .004 + r.x * k, u.cam.y * .004 + r.y * k, z);
      float d = cloudDensity(p, t);
      if (d > .01) {
        float tl = exp(-cloudDensity(p + Ls * .38, t) * 3.6);   // the sun's light through the cloud above this sample (one tap)
        float powder = 1. - exp(-d * 3.2);
        float3 shade = mix(float3(.42, .52, .68), float3(1.08, .99, .82), tl);
        float fwd = pow(max(dot(normalize(float3(r.xy, 1.)), Ls), 0.), 5.) * .35;                     // the glow gathering toward the sun's side
        float3 cc = shade * (.55 + .45 * powder) + float3(1., .92, .76) * fwd * tl;
        float a = 1. - exp(-d * dz * 11.);
        L += cc * a * T;
        pk += float3(1., .96, .86) * a * T * tl * smth(.55, 1., d) * .9;
        T *= 1. - a;
        dsum += a;
      }
    }
  }
  float gaps = 1. - clamp(dsum, 0., 1.);
  float2 sun = float2(.16 * CS.x, .10 * CS.y);
  float2 dsun = pc - sun;
  float ang = atan2(dsun.y, dsun.x);
  float shafts = pow(max(0., 1. - length(dsun) / (CS.x * 1.2)), 2.) * (.6 + .4 * sin(ang * 8. + t * .15)) * (.7 + .3 * sin(ang * 4. - t * .1 + 1.)) *
                 smth(CS.x * .12, CS.x * .55, length(dsun)) * gaps;                       // the shafts come through the gaps
  float3 outc = col * mix(1., T, amt) + L * amt + float3(1., .90, .72) * shafts * amt * .12;
  return outc;
}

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

constexpr sampler SK(filter::linear, address::clamp_to_edge);

// GL texture coordinates (v = 0 at the bottom) onto Metal's (v = 0 at the top)
#define GLT(tex, c) tex.sample(SK, float2((c).x, 1.0 - (c).y))

fragment float4 show_fs(VOut in [[stage_in]], constant ShowU& u [[buffer(0)]],
                        texture2d<float> tVid [[texture(0)]], texture2d<float> tTrail [[texture(1)]],
                        texture2d<float> tBl1 [[texture(2)]], texture2d<float> tBl2 [[texture(3)]],
                        texture2d<float> tStk [[texture(4)]], texture2d<float> tAur [[texture(5)]],
                        texture2d<float> tHold [[texture(6)]], texture2d<float> tStars [[texture(7)]],
                        texture2d<float> tDay [[texture(8)]], texture2d<float> tNight [[texture(9)]]) {
  float2 uv = in.uv;
  float2 pc = float2(uv.x, 1. - uv.y) * u.res / u.dscale + u.cam;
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
  float4 tc = GLT(tTrail, uV);
  // NO FLASHES: the footage's lights may not rise faster than the trails' attack limiter; the loop seam dissolves
  float2 vuv = uV * u.vmap.xy + u.vmap.zw;
  float3 raw = pow(mix(GLT(tHold, vuv).rgb, GLT(tVid, vuv).rgb, u.hmix), float3(1.12)) * u.expo;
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
  float2 pA = camP(u, pc, u.pcm2.w, .5);
  float2 uA = float2((pA.x - u.cam.x) / (u.res.x / u.dscale), 1. - (pA.y - u.cam.y) / (u.res.y / u.dscale));
  float3 aur = GLT(tAur, uA).rgb * (1. - u.orb.x * (1. - u.orb.y)) * (1. - .85 * u.pan.w * u.orb2.w);   // the sky's own curtain gives way to the Earth's real aurora, and by day to the footage (6b731)
  float3 col = screenB(screenB(screenB(sky * (1. - u.gx.z * wf * u.fw * ef), earth), moonL), aur);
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
  if (u.orb.x > .001) col = earthLayer(u, pc, col, tDay, tNight, pk);
  if (u.orb2.y > .001) col = cloudLayer(u, pc, col, pk);   // by day, the dive's cloud sheets   // the orbital sunrise: over the sky, under the haze and the matrix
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
      float gl = spec * rnd * tw * path * wm * u.orb2.w * u.pan.w * (1. - u.orb.x) * u.pan.z;   // pan.z: the clip's share of glitter (the calm shallows 1, the foam .2)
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

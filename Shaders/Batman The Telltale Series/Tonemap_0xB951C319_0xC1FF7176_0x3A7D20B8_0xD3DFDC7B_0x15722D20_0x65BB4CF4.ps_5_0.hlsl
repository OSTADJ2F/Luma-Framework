// 0x71E80209 = depth of field composite (A New Frontier) followed by the 0x0855D3C9 tonemap, cb0
// 0x1AF00D20 = 0x71E80209 plus an additive overlay (t0, e.g. light shafts from 0x847B3B52), resources shifted by one
// 0x2A9397C5 = 0x71E80209 with a per-channel curve, a per-channel clip (cb0[37].xyz, 0.45 in A New Frontier) and a gain/offset (cb0[4])
// 0x0A252228 = depth of field + 0xB4511668's gradient grade + scalar curve (Final Season), DOF/tonemap constants in cb1, grade in cb2
// 0xC1FF7176 = depth of field (t1/t2 blur layers, t3 scene, t0 CoC in alpha, all cb1 constants) + the 0x0855D3C9-style curve on cb1, no vignette
// Batman The Telltale Series - grade and tonemap pass, six hashes:
//   0x70F2E90E = Definitive menu grade (grade in cb2, vignette from cb1[16] / cb1[39])
//   0xF0D113B3 = Season 1 menu grade (grade in cb1, no vignette; alpha = sqrt(luma) of the graded colour)
//   0xB4511668 = Season 1 gameplay tonemap: the 0x70F2E90E grade, then the white clamp (cb1[37].w), the per-channel two-segment rational curve (cb1[5], [6], [9]) and the vignette (cb1)
//   0x0855D3C9 = tonemap without a grade: scene, then the same clamp, curve and vignette, all in cb0
//   0xF3B2850E = tonemap without a grade: scene, then the vignette only (no white clamp, no curve), all in cb0
//   0xB951C319 = 0xF3B2850E on Batman's constants: scene x cb0[6].z, vignette from cb1[16] / cb1[39] (cb1 holds the constants, cb0 is only the scene scale)
//   0x588F0A7D = Season 2 menu tonemap: luminance Reinhard (cb0[4]), no grade, no vignette
// The vanilla math is a vertical colour gradient and a per-channel gamma-like curve on the luminance term, then a scene x 2 grade.
// The chain is linear space. TONEMAP_TYPE == 0 is the exact vanilla dump for every hash.
// TONEMAP_TYPE >= 1:
//   sdrColor = the vanilla result (white clamp included on the tonemap hashes). It drives alpha and the SDR output.
//   Curve hashes (0xB4511668 / 0x0855D3C9 / 0x71E80209 / 0x1AF00D20 / 0x2A9397C5) in HDR: x = max(r0,0) / W, neutral = BatmanCompressMaxChannel(x),
//     graded = BatmanGrade(neutral * W), S = luma(BatmanGrade(W)), UpgradeToneMap(x * S, neutral * S, graded), hue restored toward graded, then the vignette.
//     Below half the clip point the result equals vanilla exactly. Seasons 1/2 (0xB4511668 / 0x0855D3C9) keep their original path: no division by W, no S.
//   Other hashes in HDR: color = the tonemap without the white clamp (curve input max(c, 0)), with hue and chroma restored from sdrColor.
//   Grade hashes: sdrColor = color.
// 0x3A7D20B8 = 0xC1FF7176's depth of field (same front, scene x cb0[6].z, CoC in t0 alpha) + radial vignette (cb1[39] / cb1[16]) and no curve.
//   HDR: hue-preserving max-channel shoulder after the vignette (identity below 1, slope 1 at 1, asymptote BATMAN_NOCURVE_SHOULDER_PEAK).
//   Alpha is sqrt(luma) of the vanilla (pre-shoulder) colour.
// 0xD3DFDC7B = 0xC1FF7176's depth of field, white clamp and curve, then 0x3A7D20B8's vignette tint on the post-curve colour
//   (tint luma from the pre-clamp DOF colour, gain cb1[16].w). HDR: 0xC1FF7176's HDR path, then the same tint. No shoulder. Alpha from the vanilla result.

// 0x15722D20 = 0xC1FF7176 without depth of field (scene = t0 x cb0[6].z): same curve and HDR path.
// 0x65BB4CF4 = 0xD3DFDC7B without depth of field (scene = t0 x cb0[6].z): same vignette tint after the curve, same HDR path.

// Asymptote of the 0x3A7D20B8 HDR shoulder. Matches the asymptote of the gameplay curve 0xC1FF7176's upper segment.
#define BATMAN_NOCURVE_SHOULDER_PEAK 2.2

#include "Includes/Common.hlsl"
#include "../Includes/ColorGradingLUT.hlsl"
#include "../Includes/Tonemap.hlsl"

// Hashes without a grade read the scene straight from t0 and only use cb0.
#if _0855D3C9 || _F3B2850E || _B951C319 || _588F0A7D || _71E80209 || _1AF00D20 || _2A9397C5
#define BATMAN_NO_GRADE 1
#endif

#if _B951C319 || _C1FF7176 || _3A7D20B8 || _D3DFDC7B || _15722D20 || _65BB4CF4
cbuffer cb0 : register(b0)
{
  float4 cb0[7]; // Batman: only the scene scale cb0[6].z is read
}
#elif _588F0A7D
cbuffer cb0 : register(b0)
{
  float4 cb0[5];
}
#elif _71E80209 || _1AF00D20 || _2A9397C5
cbuffer cb0 : register(b0)
{
  float4 cb0[41];
}
#elif BATMAN_NO_GRADE
cbuffer cb0 : register(b0)
{
  float4 cb0[40];
}
#else
cbuffer cb0 : register(b0)
{
  float4 cb0[11];
}
#endif

#if _B951C319
// 0xB951C319: Batman's constants live in cb1 (vignette cb1[16] / cb1[39]); no grade, no cb2.
cbuffer cb1 : register(b1)
{
  float4 cb1[40];
}
#elif _15722D20
cbuffer cb1 : register(b1)
{
  float4 cb1[38];
}
#elif _65BB4CF4
cbuffer cb1 : register(b1)
{
  float4 cb1[40];
}
#elif _C1FF7176 || _3A7D20B8 || _D3DFDC7B
cbuffer cb1 : register(b1)
{
  float4 cb1[41];
}
#elif _70F2E90E || _B4511668 || _0A252228
#define GRADE_CB cb2
cbuffer cb1 : register(b1)
{
#if _0A252228
  float4 cb1[41];
#else
  float4 cb1[40];
#endif
}

cbuffer cb2 : register(b2)
{
  float4 cb2[8];
}
#elif _F0D113B3
#define GRADE_CB cb1
cbuffer cb1 : register(b1)
{
  float4 cb1[8];
}
#elif BATMAN_NO_GRADE
// No grade constants: the tonemap reads cb0 only.
#else
#error "Tonemap_0x70F2E90E_0xF0D113B3_0xB4511668_0x0855D3C9_0xF3B2850E: define _70F2E90E, _F0D113B3, _B4511668, _0855D3C9 or _F3B2850E"
#endif

#if _B4511668 || _0A252228 || _B951C319 || _C1FF7176 || _D3DFDC7B || _15722D20 || _65BB4CF4
#define TM_CB cb1
#elif BATMAN_NO_GRADE
#define TM_CB cb0
#endif

SamplerState s0 : register(s0);
Texture2D<float4> t0 : register(t0);
#if _71E80209 || _1AF00D20 || _2A9397C5 || _0A252228
SamplerState s1 : register(s1);
SamplerState s2 : register(s2);
Texture2D<float4> t1 : register(t1);
Texture2D<float4> t2 : register(t2);
#endif
#if _1AF00D20
SamplerState s3 : register(s3);
Texture2D<float4> t3 : register(t3);
// 0x1AF00D20 shifts the DOF resources by one: layer A = t2/s2, layer B = t1/s1, scene = t3/s3, overlay = t0/s0.
#define DOF_A t2
#define DOF_A_S s2
#define DOF_B t1
#define DOF_B_S s1
#define DOF_SCENE t3
#define DOF_SCENE_S s3
#elif _71E80209 || _2A9397C5 || _0A252228
#define DOF_A t1
#define DOF_A_S s1
#define DOF_B t0
#define DOF_B_S s0
#define DOF_SCENE t2
#define DOF_SCENE_S s2
#endif

// Per-channel two-segment rational curve. lo / up rows: 0 = numerator slope, 1 = numerator offset, 2 = denominator slope, 3 = denominator offset.
// Above the knee, seg = 1 and the up row is added to the lo row.
float3 BatmanCurve3(float3 c, float3 knee, float4x3 lo, float4x3 up)
{
  float3 seg = step(knee, c);
  float3 num = c * (up[0] * seg + lo[0]) + (up[1] * seg + lo[1]);
  float3 den = max(c * (up[2] * seg + lo[2]) + (up[3] * seg + lo[3]), 0.0001);
  return num / den;
}

#if _B4511668 || _0855D3C9 || _71E80209 || _1AF00D20 || _2A9397C5 || _0A252228 || _C1FF7176 || _D3DFDC7B || _15722D20 || _65BB4CF4
// Scalar rows from a cb vector (the vanilla tonemap constants [5] / [6] broadcast to all channels).
float4x3 BatmanBroadcastRows(float4 k)
{
  return float4x3(k.xxx, k.yyy, k.zzz, k.www);
}

// Curve of the current hash. 0x2A9397C5 has per-channel rows cb0[19..26] and knee cb0[27].xyz; the others use the scalar rows [5], [6] and knee [9].x.
float3 BatmanCurveHash(float3 c)
{
#if _2A9397C5
  return BatmanCurve3(c, cb0[27].xyz,
                   float4x3(cb0[19].xyz, cb0[20].xyz, cb0[21].xyz, cb0[22].xyz),
                   float4x3(cb0[23].xyz, cb0[24].xyz, cb0[25].xyz, cb0[26].xyz));
#else
  return BatmanCurve3(c, TM_CB[9].xxx, BatmanBroadcastRows(TM_CB[5]), BatmanBroadcastRows(TM_CB[6]));
#endif
}

// White clamp of the current hash: cb1[37].w / cb0[37].w broadcast, or the per-channel cb0[37].xyz for 0x2A9397C5.
float3 BatmanClipW()
{
#if _2A9397C5
  return cb0[37].xyz;
#else
  return TM_CB[37].www;
#endif
}

// Gain / offset after the curve: identity, or cb0[4] for 0x2A9397C5.
float3 BatmanPost(float3 c)
{
#if _2A9397C5
  return c * cb0[4].w + cb0[4].xyz;
#else
  return c;
#endif
}

// Grade of the current hash without the white clamp: post(curve(c)).
float3 BatmanGrade(float3 c)
{
  return BatmanPost(BatmanCurveHash(c));
}
#endif

// Max-channel compression into [0,1): identity up to 0.5, then m -> 0.5 + (m-0.5)/(1+(m-0.5)*2) (slope 1 at 0.5, asymptote 1).
float3 BatmanCompressMaxChannel(float3 c)
{
  float m = max(max(c.r, c.g), c.b);
  if (m <= 0.5)
    return c;
  float mc = 0.5 + (m - 0.5) / (1.0 + (m - 0.5) * 2.0);
  return c * (mc / m);
}

// Season 2 menu tonemap (0x588F0A7D): (c * cb0[4].x + cb0[4].y) / (luma(c) + cb0[4].w).
float3 BatmanReinhard(float3 c)
{
  float lum = dot(c, float3(0.3, 0.59, 0.11));
  float inv = 1.0 / (lum + cb0[4].w);
  return (c * cb0[4].x + cb0[4].y) * inv;
}

// Vanilla vignette and luminance-driven tint. k16 = [16], k39 = [39].
float3 BatmanVignette(float3 c, float2 uv, float4 k16, float4 k39)
{
  float3 tint = k16.xyz * dot(c, float3(0.3, 0.59, 0.11)) - c;
  float2 q = uv * 2.0 - 1.0;
  float e = exp2(log2(dot(q, q) * 0.5) * k39.z);
  e = min(e, 1.0);
  e = e * k39.y + k39.x;
  e = e * k16.w;
  return e * tint + c;
}

#if _71E80209 || _1AF00D20 || _2A9397C5 || _0A252228
// DOF constants: cb0 for the ANF hashes, cb1 for 0x0A252228.
#if _0A252228
#define DOF_CB cb1
#else
#define DOF_CB cb0
#endif
// 0x71E80209 / 0x1AF00D20 / 0x2A9397C5 / 0x0A252228 depth of field composite, mirrors the dump op by op (r0..r7 = the dump's registers).
// t0 / t1 = half-res blur layers (bicubic 4-tap upsample, s0 / s1), t2 = full-res scene (alpha = depth / CoC, s2).
float3 BatmanDOFComposite(float2 uv)
{
  float4 r0 = 0.0, r1 = 0.0, r2 = 0.0, r3 = 0.0, r4 = 0.0, r5 = 0.0, r6 = 0.0, r7 = 0.0;
  uint w1 = 0, h1 = 0, lv1 = 0;
  DOF_A.GetDimensions(0, w1, h1, lv1);

  // Block 1: t1 (blur layer A)
  r0.xy = float2((float)w1, (float)h1);
  r0.zw = (uv.xxxy * r0.xxxy + float4(0.0, 0.0, -0.5, -0.5)).zw;
  r0.zw = floor(r0.zw);
  r1.xy = r0.zw + float2(0.5, 0.5);
  r1.xy = uv.xy * r0.xy - r1.xy;
  r0.xy = 1.0 / r0.xy;
  r1.zw = r1.xy * r1.xy;
  r2.xy = r1.xy * r1.zw + r1.xy;
  r2.xy = -r2.xy * float2(0.5, 0.5) + r1.zw;
  r2.zw = (-r2.xxxy + float4(0.0, 0.0, 1.0, 1.0)).zw;
  r3.xy = r1.zw * r1.xy;
  r1.xy = r1.xy * r1.zw - r1.zw;
  r1 = r1 * float4(0.5, 0.5, 2.5, 2.5);
  r1.zw = (r3.xxxy * float4(0.0, 0.0, 1.5, 1.5) - r1.zzzw).zw;
  r1.zw = (r1.zzzw + float4(0.0, 0.0, 1.0, 1.0)).zw;
  r2.zw = (-r1.zzzw + r2.zzzw).zw;
  r1.xy = r1.xy / r2.zw;
  r1.xy = r0.zw + r1.xy;
  r1.xy = r1.xy + float2(1.5, 1.5);
  r3.xy = r0.xy * r1.xy;
  r1.xy = r1.zw + r2.xy;
  r1.zw = r1.zw / r1.xy;
  r0.zw = r0.zw + r1.zw;
  r0.zw = r0.zw + float2(-0.5, -0.5);
  r3.zw = r0.xy * r0.zw;
  r0.xyz = DOF_A.Sample(DOF_A_S, r3.xw).xyz;
  r0.xyz = r2.z * r0.xyz;
  r0.xyz = r1.y * r0.xyz;
  r4.xyz = DOF_A.Sample(DOF_A_S, r3.zw).xyz;
  r5.xyz = DOF_A.Sample(DOF_A_S, r3.zy).xyz;
  r3.xyz = DOF_A.Sample(DOF_A_S, r3.xy).xyz;
  r2.xyz = r2.z * r3.xyz;
  r3.xyz = r1.x * r5.xyz;
  r1.xzw = r1.x * r4.xyz;
  r0.xyz = r1.xzw * r1.y + r0.xyz;
  r0.xyz = r3.xyz * r2.w + r0.xyz;
  r0.xyz = r2.xyz * r2.w + r0.xyz;

  // Block 1 end: scene sample and CoC blend
  r1 = DOF_SCENE.Sample(DOF_SCENE_S, uv);
  r0.xyz = r0.xyz - r1.xyz;
  r0.w = max(r1.w, DOF_CB[14].z);
  r0.w = -r0.w + DOF_CB[14].w;
  r0.w = saturate(r0.w * DOF_CB[15].z);
  r1.w = min(r1.w, DOF_CB[15].y);
  r1.w = -r1.w + DOF_CB[15].x;
  r1.w = r1.w * DOF_CB[15].w;
  r2.x = (r1.w < 0.0) ? 1.0 : 0.0;
  r0.w = (r2.x != 0.0) ? r1.w : r0.w;
  r0.w = r0.w * 0.5 + 0.5;
  r0.w = r0.w * 4.0 - 2.0;
  r1.w = r0.w * DOF_CB[14].x;
  r1.w = max(r1.w, -1.0);
  r2.x = min(r0.w, 1.0);
  r0.w = (r0.w < 0.0) ? 1.0 : 0.0;
  r1.w = (r0.w != 0.0) ? r1.w : r2.x;
  r0.w = (r0.w != 0.0) ? DOF_CB[12].y : DOF_CB[12].x;
  r0.w = min(r0.w, 0.05);
  r0.w = r1.w * r0.w;
  r0.w = r0.w * 20.0;
  r0.xyz = abs(r0.w) * r0.xyz + r1.xyz;
  r0.w = saturate(r0.w);

  // Block 2: t0 (blur layer B)
  uint w0 = 0, h0 = 0, lv0 = 0;
  DOF_B.GetDimensions(0, w0, h0, lv0);
  r2.xy = float2((float)w0, (float)h0);
  r2.zw = (uv.xxxy * r2.xxxy + float4(0.0, 0.0, -0.5, -0.5)).zw;
  r2.zw = floor(r2.zw);
  r3.xy = r2.zw + float2(0.5, 0.5);
  r3.xy = uv.xy * r2.xy - r3.xy;
  r2.xy = 1.0 / r2.xy;
  r3.zw = r3.xy * r3.xy;
  r4.xy = r3.xy * r3.zw + r3.xy;
  r4.xy = -r4.xy * float2(0.5, 0.5) + r3.zw;
  r4.zw = (-r4.xxxy + float4(0.0, 0.0, 1.0, 1.0)).zw;
  r5.xy = r3.zw * r3.xy;
  r3.xy = r3.xy * r3.zw - r3.zw;
  r3 = r3 * float4(0.5, 0.5, 2.5, 2.5);
  r3.zw = (r5.xxxy * float4(0.0, 0.0, 1.5, 1.5) - r3.zzzw).zw;
  r3.zw = (r3.zzzw + float4(0.0, 0.0, 1.0, 1.0)).zw;
  r4.zw = (-r3.zzzw + r4.zzzw).zw;
  r3.xy = r3.xy / r4.zw;
  r3.xy = r2.zw + r3.xy;
  r3.xy = r3.xy + float2(1.5, 1.5);
  r5.xy = r2.xy * r3.xy;
  r3.xy = r3.zw + r4.xy;
  r3.zw = r3.zw / r3.xy;
  r2.zw = r2.zw + r3.zw;
  r2.zw = r2.zw + float2(-0.5, -0.5);
  r5.zw = r2.xy * r2.zw;
  r2 = DOF_B.Sample(DOF_B_S, r5.xw);
  r2 = r4.z * r2;
  r2 = r3.y * r2;
  r6 = DOF_B.Sample(DOF_B_S, r5.zw);
  r7 = DOF_B.Sample(DOF_B_S, r5.zy);
  r5 = DOF_B.Sample(DOF_B_S, r5.xy);
  r5 = r4.z * r5;
  r7 = r3.x * r7;
  r6 = r3.x * r6;
  r2 = r6 * r3.y + r2;
  r2 = r7 * r4.w + r2;
  r2 = r5 * r4.w + r2;
  r1.w = saturate(r2.w * DOF_CB[40].z);
  r3.x = min(DOF_CB[12].x, 0.05);
  r1.w = r1.w * r3.x;
  r3.x = r1.w * 20.0;
  r1.w = -r1.w * 20.0 + 1.0;
  r2.xyz = r2.xyz * r3.x;
  r3.x = max(r2.w, 0.001);
  r3.x = rcp(r3.x);
  r2.xyz = r2.xyz * r3.x;
  r1.xyz = r1.xyz * r2.w + -r2.xyz;
  r2.w = 1.0 - DOF_CB[12].x;
  r0.w = r0.w * r2.w;
  r1.xyz = r0.w * r1.xyz + r2.xyz;
  r0.xyz = r0.xyz * r1.w + r1.xyz;
#if _1AF00D20
  // Additive overlay (t0 / s0), added to the DOF colour before the white clamp, as in the dump.
  r0.xyz = r0.xyz + t0.Sample(s0, uv).xyz;
#endif
  return r0.xyz;
}
#endif

#if _C1FF7176 || _3A7D20B8 || _D3DFDC7B
// 0xC1FF7176 / 0x3A7D20B8 / 0xD3DFDC7B: t1 / t2 = blur layers (B / A), t3 = scene (s3), t0 = CoC in alpha (s0). cb0 only supplies the scene scale.
SamplerState s1 : register(s1);
SamplerState s2 : register(s2);
SamplerState s3 : register(s3);
Texture2D<float4> t1 : register(t1);
Texture2D<float4> t2 : register(t2);
Texture2D<float4> t3 : register(t3);

#endif
#if _C1FF7176 || _D3DFDC7B || _15722D20 || _65BB4CF4
// Curve of 0xC1FF7176 (shared with 0xD3DFDC7B), literal to the dump: seg = (c >= cb1[9].x); rows from cb1[5] (offset) and cb1[6] (seg slope).
float3 BatmanCurveC1FF(float3 c)
{
  float3 seg = step(cb1[9].xxx, c);
  float3 r2 = cb1[6].xxx * seg + cb1[5].xxx;
  float3 r3 = cb1[6].yyy * seg + cb1[5].yyy;
  float3 r4 = cb1[6].zzz * seg + cb1[5].zzz;
  float3 r1 = cb1[6].www * seg + cb1[5].www;
  r1 = c * r4 + r1;
  r1 = max(r1, 0.0001);
  float3 num = c * r2 + r3;
  return num / r1;
}
#endif
#if _C1FF7176 || _3A7D20B8 || _D3DFDC7B

// 0xC1FF7176 depth of field composite, mirrors the dump op by op (r0..r7 = the dump's registers). Returns the colour before the white clamp.
// 0x3A7D20B8 shares this front; it also returns the radial vignette scalar (before the cb1[16].w gain) in vig.
#if _3A7D20B8 || _D3DFDC7B
float3 BatmanDOFC1FF(float2 uv, out float vig)
#else
float3 BatmanDOFC1FF(float2 uv)
#endif
{
  float4 r0 = 0.0, r1 = 0.0, r2 = 0.0, r3 = 0.0, r4 = 0.0, r5 = 0.0, r6 = 0.0, r7 = 0.0;
  float fw = 0.0, fh = 0.0, fl = 0.0;

  // Scene (x cb0[6].z) and CoC (alpha of t0)
  r0.xyz = t3.Sample(s3, uv).xyz;
  r1.xyz = r0.xyz * cb0[6].z;
#if _3A7D20B8 || _D3DFDC7B
  // 0x3A7D20B8 / 0xD3DFDC7B radial vignette scalar, as in the dump (before the CoC sample)
  float2 vq = uv * 2.0 - 1.0;
  vig = exp2(log2(dot(vq, vq) * 0.5) * cb1[39].z);
  vig = min(vig, 1.0);
  vig = vig * cb1[39].y + cb1[39].x;
#endif
  r0.w = t0.Sample(s0, uv).w;

  // Block A: t2 (layer A), bicubic 4-tap
  t2.GetDimensions(0, fw, fh, fl);
  r2.xy = float2(fw, fh);
  r2.zw = 1.0 / r2.xy;
  r3.xy = uv * r2.xy - 0.5;
  r3.xy = floor(r3.xy);
  r3.zw = r3.xy + 0.5;
  r2.xy = uv * r2.xy - r3.zw;
  r3.zw = r2.xy * r2.xy;
  r4.xy = r2.xy * r3.zw;
  r4.zw = r2.xy * r3.zw + r2.xy;
  r4.zw = -r4.zw * 0.5 + r3.zw;
  r5.xy = r3.zw * 2.5;
  r4.xy = r4.xy * 1.5 - r5.xy;
  r4.xy = r4.xy + 1.0;
  r2.xy = r2.xy * r3.zw - r3.zw;
  r2.xy = r2.xy * 0.5;
  r3.zw = -r4.zw + 1.0;
  r3.zw = -r4.xy + r3.zw;
  r4.zw = r4.xy + r4.zw;
  r4.xy = r4.xy / r4.zw;
  r2.xy = r2.xy / r3.zw;
  r4.xy = r3.xy + r4.xy;
  r4.xy = r4.xy - 0.5;
  r2.xy = r2.xy + r3.xy;
  r2.xy = r2.xy + 1.5;
  r5.zw = r2.zw * r4.xy;
  r5.xy = r2.zw * r2.xy;
  r2.xyz = t2.Sample(s2, r5.zw).xyz;
  r2.xyz = r4.z * r2.xyz;
  r6.xyz = t2.Sample(s2, float2(r5.x, r5.w)).xyz;
  r6.xyz = r3.z * r6.xyz;
  r6.xyz = r4.w * r6.xyz;
  r2.xyz = r2.xyz * r4.w + r6.xyz;
  r4.xyw = t2.Sample(s2, r5.zy).xyz;
  r4.xyz = r4.z * r4.xyw;
  r2.xyz = r4.xyz * r3.w + r2.xyz;
  r4.xyz = t2.Sample(s2, r5.xy).xyz;
  r3.xyz = r3.z * r4.xyz;
  r2.xyz = r3.xyz * r3.w + r2.xyz;

  // Block B: t1 (layer B), bicubic 4-tap
  t1.GetDimensions(0, fw, fh, fl);
  r3.xy = float2(fw, fh);
  r3.zw = 1.0 / r3.xy;
  r4.xy = uv * r3.xy - 0.5;
  r4.xy = floor(r4.xy);
  r4.zw = r4.xy + 0.5;
  r3.xy = uv * r3.xy - r4.zw;
  r4.zw = r3.xy * r3.xy;
  r5.xy = r3.xy * r4.zw;
  r5.zw = r3.xy * r4.zw + r3.xy;
  r5.zw = -r5.zw * 0.5 + r4.zw;
  r6.xy = r4.zw * 2.5;
  r5.xy = r5.xy * 1.5 - r6.xy;
  r5.xy = r5.xy + 1.0;
  r3.xy = r3.xy * r4.zw - r4.zw;
  r3.xy = r3.xy * 0.5;
  r4.zw = -r5.zw + 1.0;
  r4.zw = -r5.xy + r4.zw;
  r5.zw = r5.xy + r5.zw;
  r5.xy = r5.xy / r5.zw;
  r3.xy = r3.xy / r4.zw;
  r5.xy = r4.xy + r5.xy;
  r5.xy = r5.xy - 0.5;
  r3.xy = r3.xy + r4.xy;
  r3.xy = r3.xy + 1.5;
  r6.zw = r3.zw * r5.xy;
  r6.xy = r3.zw * r3.xy;
  r3 = t1.Sample(s1, r6.zw);
  r3 = r5.z * r3;
  r7 = t1.Sample(s1, float2(r6.x, r6.w));
  r7 = r4.z * r7;
  r7 = r5.w * r7;
  r3 = r3 * r5.w + r7;
  r7 = t1.Sample(s1, float2(r6.z, r6.y));
  r5 = r5.z * r7;
  r3 = r5 * r4.w + r3;
  r5 = t1.Sample(s1, r6.xy);
  r5 = r4.z * r5;
  r3 = r5 * r4.w + r3;

  // CoC (signed, clamped to [-1, 1]) and the two blur weights
  r0.w = r0.w * 2.0 - 1.0;
  [branch] if (r0.w < 0.0)
  {
    r1.w = r0.w * cb1[14].x;
    r1.w = max(r1.w, -1.0);
    r1.w = min(r1.w, 1.0);
    r2.w = min(cb1[12].y, 0.05);
    r1.w = r1.w * r2.w;
    r1.w = r1.w * 20.0;
  }
  else
  {
    r2.w = min(cb1[12].x, 0.05);
    r0.w = r0.w * r2.w;
    r1.w = r0.w * 20.0;
  }
  r0.w = r1.w + r1.w;
  r0.w = max(r0.w, -1.0);
  r0.w = min(r0.w, 1.0);
  r1.w = saturate(r3.w * cb1[40].w);
  r2.w = min(cb1[12].x, 0.05);
  r1.w = r1.w * r2.w;
  r2.w = r1.w * 20.0;
  r4.x = max(r3.w, 0.001);
  r2.w = r2.w / r4.x;
  r3.xyz = r2.w * r3.xyz;
  r2.w = -cb1[12].x + 1.0;
  r4.x = max(r0.w, 0.0);
  r2.w = r2.w * r4.x;
  r4.xyz = r1.xyz * r3.w - r3.xyz;
  r3.xyz = r2.w * r4.xyz + r3.xyz;
  r0.xyz = -r0.xyz * cb0[6].z + r2.xyz;
  r0.xyz = abs(r0.w) * r0.xyz + r1.xyz;
  r0.w = -r1.w * 20.0 + 1.0;
  r0.xyz = r0.xyz * r0.w + r3.xyz;
  return r0.xyz;
}
#endif

#if _65BB4CF4
// 0x65BB4CF4 front without depth of field, as the dump: radial vignette scalar (before the cb1[16].w gain) in vig, scene = t0 x cb0[6].z.
float3 BatmanPlainFrontVig(float2 uv, out float vig)
{
  float2 vq = uv * 2.0 - 1.0;
  vig = exp2(log2(dot(vq, vq) * 0.5) * cb1[39].z);
  vig = min(vig, 1.0);
  vig = vig * cb1[39].y + cb1[39].x;
  return t0.Sample(s0, uv).xyz * cb0[6].z;
}
#endif

// Gradient view position: v3 for 0x0A252228 (its input layout differs), v1 for the grade hashes.
#if _0A252228
#define BATMAN_POS v3
#else
#define BATMAN_POS v1
#endif

#if TONEMAP_TYPE >= 1
// The HDR path also runs in SDR when SDR Tonemap is on (the final pass rolls its unclipped values off to SDR white).
bool BatmanUseHDRPath()
{
  return LumaSettings.DisplayMode == 1 || LumaSettings.GameSettings.SDRTonemap > 0.0;
}
#endif

void main(
  float2 v0 : TEXCOORD0,
#if _15722D20 || _65BB4CF4
  float4 v1 : SV_Position0,
#elif _3A7D20B8 || _D3DFDC7B
  float4 v1 : TEXCOORD1,
  float4 v2 : TEXCOORD2,
  float4 v3 : SV_Position0,
#elif _C1FF7176
  // 0xC1FF7176 reads only v0.xy
#elif _0A252228
  float2 v0zw : TEXCOORD3,
  float4 v1 : TEXCOORD1,
  float4 v2 : TEXCOORD2,
  float3 v3 : TEXCOORD7,
  float4 v4 : SV_Position0,
#elif _71E80209 || _1AF00D20 || _2A9397C5
  float4 v1 : TEXCOORD1,
  float4 v2 : TEXCOORD2,
  float4 v3 : SV_Position0,
#elif !BATMAN_NO_GRADE
  float2 v0zw : TEXCOORD3,
  float3 v1 : TEXCOORD7,
  float4 v2 : SV_Position0,
#else
  float4 v2 : SV_Position0,
#endif
  out float4 o0 : SV_Target0)
{
  float3 sdrColor;
  float3 color;

#if _65BB4CF4
  // No depth of field: plain scene, then the radial vignette and tint below (as 0xD3DFDC7B).
  float vig = 0.0;
  float3 r0 = BatmanPlainFrontVig(v0.xy, vig);
#elif _3A7D20B8 || _D3DFDC7B
  // Depth of field composite, then the radial vignette below (no curve).
  float vig = 0.0;
  float3 r0 = BatmanDOFC1FF(v0.xy, vig);
#elif _15722D20
  // No depth of field: plain scene (x cb0[6].z), then the curve below (no vignette).
  float3 r0 = t0.Sample(s0, v0.xy).xyz * cb0[6].z;
#elif _C1FF7176
  // Depth of field composite, then the curve below (no vignette).
  float3 r0 = BatmanDOFC1FF(v0.xy);
#elif _71E80209 || _1AF00D20 || _2A9397C5
  // Depth of field composite, then the same tonemap as 0x0855D3C9.
  float3 r0 = BatmanDOFComposite(v0.xy);
#elif BATMAN_NO_GRADE
  // No grade: the scene is the colour.
#if _B951C319
  float3 r0 = t0.Sample(s0, v0.xy).xyz * cb0[6].z; // Batman scene scale
#else
  float3 r0 = t0.Sample(s0, v0.xy).xyz;
#endif
#else
  // Gradient term from the view direction (cb0[10] - v1), normalised by its length.
  float3 d = cb0[10].xyz - BATMAN_POS;
  float g = -d.y * rsqrt(dot(d, d)) - GRADE_CB[1].w;
  float3 r0 = saturate(g / GRADE_CB[6].xyz);
  float3 r1 = GRADE_CB[0].xyz - GRADE_CB[1].xyz;
  r0 = r0 * r1 + GRADE_CB[1].xyz;

  // Second gradient term, a power curve on a per-channel exponent.
  float s = dot(v0zw, GRADE_CB[3].yw) + GRADE_CB[4].y;
  float3 pw = (s > 0.0) ? exp2(log2(s) * GRADE_CB[5].xyz) : float3(0.0, 0.0, 0.0);
  float3 r2 = GRADE_CB[1].xyz - GRADE_CB[0].xyz;
  r1 = pw * r2 + GRADE_CB[0].xyz;
  r0 = r0 - r1;
  r0 = GRADE_CB[2].x * r0 + r1;

  // Soft clamp of the gradient towards [0, 1] and a scale.
  float3 r1s = saturate(r0);
  r1s = r1s - r0;
  r0 = GRADE_CB[2].y * r1s + r0;
  r0 = r0 * GRADE_CB[2].z;

  // Scene colour and the menu grade (0x0A252228: the scene is the DOF composite).
#if _0A252228
  float3 scene = BatmanDOFComposite(v0.xy);
#else
  float3 scene = t0.Sample(s0, v0.xy).xyz;
#endif
  r0 = scene * r0 - scene;
  r0 = GRADE_CB[7].xyz * r0 + scene;
#endif

#if _70F2E90E
  // Luminance-driven tint and a vignette (Definitive menu grade only).
  sdrColor = BatmanVignette(r0, v0.xy, cb1[16], cb1[39]);
  color = sdrColor;
#elif _F3B2850E || _B951C319
  // Vignette only: no white clamp and no curve, so the HDR colour is the same as the SDR one.
  sdrColor = BatmanVignette(r0, v0.xy, TM_CB[16], TM_CB[39]);
  color = sdrColor;
#elif _3A7D20B8
  // 0x3A7D20B8: radial vignette on the DOF colour, no white clamp and no curve (same formula as BatmanVignette, gain cb1[16].w applied as in the dump).
  float lum3A = dot(r0, float3(0.3, 0.59, 0.11));
  float ve = vig * cb1[16].w;
  float3 tint3A = cb1[16].xyz * lum3A - r0;
  sdrColor = ve * tint3A + r0;
  color = sdrColor;
#if TONEMAP_TYPE >= 1
  if (BatmanUseHDRPath()) // HDR: hue-preserving max-channel shoulder after the vignette (identity below 1, slope 1 at 1)
  {
    float m3A = max(max(color.r, color.g), color.b);
    if (m3A > 1.0)
    {
      float m2 = 1.0 + (BATMAN_NOCURVE_SHOULDER_PEAK - 1.0) * (1.0 - exp(-(m3A - 1.0) / (BATMAN_NOCURVE_SHOULDER_PEAK - 1.0)));
      color = color * (m2 / m3A);
    }
  }
#endif
#elif _C1FF7176 || _D3DFDC7B || _15722D20 || _65BB4CF4
  // 0xC1FF7176 / 0x15722D20: white clamp, curve (literal to the dump). No vignette.
  // 0xD3DFDC7B / 0x65BB4CF4: the same clamp and curve, then the vanilla vignette tint on the post-curve colour (luma from the pre-clamp colour).
#if _D3DFDC7B || _65BB4CF4
  float lumD = dot(r0, float3(0.3, 0.59, 0.11)); // luma before the white clamp, as in the dump
#endif
  sdrColor = BatmanCurveC1FF(min(r0, cb1[37].www));
#if _D3DFDC7B || _65BB4CF4
  {
    float veD = vig * cb1[16].w;
    float3 tintD = cb1[16].xyz * lumD - sdrColor;
    sdrColor = veD * tintD + sdrColor;
  }
#endif
  color = sdrColor;
#if TONEMAP_TYPE >= 1
  if (BatmanUseHDRPath()) // HDR: same path as 0x0855D3C9 (no white clamp, UpgradeToneMap, hue restore)
  {
    float3 x = max(r0, 0.0);
    float3 neutral = BatmanCompressMaxChannel(x);
    float3 graded = BatmanGrade(neutral);
    float3 hdrGraded = UpgradeToneMap(x, neutral, graded, 1.0);
    float hs = saturate(LumaSettings.GameSettings.VanillaHueRestore);
    hdrGraded = RestoreHueAndChrominance(hdrGraded, graded, 0.75 * hs, hs);
    color = hdrGraded;
#if _D3DFDC7B || _65BB4CF4
    // 0xD3DFDC7B / 0x65BB4CF4 HDR: the vanilla vignette tint on the graded HDR colour, luma from the pre-clamp DOF colour. No shoulder.
    float veHD = vig * cb1[16].w;
    float3 tintHD = cb1[16].xyz * dot(x, float3(0.3, 0.59, 0.11)) - hdrGraded;
    color = veHD * tintHD + hdrGraded;
#endif
  }
#endif
#elif _B4511668 || _0855D3C9 || _71E80209 || _1AF00D20 || _2A9397C5 || _0A252228
  // Tonemap: white clamp, per-hash curve (gain/offset for 0x2A9397C5), vignette. Constants in TM_CB (cb1 or cb0).
  float3 clipW = BatmanClipW();
  sdrColor = BatmanVignette(BatmanGrade(min(r0, clipW)), v0.xy, TM_CB[16], TM_CB[39]);
  color = sdrColor;
#if TONEMAP_TYPE >= 1
  if (BatmanUseHDRPath()) // HDR: UpgradeToneMap structure, no white clamp, scaled to the grade's white
  {
#if _B4511668 || _0855D3C9
    // Seasons 1/2 keep their original HDR path (clip 1, no normalisation); A New Frontier hashes are normalised to their clip point
    float3 x = max(r0, 0.0);
    float3 neutral = BatmanCompressMaxChannel(x);
    float3 graded = BatmanGrade(neutral);
    float3 hdrGraded = UpgradeToneMap(x, neutral, graded, 1.0);
#else
    float3 x = max(r0, 0.0) / max(clipW, 0.0001);
    float3 neutral = BatmanCompressMaxChannel(x);
    float3 graded = BatmanGrade(neutral * clipW);
    float S = GetLuminance(BatmanGrade(clipW), CS_BT709);
    float3 hdrGraded = UpgradeToneMap(x * S, neutral * S, graded, 1.0);
#endif
    float hs = saturate(LumaSettings.GameSettings.VanillaHueRestore);
    hdrGraded = RestoreHueAndChrominance(hdrGraded, graded, 0.75 * hs, hs);
    color = BatmanVignette(hdrGraded, v0.xy, TM_CB[16], TM_CB[39]);
  }
#endif
#elif _588F0A7D
  // Season 2 menu tonemap: luminance Reinhard, no grade, no vignette.
  sdrColor = BatmanReinhard(r0);
  color = sdrColor;
#if TONEMAP_TYPE >= 1
  if (BatmanUseHDRPath()) // HDR: UpgradeToneMap structure, same as the tonemap hashes above
  {
    float3 hdr = max(r0, 0.0);
    float3 neutral = BatmanCompressMaxChannel(hdr);
    float3 neutralGraded = BatmanReinhard(neutral);
    float3 hdrGraded = UpgradeToneMap(hdr, neutral, neutralGraded, 1.0);
    float hs = saturate(LumaSettings.GameSettings.VanillaHueRestore);
    hdrGraded = RestoreHueAndChrominance(hdrGraded, neutralGraded, 0.75 * hs, hs);
    color = hdrGraded;
  }
#endif
#else
  // Season 1 menu grade (and no vignette).
  sdrColor = r0;
  color = r0;
#endif

  // Vanilla alpha, from the vanilla colour.
  float alpha = sqrt(dot(sdrColor, float3(0.3, 0.59, 0.11)));

#if TONEMAP_TYPE >= 1 && !(_B4511668 || _0855D3C9 || _588F0A7D || _71E80209 || _1AF00D20 || _2A9397C5 || _0A252228 || _C1FF7176 || _3A7D20B8 || _D3DFDC7B || _15722D20 || _65BB4CF4)
  if (BatmanUseHDRPath()) // HDR (the tonemap hashes above restore hue in their own HDR path)
  {
    float3 hdrLin = color;
    float3 sdrLin = saturate(sdrColor);
    float hs = saturate(LumaSettings.GameSettings.VanillaHueRestore);
    hdrLin = RestoreHueAndChrominance(hdrLin, sdrLin, 0.75 * hs, hs);
    color = hdrLin;
    // No saturate on the HDR output.
  }
#endif

  o0.xyz = color;
  o0.w = alpha;
}

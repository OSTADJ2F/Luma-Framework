// Batman The Telltale Series - tonemap pass, eleven hashes. Luma compiles this file once per hash in the file name with _<HASH> defined.
//   0xB951C319 = scene x cb0[6].z, vignette from cb1[16] / cb1[39] (cb1 holds the constants, cb0 is only the scene scale). No grade, no curve, no depth of field.
//   0xC1FF7176 = depth of field (t1/t2 blur layers, t3 scene, t0 CoC in alpha, all cb1 constants) + per-channel curve on cb1, no vignette.
//   0x3A7D20B8 = 0xC1FF7176's depth of field + radial vignette (cb1[39] / cb1[16]), no curve.
//   0xD3DFDC7B = 0xC1FF7176's depth of field, white clamp and curve, then 0x3A7D20B8's vignette tint on the post-curve colour.
//   0x15722D20 = 0xC1FF7176 without depth of field (scene = t0 x cb0[6].z): same curve and HDR path, no vignette.
//   0x65BB4CF4 = 0xD3DFDC7B without depth of field (scene = t0 x cb0[6].z): same vignette tint after the curve, same HDR path.
//   0xEF19C504 = 0xD3DFDC7B's depth of field, white clamp, curve and vignette tint, then a levels step: saturate(x * cb1[10].x + cb1[10].y), then ^cb1[10].z.
//   0xA03192E6 = depth of field + luminance vignette tint (cb1[16] / cb1[39]), then a radial blend towards t4 (scene x cb0[6].z, weight from cb1[18]). No clamp, no curve.
//   0xBA49B154 = depth of field only: no tint, no clamp, no curve.
//   0x15546B31 = no depth of field (scene = t0 x cb0[6].z): per-channel white clamp (cb1[37].xyz), a two-segment curve (knee cb1[27].xyz, rows cb1[19..26]), then the vignette tint and a radial blend towards t1 (weight cb1[18]).
//   0x9A269B2B = 0xA03192E6's depth of field, then the same clamp, curve (rows cb1[19..26]), vignette tint and radial blend, towards t4.
// The chain is linear space. TONEMAP_TYPE == 0 is the exact vanilla dump for every hash.
// TONEMAP_TYPE >= 1:
//   No HDR path limits highlights: the display composition rolls them off to the display peak.
//   sdrColor = the vanilla result. It drives alpha and the SDR output.
//   0xC1FF7176 / 0xD3DFDC7B / 0x15722D20 / 0x65BB4CF4 / 0xEF19C504 in HDR: x = max(r0,0), neutral = BatmanCompressMaxChannel(x), graded = curve(neutral), UpgradeToneMap, hue restored toward graded. 0xD3DFDC7B / 0x65BB4CF4 / 0xEF19C504 then apply the vignette tint.
//   0xEF19C504 in HDR: the levels step without the upper clamp, y = max(x * cb1[10].x + cb1[10].y, 0), then pow(y, cb1[10].z).
//   0x3A7D20B8 / 0xA03192E6 / 0xBA49B154 have no curve, so in HDR they output the unclamped vanilla colour.
//   0x15546B31 / 0x9A269B2B in HDR: x = max(pre-clamp colour, 0), neutral = BatmanCompressMaxChannel(x), graded = the curve of neutral without the white clamp, UpgradeToneMap, hue restore toward graded; then the vignette tint (luma of the HDR colour) and the radial blend on that HDR colour. No shoulder.
//   0xB951C319 in HDR: no HDR path, the output is the SDR vignette result.
//   Alpha is sqrt(luma) of sdrColor.

#include "Includes/Common.hlsl"
#include "../Includes/ColorGradingLUT.hlsl"
#include "../Includes/Tonemap.hlsl"


cbuffer cb0 : register(b0)
{
  float4 cb0[7]; // Batman: only the scene scale cb0[6].z is read
}

// cb1 holds all constants of the nine hashes (vignette cb1[16] / cb1[39], curve cb1[5] / [6] / [9], white clamp cb1[37].w, levels cb1[10], radial blend cb1[18]).
#if _B951C319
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
#elif _15546B31
cbuffer cb1 : register(b1)
{
  float4 cb1[40];
}
#elif _C1FF7176 || _3A7D20B8 || _D3DFDC7B || _EF19C504 || _A03192E6 || _BA49B154 || _9A269B2B
cbuffer cb1 : register(b1)
{
  float4 cb1[41];
}
#else
#error "Tonemap_0xB951C319_0xC1FF7176_0x3A7D20B8_0xD3DFDC7B_0x15722D20_0x65BB4CF4_0xEF19C504_0xA03192E6_0xBA49B154_0x15546B31_0x9A269B2B: define one of _B951C319, _C1FF7176, _3A7D20B8, _D3DFDC7B, _15722D20, _65BB4CF4, _EF19C504, _A03192E6, _BA49B154, _15546B31 or _9A269B2B"
#endif

#define TM_CB cb1

SamplerState s0 : register(s0);
Texture2D<float4> t0 : register(t0);

// Per-channel two-segment rational curve. lo / up rows: 0 = numerator slope, 1 = numerator offset, 2 = denominator slope, 3 = denominator offset.
// Above the knee, seg = 1 and the up row is added to the lo row.
float3 BatmanCurve3(float3 c, float3 knee, float4x3 lo, float4x3 up)
{
  float3 seg = step(knee, c);
  float3 num = c * (up[0] * seg + lo[0]) + (up[1] * seg + lo[1]);
  float3 den = max(c * (up[2] * seg + lo[2]) + (up[3] * seg + lo[3]), 0.0001);
  return num / den;
}

#if _C1FF7176 || _D3DFDC7B || _15722D20 || _65BB4CF4 || _EF19C504
// Scalar rows from a cb vector (the vanilla tonemap constants [5] / [6] broadcast to all channels).
float4x3 BatmanBroadcastRows(float4 k)
{
  return float4x3(k.xxx, k.yyy, k.zzz, k.www);
}

// Grade of the curve hashes without the white clamp: per-channel curve (knee cb1[9].x, rows cb1[5] / cb1[6]).
float3 BatmanGrade(float3 c)
{
  return BatmanCurve3(c, TM_CB[9].xxx, BatmanBroadcastRows(TM_CB[5]), BatmanBroadcastRows(TM_CB[6]));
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

#if _C1FF7176 || _3A7D20B8 || _D3DFDC7B || _EF19C504 || _A03192E6 || _BA49B154 || _9A269B2B
// 0xC1FF7176 / 0x3A7D20B8 / 0xD3DFDC7B / 0xEF19C504 / 0xA03192E6 / 0xBA49B154 / 0x9A269B2B: t1 / t2 = blur layers (B / A), t3 = scene (s3), t0 = CoC in alpha (s0). cb0 only supplies the scene scale.
SamplerState s1 : register(s1);
SamplerState s2 : register(s2);
SamplerState s3 : register(s3);
Texture2D<float4> t1 : register(t1);
Texture2D<float4> t2 : register(t2);
Texture2D<float4> t3 : register(t3);

#endif
#if _A03192E6 || _9A269B2B
// 0xA03192E6 / 0x9A269B2B radial blend target (s4 / t4), sampled at the pixel uv and multiplied by the scene scale.
SamplerState s4 : register(s4);
Texture2D<float4> t4 : register(t4);
#endif
#if _15546B31
// 0x15546B31 radial blend target (s1 / t1, plain texture), sampled at the pixel uv and multiplied by the scene scale.
SamplerState s1 : register(s1);
Texture2D<float4> t1 : register(t1);
#endif
#if _15546B31 || _9A269B2B
// 0x15546B31 / 0x9A269B2B curve: per-channel two-segment rational curve, knee cb1[27].xyz, lo rows cb1[19..22], up rows cb1[23..26]. Literal to the 0x15546B31 dump op order (SDR and HDR).
float3 BatmanCurveRows(float3 c)
{
  float3 seg = step(cb1[27].xyz, c);
  float3 den = cb1[25].xyz * seg + cb1[21].xyz;
  float3 denOff = cb1[26].xyz * seg + cb1[22].xyz;
  den = c * den + denOff;
  den = max(den, 0.0001);
  float3 num = cb1[23].xyz * seg + cb1[19].xyz;
  float3 numOff = cb1[24].xyz * seg + cb1[20].xyz;
  num = c * num + numOff;
  return num / den;
}

// HDR tint and radial blend of 0x15546B31 / 0x9A269B2B: the vanilla vignette tint (luma of the HDR colour) and the radial blend towards target, on the HDR colour.
float3 BatmanTintBlendHDR(float3 hdr, float2 uv, float3 target)
{
  float2 q = uv * 2.0 - 1.0;
  float vigH = exp2(log2(dot(q, q) * 0.5) * cb1[39].z);
  vigH = min(vigH, 1.0);
  vigH = vigH * cb1[39].y + cb1[39].x;
  float3 tintH = cb1[16].xyz * dot(hdr, float3(0.3, 0.59, 0.11)) - hdr;
  float3 tintedH = vigH * cb1[16].w * tintH + hdr;
  float blendH = saturate((sqrt(dot(q, q)) - cb1[18].x) * cb1[18].y) * cb1[18].z;
  return blendH * (target - tintedH) + tintedH;
}
#endif
#if _C1FF7176 || _D3DFDC7B || _15722D20 || _65BB4CF4 || _EF19C504
// Curve of 0xC1FF7176 (shared with 0xD3DFDC7B and 0xEF19C504), literal to the dump: seg = (c >= cb1[9].x); rows from cb1[5] (offset) and cb1[6] (seg slope).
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
#if _C1FF7176 || _3A7D20B8 || _D3DFDC7B || _EF19C504 || _A03192E6 || _BA49B154 || _9A269B2B

// 0xC1FF7176 depth of field composite, mirrors the dump op by op (r0..r7 = the dump's registers). Returns the colour before the white clamp.
// 0x3A7D20B8 / 0xD3DFDC7B / 0xEF19C504 / 0xA03192E6 share this front; they also return the radial vignette scalar (before the cb1[16].w gain) in vig.
#if _3A7D20B8 || _D3DFDC7B || _EF19C504 || _A03192E6 || _9A269B2B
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
#if _3A7D20B8 || _D3DFDC7B || _EF19C504 || _A03192E6 || _9A269B2B
  // 0x3A7D20B8 / 0xD3DFDC7B / 0xEF19C504 / 0xA03192E6 / 0x9A269B2B radial vignette scalar, as in the dump (before the CoC sample)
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

#if TONEMAP_TYPE >= 1
// The HDR path also runs in SDR when SDR Tonemap is on (the final pass rolls its unclipped values off to SDR white).
bool BatmanUseHDRPath()
{
  return LumaSettings.DisplayMode == 1 || LumaSettings.GameSettings.SDRTonemap > 0.0;
}
#endif

void main(
  float2 v0 : TEXCOORD0,
#if _15722D20 || _65BB4CF4 || _15546B31
  float4 v1 : SV_Position0,
#elif _3A7D20B8 || _D3DFDC7B || _EF19C504 || _A03192E6 || _BA49B154 || _9A269B2B
  float4 v1 : TEXCOORD1,
  float4 v2 : TEXCOORD2,
  float4 v3 : SV_Position0,
#elif _C1FF7176
  // 0xC1FF7176 reads only v0.xy
#elif _B951C319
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
#elif _3A7D20B8 || _D3DFDC7B || _EF19C504 || _A03192E6 || _9A269B2B
  // Depth of field composite (with the radial vignette scalar); the tint / curve / levels below depend on the hash.
  float vig = 0.0;
  float3 r0 = BatmanDOFC1FF(v0.xy, vig);
#elif _15722D20 || _15546B31
  // No depth of field: plain scene (x cb0[6].z), then the curve below (no vignette). 0x15546B31: the tail below (curve, tint, blend).
  float3 r0 = t0.Sample(s0, v0.xy).xyz * cb0[6].z;
#elif _C1FF7176 || _BA49B154
  // 0xC1FF7176: depth of field composite, then the curve below (no vignette). 0xBA49B154: depth of field composite only.
  float3 r0 = BatmanDOFC1FF(v0.xy);
#else
  // 0xB951C319: no grade, no depth of field: the scene is the colour (scene x cb0[6].z, Batman scene scale).
  float3 r0 = t0.Sample(s0, v0.xy).xyz * cb0[6].z;
#endif

#if _B951C319
  // Vignette only: no white clamp and no curve, so the HDR colour is the same as the SDR one.
  sdrColor = BatmanVignette(r0, v0.xy, TM_CB[16], TM_CB[39]);
  color = sdrColor;
#elif _A03192E6
  // 0xA03192E6: vignette tint on the DOF colour (gain cb1[16].w, as the dump), then the radial blend towards t4 * scene scale; no white clamp and no curve.
  float lumA = dot(r0, float3(0.3, 0.59, 0.11));
  float veA = vig * cb1[16].w;
  float3 tintA = cb1[16].xyz * lumA - r0;
  float3 tintedA = veA * tintA + r0;
  float2 qA = v0.xy * 2.0 - 1.0;
  float blendA = saturate((sqrt(dot(qA, qA)) - cb1[18].x) * cb1[18].y) * cb1[18].z;
  float3 targetA = t4.Sample(s4, v0.xy).xyz * cb0[6].z;
  sdrColor = blendA * (targetA - tintedA) + tintedA;
  color = sdrColor;
#elif _BA49B154
  // 0xBA49B154: depth of field only (no tint, no white clamp, no curve).
  sdrColor = r0;
  color = sdrColor;
#elif _3A7D20B8
  // 0x3A7D20B8: radial vignette on the DOF colour, no white clamp and no curve (same formula as BatmanVignette, gain cb1[16].w applied as in the dump).
  float lum3A = dot(r0, float3(0.3, 0.59, 0.11));
  float ve = vig * cb1[16].w;
  float3 tint3A = cb1[16].xyz * lum3A - r0;
  sdrColor = ve * tint3A + r0;
  color = sdrColor;
#elif _15546B31
  // 0x15546B31: white clamp (per channel), curve (BatmanCurveRows), vignette tint on the curved colour (luma from the curved colour), radial blend towards t1 * scene scale.
  float3 curvedA = BatmanCurveRows(min(r0, cb1[37].xyz));
  float lumA = dot(curvedA, float3(0.3, 0.59, 0.11));
  float3 tintA = cb1[16].xyz * lumA - curvedA;
  float2 qA = v0.xy * 2.0 - 1.0;
  float dqA = dot(qA, qA);
  float halfDqA = dqA * 0.5;
  float blendA = saturate((sqrt(dqA) - cb1[18].x) * cb1[18].y) * cb1[18].z;
  float vigA = exp2(log2(halfDqA) * cb1[39].z);
  vigA = min(vigA, 1.0);
  vigA = vigA * cb1[39].y + cb1[39].x;
  float veA = vigA * cb1[16].w;
  float3 tintedA = veA * tintA + curvedA;
  float3 targetA = t1.Sample(s1, v0.xy).xyz * cb0[6].z;
  sdrColor = blendA * (targetA - tintedA) + tintedA;
  color = sdrColor;
#if TONEMAP_TYPE >= 1
  if (BatmanUseHDRPath()) // HDR: graded curve of the unclamped colour (no white clamp), UpgradeToneMap, hue restore, then the tint and blend on the HDR colour
  {
    float3 xA = max(r0, 0.0);
    float3 neutralA = BatmanCompressMaxChannel(xA);
    float3 gradedA = BatmanCurveRows(neutralA);
    float3 hdrA = UpgradeToneMap(xA, neutralA, gradedA, 1.0);
    float hsA = saturate(LumaSettings.GameSettings.VanillaHueRestore);
    hdrA = RestoreHueAndChrominance(hdrA, gradedA, 0.75 * hsA, hsA);
    color = BatmanTintBlendHDR(hdrA, v0.xy,t1.Sample(s1, v0.xy).xyz * cb0[6].z);
  }
#endif
#elif _9A269B2B
  // 0x9A269B2B: depth of field (above), white clamp (per channel), curve (literal to the dump op order), vignette tint on the curved colour (vig from the front), radial blend towards t4 * scene scale.
  float3 clampedB = min(r0, cb1[37].xyz);
  float3 segB = step(cb1[27].xyz, clampedB);
  float3 numSlopeB = cb1[23].xyz * segB + cb1[19].xyz;
  float3 numOffB = cb1[24].xyz * segB + cb1[20].xyz;
  float3 denSlopeB = cb1[25].xyz * segB + cb1[21].xyz;
  float3 denOffB = cb1[26].xyz * segB + cb1[22].xyz;
  float3 denB = clampedB * denSlopeB + denOffB;
  denB = max(denB, 0.0001);
  float3 curvedB = clampedB * numSlopeB + numOffB;
  curvedB = curvedB / denB;
  float lumB = dot(curvedB, float3(0.3, 0.59, 0.11));
  float veB = vig * cb1[16].w;
  float3 tintB = cb1[16].xyz * lumB - curvedB;
  float3 tintedB = veB * tintB + curvedB;
  float2 qB = v0.xy * 2.0 - 1.0;
  float blendB = saturate((sqrt(dot(qB, qB)) - cb1[18].x) * cb1[18].y) * cb1[18].z;
  float3 targetB = t4.Sample(s4, v0.xy).xyz * cb0[6].z;
  sdrColor = blendB * (targetB - tintedB) + tintedB;
  color = sdrColor;
#if TONEMAP_TYPE >= 1
  if (BatmanUseHDRPath()) // HDR: same graded path as 0x15546B31 (no white clamp), then the tint and blend on the HDR colour
  {
    float3 xB = max(r0, 0.0);
    float3 neutralB = BatmanCompressMaxChannel(xB);
    float3 gradedB = BatmanCurveRows(neutralB);
    float3 hdrB = UpgradeToneMap(xB, neutralB, gradedB, 1.0);
    float hsB = saturate(LumaSettings.GameSettings.VanillaHueRestore);
    hdrB = RestoreHueAndChrominance(hdrB, gradedB, 0.75 * hsB, hsB);
    color = BatmanTintBlendHDR(hdrB, v0.xy,t4.Sample(s4, v0.xy).xyz * cb0[6].z);
  }
#endif
#elif _C1FF7176 || _D3DFDC7B || _15722D20 || _65BB4CF4 || _EF19C504
  // 0xC1FF7176 / 0x15722D20: white clamp, curve (literal to the dump). No vignette.
  // 0xD3DFDC7B / 0x65BB4CF4 / 0xEF19C504: the same clamp and curve, then the vanilla vignette tint on the post-curve colour (luma from the pre-clamp colour).
  // 0xEF19C504 then applies the levels step.
#if _D3DFDC7B || _65BB4CF4 || _EF19C504
  float lumD = dot(r0, float3(0.3, 0.59, 0.11)); // luma before the white clamp, as in the dump
#endif
  sdrColor = BatmanCurveC1FF(min(r0, cb1[37].www));
#if _D3DFDC7B || _65BB4CF4 || _EF19C504
  {
    float veD = vig * cb1[16].w;
    float3 tintD = cb1[16].xyz * lumD - sdrColor;
    sdrColor = veD * tintD + sdrColor;
  }
#endif
#if _EF19C504
  // 0xEF19C504 levels: saturate(x * cb1[10].x + cb1[10].y), then ^cb1[10].z. DXBC log / exp are base 2, so written as exp2(log2 * z).
  sdrColor = exp2(log2(saturate(sdrColor * cb1[10].x + cb1[10].y)) * cb1[10].z);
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
#if _D3DFDC7B || _65BB4CF4 || _EF19C504
    // 0xD3DFDC7B / 0x65BB4CF4 / 0xEF19C504 HDR: the vanilla vignette tint on the graded HDR colour, luma from the pre-clamp DOF colour. No shoulder.
    float veHD = vig * cb1[16].w;
    float3 tintHD = cb1[16].xyz * dot(x, float3(0.3, 0.59, 0.11)) - hdrGraded;
    color = veHD * tintHD + hdrGraded;
#endif
#if _EF19C504
    // 0xEF19C504 HDR levels: as the SDR levels but without the upper clamp (y >= 0 here, so a plain pow is safe).
    float3 yEF = max(color * cb1[10].x + cb1[10].y, 0.0);
    color = pow(yEF, cb1[10].z);
#endif
  }
#endif
#else
#error "Tonemap_0xB951C319_0xC1FF7176_0x3A7D20B8_0xD3DFDC7B_0x15722D20_0x65BB4CF4_0xEF19C504_0xA03192E6_0xBA49B154_0x15546B31_0x9A269B2B: define one of the eleven hashes"
#endif

  // Vanilla alpha, from the vanilla colour.
  float alpha = sqrt(dot(sdrColor, float3(0.3, 0.59, 0.11)));

  o0.xyz = color;
  o0.w = alpha;
}

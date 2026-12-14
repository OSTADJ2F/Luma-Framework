// XeGTAO ambient occlusion for Batman: The Telltale Series (full resolution).
// Built on the shared "../Includes/XeGTAO.hlsl" (Intel XeGTAO, MIT). That header defines the entry points:
//   prefilter_depths16x16_cs  [numthreads(8,8,1)]  dispatch ((W + 15) / 16, (H + 15) / 16, 1)   (2x2 px per thread)
//   main_pass_cs              [numthreads(8,8,1)]  dispatch ((W +  7) /  8, (H +  7) /  8, 1)
//   denoise_pass_cs           [numthreads(8,8,1)]  dispatch ((W / 2 +  7) / 8, (H + 7) / 8, 1)  (2 px per thread)
//   Denoise is compiled twice when BATMAN_XEGTAO_DENOISE_PASSES is 2: first with XE_GTAO_FINAL_APPLY 0 (intermediate
//   unorm float2 visibility + edges), then with XE_GTAO_FINAL_APPLY 1 (final game AO layout). With 1 pass, only the
//   FINAL_APPLY 1 variant runs right after main_pass_cs.
//
// Resource slots (all entry points use the shared names):
//   t0  tex0   : prefilter = raw device depth (Texture2D<float>, R32_FLOAT_X8X24 view)
//                main       = linear view depth mip pyramid (R32_FLOAT, mip0 at full res)
//                denoise    = working visibility (.x) + packed edges (.y) (unorm float2)
//   s0  smp    : point clamp
//   u0  out_working_depth_mip0 / ao_term_and_edges / final_output (per entry point, see shared include)
//   u1..u4     prefilter mips 1..4 (R32_FLOAT)
//
// Constant buffer: "BatmanXeGTAO" at b10 (b11, b12, b13 are reserved by Luma for UI data, data and settings).
//   ViewportSize       uint2   full resolution of the AO output (e.g. 2560x1440)
//   ViewportPixelSize  float2  1 / ViewportSize
//   DepthA             float   view depth (m) = DepthA / (device depth + DepthB), ~0.060006 (reversed Z, near 0.06)
//   DepthB             float   ~1.0002e-4
//   CameraTanHalfFOV   float2  (tanX, tanY) reference only, the shader uses NDCToView* below
//   NDCToViewMul       float2  (2 tanX, -2 tanY): view xy = (NDCToViewMul * uv + NDCToViewAdd) * viewZ, uv in [0,1]
//   NDCToViewAdd       float2  (-tanX, +tanY)
//   AOStrength         float   scales the occlusion written to the final AO (default 1)
//   FinalValuePowerRT  float   exponent on the raw visibility before denoise (default 1)
//   RadiusOverrideRT   float   world radius override in metres, 0 = EFFECT_RADIUS * RADIUS_MULTIPLIER (default 0)
//   DebugViewRT        float   DEVELOPMENT builds only, 0 = off (1 depth, 2 normals, 3 AO x8, 4 edges)
//   FrameIndex         uint    frame counter for the temporal noise (NoiseIndexRT), so DLSS can accumulate
//
// Game AO layout (decoded from PS 0x599DE4AE, fed by PS 0xAEC16EDD, both 1D bilateral blurs over the same layout):
//   Blur input: .x, .y = packed depth key (key = x + y / 255), .w = visibility (1 = unoccluded).
//   Output:     .x, .y = key passed through from the center texel, .z = 1, .w = 1 - blurred visibility (occlusion).
//   Lit PS 0x5F08EE1D reads only .w (four manually filtered taps) and uses visibility = 1 - .w.
//   So the final game AO texture is (key.x, key.y, 1, occlusion) and this pass writes the same layout at full res:
//   .w = saturate((1 - visibility) * AOStrength), .z = 1, .x = .y = 0.
//   Deviation: the shared denoise can only write one value per pixel, so the .xy depth key is written as 0. Only
//   the game's own blur passes read the key, and those are replaced. Lit PS 0x5F08EE1D does not read .xy.
//   Note: the game's cb0[8].z * cb0[13].w factor is a bilateral depth-difference scale, not an AO strength, so it is
//   not used here. AOStrength is the separate occlusion multiplier.
//   Note: the lit PS maps screen position to AO texel with cb0[10] * cb0[11]. That mapping must match full-res output
//   when wiring (the game AO is 1280x720 today).

#ifndef LUMA_BATMAN_XEGTAO_HLSL
#define LUMA_BATMAN_XEGTAO_HLSL

// Quality: 0 Low (4 slices), 1 Medium (7), 2 High (10, default), 3 Very High (13). Slice and step counts follow the shared table.
#ifndef XE_GTAO_QUALITY
#define XE_GTAO_QUALITY 2
#endif
#if XE_GTAO_QUALITY < 0 || XE_GTAO_QUALITY > 3
#error "XE_GTAO_QUALITY must be 0..3 for Batman"
#endif

// Denoise passes: 2 (default, blur beta / 5 then blur beta) or 1 (single final blur).
#ifndef BATMAN_XEGTAO_DENOISE_PASSES
#define BATMAN_XEGTAO_DENOISE_PASSES 2
#endif
#if BATMAN_XEGTAO_DENOISE_PASSES != 1 && BATMAN_XEGTAO_DENOISE_PASSES != 2
#error "BATMAN_XEGTAO_DENOISE_PASSES must be 1 or 2"
#endif

#define XE_GTAO_GENERATE_NORMALS 1   // normals from depth, Batman has no normal buffer for AO

// Final output is RGBA16F with the game layout (see the comment block above).
#define XE_GTAO_FINAL_OUTPUT_TYPE float4
#define XE_GTAO_FINAL_VALUE(v) (v)   // v = final visibility (1 = unoccluded), already saturated by the shared code

cbuffer BatmanXeGTAO : register(b10)
{
   uint2  ViewportSize;
   float2 ViewportPixelSize;
   float  DepthA;
   float  DepthB;
   float2 CameraTanHalfFOV;
   float2 NDCToViewMul;
   float2 NDCToViewAdd;
   float  AOStrength;
   float  FinalValuePowerRT;
   float  RadiusOverrideRT;
   float  DebugViewRT;
   uint   FrameIndex;
}

// Shared header inputs
#define VIEWPORT_PIXEL_SIZE  ViewportPixelSize
#define NDC_TO_VIEW_MUL      NDCToViewMul
#define NDC_TO_VIEW_ADD      NDCToViewAdd
#define NoiseIndexRT         FrameIndex

// Raw device depth (reversed Z, [0,1]) -> positive linear view depth in metres
float XeGTAO_ScreenSpaceToViewSpaceDepth(const float screenDepth)
{
   return DepthA * rcp(max(screenDepth + DepthB, 1e-12));
}

// Encode the game AO layout from the final visibility. The key (.x, .y) is 0, see the deviation note above.
float4 Batman_XeGTAO_EncodeFinal(float visibility)
{
   const float occlusion = saturate((1.0 - saturate(visibility)) * AOStrength);
   return float4(0.0, 0.0, 1.0, occlusion);
}
#define XE_GTAO_ENCODE_FINAL(v) Batman_XeGTAO_EncodeFinal(v)

#include "../Includes/XeGTAO.hlsl"

#endif // LUMA_BATMAN_XEGTAO_HLSL

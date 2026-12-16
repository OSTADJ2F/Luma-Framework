// Batman The Telltale Series - game AO reinterleave 0x1AD1137A: a plain copy of t0 at the texcoord.
// Faithful translation of the dump (verified with RENDER_SCALE_PATCH 0).
// It is also the depth of field's downsample AFTER the upscaler (full size, always vanilla): only its draws before the upscaler get a scale
// (LumaData.GameData.RenderUVScale / RenderUVMax are (1,1) otherwise, see "main.cpp"). With the scale, the copy reads the sub-rect of t0 that the AO chain wrote.

#include "Includes/Common.hlsl"
#include "Includes/RenderScaleAO.hlsl"

SamplerState s0 : register(s0);
Texture2D<float4> t0 : register(t0);

void main(
  float2 v0 : TEXCOORD0,
  float4 v1 : SV_Position0,
  out float4 o0 : SV_Target0)
{
  o0.xyzw = t0.Sample(s0, RS_UV(v0.xy)).xyzw;
}

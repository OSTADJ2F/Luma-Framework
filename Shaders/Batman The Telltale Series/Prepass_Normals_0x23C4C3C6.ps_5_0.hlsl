// Batman The Telltale Series - depth + normals prepass (scene geometry, depth EQUAL later) 0x23C4C3C6.
// Faithful translation of the dump (verified with RENDER_SCALE_PATCH 0). Writes its texcoord and the screen position's offset from the view ray (NDC from SV_Position and 1 / viewport).
// Render scale (RENDER_SCALE_PATCH 1): it draws in the top left, SV_Position * (1 / full viewport) only spans the sub-rect, so the NDC is divided by the scale to span the whole screen
// (the same picture as the vanilla one at the render size). No texture reads.

#include "Includes/Common.hlsl"
#include "Includes/RenderScaleAO.hlsl"

cbuffer cb0 : register(b0)
{
  float4 cb0[11];
}

void main(
  float2 v0 : TEXCOORD7,
  float3 v1 : TEXCOORD9,
  float4 v2 : SV_Position0,
  out float4 o0 : SV_Target0)
{
  float4 r0;
  r0.xy = RS_UNSC2(v2.xy * cb0[10].xy);
  r0.xy = r0.xy * float2(2.0, -2.0) + float2(-1.0, 1.0);
  r0.zw = v1.xy / v1.zz;
  r0.xy = -r0.zw + r0.xy;
  o0.zw = r0.xy * 0.25 + 0.5;
  o0.xy = v0.xy;
}

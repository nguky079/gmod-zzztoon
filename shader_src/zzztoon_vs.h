#include "common_vs_fxc.h"

#define METRES_PER_UNIT 0.0254
#ifndef ZT_OUTLINE_SCALE
#define ZT_OUTLINE_SCALE 0.6   // 1.0 = the game's own width
#endif

struct VS_INPUT
{
	float4 vPos      : POSITION;
	float4 vTexCoord : TEXCOORD0;
#ifdef ZT_FLEX
	float4 vNormal      : NORMAL0;
	float4 vBoneWeights : BLENDWEIGHT;
	float4 vBoneIndices : BLENDINDICES;
	float3 vPosFlex     : POSITION1;
	float3 vNormalFlex  : NORMAL1;
#else
	float3 vNormal   : NORMAL0;
#endif
};

struct VS_OUTPUT
{
	float4 proj     : POSITION;
	float2 uv       : TEXCOORD0;
	float3 pos      : TEXCOORD1;
	float3 normal   : TEXCOORD2;
	float3 camRight : TEXCOORD3;
	float3 camUp    : TEXCOORD4;
};

#ifdef ZT_FLEX
// Face flexes don't work with $softwareskin, so faces are drawn without it. The engine then leaves the flex offsets, the
// bones and unpacking the vertices to us. Packed values are far outside the unpacked range, so they can be told apart.
void FlexAndSkin(VS_INPUT v, out float3 pos, out float3 normal)
{
	float3 n = v.vNormal.xyz;
	float4 size = abs(v.vNormal);
	if (max(max(size.x, size.y), size.z) > 1.5)
		_DecompressUByte4Normal(v.vNormal, n);

	float4 p = float4(v.vPos.xyz, 1);
	ApplyMorph(v.vPosFlex, v.vNormalFlex, p.xyz, n);

	float2 w = v.vBoneWeights.xy;
	if (max(w.x, w.y) > 1.5 || min(w.x, w.y) < -0.5)
		w = (w + 1.0) / 32768.0;
	int3 b = D3DCOLORtoUBYTE4(v.vBoneIndices).xyz;
	float4x3 m = cModel[b.x] * w.x + cModel[b.y] * w.y + cModel[b.z] * (1.0 - w.x - w.y);
	pos = mul(p, m);
	normal = mul(n, (float3x3)m);
}
#endif

VS_OUTPUT main(VS_INPUT v)
{
	float3 pos, normal;
#ifdef ZT_FLEX
	FlexAndSkin(v, pos, normal);
#else
	SkinPositionAndNormal(0, v.vPos, v.vNormal, 0, 0, pos, normal);
#endif
	normal = normalize(normal);

	// Clip x, y and w are dot products with the camera's right, up and forward axes
	float3 right = float3(cViewProj[0][0], cViewProj[1][0], cViewProj[2][0]);
	float3 up    = float3(cViewProj[0][1], cViewProj[1][1], cViewProj[2][1]);

#ifdef ZT_HULL
	// "ZZZ Outline Hull": push along the screen-plane normal by a width that follows distance and FOV
	float3 fwd = float3(cViewProj[0][3], cViewProj[1][3], cViewProj[2][3]);
	float depth = mul(float4(pos, 1), cViewProj).w * METRES_PER_UNIT;
	float d = max(depth, 0.0) / max(length(up), 0.0001);
	float s = saturate(d * 10.0);
	float w = saturate(d - 0.1) * (0.005 - 0.00105 * s) + 0.00105 * s;
	w = lerp(w, 0.0035, saturate(d * 0.5 - 1.05));
	float3 dir = normal - fwd * dot(normal, fwd);
	dir /= max(length(dir), 0.0001);
	pos += dir * (w * ZT_OUTLINE_SCALE / METRES_PER_UNIT);
#endif

	VS_OUTPUT o = (VS_OUTPUT)0;
	o.proj = mul(float4(pos, 1), cViewProj);
#ifdef ZT_HULL
	// Sit slightly behind the surface, or the hull fights with the inside of double-sided cloth
	float4 back = mul(float4(pos + normalize(pos - cEyePos) * 0.15, 1), cViewProj);
	o.proj.z = back.z / back.w * o.proj.w;
#endif
#ifdef ZT_PULL
	// Keep the place on screen, but take the depth of the point this fraction of the way from the viewer. Scaling keeps
	// flat surfaces flat, so layers that lie close together stay in order.
	float4 near = mul(float4(lerp(cEyePos, pos, ZT_PULL), 1), cViewProj);
	o.proj.z = near.z / near.w * o.proj.w;
#endif
	o.uv = v.vTexCoord.xy;
	o.pos = pos;
	o.normal = normal;
	o.camRight = normalize(right);
	o.camUp = normalize(up);
	return o;
}

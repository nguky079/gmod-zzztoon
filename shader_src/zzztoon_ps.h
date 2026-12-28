// ZZZToon pixel shader body, included by each generated zzzt_*_ps3x.hlsl. GPL-3.0-or-later.
// Based on HJT_Shaders by HJT Studio (modified version).
#include "common_ps_fxc.h"
#include "zzztoon_core.h"

sampler AlbedoTex : register(s0);  // rgb albedo (sRGB), a emission mask
sampler LightTex  : register(s1);  // body: rg normal, b shadow bias, a height blend. face: SDF lightmap
sampler DataTex   : register(s2);  // r material ID, g metal, b specular mask, a smoothness
sampler MatcapTex : register(s3);  // up to 5 matcaps side by side in an 8-tile strip (sRGB)

float4 C0 : register(c0);  // xyz light direction, w opacity of eyes seen through hair
float4 C1 : register(c1);  // rgb light colour, w dot(light, head left)
float4 C2 : register(c2);  // rgb ambient,      w dot(light, head forward)
float4 C3 : register(c3);  // x rim strength, yzw head centre (generic faces only)

struct PS_INPUT
{
	float2 uv       : TEXCOORD0;
	float3 pos      : TEXCOORD1;
	float3 normal   : TEXCOORD2;
	float3 camRight : TEXCOORD3;
	float3 camUp    : TEXCOORD4;
};

#define METRES_PER_UNIT 0.0254

// Set by tools/convert_port.py, for ports that only have a colour and a normal map
#ifndef ZT_ALPHACLIP
#define ZT_ALPHACLIP 0      // 1: albedo alpha is a cut-out instead of the emission mask. 2: both, 0 = cut out, 0.2-1 = mask
#endif
#ifndef ZT_PLAIN_NORMAL
#define ZT_PLAIN_NORMAL 0   // LightTex is an ordinary normal map: no shadow bias or height blend
#endif
#ifndef ZT_OUTLINE_MASK
#define ZT_OUTLINE_MASK 0   // face lightmap blue switches the outline off (eyes, mouth)
#endif

#ifndef ZT_GENERIC
#define ZT_GENERIC 0        // for models with nothing prepared: 1 body, 2 skin, 3 hair, 4 face, 5 metal
#endif

#ifndef ZT_SEE
#define ZT_SEE 0            // the pass that shows eyes and brows through the hair, with C0.w as opacity. 2 = also reads a prepared face map
#endif

#if ZT_GENERIC
// Without a mask texture, skin is told apart by its colour. A blurrier mip keeps single pixels from flipping.
float IsSkin(float2 uv)
{
	float3 c = PowC(max(tex2Dbias(AlbedoTex, float4(uv, 0.0, 2.0)).rgb, 0.0001), 1.0 / 2.2);
	float d = c.r - c.b;
#if ZT_GENERIC == 4
	// Brown lashes have a skin hue too, but are much darker than the texture on average (its smallest mip)
	float mean = pow(max(tex2Dlod(AlbedoTex, float4(0.5, 0.5, 0.0, 12.0)).r, 0.0001), 1.0 / 2.2);
	// Pink eye shadow is painted on the skin, so it counts as well. Irises are more saturated, eye whites less.
	float low = min(c.g, c.b);
	return (c.r > clamp(mean * 0.7, 0.25, 0.62) && c.r >= max(c.g, c.b) && c.r - low > 0.036 * c.r
	        && low > (c.b > c.g * 1.05 ? 0.6 : 0.35) * c.r) ? 1.0 : 0.0;
#else
	return (c.r > 0.78 && c.g > 0.6 && c.r >= c.g && c.g >= c.b - 0.03 && d > 0.05 && d < 0.36) ? 1.0 : 0.0;
#endif
}
#endif

// Tangent frame from screen derivatives, so the model needs no exported tangents
float3 PerturbNormal(float3 n, float3 p, float2 uv, float3 tn)
{
	float3 dp1 = ddx(p), dp2 = ddy(p);
	float2 du1 = ddx(uv), du2 = ddy(uv);
	float3 p2 = cross(dp2, n), p1 = cross(n, dp1);
	float s = dot(cross(dp1, dp2), n) < 0.0 ? -1.0 : 1.0;
	float3 t = (p2 * du1.x + p1 * du2.x) * s;
	float3 b = (p2 * du1.y + p1 * du2.y) * -s;  // texture v runs down, the game's normal maps are y-up
	t /= sqrt(max(dot(t, t), 1e-20));
	b /= sqrt(max(dot(b, b), 1e-20));
	return normalize(t * tn.x + b * tn.y + n * max(tn.z, 0.001));
}

float4 main(PS_INPUT i) : COLOR
{
	float4 alb = tex2D(AlbedoTex, i.uv);
#if ZT_GENERIC
	float skin = IsSkin(i.uv);
#if ZT_GENERIC == 1
	float4 data = float4(skin > 0.5 ? 0.9 : 0.7, 0.0, 0.0, 0.0);
#elif ZT_GENERIC == 2 || ZT_GENERIC == 4
	float4 data = float4(0.9, 0.0, 0.0, 0.0);
#elif ZT_GENERIC == 5
	float4 data = float4(0.7, 0.35, 0.6, 0.6);
#else
	float4 data = float4(0.7, 0.0, 0.0, 0.0);
#endif
#else
	float4 data = tex2D(DataTex, i.uv);
#endif
#if ZT_ALPHACLIP == 2
	clip(alb.a - 0.1);
	alb.a = saturate((alb.a - 0.2) * 1.25);
#elif ZT_ALPHACLIP
	clip(alb.a - 0.5);
	alb.a = 0.0;
#endif

#if ZT_SEE
#if ZT_SEE == 2
	// Prepared faces mark what is not part of the skin in blue. Elsewhere only the colour tells.
	if (tex2D(LightTex, i.uv).b < 0.5) skin = 0.0;
#endif
	clip(0.5 - skin);
#endif

	ToonLight l;
	l.dir = normalize(C0.xyz);
	l.color = C1.rgb;
	l.ambient = C2.rgb;
	l.rim = C3.x;

	float3 n = normalize(i.normal);
	float id = DecodeID(data.r);
	float3 color;

#if ZT_OUTLINE
#if ZT_GENERIC == 4
	clip(skin - 0.5);  // eyes, brows and lashes painted on the face texture
#endif
#if ZT_OUTLINE_MASK
	clip(tex2D(LightTex, i.uv).b - 0.5);
#endif
	color = OutlineShade(alb.rgb * ZT_COLOR, data.g * ZT_METALLIC, id, n, l);
#else
	ToonSurface s;
	float3 toEye = cEyePos - i.pos;

	// Inside of double-sided cloth: turn the normal towards the viewer
	float3 fn = cross(ddx(i.pos), ddy(i.pos));
	if (dot(fn, toEye) * dot(fn, n) < 0.0) n = -n;

	s.albedo = alb.rgb * ZT_COLOR;
	s.geoNormal = n;
	s.view = normalize(toEye);
	s.id = id;
	s.metal = data.g * ZT_METALLIC;
	s.specMask = data.b;
	s.smoothness = data.a * ZT_GLOSSINESS;
	s.dist = length(toEye) * METRES_PER_UNIT;

	float4 sdf = float4(0.0, 0.0, 0.0, 0.0);
	float sdfPlainG = 0.0;
	float2 head = float2(C1.w, C2.w);
#if ZT_FACE
	s.normal = n;
	s.bias = 0.0;
	s.heightBlend = 0.0;
	sdf = tex2D(LightTex, float2(FaceAngle(head) < 0.0 ? 1.0 - i.uv.x : i.uv.x, i.uv.y));
	sdfPlainG = tex2D(LightTex, i.uv).g;
#else
	float4 lt = tex2D(LightTex, i.uv);
#if ZT_GENERIC
	if (lt.g < 0.004) lt = float4(0.5, 0.5, 1.0, 1.0);  // a missing texture is pink and black, so no green at all
	lt.g = 1.0 - lt.g;  // Source normal maps are y-down
#endif
	s.normal = PerturbNormal(n, i.pos, i.uv, UnpackNormal(lt.rg));
#if ZT_GENERIC == 4
	// Shade the face like a ball around the head, so the nose and lips don't break up the shadow.
	// Eyes and brows darken with it, on the curve the game uses for eyes.
	s.geoNormal = normalize((i.pos - C3.yzw) * float3(1.0, 1.0, 0.6));
	s.normal = s.geoNormal;
	float ball = dot(s.normal, l.dir);
	s.albedo = lerp(ClothAlbedo(s.albedo, ball, ball), s.albedo, skin);
	l.rim *= skin;
#endif
	s.bias = ZT_PLAIN_NORMAL != 0 ? 0.0 : lt.b * 2.0 - 1.0;
	s.heightBlend = ZT_PLAIN_NORMAL != 0 ? 0.0 : lt.a;
#endif

	s.matcapUV = float2(dot(s.normal, normalize(i.camRight)), -dot(s.normal, normalize(i.camUp))) * 0.5 + 0.5;
	float em = alb.a;
#if ZT_MATCAP
	float2 muv = clamp(s.matcapUV, 0.004, 0.996);
	float4 mc = tex2D(MatcapTex, float2((muv.x + id) * 0.125, muv.y));
	mc *= PICKF(id, ZT_MATCAP_ON);
	// The emission channel also carries the matcap mask in its low fifth
	float mask = 1.0;
#if ZT_MATCAP_USE_MASK
	mask = em;
#if ZT_EMISSION
	mask = em < 0.2001 ? min(em * 5.1, 1.0) : 0.0;
#endif
	em = max((em - 0.2) * 1.25, 0.0);
#endif
	s.albedo = ApplyMatcap(s.albedo, mc, mask, PickC(id, ZT_MATCAP_TINT), PICKF(id, ZT_MATCAP_COLOR_BURST),
	                       PICKF(id, ZT_MATCAP_ALPHA_BURST), PICKF(id, ZT_MATCAP_MODE));
#endif
	s.emission = em * float(ZT_EMISSION);
	color = ToonShade(s, l, head, sdf, sdfPlainG);
#endif

#if ZT_SEE
	return FinalOutput(float4(max(color, 0.0), C0.w), 0.0, PIXEL_FOG_TYPE_NONE, TONEMAP_SCALE_LINEAR);
#endif
	// screenspace_general alpha-tests against 0, so alpha must stay above it
	return FinalOutput(float4(max(color, 0.0), 1.0), 0.0, PIXEL_FOG_TYPE_NONE, TONEMAP_SCALE_LINEAR);
}

// ZZZToon - Zenless Zone Zero style toon lighting for Garry's Mod.
// Based on HJT_Shaders by HJT Studio. This is a MODIFIED version: an HLSL rewrite of the
// Blender node groups in hjt_shaders/profiles/zzz/build/build_groups.py. GPL-3.0-or-later.
//
// Only lighting maths lives here, with no engine calls, so tools/preview can run it in WebGL.
// The generated per-material file defines the ZT_* values before including this.

struct ToonSurface
{
	float3 albedo;       // linear
	float3 normal;       // world, normal mapped
	float3 geoNormal;    // world, interpolated
	float3 view;         // surface -> eye
	float bias;          // LightTex.b * 2 - 1
	float heightBlend;   // vertex colour alpha (0 when not baked)
	float id;            // material index 0-4
	float metal;
	float specMask;
	float smoothness;
	float emission;
	float2 matcapUV;
	float dist;          // metres to the eye
};

struct ToonLight
{
	float3 dir;          // surface -> light
	float3 color;
	float3 ambient;
	float rim;           // rim strength, 0 = off
};

// Weights of the seven toon bands
struct ToonBands
{
	float lit; float front; float sss; float shallow; float shallowFade; float shadow; float shadowFade;
};

// The game's band tints (skin and non-skin share these defaults)
#define TINT_FRONT        float3(1.0, 0.97453, 0.87264)
#define TINT_SSS          float3(1.0, 0.82311, 0.78774)
#define TINT_SHALLOW      float3(1.0, 0.9, 0.935)
#define TINT_SHALLOW_FADE float3(0.8, 0.68, 0.72138)
#define TINT_SHADOW       float3(0.75102, 0.72245, 0.8)
#define TINT_SHADOW_FADE  float3(0.67663, 0.63587, 0.75)
#define TINT_OUTLINE      float3(0.75102, 0.72245, 0.8)

// Pick one of five per-ID values without indexing (ps_3_0 can't index constants dynamically)
float  PickF(float id, float a, float b, float c, float d, float e)
{ return id < 0.5 ? a : (id < 1.5 ? b : (id < 2.5 ? c : (id < 3.5 ? d : e))); }
float3 PickC(float id, float3 a, float3 b, float3 c, float3 d, float3 e)
{ return id < 0.5 ? a : (id < 1.5 ? b : (id < 2.5 ? c : (id < 3.5 ? d : e))); }
#define PICKF(id, L) PickF(id, L(0), L(1), L(2), L(3), L(4))

float DecodeID(float r) { return max(4.0 - floor(r * 5.0), 0.0); }
float Smooth01(float x) { x = saturate(x); return x * x * (3.0 - 2.0 * x); }
float3 PowC(float3 c, float e) { return pow(max(c, float3(0.00001, 0.00001, 0.00001)), float3(e, e, e)); }

float3 UnpackNormal(float2 rg)
{
	float2 n = (rg * 2.0 - 1.004) * ZT_BUMP_SCALE;
	return float3(n, sqrt(1.0 - min(dot(n, n), 1.0)));
}

// "ZZZ Toon Bands"
ToonBands CalcBands(float x, float smoothness)
{
	float w = max(smoothness, 0.00001);
	float den = 2.0 - 3.0 * w;
	float x3 = x * 3.0;
	float a0 = (x3 + 3.0) / den;
	float a1 = (x3 - 1.5 * w + 1.0) / den;
	float a2 = (x3 - 4.5 * w - 1.0) / den;
	float b0 = (x + 0.3333) / w + 0.5;
	float b1 = (x - 0.3333) / w + 0.5;
	float b2 = (x - 0.3333) / w - 0.5;

	ToonBands b;
	b.shadowFade  = saturate(1.0 - a0);
	b.shadow      = saturate(min(1.0 - b0, a0));
	b.shallowFade = saturate(min(b0, 1.0 - a1));
	b.shallow     = saturate(min(1.0 - b1, a1));
	b.sss         = saturate(min(1.0 - b2, b1));
	b.front       = saturate(min(b2, 1.0 - a2));
	b.lit         = saturate(a2);
	return b;
}

// "ZZZ Body Bands"
float BodyRamp(ToonSurface s, ToonLight l, float ndl)
{
	float t = saturate(min(l.dir.z * 3.0, 1.0) * -0.5 + s.normal.z + 1.5);
	float xh = (ndl + 1.0) * t - 1.0;
	return s.bias * 2.0 + lerp(ndl, xh, s.heightBlend);
}

// "ZZZ Face SDF Bands". head.x = dot(light, head left), head.y = dot(light, head forward)
float FaceAngle(float2 head) { return atan2(head.x, head.y + abs(head.x) * 0.5); }

ToonBands FaceBands(ToonBands body, float angle, float4 sdfMirrored, float sdfPlainG, float smoothness)
{
	float th = abs(angle) / 3.14159265;
	float mg = sdfMirrored.g;
	float gsel = (mg > 0.4 && mg < 0.95) ? mg : sdfPlainG;
	float w = lerp(smoothness, 0.025, saturate((gsel - 0.5) * 2.5));
	w = (gsel < 0.9501 && gsel > 0.3999) ? w : 0.0;
	w = max(w, 0.00001);

	float t0 = (sdfMirrored.r * 1.2 - 0.6) / (w * 4.0 + 1.0) + 0.6;
	float t1 = t0 - w;
	float t2 = t1 - w;
	float m = sdfMirrored.a;

	ToonBands b;
	b.lit         = lerp(body.lit, saturate((t2 - th) * 8.0), m);
	b.front       = lerp(body.front, min(saturate((th - t2 + 0.125) * 8.0), saturate((t1 - th) / w)), m);
	b.sss         = lerp(body.sss, min(saturate((t0 - th) / w), saturate((th - t2) / w)), m);
	b.shallow     = body.shallow * (1.0 - m);
	b.shallowFade = body.shallowFade * (1.0 - m);
	b.shadow      = lerp(body.shadow, saturate((th - t1) / w), m);
	b.shadowFade  = body.shadowFade * (1.0 - m);
	return b;
}

// "ZZZ Diffuse Color"
float3 DiffuseLight(ToonBands b, ToonLight l, float3 shallowCol, float3 shadowCol)
{
	float3 lit = (TINT_FRONT * b.front + TINT_SSS * b.sss + float3(b.lit, b.lit, b.lit)) * l.color;
	float3 shade = shallowCol * (TINT_SHALLOW * b.shallow + TINT_SHALLOW_FADE * b.shallowFade)
	             + shadowCol * (TINT_SHADOW * b.shadow + TINT_SHADOW_FADE * b.shadowFade);
	float peak = max(max(max(l.color.r, l.color.g), l.color.b), 0.00001);
	return lit + shade * l.color * min(1.0 / peak, 1.0);
}

// "ZZZ Cloth Albedo": darker, richer albedo away from the light. Not used on skin or faces.
float3 ClothAlbedo(float3 albedo, float ndl, float ndlGeo)
{
	float d = saturate((ndlGeo - ndl) * -3.0 + 1.0);
	d = min(d * 2.0 * sqrt(d), 1.0);
	float s = saturate(ndl);
	float k = ((ndl * 0.5 + 0.5) * d - s) * 0.5 + s;
	float lum = dot(albedo, float3(0.29, 0.6, 0.11));
	float k1 = lum * 0.2875 + 1.4375;
	float3 pw = PowC(albedo, k * (1.0 - k1) + k1);
	return lerp((pw + albedo) * 0.5, pw, saturate(ndlGeo));
}

// "ZZZ MatCap" (without the refraction and scrolling variants)
float3 ApplyMatcap(float3 albedo, float4 mc, float mask, float3 tint, float colorBurst, float alphaBurst, float mode)
{
	float3 c = tint * mc.rgb;
	float a = saturate(alphaBurst * mc.a * mask);
	float3 cb = c * colorBurst;
	float3 replaced = lerp(albedo, cb, a);
	float3 added = albedo + cb * a;
	float3 lay = saturate((c - 0.5) * colorBurst + c);
	lay = (lay - 0.5) * a + 0.5;
	float3 dark = 2.0 * albedo * lay;
	float3 lite = 1.0 - 2.0 * (1.0 - albedo) * (1.0 - lay);
	float3 overlay = float3(albedo.r < 0.5 ? dark.r : lite.r, albedo.g < 0.5 ? dark.g : lite.g, albedo.b < 0.5 ? dark.b : lite.b);
	return mode < 0.5 ? replaced : (mode < 1.5 ? added : overlay);
}

// "ZZZ Specular"
float3 Specular(ToonSurface s, ToonLight l, float3 albedo, float ndl, float x)
{
	float range = PICKF(s.id, ZT_SPEC_RANGE);
	float3 h = normalize(s.view + l.dir);
	float ndh = dot(s.normal, h);
	float nl = saturate(ndl * range * 0.75 + 0.25);
	float nh = saturate(ndh * range * 0.75 + 0.25);
	float lh = saturate(dot(l.dir, h) * range * 0.75 + 0.25);
	float lh2 = max(lh * lh, 0.1);

	float a = (1.0 - s.smoothness) * (1.0 - s.smoothness);
	float a2 = a * a;
	float dd = nh * nh * (a2 - 1.0) + 1.00001;
	float ggx = saturate(a2 / (lh2 * dd * dd * (a * 4.0 + 2.0)) - s.smoothness);
	ggx = ggx * nl / max(a, 0.00001);
	ggx = saturate(ggx * PICKF(s.id, ZT_TOON_SPEC) * PICKF(s.id, ZT_MODEL_SIZE) * 10.0) * 100.0 * s.specMask;

	// Hair highlight: the mask is a height the light sweeps across
	float shp = saturate(x * 1.5 - 0.5);
	float thr = 1.0 - shp * shp * saturate(ndh);
	float shape = saturate((s.specMask - thr) / max(PICKF(s.id, ZT_SHAPE_SOFT), 0.00001));
	shape *= min(0.166663 / lh2, 1.0) * nl * 100.0;

	float sp = (PICKF(s.id, ZT_HIGHLIGHT_SHAPE) > 0.5 ? shape : ggx) * ZT_SPEC_INTENSITY;
	float3 f0 = lerp(float3(0.04, 0.04, 0.04), albedo, s.metal);
	return PickC(s.id, ZT_SPEC_COLOR) * f0 * sp;
}

// "ZZZ Rim", the game's soft rim
float3 RimGlow(ToonSurface s, ToonLight l, float ndl)
{
	float k = min(s.dist * 0.083333336, 1.0);
	float vdn = dot(s.view, s.normal);
	float edge = Smooth01((1.0 - vdn - (0.6 - 0.3 * k)) * 5.0);
	float bl = saturate(dot(s.view, l.dir) * -0.5 + 0.5);
	float h = s.normal.z * 0.5 + 0.5;
	float hs = Smooth01((h * h - 0.2) * 1.25);
	float height = hs * (pow(max(hs, 0.00001), 5.0) * 0.5 + 0.5);
	float facing = (ndl * 0.5 + 0.5) * 1.4 + 0.1;
	float below = saturate(-s.view.z) * (s.metal + 2.5) + 0.5;
	float fade = 1.0 - 0.7 * saturate(s.dist * 0.2 - 1.0);
	float mask = edge * (bl * 0.8 + 0.2) * height * facing * below * fade;

	float3 l2 = l.color * l.color;
	float3 l4 = l2 * l2;
	float3 l8 = l4 * l4;
	float mean = dot(l.color, float3(0.33, 0.33, 0.33));
	float3 tint = l8 * (mean / max(dot(l8, float3(0.7, 0.7, 0.7)), 0.01));
	tint = lerp(tint, l.ambient, pow(max(bl, 0.00001), 40.0));

	float3 diff = s.albedo * (1.0 - 0.96 * s.metal);
	float dm = dot(diff, float3(0.33, 0.33, 0.33));
	float3 hue = normalize(PowC(saturate(diff), 0.2)) * ((1.0 - 0.2 * dm * dm) * 0.1);
	float3 base = lerp(hue, s.albedo, s.metal);

	float3 c = tint * base * PickC(s.id, ZT_RIM_COLOR) * (l.rim * 48.0 * mask);
	float sum = c.r + c.g + c.b;
	return c * (sum * sum * 0.05 + 1.0);
}

// "ZZZ Combine"
float3 ToonShade(ToonSurface s, ToonLight l, float2 head, float4 sdfMirrored, float sdfPlainG)
{
	float ndl = dot(s.normal, l.dir);
	float smoothness = PICKF(s.id, ZT_ALBEDO_SMOOTH);
	float x = BodyRamp(s, l, ndl);
	ToonBands bands = CalcBands(x, smoothness);
	float3 albedo = s.albedo;
	float3 spec = float3(0.0, 0.0, 0.0);

#if ZT_FACE
	bands = FaceBands(bands, FaceAngle(head), sdfMirrored, sdfPlainG, smoothness);
#else
	float isSkin = abs(s.id - ZT_SKIN_ID) < 0.5 ? 1.0 : 0.0;
	albedo = lerp(ClothAlbedo(albedo, ndl, dot(s.geoNormal, l.dir)), albedo, isSkin);
	spec = Specular(s, l, albedo, ndl, x);
#endif

	float3 light = DiffuseLight(bands, l, PickC(s.id, ZT_SHALLOW_COLOR), PickC(s.id, ZT_SHADOW_COLOR));
	float nonMetal = 1.0 - 0.96 * s.metal;
	float3 specLit = spec * light;
	float3 result = light * albedo * nonMetal + specLit;
	result += RimGlow(s, l, ndl);
	result += s.albedo * nonMetal * l.ambient;
	result += PickC(s.id, ZT_EMISSION_COLOR) * s.albedo * s.emission;
	return result;
}

float3 RGBtoHSV(float3 c)
{
	float4 p = c.g < c.b ? float4(c.b, c.g, -1.0, 0.66666667) : float4(c.g, c.b, 0.0, -0.33333333);
	float4 q = c.r < p.x ? float4(p.x, p.y, p.w, c.r) : float4(c.r, p.y, p.z, p.x);
	float d = q.x - min(q.w, q.y);
	return float3(abs(q.z + (q.w - q.y) / (6.0 * d + 0.0000001)), d / (q.x + 0.0000001), q.x);
}
float3 HSVtoRGB(float3 c)
{
	float3 p = abs(frac(float3(c.x, c.x, c.x) + float3(1.0, 0.66666667, 0.33333333)) * 6.0 - 3.0);
	return c.z * lerp(float3(1.0, 1.0, 1.0), saturate(p - 1.0), c.y);
}

// "ZZZ Outline Color"
float3 OutlineShade(float3 albedo, float metal, float id, float3 n, ToonLight l)
{
	float3 hsv = RGBtoHSV(lerp(float3(1.0, 1.0, 1.0), albedo * (1.0 - metal), PICKF(id, ZT_OUTLINE_ALBEDO)));
	float v = hsv.z * ((hsv.z + 1.0 - hsv.y) * -0.2 + 0.8);
	float lit = saturate((dot(n, l.dir) - 0.28) * 10.0);
	float3 oc = PickC(id, ZT_OUTLINE_COLOR);
	float peak = max(max(max(l.color.r, l.color.g), l.color.b), 1.0);
	return HSVtoRGB(float3(hsv.x, hsv.y, v * (lit * 0.3 + 0.7))) * oc * (l.color / peak) * TINT_OUTLINE
	     + HSVtoRGB(float3(hsv.x, hsv.y, v)) * oc * l.ambient;
}

#include <metal_stdlib>
using namespace metal;

struct ProbeOut {
	float4 position [[position]];
	float4 color;
	float2 uv;
};

static void probe_vertex(uint vid, thread float4 &position, thread float2 &uv)
{
	uint quad = vid / 6;
	uint corner = vid % 6;
	float x0 = quad ? 0.0f : -1.0f;
	float x1 = quad ? 1.0f : 0.0f;
	float x = x0;
	float y = -1.0f;
	switch (corner) {
	case 0: x = x0; y = -1.0f; break;
	case 1: x = x1; y = -1.0f; break;
	case 2: x = x0; y = 1.0f; break;
	case 3: x = x0; y = 1.0f; break;
	case 4: x = x1; y = -1.0f; break;
	default: x = x1; y = 1.0f; break;
	}
	position = float4(x, y, 0.0f, 1.0f);
	uv = float2(quad ? 0.75f : 0.25f, 0.5f);
}

vertex ProbeOut vtex_sample(uint vid [[vertex_id]],
                            texture2d<half> tex [[texture(0)]],
                            sampler smp [[sampler(0)]])
{
	ProbeOut out;
	probe_vertex(vid, out.position, out.uv);
	out.color = float4(tex.sample(smp, out.uv, level(0)));
	return out;
}

vertex ProbeOut vtex_pass(uint vid [[vertex_id]])
{
	ProbeOut out;
	probe_vertex(vid, out.position, out.uv);
	out.color = float4(0.0f);
	return out;
}

fragment half4 vtex_color(ProbeOut in [[stage_in]])
{
	return half4(in.color);
}

fragment half4 ftex_reference(ProbeOut in [[stage_in]],
                              texture2d<half> tex [[texture(0)]],
                              sampler smp [[sampler(0)]])
{
	return tex.sample(smp, in.uv, level(0));
}

#include <metal_stdlib>
using namespace metal;

// Shared by every pass. All positions are in drawable pixels, origin top-left, y down.
struct Uniforms {
    float2 viewportPx;   // drawable size in pixels
    float2 originPx;     // where canvas (0, 0) is, in pixels
    float scalePx;       // pixels per canvas unit (zoom x screen scale)
    float radiusScale;   // stroke width factor of the model transform (lasso scaling)
    float2 m0;           // model transform (CGAffineTransform a, b)
    float2 m1;           //                 (c, d)
    float2 m2;           //                 (tx, ty)
};

static float2 model(float2 p, constant Uniforms &u) {
    return u.m0 * p.x + u.m1 * p.y + u.m2;
}

static float4 toClip(float2 p, constant Uniforms &u) {
    return float4(p.x / u.viewportPx.x * 2.0 - 1.0, 1.0 - p.y / u.viewportPx.y * 2.0, 0.0, 1.0);
}

// MARK: - Ink
//
// Each stroke is a chain of segments. Every segment is drawn as a capsule (a segment with round
// ends) of constant radius: the quad around it is expanded in pixel space and the fragment shader
// computes the exact distance to the segment, so edges are anti-aliased at the current zoom and
// screen resolution, and caps and joins are round. A stroke is drawn in one of two ways
// (`InkStroke.paints`), both keeping overlapping capsules of a stroke from darkening or
// thickening its joints:
// - darken (strokes saved before build 97, Goodnotes lines): MIN blending on
//   1 - coverage x (1 - colour), the darker of ink and page in each of red, green and blue;
// - paint (strokes written since): two draws of the same capsules. `ink_cover_fragment` writes
//   1 - coverage into the target's alpha with MIN blending (alpha is 1 everywhere before: the
//   page, paper and tiles all write 1), so each pixel holds the stroke's largest coverage; then
//   `ink_paint_fragment` blends the colour over the page by that coverage and sets alpha back
//   to 1, so later capsules of the same stroke on that pixel change nothing.
// The stroke being written and committed strokes use exactly these shaders.

struct Segment {
    float4 ab;  // a.xy, b.xy in canvas units
    float4 r;   // r.x = radius in canvas units, r.yzw = colour
};

struct InkOut {
    float4 position [[position]];
    float2 a [[flat]];
    float2 b [[flat]];
    float radius [[flat]];
    float3 color [[flat]];
};

vertex InkOut ink_vertex(uint vid [[vertex_id]],
                         uint iid [[instance_id]],
                         const device Segment *segments [[buffer(0)]],
                         constant Uniforms &u [[buffer(1)]]) {
    Segment s = segments[iid];
    float2 A = model(s.ab.xy, u) * u.scalePx + u.originPx;
    float2 B = model(s.ab.zw, u) * u.scalePx + u.originPx;
    float R = s.r.x * u.radiusScale * u.scalePx;
    float2 d = B - A;
    float len = length(d);
    float2 dir = len > 1e-4 ? d / len : float2(1.0, 0.0);
    float2 nrm = float2(-dir.y, dir.x);
    float ext = R + 1.5;  // room for anti-aliasing
    float2 p;
    switch (vid) {
        case 0: p = A - dir * ext - nrm * ext; break;
        case 1: p = A - dir * ext + nrm * ext; break;
        case 2: p = B + dir * ext - nrm * ext; break;
        default: p = B + dir * ext + nrm * ext; break;
    }
    InkOut o;
    o.position = toClip(p, u);
    o.a = A;
    o.b = B;
    o.radius = R;
    o.color = s.r.yzw;
    return o;
}

static float inkCoverage(InkOut in) {
    float2 p = in.position.xy;  // pixel centre
    float2 ab = in.b - in.a;
    float l2 = dot(ab, ab);
    float t = l2 > 0.0 ? clamp(dot(p - in.a, ab) / l2, 0.0, 1.0) : 0.0;
    float dist = length(p - (in.a + ab * t));
    return clamp(in.radius - dist + 0.5, 0.0, 1.0);
}

fragment float4 ink_fragment(InkOut in [[stage_in]]) {
    float coverage = inkCoverage(in);
    if (coverage <= 0.0) {
        discard_fragment();
    }
    float3 v = 1.0 - coverage * (1.0 - in.color);  // combined with MIN blending
    return float4(v, 1.0);
}

// Paint, first draw: 1 - coverage into alpha only (MIN blending).
fragment float4 ink_cover_fragment(InkOut in [[stage_in]]) {
    float coverage = inkCoverage(in);
    if (coverage <= 0.0) {
        discard_fragment();
    }
    return float4(0.0, 0.0, 0.0, 1.0 - coverage);
}

// Paint, second draw: colour x (1 - alpha) + page x alpha, and alpha back to 1.
fragment float4 ink_paint_fragment(InkOut in [[stage_in]]) {
    float coverage = inkCoverage(in);
    if (coverage <= 0.0) {
        discard_fragment();
    }
    return float4(in.color, 1.0);
}

// MARK: - PDF tiles and page backgrounds

struct QuadVertex {
    float2 positionPx;
    float2 uv;
};

struct QuadOut {
    float4 position [[position]];
    float2 uv;
};

vertex QuadOut quad_vertex(uint vid [[vertex_id]],
                           constant QuadVertex *vertices [[buffer(0)]],
                           constant Uniforms &u [[buffer(1)]]) {
    QuadOut o;
    o.position = toClip(vertices[vid].positionPx, u);
    o.uv = vertices[vid].uv;
    return o;
}

fragment float4 tile_fragment(QuadOut in [[stage_in]],
                              texture2d<float> tile [[texture(0)]],
                              sampler smp [[sampler(0)]]) {
    // Opaque (alpha 1): painted ink keeps its coverage in the alpha channel for a moment.
    return float4(tile.sample(smp, in.uv).rgb, 1.0);
}

// A text box or picture (premultiplied BGRA), blended over the page; alpha is left at 1.
fragment float4 element_fragment(QuadOut in [[stage_in]],
                                 texture2d<float> picture [[texture(0)]],
                                 sampler smp [[sampler(0)]]) {
    return picture.sample(smp, in.uv);
}

fragment float4 solid_fragment(QuadOut in [[stage_in]],
                               constant float4 &color [[buffer(0)]]) {
    return color;
}

// A page's shadow: the blurred square's coverage (PageShadow) as black at `opacity`, blended
// over what is drawn (source over).
fragment float4 shadow_fragment(QuadOut in [[stage_in]],
                                texture2d<float> shadow [[texture(0)]],
                                sampler smp [[sampler(0)]],
                                constant float &opacity [[buffer(0)]]) {
    float a = shadow.sample(smp, in.uv).r * opacity;
    return float4(0.0, 0.0, 0.0, a);
}

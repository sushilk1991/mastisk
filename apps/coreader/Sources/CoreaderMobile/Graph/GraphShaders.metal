#include <metal_stdlib>
using namespace metal;

// The graph map on the GPU: every page is one instanced quad (a disc drawn in the fragment
// shader), every link one instanced quad (a line of a given width). Pan and zoom are two
// numbers in `GraphUniforms`, so moving the picture costs the CPU nothing per page or link.

struct GraphUniforms {
    float2 viewSize;        // points
    float2 centre;          // display coordinates at the middle of the view
    float scale;            // points per unit of the map
    float zoomBoost;        // grows dots as you zoom in
    uint transposed;        // the map is shown turned a quarter, to fill a tall screen
    uint kindMask;          // bit k set: kind k is shown
    uint dimOthers;         // 1: pages that are not lit fade back
    float edgeWidth;        // points
    float4 edgeColor;
    float4 ink;
    float4 page;
    float4 kindColors[8];
};

static float2 toDisplay(float2 world, constant GraphUniforms &u) {
    return u.transposed != 0 ? world.yx : world.xy;
}

/// Points from the middle of the view, y down.
static float2 toView(float2 world, constant GraphUniforms &u) {
    return (toDisplay(world, u) - u.centre) * u.scale;
}

static float4 clip(float2 offsetFromMiddle, constant GraphUniforms &u) {
    return float4(offsetFromMiddle.x / (u.viewSize.x * 0.5), -offsetFromMiddle.y / (u.viewSize.y * 0.5), 0, 1);
}

constant float4 hidden = float4(2, 2, 0, 1);

// MARK: Pages

struct NodeOut {
    float4 position [[position]];
    float2 local;           // points from the dot's middle
    float radius;
    float4 color;
    float ring;             // 0 none, 1 selected
};

/// flags: 1 selected, 2 lit (selected's neighbour or a search match)
vertex NodeOut nodeVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                          constant GraphUniforms &u [[buffer(0)]],
                          const device float2 *positions [[buffer(1)]],
                          const device uint *order [[buffer(2)]],
                          const device uchar *kinds [[buffer(3)]],
                          const device float *sizes [[buffer(4)]],
                          const device uchar *flags [[buffer(5)]]) {
    uint node = order[iid];
    uint kind = kinds[node];
    NodeOut out;
    out.local = 0; out.radius = 0; out.color = 0; out.ring = 0;
    if ((u.kindMask & (1u << kind)) == 0) { out.position = hidden; return out; }

    uchar f = flags[node];
    float radius = min(sizes[node] * u.zoomBoost, 26.0);
    bool lit = (f & 3) != 0;
    float margin = 5;
    float2 corner = float2(float(vid & 1) * 2 - 1, float(vid >> 1) * 2 - 1);
    float2 centre = toView(positions[node], u);
    float2 view = u.viewSize * 0.5 + float2(margin + radius);
    if (abs(centre.x) > view.x || abs(centre.y) > view.y) { out.position = hidden; return out; }

    float4 color = u.kindColors[min(kind, 7u)];
    color.a = (u.dimOthers != 0 && !lit) ? 0.10 : 0.88;
    out.position = clip(centre + corner * (radius + margin), u);
    out.local = corner * (radius + margin);
    out.radius = radius;
    out.color = color;
    out.ring = (f & 1) != 0 ? 1.0 : 0.0;
    return out;
}

fragment float4 nodeFragment(NodeOut in [[stage_in]], constant GraphUniforms &u [[buffer(0)]]) {
    float d = length(in.local);
    float fill = saturate(in.radius + 0.5 - d);
    // A thin page-coloured edge keeps neighbouring big dots apart.
    float rim = in.radius > 3.5 ? saturate(d - (in.radius - 1.0)) : 0;
    float3 rgb = mix(in.color.rgb, u.page.rgb, rim * 0.55);
    float4 result = float4(rgb, in.color.a * fill);
    if (in.ring > 0.5) {
        float ringRadius = in.radius + 3.0;
        float ring = saturate(1.2 - abs(d - ringRadius));
        result = mix(result, float4(u.ink.rgb, 1), ring);
        result.a = max(result.a, ring);
    }
    if (result.a < 0.003) discard_fragment();
    return result;
}

// MARK: Links

struct EdgeOut {
    float4 position [[position]];
    float across;           // signed points from the line's middle
    float halfWidth;
};

vertex EdgeOut edgeVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                          constant GraphUniforms &u [[buffer(0)]],
                          const device float2 *positions [[buffer(1)]],
                          const device uint2 *edges [[buffer(2)]],
                          const device uchar *kinds [[buffer(3)]]) {
    uint2 e = edges[iid];
    EdgeOut out;
    out.across = 0; out.halfWidth = 0;
    if ((u.kindMask & (1u << kinds[e.x])) == 0 || (u.kindMask & (1u << kinds[e.y])) == 0) { out.position = hidden; return out; }
    float2 a = toView(positions[e.x], u), b = toView(positions[e.y], u);
    float2 reach = u.viewSize * 0.5 + 4;
    if ((a.x < -reach.x && b.x < -reach.x) || (a.x > reach.x && b.x > reach.x) ||
        (a.y < -reach.y && b.y < -reach.y) || (a.y > reach.y && b.y > reach.y)) { out.position = hidden; return out; }
    float2 along = b - a;
    float length2 = max(length(along), 1e-3);
    float2 direction = along / length2;
    float2 normal = float2(-direction.y, direction.x);
    float halfWidth = max(u.edgeWidth, 1.0) * 0.5 + 0.5;
    float side = float(vid & 1) * 2 - 1;
    float2 end = (vid >> 1) == 0 ? a - direction * 0.5 : b + direction * 0.5;
    out.position = clip(end + normal * side * halfWidth, u);
    out.across = side * halfWidth;
    out.halfWidth = u.edgeWidth * 0.5;
    return out;
}

fragment float4 edgeFragment(EdgeOut in [[stage_in]], constant GraphUniforms &u [[buffer(0)]]) {
    float coverage = saturate(in.halfWidth + 0.5 - abs(in.across));
    return float4(u.edgeColor.rgb, u.edgeColor.a * coverage);
}

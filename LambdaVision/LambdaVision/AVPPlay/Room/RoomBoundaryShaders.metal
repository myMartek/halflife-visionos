//
//  RoomBoundaryShaders.metal
//  LambdaVision
//
//  The play area's wall (LVRoomBoundary.swift): Klepton's KleptonBoundary wall shader (MIT, see
//  THIRD-PARTY-LICENSES.md), drawn for both eyes at once by vertex amplification like the app's other passes.
//

#include <metal_stdlib>
using namespace metal;

struct RoomWallUniforms {
    float4x4 mvp[2];   // per eye: clip from the room's frame
    float4 near[3];    // head and hands in the room's frame, w = how near (0…1)
    float4 color;      // the wall's colour
    float4 limits;     // x: the most opaque it gets
};

struct RoomWallOut {
    float4 pos [[position]];
    float3 room;
    float s;
};

vertex RoomWallOut roomWallVertex(uint vid [[vertex_id]],
                                  ushort amp [[amplification_id]],
                                  const device float4 *v [[buffer(0)]],
                                  constant RoomWallUniforms &u [[buffer(1)]])
{
    float4 p = v[vid];
    RoomWallOut o;
    o.pos = u.mvp[amp] * float4(p.xyz, 1.0);
    o.room = p.xyz;
    o.s = p.w;
    return o;
}

fragment float4 roomWallFragment(RoomWallOut in [[stage_in]],
                                 constant RoomWallUniforms &u [[buffer(1)]])
{
    float a = 0.0;
    for (int k = 0; k < 3; k++) {
        float t = u.near[k].w;
        if (t <= 0.0) continue;
        float d = distance(in.room, u.near[k].xyz);
        float reach = 0.35 + 0.9 * t;
        a = max(a, t * (1.0 - smoothstep(0.15, reach, d)));
    }
    // a 25 cm grid, its lines 1.5 cm wide
    float2 g = abs(fract(float2(in.s, in.room.y) / 0.25 + 0.5) - 0.5) * 0.25;
    float line = 1.0 - smoothstep(0.006, 0.014, min(g.x, g.y));
    float top = 1.0 - smoothstep(2.0, 2.6, in.room.y);
    float alpha = clamp(a * (0.22 + 0.78 * line) * top * u.limits.x, 0.0, 1.0);
    return float4(u.color.rgb * alpha, alpha);
}

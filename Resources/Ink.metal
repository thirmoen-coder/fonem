#include <metal_stdlib>
using namespace metal;

// Draw a continuous sheet of ink points. Columns follow the window size,
// rows describe depth. The volume changes the shape, never the draw count.
struct Uniforms {
    float width, scale, seconds, activity;
    float amplitude, night, columns, height;
};
struct Dot {
    float4 position [[position]];
    float size [[point_size]];
    float4 color;
};
vertex Dot inkVertex(uint id [[vertex_id]], constant Uniforms& u [[buffer(0)]]) {
    uint row = id / uint(u.columns);
    float z = float(row) / 78.0;
    float x = (float(id % uint(u.columns)) + fract(4.15*z)) / (u.columns-1.0);
    float r = z * (1-z) * 4;
    // The host advances this phase only with input or while processing.
    float d = u.seconds;
    float p = sin(d * 1.95) * 0.32 * u.activity;
    // A small travelling response follows the leading crest.
    p += 0.075 * u.amplitude * sin(9.0*x - 3.4*d) * u.activity;
    float p0 = p + z * 1.86;
    float offset = u.activity * u.amplitude * cos(z * 3.2 + d * 3.6);
    float front = 0.66 + 0.18*z - 0.175*cos(x*6.85-0.7+p0*0.38);
    float depth = (0.33-z)*0.47*sin(x*8.1-0.2+p0);
    float crest = max(0.0f, cos((x-0.86)*8.4 - 1.1*z + 0.38+p*0.55));
    float hill = (0.18+0.28*r)*crest*crest*crest*crest;
    float fold = 0.15*sin(13.8*x - 3.9*z + 1.65 + 0.27*p);
    float ripple = 0.024*sin(22*x+p0*2.2)+0.135*offset*cos(13*x+d*1.4);
    float s = sin(M_PI_F*x);
    float rise = 0.4*s*s*s;
    float y = front + depth - hill + fold + ripple + 0.31*z - rise + 0.07;
    // Extra headroom keeps high input peaks entirely within the drawing surface.
    y = 1.0 - 0.7*(1.0-y)*(1.0 + 0.21*u.activity);
    float a = (0.88 - 0.08*u.night)*(0.08 + 0.92*pow(r,0.82));
    Dot out;
    out.position = float4(x*2-1, 1-y*2,0,1);
    out.size = (0.78 + 1.24*r) * u.scale;
    out.color = float4(0.99, 0.21+0.34*z+u.night*0.10, 0.06+0.15*z, a);
    return out;
}
fragment float4 inkFragment(Dot dot [[stage_in]], float2 p [[point_coord]]) {
    float opacity = (1.0 - smoothstep(0.22f,0.52f,distance(p,float2(0.5f))))*dot.color.a;
    return float4(dot.color.rgb * opacity,opacity);
}

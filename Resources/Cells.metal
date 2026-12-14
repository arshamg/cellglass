#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float4 camera;       // world center, NDC scale
    float4 paint;        // diameter in pixels, opacity, min, inverse range
    float4 options;      // category count or 0, focus or -1, brush active, isolate
    float4 background;
    float4 mode;         // light, high contrast expression, pass, logarithmic
};
struct Varying {
    float4 position [[position]];
    float diameter [[point_size]];
    half4 color;
};

constant bool volume [[function_constant(0)]];
struct Rotation { float4 origin, right, up, front; };

vertex Varying cell_vertex(uint v [[vertex_id]],
                             const device float2 *xy [[buffer(0)]],
                             const device float *value [[buffer(1)]],
                             const device uchar *mask [[buffer(2)]],
                             constant Uniforms &u [[buffer(3)]],
                             const device float4 *palette [[buffer(4)]],
                             const device float *z [[buffer(5), function_constant(volume)]],
                             constant Rotation &rotation [[buffer(6), function_constant(volume)]]) {
    uint i = v;
    float2 projected=xy[i];
    float depth=0;
    if (volume) {
        float3 p=float3(projected,z[i])-rotation.origin.xyz;
        projected=float2(dot(p,rotation.right.xyz),dot(p,rotation.up.xyz));
        depth=clamp(.5f-.48f*dot(p,rotation.front.xyz)*rotation.origin.w,.001f,.999f);
        // Emphasized points stay in front of muted context.
        if (u.mode.z>0) depth=depth*.5f+(u.mode.z==1 ? .5f:0.f);
    }
    float2 pos = (projected-u.camera.xy)*u.camera.zw;
    Varying o;
    o.position = float4(pos,depth,1);
    o.diameter = u.paint.x;
    if (!all(isfinite(pos)) || any(abs(pos)>1.03f)) {
        o.position = float4(2,2,0,1);
        o.color = half4(0);
        return o;
    }
    float x = value[i];
    bool group = u.options.x>0;
    bool match = (u.options.y<0 || x==u.options.y) && (u.options.z==0 || mask[i]);
    half3 color;
    half alpha = half(u.paint.y);
    if (!isfinite(x)) {
        color = half3(.43h,.46h,.52h);
    } else if (group) {
        color = half3(palette[uint(clamp(x,0.f,u.options.x-1))].xyz);
    } else {
        float t = saturate((x-u.paint.z)*u.paint.w);
        if (u.mode.w>0) t = log2(1+15*t)*0.25f;
        float q = t*5;
        uint lo = min(uint(q),4u);
        color = half3(mix(palette[lo].xyz,palette[lo+1].xyz,q-float(lo)));
        if (u.mode.y>0) {
            // A muted first pass avoids hiding positive signal under later zeroes.
            match = t>0.00001f;
        }
    }
    if (u.mode.z>=1) {
        if (match != (u.mode.z==2)) {
            o.position = float4(2,2,0,1);
        } else if (!match) {
            color = mix(half3(u.background.rgb),half3(.48h,.53h,.60h),u.mode.x==1 ? .34h:.40h);
            alpha *= .46h;
        } else {
            alpha = min(1.h,alpha*1.25h);
        }
    }
    if (volume) color*=half(1.12f-.3f*depth);
    o.color = half4(color, alpha);
    return o;
}

fragment half4 cell_fragment(Varying in [[stage_in]], float2 uv [[point_coord]]) {
    half2 p = half2(uv)*2.h-1.h;
    half r2 = dot(p,p);
     // Avoid aliasing at glyph boundaries while retaining tiny points.
    half edge = saturate((1.h-r2)*max(1.h,half(in.diameter)*.28h)+.15h);
    return half4(in.color.rgb,in.color.a*edge);
}

fragment half4 spatial_fragment(Varying in [[stage_in]],float2 uv [[point_coord]]) {
    half2 p=half2(uv)*2.h-1.h;
    half r2=dot(p,p);
    if(r2>1.h) discard_fragment();
    half edge=saturate((1.h-r2)*max(1.h,half(in.diameter)*.28h)+.2h);
    return half4(in.color.rgb*(1.04h-.13h*r2),in.color.a*edge);
}

// At atlas scale most point sprites cover the same pixels. Resolve visibility
// at pixel centers first, then shade only visible pixels. Each input point
// participates. Active points and non-zero expression win over background.
struct Screen {
    uint width, height, count, unused; // extended grid and input count
    int2 origin, viewSize;            // visible rectangle in the grid
    float2 shift, base;               // subpixel shift and first integer pixel
};
kernel void place_cells(
    const device float2 *positions [[buffer(0)]],
    const device float *values [[buffer(1)]],
    const device uchar *mask [[buffer(2)]],
    constant Uniforms &u [[buffer(3)]],
    device atomic_uint *pixels [[buffer(4)]],
    constant Screen &screen [[buffer(5)]],
    uint i [[thread_position_in_grid]]) {
    if (i>=screen.count) return;
    // Round before subtracting the integer origin. A cached crop and a
    // newly binned viewport then resolve even boundary points identically.
    float2 point = floor((positions[i]-u.camera.xy)*u.camera.zw + screen.shift) - screen.base;
    if (!all(point>=0.f) || !all(point<float2(screen.width,screen.height))) return;
    uint2 p = uint2(point);
    bool prominent = u.options.z==0 || mask[i];
    if (u.options.y>=0) prominent &= values[i]==u.options.y;
    if (u.mode.y>0) prominent = values[i]>0;
    if (u.options.w>0 && !prominent) return;
    uint code = (prominent ? 0x80000000u:0u) | (i+1);
    atomic_fetch_max_explicit(&pixels[p.y*screen.width+p.x],code,memory_order_relaxed);
}
vertex float4 cover(uint v [[vertex_id]]) {
    return float4(v==1 ? 3.f:-1.f, v==2 ? 3.f:-1.f, 0, 1);
}
fragment half4 shade_cells(float4 screenPos [[position]],
                           const device uint *pixels [[buffer(0)]],
                           const device float *value [[buffer(1)]],
                           constant Screen &s [[buffer(2)]],
                           constant Uniforms &u [[buffer(3)]],
                           const device float4 *palette [[buffer(4)]]) {
    int2 p = int2(screenPos.xy) + s.origin;
    uint key = pixels[p.y*s.width+p.x];
    float weight = key ? 1:0;
    if (u.paint.x>1.2 && key==0) {
        float radius = u.paint.x*0.5f;
        int r = min(3,int(radius+.4f));
        for(int j=-r;j<=r;++j) {
            for(int i=-r;i<=r;++i) {
                int2 q = p+int2(i,j);
                if (any(q<s.origin) || any(q>=s.origin+s.viewSize)) continue;
                float a=saturate(radius+.4f-fast::sqrt(float(i*i+j*j)));
                if (a<=weight) continue;
                uint candidate=pixels[q.y*s.width+q.x];
                if (candidate) { weight=a; key=candidate; }
            }
        }
    }
    if (!key) return half4(u.background);
    float x=value[(key&0x7fffffffu)-1];
    half3 bg=half3(u.background.rgb), color;
    half alpha=half(u.paint.y*weight);
    if (!(key&0x80000000u)) {
        color=mix(bg,half3(.48h,.53h,.60h),u.mode.x==1 ? .34h:.40h);
        alpha *= .66h;
    } else if (!isfinite(x)) {
        color=half3(.43h,.46h,.52h);
    } else if (u.options.x>0) {
        color=half3(palette[uint(clamp(x,0.f,u.options.x-1))].xyz);
    } else {
        float t=saturate((x-u.paint.z)*u.paint.w);
        if (u.mode.w>0) t=log2(1+15*t)*0.25f;
        float q=t*5;
        uint lo=min(uint(q),4u);
        color=half3(mix(palette[lo].xyz,palette[lo+1].xyz,q-float(lo)));
    }
    return half4(mix(bg,color,alpha),1.h);
}

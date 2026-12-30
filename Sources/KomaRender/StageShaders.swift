import Foundation

extension Studio3D {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Point { float4 p, n; };
    struct Config {
        float4 camera, screen, position, rotation, tint, surface, light, key, target, fill, fillColor;
        float4 flags, maps, optics, particle, motion, burst, rig;
        float4 eye, across, up, back, options, glow, effects, wind, bounce;
    };
    struct Varying {
        float4 position [[position]];
        float3 n, view, world;
        float2 uv;
    };
    struct Shadow { float4 position [[position]]; float2 uv; };
    float3 rx(float3 p, float a) {
        return float3(p.x,p.y*cos(a)-p.z*sin(a),p.y*sin(a)+p.z*cos(a));
    }
    float3 ry(float3 p, float a) {
        return float3(p.x*cos(a)+p.z*sin(a),p.y,-p.x*sin(a)+p.z*cos(a));
    }
    float3 rz(float3 p, float a) {
        return float3(p.x*cos(a)-p.y*sin(a),p.x*sin(a)+p.y*cos(a),p.z);
    }
    float3 turn(float3 p,float3 e) { return rz(ry(rx(p,e.x),e.y),e.z); }
    float hash1(float n) { return fract(sin(n*3.1982 + 0.928)*4375.254); }
    float3 lightSpace(float3 p,constant Config &u) {
        float3 v = rx(ry(p-u.target.xyz,-u.light.x),u.light.y);
        return float3(v.xy/6.0,0.5-v.z/30.0);
    }
    Varying object(Point point,uint instance,constant Config &u) {
        float3 rot = u.rotation.xyz;
        float size = u.position.w;
        float3 center = u.position.xyz;
        if (u.particle.y > 0.0) {
            float id = float(instance)+u.motion.w;
            float lifetime = u.particle.y;
            float tick = u.particle.x-u.burst.y;
            float seed = (1.0-u.burst.x)*hash1(id+20.0);
            float phase = tick/lifetime + (u.burst.z>0.5 ? -seed : seed);
            float cycle = fract(phase);
            if (tick<0.0 || (u.burst.z>0.5 && (phase<0.0 || phase>=1.0))) size = 0.0;
            float t = cycle*lifetime;
            float az = 6.2831853*hash1(id+32.0);
            float angle = acos(mix(1.0,cos(u.particle.w),hash1(id+18.0)));
            float3 velocity = float3(sin(angle)*cos(az),cos(angle),sin(angle)*sin(az))*u.particle.z*(0.62+0.76*hash1(id+45.0));
            float3 offset = velocity*t + float3(0.0,-0.5*u.motion.x*t*t,0.0);
            float drag = max(0.0,u.wind.z);
            float2 drift = u.wind.xy;
            if (drag>0.0001) {
                float s = (1.0-exp(-drag*t))/drag;
                offset.xz = velocity.xz*s + drift*((t-s)/drag);
            } else offset.xz += 0.5*drift*t*t;
            if (u.wind.w>0.0) {
                float wave = hash1(id+80.0)*6.2831853;
                offset.xz += u.wind.w*float2(sin(wave+3.0*t)-sin(wave),cos(wave+4.3*t)-cos(wave))*smoothstep(0.0,0.25,t);
            }
            // Solve ballistic impacts analytically. Evaluation depends on the
            // frame time, never on playback direction or preceding frames.
            if (u.bounce.x>0.5 && u.motion.x>0.0001) {
                float height = max(0.0,center.y-u.fill.w);
                float speed = sqrt(max(0.0,velocity.y*velocity.y+2.0*u.motion.x*height));
                float impact = (velocity.y+speed)/u.motion.x;
                if (t>impact) {
                    float remaining = t-impact;
                    float traveled = impact;
                    float horizontal = 1.0;
                    float y = 0.0;
                    for (uint i=0;i<16;i++) {
                        speed *= u.bounce.y;
                        horizontal *= 1.0-u.bounce.z;
                        float hop = 2.0*speed/u.motion.x;
                        traveled += min(hop,remaining)*horizontal;
                        if (remaining<hop) {
                            y = speed*remaining-0.5*u.motion.x*remaining*remaining;
                            break;
                        }
                        remaining -= hop;
                    }
                    offset.y = u.fill.w-center.y+max(0.0,y);
                    offset.xz *= traveled/max(t,0.00001);
                }
            }
            center += offset;
            size *= u.motion.z*(0.36+hash1(id+52.0))*smoothstep(0.0,0.065,cycle)*(1-smoothstep(0.75,1.0,cycle));
            rot += t*u.motion.y*(float3(hash1(id+61.0),hash1(id+17.0),hash1(id+71.0))*2.0-1.0);
        }
        float3 p = turn(point.p.xyz,rot)*size+center;
        float3 n = turn(point.n.xyz,rot);
        if (u.flags.w > 0.5) {
            p = float3(point.p.x*29.0,u.fill.w,point.p.z*29.0);
            n = float3(0,1,0);
        }
        float3 eye = u.target.xyz + ry(rx(float3(0,0,u.camera.z),-u.camera.y),u.camera.x);
        float3 v = rx(ry(p-u.target.xyz,-u.camera.x),u.camera.y);
        float d = u.camera.z-v.z;
        if (u.eye.w > 0.5) {
            eye = u.eye.xyz;
            float3 rel = p-eye;
            v = float3(dot(rel,u.across.xyz),dot(rel,u.up.xyz),dot(rel,u.back.xyz));
            d = -v.z;
        }
        Varying o;
        float2 xy = (v.xy + u.optics.xy*(d/u.target.w-1.0))*u.screen.xy*u.screen.z/u.camera.w;
        o.position = u.screen.w > 0.5 ? float4(xy/u.camera.z,(d-0.04)/99.96,1.0) : float4(xy,(d-0.04)*1.0004,d);
        o.n = n; o.view = eye-p; o.world = p;
        if (u.flags.x > 0.5) o.uv = float2(point.p.w,point.n.w);
        else {
            float3 v = normalize(point.p.xyz);
            float3 q = abs(point.n.xyz);
            float2 uv = q.z >= max(q.x,q.y) ? point.p.xy : (q.x > q.y ? point.p.zy : point.p.xz);
            o.uv = uv*float2(0.5,-0.5)+0.5;
        }
        o.uv *= u.maps.x;
        return o;
    }
    // Morph deltas are local, then the joint palette animates position and
    // inverse-transformed normals. Keep .w free for both texture coordinates.
    Point animatePoint(uint id, Point src, constant Config& u,
        device const float4* pose,device const ushort4* influences,device const Point* targets) {
        if (u.rig.y < 0.5) return src;
        uint blocks = uint(u.rig.x),count = uint(u.rig.y);
        for (uint m=0; m<uint(u.rig.z); m++) {
            float k = pose[count*8+m].x;
            Point delta = targets[m*uint(u.rig.w)+id];
            src.p.xyz += k*delta.p.xyz;
            src.n.xyz += k*delta.n.xyz;
        }
        float3 p = 0, norm = 0;
        float total = 0.0;
        for (uint group=0;group<max(1u,blocks);group++) {
            uint i = (id*blocks+group)*2;
            ushort4 joints = ushort4(0);
            float4 weights = float4(1,0,0,0);
            if (blocks>0) {
                joints = influences[i];
                weights = float4(influences[i+1]) / 65535.0;
            }
            for (uint k=0;k<4;k++) {
                if (weights[k]<=0.0 || uint(joints[k])>=count) continue;
                uint off = uint(joints[k])*8;
                float4x4 h = float4x4(pose[off],pose[off+1],pose[off+2],pose[off+3]);
                float3x3 n = float3x3(pose[off+4].xyz,pose[off+5].xyz,pose[off+6].xyz);
                p += weights[k]*(h*float4(src.p.xyz,1)).xyz;
                norm += weights[k]*(n*src.n.xyz);
                total += weights[k];
            }
        }
        if(total>0.0000001) src.p.xyz = p/total;
        if(dot(norm,norm)>1e-10) src.n.xyz = normalize(norm);
        return src;
    }
    vertex Varying studioVertex(uint id [[vertex_id]],uint instance [[instance_id]],device const Point* points [[buffer(0)]],constant Config& u [[buffer(1)]],
        device const float4* pose [[buffer(2)]],device const ushort4* weights [[buffer(3)]],device const Point* targets [[buffer(4)]]) {
        return object(animatePoint(id,points[id],u,pose,weights,targets),instance,u);
    }
    vertex Shadow castVertex(uint id [[vertex_id]],uint instance [[instance_id]],device const Point* points [[buffer(0)]],constant Config& u [[buffer(1)]],
        device const float4* pose [[buffer(2)]],device const ushort4* weights [[buffer(3)]],device const Point* targets [[buffer(4)]]) {
        Varying v = object(animatePoint(id,points[id],u,pose,weights,targets),instance,u);
        Shadow s;
        s.position = float4(lightSpace(v.world,u),1.0); s.uv = v.uv;
        return s;
    }
    fragment void castFragment(Shadow s [[stage_in]],constant Config& u [[buffer(1)]],texture2d<float> albedo [[texture(0)]]) {
        constexpr sampler samp(filter::linear,mip_filter::linear,address::repeat);
        float threshold = u.options.y>0.5 ? max(u.maps.y,0.5) : u.maps.y;
        if (threshold > 0.0 && albedo.sample(samp,s.uv).a*u.tint.a < threshold) discard_fragment();
    }
    float visibility(float3 p,float nl,constant Config& u,depth2d<float> depths) {
        if (u.light.w <= 0.0) return 1.0;
        float3 light = lightSpace(p,u);
        float2 loc = light.xy*float2(0.5,-0.5)+0.5;
        if (any(loc<0.0) || any(loc>1.0) || light.z < 0.0 || light.z > 1.0) return 1.0;
        constexpr sampler ss(filter::linear,address::clamp_to_edge,compare_func::less_equal);
        float z = light.z-max(0.00028,0.0012*(1.0-nl));
        float v = 0.0;
        for (int y=-1;y<=1;y++) for (int x=-1;x<=1;x++) {
            v += depths.sample_compare(ss,loc+float2(x,y)*u.key.w/1536.0,z);
        }
        return mix(1.0,v/9.0,u.light.w);
    }
    fragment float4 studioFragment(Varying f [[stage_in]],constant Config& u [[buffer(1)]],
            constant float4* lamps [[buffer(2)]],
            texture2d<float> emissive [[texture(5)]],texture2d<float> occlusion [[texture(6)]],
            texture2d<float> albedo [[texture(0)]],texture2d<float> normals [[texture(1)]],
            texture2d<float> material [[texture(2)]],texture2d<float> environment [[texture(3)]],depth2d<float> depths [[texture(4)]]) {
        constexpr sampler smp(filter::linear,mip_filter::linear,address::repeat);
        float4 tex = albedo.sample(smp,f.uv);
        if (u.maps.y > 0.0 && tex.a*u.tint.a < u.maps.y) discard_fragment();
        float opacity = u.options.y>0.5 ? saturate(tex.a*u.tint.a) : 1.0;
        if (opacity<0.0001) discard_fragment();
        if (u.options.x>0.5) return float4(saturate(u.tint.rgb*tex.rgb)*opacity,opacity);
        float3 n = normalize(f.n),v = u.screen.w>0.5 ? u.back.xyz : normalize(f.view);
        if (u.flags.y > 0.5) {
            float3 dx = dfdx(f.world),dy = dfdy(f.world);
            float2 ux = dfdx(f.uv),uy = dfdy(f.uv);
            float det = ux.x*uy.y-uy.x*ux.y;
            if (abs(det)>1e-12) {
                float3 t = normalize((dx*uy.y-dy*ux.y)/det);
                float3 b = normalize((dy*ux.x-dx*uy.x)/det);
                float3 normal = normals.sample(smp,f.uv).xyz*2.0-1.0;
                normal.xy *= u.options.z;
                n = normalize(t*normal.x+b*normal.y+n*normal.z);
            }
        }
        if (dot(n,v)<0.0) n = -n;
        float3 l = ry(rx(float3(0,0,1),-u.light.y),u.light.x);
        float3 h = normalize(l+v);
        float nv = saturate(dot(n,v)), nl = saturate(dot(n,l)), nh = saturate(dot(n,h));
        float visible = visibility(f.world,nl,u,depths);
        if (u.flags.w > 1.5) return float4(0,0,0,1.0-visible);
        float3 orm = u.flags.z > 0.5 ? material.sample(smp,f.uv).rgb : float3(1.0);
        float metal = u.surface.x*orm.b, rough = max(0.03,u.surface.y*orm.g);
        float3 base = pow(saturate(u.tint.xyz*tex.rgb),float3(2.2));
        float3 f0 = mix(float3(0.045),base,metal);
        float3 fresnel = f0 + (1.0-f0)*powr(saturate(1.0-dot(v,h)),5.0);
        float a = max(0.045,rough*rough);
        float d = 1.0 + nh*nh*(a*a-1.0);
        float k = (rough+1.0)*(rough+1.0)*0.125;
        float g = (nv*(1.0-k)+k)*(nl*(1.0-k)+k);
        float3 specular = fresnel*(a*a)/(max(0.000001,4.0*d*d*g));
        float3 diffuse = base*(1.0-metal)*(1.0-fresnel);
        float3 direct = (diffuse+specular)*u.key.rgb*nl*u.light.z*visible;
        for (uint i=0;i<uint(u.across.w);i++) {
            float4 source = lamps[i*4];
            float4 axis = lamps[i*4+1],energy = lamps[i*4+2],cone = lamps[i*4+3];
            float3 direction = -axis.xyz;
            float amplitude = energy.w;
            if (source.w>0.5) {
                float3 difference = source.xyz-f.world;
                float d2 = max(0.0001,dot(difference,difference));
                direction = difference*rsqrt(d2);
                amplitude /= d2;
                if (axis.w>0.0) {
                    float q = d2/(axis.w*axis.w);
                    amplitude *= saturate(1.0-q*q);
                }
                if (source.w>1.5) {
                    float factor = saturate((dot(-direction,axis.xyz)-cone.x)/max(0.000001,cone.y-cone.x));
                    amplitude *= factor*factor;
                }
            }
            float dotL = saturate(dot(direction,n));
            if (amplitude<=0.0 || dotL<=0.0) continue;
            float3 halfway = normalize(v+direction);
            float dotH = saturate(dot(n,halfway));
            float3 F = f0+(1.0-f0)*powr(saturate(1.0-dot(v,halfway)),5.0);
            float D = 1.0+dotH*dotH*(a*a-1.0);
            float G = (nv*(1.0-k)+k)*(dotL*(1.0-k)+k);
            float3 reflection = F*(a*a)/max(0.000001,4.0*D*D*G);
            direct += (base*(1.0-metal)*(1.0-F)+reflection)*dotL*amplitude*energy.rgb/3.14159265;
        }
        float3 r = reflect(-v,n);
        float sky = smoothstep(-0.65,0.9,r.y);
        float strip = powr(saturate(1.0-abs(r.x+0.48)*2.1),3.0)*(1.0-rough);
        float3 env = mix(float3(0.045,0.06,0.1),float3(0.95,1.02,1.25),sky);
        if (u.maps.w > 0.0) {
            float2 uv = float2(0.5+(atan2(r.z,r.x)+u.optics.z)/6.2831853,acos(clamp(r.y,-1.0,1.0))/3.14159265);
            float lod = rough*float(max(1u,environment.get_num_mip_levels())-1u);
            env = pow(max(float3(0),environment.sample(smp,uv,level(lod)).rgb),float3(2.2))*u.maps.w;
            strip = 0.0;
        }
        float ao = u.effects.x>0.5 ? mix(1.0,occlusion.sample(smp,f.uv).r,u.options.w) : orm.r;
        float3 indirect = (base*(0.31+0.35*(n.y+1.0))*(1.0-metal)+env*f0)*u.surface.z*ao;
        float edge = powr(1.0-nv,3.0)*u.surface.w;
        float3 fill = ry(rx(float3(0,0,1),-u.fill.y),u.fill.x);
        float3 lit = direct + indirect + f0*strip*1.9 + edge*float3(0.55,0.78,1.05);
        lit += base*(u.fillColor.rgb*saturate(dot(n,fill))*u.fill.z + u.maps.z);
        lit += u.glow.rgb*u.glow.w*pow(max(float3(0.0),emissive.sample(smp,f.uv).rgb),float3(2.2));
        lit = clamp(lit*u.back.w,0.0,1000000.0);
        float3 mapped = (lit*(2.51*lit+0.03))/(lit*(2.43*lit+0.59)+0.14);
        return float4(pow(saturate(mapped),float3(1.0/2.2))*opacity,opacity);
    }
    """
}

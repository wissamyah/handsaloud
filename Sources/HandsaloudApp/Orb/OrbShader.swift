/// The orb is drawn entirely by this Metal source, compiled when the app starts.
///
/// Three passes: the orb and its particles in high dynamic range, a blur for the
/// glow, and a final blend that keeps the surroundings transparent.
enum OrbShader {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float4 primary;     // state colour
        float4 secondary;   // its companion
        float4 sound;       // level, low, mid, high
        float4 motion;      // time, turn, energy, calm (1 when Reduce Motion is on)
        float4 shape;       // listen, think, speak, ask
        float4 aim;         // direction x and y, strength, radius
        float4 view;        // width, height, particle size, light background
        float4 impact;      // push, tension, number of strikes, flash
        float4 waveAge;     // four shockwaves, 0 to 1
        float4 wavePower;
        float4 shake;       // offset x and y, flow, asleep
    };

    // MARK: Noise

    static float hash(float3 p) {
        p = fract(p * float3(0.1031, 0.1030, 0.0973));
        p += dot(p, p.yxz + 33.33);
        return fract((p.x + p.y) * p.z);
    }

    static float noise(float3 p) {
        float3 i = floor(p), f = fract(p);
        f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
        return mix(mix(mix(hash(i), hash(i + float3(1,0,0)), f.x), mix(hash(i + float3(0,1,0)), hash(i + float3(1,1,0)), f.x), f.y),
                   mix(mix(hash(i + float3(0,0,1)), hash(i + float3(1,0,1)), f.x), mix(hash(i + float3(0,1,1)), hash(i + float3(1,1,1)), f.x), f.y), f.z);
    }

    static float fbm(float3 p) {
        float value = 0.0, size = 0.5;
        for (int i = 0; i < 4; i++) {
            value += size * noise(p);
            p = p * 2.03 + float3(17.1, 9.2, 4.7);
            size *= 0.5;
        }
        return value;
    }

    // Bright threads where the noise crosses its middle value.
    static float threads(float3 p, float sharpness) {
        float n = 1.0 - abs(fbm(p) * 2.0 - 0.94);
        return pow(saturate(n), sharpness);
    }

    static float3 turnY(float3 p, float a) { float s = sin(a), c = cos(a); return float3(c * p.x + s * p.z, p.y, c * p.z - s * p.x); }
    static float3 turnX(float3 p, float a) { float s = sin(a), c = cos(a); return float3(p.x, c * p.y - s * p.z, s * p.y + c * p.z); }
    static float2 turn(float2 p, float a) { float s = sin(a), c = cos(a); return float2(c * p.x - s * p.y, s * p.x + c * p.y); }

    // MARK: Impact

    // How far the speaking surface stands out at a point of the unit sphere.
    // Deep sounds heave the whole body, vowels raise crests, and sharp consonants pull out spikes, like magnetic fluid.
    static float relief(float3 n, constant Uniforms &u) {
        float low = u.sound.y, mid = u.sound.z, high = u.sound.w, tension = u.impact.y, flow = u.shake.z;
        float3 q = turnY(n, u.motion.y * 0.7);
        float body = (noise(q * 1.5 + float3(0.0, flow * 0.45, 0.0)) - 0.5) * 2.0;
        float crest = pow(saturate((noise(q * 3.3 + float3(flow * 0.5, 0.0, 4.0)) - 0.42) * 2.0), 1.6);
        float spike = pow(saturate((noise(q * 7.5 - float3(0.0, flow * 0.6, 2.0)) - 0.47) * 2.3), 2.2);
        float height = body * low * 0.15 + crest * (mid * 0.24 + tension * 0.10) + spike * (0.10 * mid + 0.30 * high + 0.24 * tension);
        // Shockwaves race around the surface from where each strike landed.
        for (int i = 0; i < 4; i++) {
            if (u.waveAge[i] >= 1.0) continue;
            float s = float(i) * 2.1 + 0.7;
            float3 pole = normalize(float3(cos(s), 0.6 * sin(s * 1.7), 0.75));
            float away = acos(clamp(dot(n, pole), -1.0, 1.0)) - u.waveAge[i] * 3.6;
            height += u.wavePower[i] * (1.0 - u.waveAge[i]) * (0.12 * exp(-away * away * 34.0) - 0.05 * exp(-(away + 0.28) * (away + 0.28) * 34.0));
        }
        return height;
    }

    // Asleep, a few electrons keep circling the heart. Now and then one jumps to another orbit.
    static float3 electrons(float2 p, constant Uniforms &u) {
        float3 light = float3(0.0);
        float t = u.motion.x;
        for (int i = 0; i < 11; i++) {
            float s = float(i) * 5.17 + 1.0;
            float a = hash(float3(s, 1.0, 4.0)), b = hash(float3(s, 6.0, 2.0)), c = hash(float3(3.0, s, 8.0));
            float turnTime = t * 0.16 + b * 5.0, lap = floor(turnTime);
            float from = 0.26 + 0.60 * hash(float3(s, lap, 5.0)), to = 0.26 + 0.60 * hash(float3(s, lap + 1.0, 5.0));
            float leap = smoothstep(0.90, 1.0, fract(turnTime));
            float orbit = mix(from, to, leap), pace = (a > 0.5 ? 1.0 : -1.0) * (2.2 + 2.4 * b);
            float spark = 4.0 * leap * (1.0 - leap);
            for (int k = 0; k < 6; k++) {
                float angle = t * pace + c * 6.2831853 - float(k) * 0.10 * sign(pace);
                float3 place = turnX(turnY(float3(cos(angle), 0.0, sin(angle)) * orbit, a * 6.2831853), 0.35 + 2.4 * c);
                float2 gap = p - place.xy;
                float fade = pow(0.62, float(k)) * (0.45 + 0.55 * saturate(place.z + 0.5));
                // Never smaller than a pixel and a half, however small the orb is.
                float size = max(0.036 + 0.012 * b, 3.0 / u.view.y / u.aim.w);
                light += mix(mix(u.primary.rgb, u.secondary.rgb, b), float3(1.0), k == 0 ? 0.65 : 0.15) * exp(-dot(gap, gap) / (size * size)) * fade * (1.0 + 1.6 * spark);
            }
        }
        return light;
    }

    // Electricity from the heart. Every strike finds new paths, and they jump while they last.
    static float lightning(float2 p, constant Uniforms &u) {
        float r = length(p), sum = 0.0;
        float jump = floor(u.motion.x * 30.0), power = max(u.impact.w, u.impact.y * 0.55);
        if (power < 0.02) return 0.0;
        for (int i = 0; i < 6; i++) {
            float seed = u.impact.z * 1.37 + float(i) * 7.31;
            float2 way = float2(cos(hash(float3(seed, 1.0, 2.0)) * 6.2831853), sin(hash(float3(seed, 1.0, 2.0)) * 6.2831853));
            float along = dot(p, way), across = dot(p, float2(-way.y, way.x));
            float bend = (noise(float3(along * 4.5, seed, jump * 0.21)) - 0.5) * 0.42 + (noise(float3(along * 15.0, seed, jump * 1.7)) - 0.5) * 0.13;
            float reach = 0.85 + 0.55 * hash(float3(seed, 5.0, 3.0)) * power;
            float on = smoothstep(0.03, 0.14, along) * (1.0 - smoothstep(reach - 0.25, reach, r));
            float gap = abs(across - bend * saturate(along * 1.6));
            sum += on * (0.0085 / (gap + 0.0075)) * (0.45 + 0.55 * hash(float3(seed, jump, 9.0)));
        }
        return max(sum - 0.10, 0.0) * power;
    }

    // MARK: Orb

    struct QuadOut { float4 position [[position]]; float2 uv; };

    vertex QuadOut quadVertex(uint id [[vertex_id]]) {
        float2 corner = float2((id << 1) & 2, id & 2);
        QuadOut out;
        out.position = float4(corner * 2.0 - 1.0, 0.0, 1.0);
        out.uv = corner;
        return out;
    }

    // One instrument ring, tilted in space. Returns brightness; `front` tells which half faces the viewer.
    static float ring(float2 p, float radius, float tilt, float roll, float spin, float width, float arcs, float gap, float pixel, thread float &front) {
        float2 q = turn(p, roll);
        front = q.y < 0.0 ? 1.0 : 0.0;
        float squash = max(cos(tilt), 0.08);
        q.y /= squash;
        float r = length(q);
        float angle = atan2(q.y, q.x) + spin;
        // Keep the line evenly thick although the ring is squashed.
        float thin = mix(squash, 1.0, abs(q.x) / max(r, 1e-4));
        float line = 1.0 - smoothstep(width, width + pixel * 1.6, abs(r - radius) * thin);
        float part = fract(angle / 6.2831853 * arcs);
        float cut = smoothstep(0.0, 0.02, part) * (1.0 - smoothstep(gap, gap + 0.02, part));
        // Light runs along each arc and fades at its tail.
        return line * cut * (0.35 + 0.65 * pow(part / gap, 2.0));
    }

    static float ticks(float2 p, float radius, float length_, float count, float spin, float pixel) {
        float r = length(p);
        float angle = (atan2(p.y, p.x) + spin) / 6.2831853 * count;
        float across = abs(fract(angle) - 0.5) / count * 6.2831853 * r;
        float line = 1.0 - smoothstep(pixel * 0.6, pixel * 1.8, across);
        float major = fmod(floor(angle) + count * 8.0, 5.0) < 0.5 ? 1.0 : 0.45;
        return line * major * smoothstep(radius - pixel, radius, r) * (1.0 - smoothstep(radius + length_ * major, radius + length_ * major + pixel, r));
    }

    fragment float4 orbFragment(QuadOut in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
        float t = u.motion.x, spin = u.motion.y, energy = u.motion.z;
        float level = u.sound.x, low = u.sound.y, mid = u.sound.z, high = u.sound.w;
        float listen = u.shape.x, think = u.shape.y, speak = u.shape.z, ask = u.shape.w;
        float2 p = (in.uv * 2.0 - 1.0) * float2(u.view.x / u.view.y, 1.0) - u.shake.xy;
        float push = u.impact.x, tension = u.impact.y * speak;
        float pixel = 2.0 / u.view.y;
        float3 A = u.primary.rgb, B = u.secondary.rgb;

        float angle = atan2(p.y, p.x);
        float2 way = p / max(length(p), 1e-4);

        // The surface swells with sound, and leans towards whatever it is reaching for.
        float wobble = noise(float3(way * 1.7, t * 0.9)) - 0.5;
        float ripple = noise(float3(way * 5.0, t * 2.4)) - 0.5;
        float R = u.aim.w * (1.0 + 0.012 * sin(t * 1.3) + low * 0.055 + level * wobble * 0.16 + mid * ripple * 0.07);
        if (speak > 0.01) R *= 1.0 + speak * relief(float3(way, 0.0), u);
        R *= 1.0 + push;
        R *= 1.0 + u.aim.z * 0.10 * pow(saturate(dot(way, u.aim.xy)), 4.0);
        float d = length(p);

        float3 color = float3(0.0);
        float alpha = 0.0;

        // A dark halo keeps the light readable on white windows.
        float halo = exp(-max(d - R, 0.0) * 7.5);
        alpha = halo * mix(0.20, 0.42, u.view.w);

        // Glow in the air around it.
        float air = exp(-max(d - R, 0.0) * (9.0 - energy * 3.0));
        color += mix(A, B, 0.35) * air * (0.16 + 0.22 * energy + (0.35 - 0.20 * speak) * level);

        // Rays of sound leaving the edge while listening or speaking.
        float ray = noise(float3(way * 9.0, t * 1.6));
        float rays = pow(saturate(ray), 3.0) * exp(-max(d - R, 0.0) * 14.0) * step(R * 0.98, d);
        color += A * rays * (0.9 * level * (listen + speak) + 0.12);

        // Each strike throws a shockwave into the air, torn by turbulence and split into two colours.
        for (int i = 0; i < 4; i++) {
            float age = u.waveAge[i];
            if (age >= 1.0) continue;
            float torn = noise(float3(way * 3.5, float(i) * 9.0 + age * 2.0));
            float at = u.aim.w * (1.02 + 1.15 * (1.0 - pow(1.0 - age, 1.8)) + 0.10 * (torn - 0.5));
            float thick = pixel * 1.5 + 0.016 * age;
            float fall = speak * u.wavePower[i] * pow(1.0 - age, 1.7) * smoothstep(0.22, 0.62, torn) * step(R, d);
            float a = (d - at) / thick, b = (d - at + thick * 1.4) / thick;
            color += (mix(A, float3(1.0), 0.45) * exp(-a * a) + B * exp(-b * b) * 0.9 + A * exp(-abs(d - at) * 24.0) * 0.16) * fall * 1.5;
        }
        // Jets of light from the crests.
        if (speak > 0.01) {
            float jet = pow(saturate((noise(float3(way * 6.5, u.shake.z * 0.8)) - 0.42) * 2.1), 2.0);
            color += mix(A, float3(1.0), 0.3) * jet * exp(-max(d - R, 0.0) * (15.0 - 7.0 * tension)) * step(R * 0.98, d) * speak * (0.35 * level + 1.1 * tension);
        }

        if (d < R) {
            float z = sqrt(max(R * R - d * d, 0.0)) / R;
            float3 n = float3(p / R, z);
            float facing = z;

            // Look through the glass at several depths, so the threads have real parallax.
            float3 plasma = float3(0.0);
            float swirl = think * 2.4;
            for (int i = 0; i < 4; i++) {
                float depth = 1.0 - float(i) * 0.24;
                float3 q = float3(p / R, z * depth) * (0.9 + 0.22 * float(i));
                float distance_ = length(q);
                q = turnX(turnY(q, spin * (1.0 + 0.25 * float(i)) + swirl * (1.0 - distance_)), 0.42 + 0.1 * sin(t * 0.23));
                float3 bend = float3(noise(q * 1.7 + t * 0.21), noise(q * 1.7 + 5.2 - t * 0.17), noise(q * 1.7 + 9.1)) - 0.5;
                float3 s = q * (1.35 + 0.5 * high) + bend * (1.1 + 1.2 * mid);
                float thread_ = threads(s + float3(0.0, 0.0, t * 0.10), 30.0 - 6.0 * energy);
                float veil = fbm(s * 0.9 + 3.0);
                float3 tint = mix(A, B, smoothstep(0.42, 0.72, veil + 0.05 * float(i)));
                float weight = 1.0 - 0.17 * float(i);
                plasma += tint * thread_ * weight * (0.70 + 0.65 * energy + 0.55 * level);
                plasma += tint * veil * veil * 0.15 * weight * (0.5 + energy);
            }

            float3 deep = mix(B, A, 0.35) * 0.05;
            float3 inside = deep + plasma;

            // The heart: white-hot, pulsing with the voice.
            float2 heart = p / R - u.aim.xy * u.aim.z * 0.22;
            float h = length(heart);
            float beat = 0.75 + 0.65 * energy + (1.5 - 1.25 * speak) * level + 0.25 * ask * (0.5 + 0.5 * sin(t * 6.0));
            inside += mix(A, float3(1.0), 0.72) * exp(-h * h * (38.0 - 14.0 * level + 34.0 * speak)) * beat * 1.5;
            inside += A * exp(-h * h * 5.0) * 0.36 * beat;

            // The struck surface: real relief, lit like liquid metal, with white heat on the crests.
            if (speak > 0.01) {
                float here = relief(n, u);
                float3 side = normalize(cross(n, float3(0.13, 0.97, 0.21))), upward = cross(side, n);
                float slopeA = (relief(normalize(n + side * 0.035), u) - here) / 0.035, slopeB = (relief(normalize(n + upward * 0.035), u) - here) / 0.035;
                float3 bump = normalize(n - (side * slopeA + upward * slopeB) * 1.15);
                float glint = pow(saturate(dot(bump, normalize(float3(-0.45, 0.62, 0.64)))), 26.0);
                float under = pow(saturate(dot(bump, normalize(float3(0.62, -0.55, 0.45)))), 12.0);
                float grazing = pow(1.0 - saturate(bump.z), 2.2);
                float heat = saturate(here * 4.2);
                inside *= 1.0 - speak * (0.30 + 0.45 * saturate(0.4 - here * 3.0) * saturate(level * 1.4));
                inside += speak * (mix(A, float3(1.0), 0.75) * glint * (0.35 + 0.75 * level) + B * under * (0.25 + 0.9 * level)
                    + mix(B, A, 0.5) * grazing * (0.20 + 0.40 * level) + mix(A, float3(1.0), 0.35) * heat * heat * (0.18 + 0.55 * tension));
            }

            if (u.shake.w > 0.01) inside += electrons(p / R, u) * u.shake.w * (0.85 + 0.15 * sin(t * 1.9));

            // Glass: a bright rim, a soft highlight and a hint of split colour.
            float rim = pow(1.0 - facing, 2.6);
            float edge = smoothstep(0.86, 0.985, d / R) * (1.0 - smoothstep(0.985, 1.0, d / R));
            inside += mix(A, B, 0.5 + 0.5 * sin(angle * 2.0 + t * 0.5)) * rim * (0.75 + 0.5 * energy);
            inside += mix(A, float3(1.0), 0.55) * edge * 0.55;
            float shine = pow(saturate(dot(n, normalize(float3(-0.45, 0.62, 0.64)))), 34.0);
            float bounce = pow(saturate(dot(n, normalize(float3(0.55, -0.68, 0.48)))), 14.0);
            inside += mix(A, float3(1.0), 0.35) * shine * 0.30 * (1.0 - 0.8 * speak) + B * bounce * 0.22;

            float cover = 1.0 - smoothstep(R - pixel * 1.5, R, d);
            color = mix(color, inside, cover);
            alpha = mix(alpha, 0.90, cover);
        }

        if (speak > 0.01) {
            float bolt = lightning(p / u.aim.w, u) * speak;
            color += mix(A, float3(1.0), 0.5) * bolt * 1.7;
        }

        // Instrument rings. They tighten when thinking and open when listening.
        float open = 1.0 + 0.05 * listen + 0.06 * level + 1.5 * push * speak;
        float front;
        float visible = 0.55 + 0.6 * energy;
        float r1 = ring(p, u.aim.w * 1.32 * open, 1.16 - 0.35 * think, 0.42, spin * 2.2, pixel * 0.9, 3.0, 0.72, pixel, front);
        color += A * r1 * visible * 1.5 * ((front > 0.5 || d > R) ? 1.0 : 0.12);
        float r2 = ring(p, u.aim.w * 1.50 * open, 1.24 - 0.5 * think, -0.62, -spin * 1.6, pixel * 0.7, 2.0, 0.58, pixel, front);
        color += B * r2 * visible * 1.5 * ((front > 0.5 || d > R) ? 1.0 : 0.12);

        // A flat dial that turns slowly, with a sweep of light while thinking.
        // While speaking, the dial is a live meter of the voice.
        float meter = noise(float3(way * 7.0, u.shake.z * 1.6)) * mix(low, high, 0.5 + 0.5 * way.y) * speak;
        float dial = ticks(p, u.aim.w * (1.62 + 0.9 * push * speak), u.aim.w * (0.050 + 0.10 * level + 0.42 * meter * meter), 120.0, spin * 0.5, pixel);
        float sweep = pow(0.5 + 0.5 * cos(angle - spin * 7.0), 10.0);
        color += mix(A, B, 0.3) * dial * (0.16 + 0.24 * energy + 1.5 * think * sweep + 0.9 * level + 0.5 * ask);

        // Waiting for an answer: rings leave the orb like a held breath.
        if (ask > 0.01) {
            float wave = fract(t * 0.55);
            float ringAt = R * (1.0 + wave * 0.75);
            color += A * ask * (1.0 - wave) * 0.9 * (1.0 - smoothstep(pixel, pixel * 4.0, abs(d - ringAt)));
        }

        // Never cut the glow at the edge of the window.
        float2 inset = 1.0 - abs(in.uv * 2.0 - 1.0);
        float fade = smoothstep(0.0, 0.16, min(inset.x, inset.y));
        // Asleep, only the middle is drawn, so the glow ends before that.
        fade *= mix(1.0, 1.0 - smoothstep(0.20, 0.36, length(in.uv * 2.0 - 1.0)), u.shake.w);
        return float4(color * fade, saturate(alpha * fade));
    }

    // MARK: Particles

    struct DotOut { float4 position [[position]]; float size [[point_size]]; float4 color; };

    vertex DotOut dotVertex(uint id [[vertex_id]], constant Uniforms &u [[buffer(0)]], constant float &count [[buffer(1)]]) {
        float i = float(id) + 0.5;
        float t = u.motion.x, spin = u.motion.y, energy = u.motion.z;
        float listen = u.shape.x, think = u.shape.y, speak = u.shape.z;
        float seed = hash(float3(i * 0.37, i * 0.11, 7.0)), seed2 = hash(float3(i * 0.17, 3.0, i * 0.23));

        // Even points on a sphere.
        float y = 1.0 - 2.0 * i / count;
        float round_ = sqrt(max(1.0 - y * y, 0.0));
        float turnBy = i * 2.39996323;
        float3 shell = float3(cos(turnBy) * round_, y, sin(turnBy) * round_);

        float swell = noise(shell * 2.2 + float3(0.0, t * 0.7, 0.0));
        float reach = 1.07 + 0.05 * seed + 0.16 * swell * energy;
        // Listening pulls waves inward from outside; speaking pushes them out from the middle.
        float band = sin(shell.y * 9.0 + t * (listen > speak ? 5.0 : -7.0));
        reach += u.sound.x * (0.16 + 0.26 * swell) + u.sound.z * 0.10 * band;
        // Shockwaves sweep the cloud outwards, and some of it is torn loose.
        float hit = 0.0;
        for (int i = 0; i < 4; i++) {
            float age = u.waveAge[i];
            if (age >= 1.0) continue;
            float away = reach - (1.0 + age * 1.1);
            hit += u.wavePower[i] * (1.0 - age) * exp(-away * away * 16.0);
            float loose = step(0.80, fract(seed2 * 7.0 + float(i) * 0.37));
            reach += speak * loose * u.wavePower[i] * (0.25 + 0.75 * seed) * age * (1.0 - age) * 3.0;
        }
        hit *= speak;
        reach += hit * (0.22 + 0.30 * seed) + u.impact.x * speak;
        float3 a = turnX(turnY(shell * reach, spin * 1.3 + hit * 0.25 * (seed - 0.5)), 0.35);

        // Thinking gathers the cloud into a spinning disc.
        float lane = 1.12 + 0.62 * pow(seed, 1.4);
        float orbit = turnBy + spin * (5.2 / (lane * lane));
        float3 disc = float3(cos(orbit) * lane, (seed2 - 0.5) * 0.10, sin(orbit) * lane);
        disc = turnX(disc, 0.42 + 0.08 * sin(t * 0.6));
        float3 place = mix(a, disc, smoothstep(0.0, 1.0, saturate(think * 1.6 - seed * 0.6)));

        // Reaching: part of the cloud streams towards the target.
        float stream = step(0.62, seed) * u.aim.z;
        float along = fract(seed2 + t * 0.9);
        float2 side = float2(-u.aim.y, u.aim.x) * (seed - 0.81) * (1.2 - along);
        float3 comet = float3(u.aim.xy * (0.9 + along * 1.15) + side, 0.25);
        place = mix(place, comet, stream);

        float depth = 1.0 / (1.0 - place.z * 0.22);
        float2 screen = place.xy * u.aim.w * depth;
        DotOut out;
        screen += u.shake.xy;
        out.position = float4(screen.x * u.view.y / u.view.x, screen.y, 0.0, 1.0);
        // The orb hides what passes behind it.
        float hidden = place.z < 0.0 ? smoothstep(0.90, 1.02, length(screen) / u.aim.w) : 1.0;
        float near = saturate(place.z * 0.5 + 0.6);
        float twinkle = 0.65 + 0.35 * sin(t * (1.0 + 3.0 * seed) + seed2 * 40.0);
        float bright = hidden * near * twinkle * (0.20 + 0.45 * energy + 0.8 * u.sound.x + 0.35 * stream + 1.6 * hit);
        bright *= mix(1.0, 1.0 - along, stream);
        float3 tint = mix(u.primary.rgb, u.secondary.rgb, seed2);
        tint = mix(tint, float3(1.0), 0.25 * step(0.9, seed));
        out.size = u.view.z * (0.8 + 1.5 * seed * seed) * depth * (1.0 + 0.7 * hit);
        float2 inset = 1.0 - abs(out.position.xy);
        out.color = float4(tint * bright * smoothstep(0.0, 0.16, min(inset.x, inset.y)), 1.0);
        return out;
    }

    fragment float4 dotFragment(DotOut in [[stage_in]], float2 at [[point_coord]]) {
        float r = length(at - 0.5) * 2.0;
        float glow = exp(-r * r * 4.0) * (1.0 - smoothstep(0.8, 1.0, r));
        return float4(in.color.rgb * glow, glow * 0.12 * max(in.color.r, max(in.color.g, in.color.b)));
    }

    // MARK: Final blend

    fragment float4 blendFragment(QuadOut in [[stage_in]], texture2d<float> scene [[texture(0)]], texture2d<float> tight [[texture(1)]], texture2d<float> wide [[texture(2)]], constant float &contained [[buffer(0)]]) {
        constexpr sampler smooth(filter::linear, address::clamp_to_edge);
        float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
        float4 base = scene.sample(smooth, uv);
        float3 bloom = tight.sample(smooth, uv).rgb * 0.30 + wide.sample(smooth, uv).rgb * 0.45;
        float2 inset = 1.0 - abs(in.uv * 2.0 - 1.0);
        float fade = smoothstep(0.0, 0.22, min(inset.x, inset.y));
        // In the notch the glow ends inside the black, so no edge shows.
        fade *= mix(1.0, 1.0 - smoothstep(0.076, 0.102, length(in.uv * 2.0 - 1.0)), contained);
        float3 light = (base.rgb + bloom) * fade;
        // Bright areas roll off to white while keeping their hue.
        float peak = max(light.r, max(light.g, light.b));
        float3 mapped = light * ((1.0 - exp(-peak * 1.15)) / max(peak, 1e-4));
        mapped = mix(mapped, float3(1.0), smoothstep(1.5, 5.0, peak) * 0.92);
        float strongest = max(mapped.r, max(mapped.g, mapped.b));
        float alpha = saturate(max(base.a * fade, strongest * 0.92));
        // A little noise hides banding in the dark gradients.
        float grain = (hash(float3(in.position.xy, 1.0)) - 0.5) / 255.0;
        return float4(min(mapped + grain * alpha, alpha), alpha);
    }
    """
}

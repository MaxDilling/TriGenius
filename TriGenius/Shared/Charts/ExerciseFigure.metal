#include <metal_stdlib>
using namespace metal;

// The exercise figure, raymarched: body, clothing, muscles and machines are one distance
// field, so what covers what is decided per pixel and no pose needs a drawing order.
// Joints melt into each other (`join`), the outline is where a ray just misses a nearer
// surface, and muscles are flat patches in the body part's own coordinates.
//
// `FigureScene.uniforms` writes `Uniforms` in this order, every field a float4.

struct Side {
    float4 shoulder, elbow, hand /* w: flat palm */, hip, knee, ankle;
    float4 upperArmFront, forearmBack, thighFront, shinFront, toes, instep, grip, knuckles, deltoidTop, deltoidEnd;
};
struct Block { float4 center /* w: metal */, half_ /* w: angle */; };
struct Rod { float4 a /* w: radius */, b /* w: dark */; };

struct Uniforms {
    float4 right, up, toward;
    float4 frame;      // centre in (right, up), metres per pixel
    float4 floor_;     // centre x z, radii
    float4 counts;     // bells, blocks, rods, barbell
    float4 outline, skin, shirt, shorts, sock, shoe, hair, metal, plate, pad, floorColor, heavy;
    float4 muscles[17]; // x: 2 primary, 1 secondary, in `GarminMuscle.allCases` order
    float4 pelvis /* w: twist */, trunkUp /* w: flex */, trunkFront /* w: curl */, trunkSide /* w: lean */, shoulders /* w: shrug */, chestUp, head, headFront, headUp, bar;
    Side sides[2];
    Rod bells[2];      // centre, axis
    Block blocks[12];
    Rod rods[16];
};

enum Muscle { calves, hamstrings, quads, glutes, abductors, hips, adductors, lowerBack, abs_, obliques, lats, traps, shoulders, chest, biceps, triceps, forearm };
// Paired parts: + 0 near side, + 1 far side.
enum Part { trunkPart = 1, neckPart, headPart, thighPart = 10, shinPart = 12, footPart = 14, upperArmPart = 20, forearmPart = 22, handPart = 24, metalPart = 30, platePart, padPart };

static float join(float a, float b, float k) { float h = max(k - abs(a - b), 0.) / k; return min(a, b) - h * h * k * .25; }
static float ellipsoid(float3 p, float3 r) {
    float a = length(p / r), b = length(p / (r * r));
    return a < 1e-4 ? -min(r.x, min(r.y, r.z)) : a * (a - 1.) / b;
}
static float cone(float3 p, float3 a, float3 b, float r1, float r2) {
    float3 d = b - a; float h = saturate(dot(p - a, d) / dot(d, d));
    return length(p - a - d * h) - mix(r1, r2, h);
}
/// The same on a surface: how a muscle's patch is drawn.
static float strip(float2 p, float2 a, float2 b, float r1, float r2) {
    float2 d = b - a; float h = saturate(dot(p - a, d) / dot(d, d));
    return length(p - a - d * h) - mix(r1, r2, h);
}
static float box(float3 p, float3 b, float r) { float3 q = abs(p) - b + r; return length(max(q, 0.)) + min(max(q.x, max(q.y, q.z)), 0.) - r; }
/// A cylinder given the distance along and across its axis.
static float cylinder(float along, float across, float h, float r, float e) {
    float2 d = float2(across - r, abs(along) - h) + e;
    return min(max(d.x, d.y), 0.) + length(max(d, 0.)) - e;
}
static float inside(float d) { return 1. - smoothstep(-.001, .001, d); }
static float line(float x, float at) { return 1. - smoothstep(.0025, .0055, abs(x - at)); }
static float3 axes(float3 v, float3 x, float3 y, float3 z) { return float3(dot(v, x), dot(v, y), dot(v, z)); }

struct Figure {
    constant Uniforms &u;
    /// What the last `distance` was closest to.
    int part;
    /// How close the last ray came to the figure.
    float miss;

    void take(thread float &best, float d, int id) { if (d < best) { best = d; part = id; } }

    float3 inTrunk(float3 p) {
        p -= u.pelvis.xyz;
        float x = dot(p, u.trunkFront.xyz), y = dot(p, u.trunkUp.xyz), z = dot(p, u.trunkSide.xyz);
        float2 b = float2(u.trunkFront.w, u.trunkSide.w); float bent = length(b);
        if (bent > 1e-4 && y > 0.) { // the bent spine laid out straight
            b /= bent;
            float r = .5 / bent, s = dot(float2(x, z), b), a = min(atan2(y, r - s), bent), ds = s - r * (1. - cos(a)), dy = y - r * sin(a);
            float2 shift = b * (ds * cos(a) - dy * sin(a) - s);
            x += shift.x; z += shift.y; y = r * a + ds * sin(a) + dy * cos(a);
        }
        float t = u.pelvis.w * saturate(y / .5), c = cos(t), s = sin(t);
        return float3(x * c + z * s, y, z * c - x * s);
    }

    // `ExercisePose.Trunk.distance` is this on the CPU: change both together.
    float trunk(float3 q) {
        float flex = u.trunkUp.w;
        float3 m = float3(q.xy, abs(q.z));
        float d = ellipsoid(q - float3(.005, .36, 0), float3(.112, .18, .172));
        d = join(d, ellipsoid(q - float3(.005, .17, 0), float3(.086, .2, .126)), .08);
        d = join(d, ellipsoid(q - float3(.006 + .008 * flex, .015 + .014 * flex, 0), float3(.092 - .008 * flex, .108 - .018 * flex, .134)), .17);
        float3 buttock = float3(q.xy, sqrt(q.z * q.z + .0016));
        d = join(d, ellipsoid(buttock - float3(-.012 + .03 * flex, .005 + .03 * flex, .065), float3(.074, .085, .078) * (1. - .12 * flex)), .1);
        return join(d, cone(m, float3(-.008, .53, 0), float3(-.004, .478 + u.shoulders.w, .16), .05, .056), .09);
    }

    // Far from a part, a bound on its distance stands in for its shape: most steps of
    // most rays are nowhere near most parts.

    float head(float3 p) {
        float off = length(p - u.head.xyz);
        if (off > .3) return off - .14;
        float3 h = axes(p - u.head.xyz, u.headFront.xyz, u.headUp.xyz, cross(u.headFront.xyz, u.headUp.xyz));
        float d = join(ellipsoid(h, float3(.096, .104, .086)), ellipsoid(h - float3(.026, -.055, 0), float3(.06, .06, .054)), .05);
        d = min(d, ellipsoid(float3(h.xy, abs(h.z)) - float3(-.008, -.024, .084), float3(.018, .027, .014)));
        d = join(d, ellipsoid(h - float3(-.034, -.012, 0), float3(.082, .108, .089)), .03);
        return join(d, ellipsoid(h - float3(.03, .075, 0), float3(.068, .042, .062)), .03);
    }

    float hand(float3 p, int i) {
        constant Side &s = u.sides[i];
        float3 w = p - s.hand.xyz;
        float off = length(w);
        if (off > .32) return off - .19;
        if (s.hand.w > .5) { // flat: a palm that widens to the knuckles, four fingers, the thumb toward the midline
            w.z *= i == 0 ? -1. : 1.;
            float d = join(cone(w, float3(-.005, .006, 0), float3(.03, -.008, 0), .029, .021),
                           box(float3(w.x - .05, w.y + .0135 - .05 * max(.05 - w.x, 0.), w.z / (.82 + 2.2 * clamp(w.x, 0., .085))), float3(.04, .0135, .041), .013), .025);
            const float tips[4] = {.128, .15, .158, .148};
            for (int j = 0; j < 4; j++) {
                float z = 1.5 - j;
                float3 mid = float3(.115, -.012, z * .026);
                d = join(d, min(cone(w, float3(.078, -.013, z * .0205), mid, .0115, .0105), cone(w, mid, float3(tips[j], -.0195, z * .03), .0105, .0085)), .006);
            }
            float3 thumb = float3(.055, -.014, .06);
            return join(d, min(cone(w, float3(.018, -.012, .028), thumb, .015, .012), cone(w, thumb, float3(.088, -.0185, .071), .012, .0095)), .014);
        }
        float3 q = axes(w, s.grip.xyz, s.knuckles.xyz, cross(s.grip.xyz, s.knuckles.xyz));
        float d = join(box(q - float3(0, .004, 0), float3(.042, .036, .031), .024), cone(q, float3(0, -.055, 0), float3(0, -.02, 0), .026, .03), .03);
        if (u.counts.x > 0. && i == 1) q.z = -q.z;
        return min(d, cone(q, float3(.026, -.03, .012), float3(.045, .012, .026), .0145, .012));
    }

    float body(float3 p, thread float &best) {
        float d = trunk(inTrunk(p));
        take(best, d, trunkPart);
        float neck = cone(p, u.shoulders.xyz - u.chestUp.xyz * .02, u.head.xyz - u.headUp.xyz * .05, .052, .046);
        take(best, neck, neckPart);
        d = join(d, neck, .04);
        float skull = head(p);
        take(best, skull, headPart);
        d = join(d, skull, .015);
        for (int i = 0; i < 2; i++) {
            d = leg(p, i, d, best);
            best = min(best, d); // an arm close to the melted hips does not colour them
            d = arm(p, i, d, best);
        }
        return d;
    }

    float leg(float3 p, int i, float d, thread float &best) {
        constant Side &s = u.sides[i];
        float3 hip = s.hip.xyz, knee = s.knee.xyz, ankle = s.ankle.xyz, front = s.thighFront.xyz, shinFront = s.shinFront.xyz;
        float bound = min(cone(p, hip, knee, .1, .08), min(cone(p, knee, ankle, .08, .06), length(p - ankle) - .2));
        if (bound > .15) return min(d, bound);
        float thigh = cone(p, hip, knee, .073, .056);
        thigh = join(thigh, cone(p, mix(hip, knee, .3) + front * .018, mix(hip, knee, .75) + front * .012, .07, .05), .04);
        thigh = min(thigh, max(cone(p, hip, mix(hip, knee, .52) + front * .012, .074, .071), dot(p - hip, normalize(knee - hip)) - .215));
        take(best, thigh, thighPart + i);
        float shin = join(cone(p, knee, ankle, .049, .034), cone(p, mix(knee, ankle, .2) - shinFront * .022, mix(knee, ankle, .48) - shinFront * .014, .042, .034), .07);
        take(best, shin, shinPart + i);
        d = join(d, join(thigh, shin, .06), mix(.13, .004, smoothstep(.12, .3, length(p - hip))));

        float3 f = axes(p - ankle, s.toes.xyz, s.instep.xyz, normalize(cross(s.toes.xyz, s.instep.xyz)));
        float shoe = max(cone(float3(f.xy, f.z * .85), float3(-.022, -.035, 0), float3(.145, -.052, 0), .05, .036), -(f.y + .078));
        shoe = join(shoe, cone(p, ankle - normalize(ankle - knee) * .032, ankle + s.toes.xyz * .03 - s.instep.xyz * .025, .04, .043), .035);
        take(best, shoe, footPart + i);
        return min(d, shoe);
    }

    float arm(float3 p, int i, float d, thread float &best) {
        constant Side &s = u.sides[i];
        float3 shoulder = s.shoulder.xyz, elbow = s.elbow.xyz, wrist = s.hand.xyz;
        float bound = min(cone(p, shoulder, elbow, .08, .07), min(cone(p, elbow, wrist, .07, .05), length(p - wrist) - .19));
        if (bound > .15) return min(d, bound);
        float upper = join(cone(p, shoulder, elbow, .052, .039), ellipsoid(p - mix(shoulder, elbow, .14), float3(.058)), .03);
        upper = min(upper, max(cone(p, shoulder, mix(shoulder, elbow, .5), .058, .061), dot(p - shoulder, normalize(elbow - shoulder)) - .14));
        take(best, upper, upperArmPart + i);
        float lower = join(cone(p, elbow, wrist - normalize(wrist - elbow) * .03, .039, .027), cone(p, mix(elbow, wrist, .15), mix(elbow, wrist, .4), .043, .036), .03);
        take(best, lower, forearmPart + i);
        float fist = hand(p, i);
        take(best, fist, handPart + i);
        return join(d, join(join(upper, lower, .02), fist, .02), mix(.095, .004, smoothstep(.06, .145, length(p - shoulder))));
    }

    float distance(float3 p) {
        float best = 1e9;
        float d = body(p, best);
        if (u.counts.w > 0.) {
            float3 q = p - u.bar.xyz; q.z = abs(q.z);
            float r = length(q.xy);
            take(d, min(min(cylinder(q.z, r, .62, .014, .002), cylinder(q.z - .81, r, .19, .025, .004)), cylinder(q.z - .61, r, .012, .042, .004)), metalPart);
        }
        for (int i = 0; i < int(u.counts.x); i++) {
            float3 q = p - u.bells[i].a.xyz;
            float along = dot(q, u.bells[i].b.xyz), r = length(q - u.bells[i].b.xyz * along);
            take(d, cylinder(along, r, .09, .015, .002), metalPart);
            take(d, cylinder(abs(along) - .105, r, .034, .066, .01), platePart);
        }
        for (int i = 0; i < int(u.counts.y); i++) {
            constant Block &b = u.blocks[i];
            float3 q = p - b.center.xyz; float c = cos(b.half_.w), s = sin(b.half_.w);
            bool isMetal = b.center.w > .5;
            take(d, box(float3(q.x * c + q.y * s, q.y * c - q.x * s, q.z), b.half_.xyz, isMetal ? .005 : .02), isMetal ? metalPart : padPart);
        }
        for (int i = 0; i < int(u.counts.z); i++) take(d, cone(p, u.rods[i].a.xyz, u.rods[i].b.xyz, u.rods[i].a.w, u.rods[i].a.w), u.rods[i].b.w > .5 ? platePart : metalPart);
        return d;
    }

    float3 normal(float3 p) {
        float2 e = float2(1, -1) * .011;
        return normalize(e.xyy * distance(p + e.xyy) + e.yyx * distance(p + e.yyx) + e.yxy * distance(p + e.yxy) + e.xxx * distance(p + e.xxx));
    }

    // MARK: Colour

    float3 worked(float3 c, Muscle m, float amount) {
        float level = u.muscles[m].x;
        return level > .5 ? mix(c, level > 1.5 ? u.heavy.xyz : mix(u.skin.xyz, u.heavy.xyz, .36), amount) : c;
    }

    static float gluteus(float2 q) {
        return max(join(strip(q, float2(.062, .03), float2(.085, -.04), .05, .052), strip(q, float2(.08, .02), float2(.172, -.02), .045, .045), .03), .004 - q.x);
    }

    float3 thighMuscles(float3 p, int i, float3 c) {
        constant Side &s = u.sides[i];
        float3 ax = normalize(s.knee.xyz - s.hip.xyz), q = p - s.hip.xyz, t = inTrunk(p);
        float along = dot(q, ax), x = dot(q, s.thighFront.xyz), z = dot(q, cross(ax, s.thighFront.xyz)) * (i == 0 ? 1. : -1.);
        float angle = atan2(z, x), r = min(length(float2(x, z)), .085);
        float2 f = float2(angle * r, along), h = float2((M_PI_F - abs(angle)) * r, along);
        float glute = t.x < .07 ? gluteus(float2(abs(t.z) + max(t.x + .03, 0.) * .8, t.y)) : 1.;
        float rectus = strip(f, float2(.004, .1), float2(.002, .35), .034, .02);
        float outer = max(strip(f, float2(.072, .14), float2(.048, .34), .034, .024), .003 - rectus);
        float inner = max(strip(f, float2(-.056, .2), float2(-.04, .36), .014, .026), .003 - rectus);
        // Placed on the thigh, below the crease: on the trunk it would slide along a folded leg.
        c = worked(c, hips, inside(max(strip(f, float2(.008, .115), float2(-.012, .175), .04, .026), length(float2(x, z)) - .105)));
        c = worked(c, quads, inside(min(rectus, min(outer, inner))));
        c = worked(c, hamstrings, inside(max(max(strip(h, float2(.034, .15), float2(.034, .33), .036, .022), .0025 - h.x), .005 - glute)));
        c = worked(c, adductors, inside(max(max(strip(f, float2(-.105, .08), float2(-.09, .28), .03, .014), .006 - inner), .005 - glute)));
        c = worked(c, abductors, inside(max(strip(f, float2(.128, -.01), float2(.118, .1), .036, .02), .006 - glute)));
        return worked(c, glutes, inside(glute));
    }

    float3 upperArmMuscles(float3 p, int i, float3 c) {
        constant Side &s = u.sides[i];
        float3 ax = normalize(s.elbow.xyz - s.shoulder.xyz), q = p - s.shoulder.xyz, b = s.upperArmFront.xyz;
        float t = dot(q, ax);
        float2 r = float2(dot(q, b), dot(q, cross(ax, b)));
        float angle = abs(atan2(r.y, r.x)), l = length(r);
        // Measured on the arm, not on the wider sleeve, which would split the patch.
        float deltoid = cone(p - (q - ax * t) * (1. - min(1., .046 / max(l, 1e-4))) * smoothstep(-.02, .05, t) * (1. - smoothstep(.075, .11, l)),
                             s.deltoidTop.xyz, s.deltoidEnd.xyz, .06, .028);
        // Beyond the arm lies the trunk, which these two must not run on to.
        float off = max(.004 - deltoid, l - .068);
        c = worked(c, biceps, inside(max(max(strip(float2(angle * .045, t), float2(.024, .09), float2(.02, .22), .021, .013), .002 - angle * .045), off)));
        c = worked(c, triceps, inside(max(strip(float2((M_PI_F - angle) * .045, t), float2(0, .085), float2(0, .225), .054, .032), off)));
        return worked(c, shoulders, inside(deltoid));
    }

    float3 trunkColor(float3 p) {
        float3 q = inTrunk(p);
        float2 b = float2(abs(q.z), q.y);
        float3 c = q.y < .105 ? u.shorts.xyz : u.shirt.xyz;
        if (q.x < 0.) {
            float trap = join(strip(b, float2(0, .5), float2(0, .3), .05, .006), strip(b, float2(.02, .505), float2(.13, .49), .035, .02), .04);
            float erector = max(strip(b, float2(.03, .27), float2(.036, .14), .012, .032), .0035 - b.x);
            float lat = join(strip(b, float2(.125, .39), float2(.05, .225), .04, .012), strip(b, float2(.07, .34), float2(.12, .38), .03, .03), .04);
            c = worked(c, traps, inside(trap));
            c = worked(c, lats, inside(max(max(lat, .007 - trap), .007 - erector)));
            c = worked(c, lowerBack, inside(erector));
        }
        if (q.x > -.03) {
            c = worked(c, chest, inside(max(strip(b, float2(.045, .405), float2(.125, .425), .05, .036), .003 - b.x)));
            float row = fract((q.y - .16) / .062) * .062;
            c = worked(c, abs_, inside(max(max(strip(b, float2(.034, .14), float2(.043, .315), .032, .04), .0025 - b.x), .002 - abs(row - .031))));
        }
        c = worked(c, obliques, inside(strip(float2(atan2(b.x, q.x) * .125, q.y), float2(.142, .155), float2(.172, .275), .04, .03)));
        if (q.y > .35) c = upperArmMuscles(p, q.z > 0. ? 0 : 1, c);
        if (q.y < .1) c = thighMuscles(p, q.z > 0. ? 0 : 1, c);
        return mix(c, u.outline.xyz, .7 * line(q.y, .105));
    }

    float3 handColor(float3 p, int i) {
        constant Side &s = u.sides[i];
        float3 w = p - s.hand.xyz;
        if (s.hand.w > .5) { // the gaps between the fingers
            float r = abs(w.z) / (.0205 + .0055 * clamp((w.x - .078) / .037, 0., 2.));
            return mix(u.skin.xyz, u.outline.xyz, .6 * (1. - smoothstep(.05, .11, min(r, abs(r - 1.)))) * smoothstep(.074, .084, w.x) * step(abs(w.z), .052));
        }
        float a = dot(w, s.grip.xyz);
        return mix(u.skin.xyz, u.outline.xyz, .5 * max(line(a, 0.), max(line(a, .021), line(a, -.021))) * smoothstep(-.008, 0., dot(w, s.knuckles.xyz)));
    }

    float3 color(float3 p, int id) {
        if (id == metalPart) return u.metal.xyz;
        if (id == platePart) return u.plate.xyz;
        if (id == padPart) return u.pad.xyz;
        if (id == trunkPart) return trunkColor(p);
        if (id == neckPart) return dot(p - u.shoulders.xyz, u.chestUp.xyz) < .052 ? u.shirt.xyz : u.skin.xyz;
        if (id == headPart) {
            float3 h = axes(p - u.head.xyz, u.headFront.xyz, u.headUp.xyz, cross(u.headFront.xyz, u.headUp.xyz));
            bool ear = length((float3(h.xy, abs(h.z)) - float3(-.008, -.024, .09)) / float3(.022, .031, .016)) < 1.;
            bool face = h.x > .012 && h.y < .048 - max(0., .06 - h.x) * .5;
            return ear || face || h.y < -.088 + h.x * .3 ? u.skin.xyz : u.hair.xyz;
        }
        int i = id % 2;
        constant Side &s = u.sides[i];
        if (id < shinPart) return thighMuscles(p, i, dot(p - s.hip.xyz, normalize(s.knee.xyz - s.hip.xyz)) < .216 ? u.shorts.xyz : u.skin.xyz);
        if (id < footPart) {
            float3 ax = normalize(s.ankle.xyz - s.knee.xyz), q = p - s.knee.xyz, b = s.shinFront.xyz;
            float t = dot(q, ax), a = (M_PI_F - abs(atan2(dot(q, cross(ax, b)), dot(q, b)))) * .05;
            float3 c = worked(u.skin.xyz, calves, inside(max((length((float2(a, t) - float2(.03, .135)) / float2(.031, .078)) - 1.) * .031, .002 - a)));
            return mix(t > .35 ? u.sock.xyz : c, u.outline.xyz, .7 * line(t, .35));
        }
        if (id < upperArmPart) return dot(p - s.ankle.xyz, s.instep.xyz) < -.058 ? u.metal.xyz : u.shoe.xyz;
        if (id < forearmPart) return upperArmMuscles(p, i, dot(p - s.shoulder.xyz, normalize(s.elbow.xyz - s.shoulder.xyz)) < .141 ? u.shirt.xyz : u.skin.xyz);
        if (id < handPart) {
            float3 ax = normalize(s.hand.xyz - s.elbow.xyz), q = p - s.elbow.xyz, b = s.forearmBack.xyz;
            return worked(u.skin.xyz, forearm, inside(strip(float2(atan2(dot(q, cross(ax, b)), dot(q, b)) * .036, dot(q, ax)), float2(0, .05), float2(0, .21), .05, .01)));
        }
        return handColor(p, i);
    }

    /// Two flat tones, and the far side's limbs a shade darker.
    float3 shaded(float3 p, int id) {
        float3 n = normal(p), c = color(p, id), toward = u.toward.xyz;
        if (id == trunkPart) { // lit as one smooth egg, so folds of the shape cast no blotches
            float3 t = inTrunk(p), q = (t - float3(0, .2, 0)) / float3(.0121, .16, .0256);
            float a = u.pelvis.w * saturate(t.y / .5), arm = min(length(p - u.sides[0].shoulder.xyz), length(p - u.sides[1].shoulder.xyz));
            q = float3(q.x * cos(a) - q.z * sin(a), q.y, q.x * sin(a) + q.z * cos(a));
            float2 b = float2(u.trunkFront.w, u.trunkSide.w); float bent = length(b), h = bent * saturate(t.y / .5);
            if (bent > 1e-4) {
                float s = dot(q.xz, b / bent), y = q.y;
                q.y = y * cos(h) - s * sin(h);
                q.xz += b / bent * (s * cos(h) + y * sin(h) - s);
            }
            n = normalize(mix(normalize(u.trunkFront.xyz * q.x + u.trunkUp.xyz * q.y + u.trunkSide.xyz * q.z), n, .25 * smoothstep(.17, .08, arm)));
        }
        float light = dot(n, normalize(u.up.xyz * .75 - u.right.xyz * .4 + toward * .95));
        c = mix(c, u.outline.xyz, .12 * (1. - smoothstep(-.04, .04, light - .12)));
        if (id >= thighPart && id < metalPart) {
            constant Side &s = u.sides[id % 2];
            float away = (id % 2 == 0 ? -1. : 1.) * toward.z, root = length(p - (id < upperArmPart ? s.hip.xyz : s.shoulder.xyz));
            c = mix(c, u.outline.xyz, .3 * smoothstep(.1, .6, away) * smoothstep(.05, .2, root));
        }
        return c;
    }

    /// One ray, premultiplied.
    float4 ray(float2 at) {
        float3 origin = u.right.xyz * at.x + u.up.xyz * at.y + u.toward.xyz * 3., dir = -u.toward.xyz;
        float t = 1.2, previous = 1e9, closest = 1e9, wide = max(1., u.frame.z / .012);
        for (int n = 0; n < 170; n++) {
            float3 p = origin + dir * t;
            if (p.y < -.02 || t > 5.) break;
            float d = distance(p);
            if (d < .0008) {
                miss = 0.;
                return float4(closest < .0034 * wide ? u.outline.xyz : shaded(p, part), 1);
            }
            if (d > previous) closest = min(closest, previous);
            previous = d;
            t += max(d * .75, .0012);
        }
        miss = closest;
        if (closest < .0078 * wide) return float4(u.outline.xyz, 1);
        float3 ground = origin - dir * (origin.y / dir.y);
        float onFloor = 1. - smoothstep(.985, 1., length((ground.xz - u.floor_.xy) / u.floor_.zw));
        if (onFloor <= 0.) return float4(0);
        return float4(u.floorColor.xyz * mix(.86, 1., saturate(distance(ground + float3(0, .01, 0)) / .12)), 1) * onFloor;
    }
};

kernel void exerciseFigure(constant Uniforms &u [[buffer(0)]], device uchar4 *pixels [[buffer(1)]],
                           uint2 at [[thread_position_in_grid]], uint2 size [[threads_per_grid]]) {
    Figure figure = {u, 0, 1e9};
    float2 px = (float2(at) + .5 - float2(size) * .5) * float2(1, -1);
    float4 c = figure.ray((px + float2(-.25, -.25)) * u.frame.z + u.frame.xy);
    if (figure.miss <= max(.03, u.frame.z * 1.5)) {
        for (float2 o : {float2(.25, -.25), float2(-.25, .25), float2(.25, .25)}) c += figure.ray((px + o) * u.frame.z + u.frame.xy);
        c *= .25;
    }
    pixels[at.y * size.x + at.x] = uchar4(round(c * 255.));
}

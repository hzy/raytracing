#version 300 es
precision highp float;

in vec2 vUv;
out vec4 fragColor;

uniform float uTime;
uniform vec2 uResolution;
uniform int uFrame;
uniform sampler2D uTexture;
uniform vec3 uCameraPos;
uniform vec3 uCameraTarget;

#define PI 3.14159265359
#define MAX_BOUNCES 8
#define EPSILON 0.001
#define INFINITY 10000.0

// Random Number Generator
uint seed;
uint pcg_hash(uint s) {
    uint state = s * 747796405u + 2891336453u;
    uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}
float rand() {
    seed = pcg_hash(seed);
    return float(seed) / 4294967296.0;
}

// Structs
struct Ray { vec3 o; vec3 d; };
struct Hit { float t; vec3 n; int id; vec2 uv; };

// Scene Objects
// ID 0: None
// ID 1: Left Wall (Red)
// ID 2: Right Wall (Green)
// ID 3: Floor (White)
// ID 4: Ceiling (White)
// ID 5: Back Wall (White)
// ID 6: Light
// ID 7: Sphere (Metal)
// ID 8: Rubiks Cube

// Intersections
float iPlane(Ray r, vec3 n, float d) {
    float denom = dot(n, r.d);
    // Modified to Single-sided: Only intersect if ray is opposing normal (entering the surface)
    // This allows the camera to see through the back of walls
    if (denom < -1e-6) {
        float t = (d - dot(n, r.o)) / denom;
        return t >= EPSILON ? t : INFINITY;
    }
    return INFINITY;
}

float iSphere(Ray r, vec3 center, float radius) {
    vec3 oc = r.o - center;
    float b = dot(oc, r.d);
    float c = dot(oc, oc) - radius * radius;
    float h = b * b - c;
    if (h < 0.0) return INFINITY;
    h = sqrt(h);
    float t = -b - h;
    if (t > EPSILON) return t;
    t = -b + h;
    if (t > EPSILON) return t;
    return INFINITY;
}

// Box Intersection (Axis Aligned at origin, but we can transform ray)
float iBox(Ray r, vec3 size, out vec3 normal) {
    vec3 m = 1.0 / r.d;
    vec3 n = m * r.o;
    vec3 k = abs(m) * size;
    vec3 t1 = -n - k;
    vec3 t2 = -n + k;
    float tN = max(max(t1.x, t1.y), t1.z);
    float tF = min(min(t2.x, t2.y), t2.z);
    if (tN > tF || tF < 0.0) return INFINITY;
    
    float t = tN > EPSILON ? tN : tF; // Should be tN usually
    if (t < EPSILON) return INFINITY;

    // Calc normal
    vec3 p = r.o + r.d * t;
    vec3 s = step(abs(p - size), vec3(1e-4)) - step(abs(p + size), vec3(1e-4));
    // Approximate normal based on hit face
    // Or just project p onto box?
    // Analytically:
    if (t1.x > t1.y && t1.x > t1.z) normal = vec3(-sign(r.d.x), 0, 0);
    else if (t1.y > t1.x && t1.y > t1.z) normal = vec3(0, -sign(r.d.y), 0);
    else normal = vec3(0, 0, -sign(r.d.z));
    
    // For inside box case (tN < 0), logic is different, but we assume outside view
    return t;
}

// Helper for Rotated Box
float iBoxRotated(Ray r, vec3 pos, vec3 size, float angleY, out vec3 normal, out vec3 localPos) {
    // Transform ray to local space
    vec3 ro = r.o - pos;
    float c = cos(angleY); float s = sin(angleY);
    mat3 rot = mat3(c, 0, s, 0, 1, 0, -s, 0, c); // Rotation around Y
    // Inverse rotation (transpose)
    vec3 localO = ro * rot; // ro * M = M^T * ro
    vec3 localD = r.d * rot;
    
    Ray localR = Ray(localO, localD);
    float t = iBox(localR, size, normal);
    
    if (t < INFINITY) {
        normal = rot * normal; // Transform normal back to world
        localPos = localO + localD * t; // Store local hit pos for texture
    }
    return t;
}

// Scene Distance
Hit intersect(Ray r) {
    Hit h; h.t = INFINITY; h.id = 0;
    
    float t; vec3 n;
    
    // Walls (Box centered at 0,1,0 size 2,2,2)
    // Left (x = -1)
    t = iPlane(r, vec3(1, 0, 0), -1.0); if (t < h.t) { h.t = t; h.n = vec3(1,0,0); h.id = 1; }
    // Right (x = 1)
    t = iPlane(r, vec3(-1, 0, 0), -1.0); if (t < h.t) { h.t = t; h.n = vec3(-1,0,0); h.id = 2; }
    // Floor (y = 0)
    t = iPlane(r, vec3(0, 1, 0), 0.0); if (t < h.t) { h.t = t; h.n = vec3(0,1,0); h.id = 3; }
    // Ceiling (y = 2)
    t = iPlane(r, vec3(0, -1, 0), -2.0); if (t < h.t) { h.t = t; h.n = vec3(0,-1,0); h.id = 4; }
    // Back (z = -1)
    t = iPlane(r, vec3(0, 0, 1), -1.0); if (t < h.t) { h.t = t; h.n = vec3(0,0,1); h.id = 5; }
    
    // Light (Plane at y=1.99, constrained xz)
    t = iPlane(r, vec3(0, -1, 0), -1.99);
    if (t < h.t) {
        vec3 p = r.o + r.d * t;
        if (abs(p.x) < 0.25 && abs(p.z) < 0.25) { // Small light
             h.t = t; h.n = vec3(0,-1,0); h.id = 6;
        }
    }
    
    // Metal Sphere
    t = iSphere(r, vec3(-0.4, 0.3, -0.4), 0.3);
    if (t < h.t) { h.t = t; h.n = normalize((r.o + r.d * t) - vec3(-0.4, 0.3, -0.4)); h.id = 7; }
    
    // Rubik's Cube
    vec3 localP;
    t = iBoxRotated(r, vec3(0.4, 0.3, 0.2), vec3(0.3), -0.5, n, localP);
    if (t < h.t) { h.t = t; h.n = n; h.id = 8; h.uv = localP.xz; /* abuse uv for local pos */ 
        // We need 3D local pos, let's reconstruct it later or store in temp global
    }
    
    return h;
}

// Helper for Rotated Box
void rotate2D(inout vec2 v, float angle) {
    float c = cos(angle);
    float s = sin(angle);
    v = mat2(c, -s, s, c) * v;
}

vec3 getRubiksColor(vec3 localPos, vec3 normal) {
    // Scramble Logic: Apply a sequence of slice rotations
    // We modify localPos and normal as if the cube was twisted
    
    vec3 p = localPos;
    vec3 n = normal;
    
    // Twist 1: Top Layer (y > 0.1) -> Rotate 90 degrees around Y
    if (p.y > 0.1) {
        rotate2D(p.xz, PI * 0.5);
        rotate2D(n.xz, PI * 0.5);
    }
    
    // Twist 2: Right Layer (x > 0.1) -> Rotate -90 degrees around X
    // Note: Use current p, allowing for complex scrambling overlap
    if (p.x > 0.1) {
        rotate2D(p.yz, -PI * 0.5);
        rotate2D(n.yz, -PI * 0.5);
    }
    
    // Twist 3: Front Layer (z > 0.1) -> Rotate 90 degrees around Z
    if (p.z > 0.1) {
        rotate2D(p.xy, PI * 0.5);
        rotate2D(n.xy, PI * 0.5);
    }
    
    // Twist 4: Bottom Layer (y < -0.1) -> Rotate 180 degrees around Y
    if (p.y < -0.1) {
        rotate2D(p.xz, PI);
        rotate2D(n.xz, PI);
    }

    // Box bounds -0.3 to 0.3
    // Normalized: (p + 0.3) / 0.6 = 0..1
    vec3 normP = (p + 0.3) / 0.6;
    
    // 3x3 grid
    vec3 f = fract(normP * 3.0);
    float thickness = 0.04; 
    
    // Determine face based on local normal
    vec3 absN = abs(n);
    
    bool isGap = false;
    if (absN.x > 0.5) {
        // Face X: check gaps in Y and Z
        isGap = (f.y < thickness || f.y > 1.0 - thickness) ||
                (f.z < thickness || f.z > 1.0 - thickness);
    } else if (absN.y > 0.5) {
        // Face Y: check gaps in X and Z
        isGap = (f.x < thickness || f.x > 1.0 - thickness) ||
                (f.z < thickness || f.z > 1.0 - thickness);
    } else {
        // Face Z: check gaps in X and Y
        isGap = (f.x < thickness || f.x > 1.0 - thickness) ||
                (f.y < thickness || f.y > 1.0 - thickness);
    }
                 
    if (isGap) return vec3(0.01); // Black plastic
    
    // Sticker Colors based on Normal of the face
    vec3 sticker = vec3(0);
    if (abs(n.x) > 0.5) sticker = n.x > 0.0 ? vec3(1.0, 0.3, 0.0) : vec3(0.8, 0.0, 0.0); // Orange / Red
    else if (abs(n.y) > 0.5) sticker = n.y > 0.0 ? vec3(1.0, 1.0, 1.0) : vec3(1.0, 1.0, 0.0); // White / Yellow
    else sticker = n.z > 0.0 ? vec3(0.0, 0.2, 1.0) : vec3(0.0, 0.6, 0.0); // Blue / Green
    
    return sticker;
}

vec3 cosineSampleHemisphere(vec3 n) {
    float r1 = rand();
    float r2 = rand();
    float r = sqrt(r1);
    float theta = 2.0 * PI * r2;
    vec3 v = vec3(r * cos(theta), r * sin(theta), sqrt(1.0 - r1));
    
    // Basis
    vec3 up = abs(n.z) < 0.999 ? vec3(0,0,1) : vec3(1,0,0);
    vec3 x = normalize(cross(up, n));
    vec3 y = cross(n, x);
    return x * v.x + y * v.y + n * v.z;
}

void main() {
    // Init Seed
    seed = uint(gl_FragCoord.x) * 1973u + uint(gl_FragCoord.y) * 9277u + uint(uFrame) * 26699u;
    
    // Antialiasing (Jitter)
    vec2 jitter = vec2(rand(), rand()) - 0.5; // -0.5 to 0.5 pixels
    
    // Camera setup
    // Add jitter to pixel coordinates before normalizing
    vec2 p = gl_FragCoord.xy + jitter;
    vec2 uv = (p * 2.0 - uResolution) / uResolution.y;
    
    vec3 camFwd = normalize(uCameraTarget - uCameraPos);
    vec3 camRight = normalize(cross(camFwd, vec3(0, 1, 0)));
    vec3 camUp = cross(camRight, camFwd);
    
    vec3 rd = normalize(uv.x * camRight + uv.y * camUp + 2.0 * camFwd);
    vec3 ro = uCameraPos;
    
    vec3 throughput = vec3(1.0);
    vec3 radiance = vec3(0.0);
    
    bool lastSpecular = true; // First ray counts as specular (direct vision)

    for (int i = 0; i < MAX_BOUNCES; i++) {
        Hit h = intersect(Ray(ro, rd));
        
        if (h.t == INFINITY) {
            // Background color (black for closed box, but let's add faint ambient)
            radiance += throughput * vec3(0.01); 
            break;
        }
        
        vec3 p = ro + rd * h.t;
        vec3 n = h.n;
        
        // Emissive
        if (h.id == 6) {
            if (lastSpecular) {
                radiance += throughput * vec3(15.0);
            }
            break; 
        }
        
        // Material props
        vec3 albedo = vec3(0.8);
        float metal = 0.0;
        float rough = 1.0;
        
        if (h.id == 1) albedo = vec3(0.8, 0.1, 0.1); // Red wall
        else if (h.id == 2) albedo = vec3(0.1, 0.8, 0.1); // Green wall
        else if (h.id == 7) { // Metal Sphere
            albedo = vec3(0.9);
            metal = 1.0;
            rough = 0.1;
        }
        else if (h.id == 8) { // Rubik's
             // Need to re-calculate localPos for coloring
             vec3 center = vec3(0.4, 0.3, 0.2);
             vec3 size = vec3(0.3);
             float ang = -0.5;
             float c = cos(ang); float s = sin(ang);
             mat3 rot = mat3(c, 0, s, 0, 1, 0, -s, 0, c);
             vec3 localP = (p - center) * rot;
             
             albedo = getRubiksColor(localP, n * rot); // pass local normal approx
             metal = 0.0;
             rough = 0.1; // Shiny plastic
        }
        
        vec3 nextRo = p + n * EPSILON;
        vec3 nextRd;

        if (metal > 0.5) {
            // Specular Reflection (Keep as is, NEE not efficient for specular)
            vec3 reflected = reflect(rd, n);
            vec3 randomDir = cosineSampleHemisphere(n);
            nextRd = normalize(mix(reflected, randomDir, rough * rough)); 
            
            // Fresnel (Schlick)
            float f0 = 0.04; 
            f0 = mix(f0, 1.0, metal);
            throughput *= albedo; // Simplified metal workflow
            lastSpecular = true;
        } else {
            // Diffuse: Apply Next Event Estimation (Explicit Light Sampling)
            lastSpecular = false;
            
            // 1. Sample Light Directly
            // Light Geometry: Square at y=1.99, size=0.5x0.5, centered at 0,0
            float lightArea = 0.5 * 0.5;
            vec3 lightEmission = vec3(15.0);
            vec3 lightN = vec3(0, -1, 0);
            
            // Random point on light
            vec2 rLight = vec2(rand(), rand()) - 0.5; // -0.5 to 0.5
            vec3 lightPos = vec3(rLight.x * 0.5, 1.99, rLight.y * 0.5);
            
            vec3 L = lightPos - p;
            float distSq = dot(L, L);
            float dist = sqrt(distSq);
            L /= dist; // Normalize
            
            // Visibility Check
            Ray shadowRay = Ray(nextRo, L);
            Hit sh = intersect(shadowRay);
            
            // If nothing hit (or hit strictly further than light), it's visible
            // Note: Our intersect returns light at dist, so checking sh.t >= dist - eps
            bool visible = true;
            if (sh.t < dist - 0.01) visible = false;
            
            if (visible) {
                float cosTheta = max(0.0, dot(n, L));
                float cosLight = max(0.0, dot(lightN, -L));
                
                if (cosTheta > 0.0 && cosLight > 0.0) {
                    // BRDF * Emission * GeometryTerm / PDF
                    // Lambertian BRDF = albedo / PI
                    // PDF = 1 / Area
                    // GeometryTerm = cosTheta * cosLight / distSq
                    vec3 directLight = (albedo / PI) * lightEmission * (cosTheta * cosLight / distSq) * lightArea;
                    radiance += throughput * directLight;
                }
            }
            
            // 2. Indirect Ray (standard path tracing)
            nextRd = cosineSampleHemisphere(n);
            throughput *= albedo;
            // Since we explicitly sampled direct light, we shouldn't add it again if we randomly hit it
            // Logic handled in next bounce check (h.id == 6)
        }
        
        rd = nextRd;
        ro = nextRo;
        
        // Russian Roulette
        if (i > 3) {
            float p = max(throughput.r, max(throughput.g, throughput.b));
            if (rand() > p) break;
            throughput /= p;
        }
    }
    
    // Temporal Accumulation
    vec3 prev = texture(uTexture, vUv).rgb;
    float weight = 1.0 / (float(uFrame) + 1.0);
    vec3 finalColor = mix(prev, radiance, weight);
    
    fragColor = vec4(finalColor, 1.0);
}

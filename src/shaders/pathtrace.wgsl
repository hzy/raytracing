// Path Tracing Shader (WebGPU WGSL)

struct VertexOutput {
  @builtin(position) position: vec4f,
  @location(0) uv: vec2f,
};

@vertex
fn vs_main(@builtin(vertex_index) vi: u32) -> VertexOutput {
  let x = f32(i32(vi & 1u) * 4 - 1);
  let y = f32(i32(vi >> 1u) * 4 - 1);
  var out: VertexOutput;
  out.position = vec4f(x, y, 0.0, 1.0);
  out.uv = vec2f(x * 0.5 + 0.5, 1.0 - (y * 0.5 + 0.5));
  return out;
}

struct Uniforms {
  time: f32,
  frame: u32,
  resolution: vec2f,
  camera_pos: vec3f,
  _pad0: f32,
  camera_target: vec3f,
  _pad1: f32,
};

@group(0) @binding(0) var<uniform> u: Uniforms;
@group(0) @binding(1) var prev_frame: texture_2d<f32>;

const PI: f32 = 3.14159265359;
const MAX_BOUNCES: i32 = 8;
const EPSILON: f32 = 0.001;
const INFINITY: f32 = 10000.0;

// RNG
var<private> seed: u32;

fn pcg_hash(s: u32) -> u32 {
  let state = s * 747796405u + 2891336453u;
  let word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
  return (word >> 22u) ^ word;
}

fn rand() -> f32 {
  seed = pcg_hash(seed);
  return f32(seed) / 4294967296.0;
}

// Structs
struct Ray { o: vec3f, d: vec3f };
struct Hit { t: f32, n: vec3f, id: i32, uv: vec2f };
struct BoxHit { t: f32, normal: vec3f };
struct RotatedBoxHit { t: f32, normal: vec3f, local_pos: vec3f };

// Intersections
fn iPlane(r: Ray, n: vec3f, d: f32) -> f32 {
  let denom = dot(n, r.d);
  if (denom < -1e-6) {
    let t = (d - dot(n, r.o)) / denom;
    if (t >= EPSILON) { return t; }
  }
  return INFINITY;
}

fn iSphere(r: Ray, center: vec3f, radius: f32) -> f32 {
  let oc = r.o - center;
  let b = dot(oc, r.d);
  let c = dot(oc, oc) - radius * radius;
  let h2 = b * b - c;
  if (h2 < 0.0) { return INFINITY; }
  let h = sqrt(h2);
  let t1 = -b - h;
  if (t1 > EPSILON) { return t1; }
  let t2 = -b + h;
  if (t2 > EPSILON) { return t2; }
  return INFINITY;
}

fn iBox(r: Ray, size: vec3f) -> BoxHit {
  let m = 1.0 / r.d;
  let n = m * r.o;
  let k = abs(m) * size;
  let t1 = -n - k;
  let t2 = -n + k;
  let tN = max(max(t1.x, t1.y), t1.z);
  let tF = min(min(t2.x, t2.y), t2.z);
  if (tN > tF || tF < 0.0) { return BoxHit(INFINITY, vec3f(0.0)); }

  var t = tN;
  if (tN <= EPSILON) { t = tF; }
  if (t < EPSILON) { return BoxHit(INFINITY, vec3f(0.0)); }

  var normal = vec3f(0.0);
  if (t1.x > t1.y && t1.x > t1.z) { normal = vec3f(-sign(r.d.x), 0.0, 0.0); }
  else if (t1.y > t1.x && t1.y > t1.z) { normal = vec3f(0.0, -sign(r.d.y), 0.0); }
  else { normal = vec3f(0.0, 0.0, -sign(r.d.z)); }

  return BoxHit(t, normal);
}

fn iBoxRotated(r: Ray, pos: vec3f, size: vec3f, angle_y: f32) -> RotatedBoxHit {
  let ro = r.o - pos;
  let c = cos(angle_y);
  let s = sin(angle_y);
  let rot = mat3x3f(vec3f(c, 0.0, s), vec3f(0.0, 1.0, 0.0), vec3f(-s, 0.0, c));
  // v * M in GLSL = transpose(M) * v, same semantics in WGSL
  let local_o = ro * rot;
  let local_d = r.d * rot;

  let local_r = Ray(local_o, local_d);
  let bh = iBox(local_r, size);

  if (bh.t < INFINITY) {
    let world_normal = rot * bh.normal;
    let local_pos = local_o + local_d * bh.t;
    return RotatedBoxHit(bh.t, world_normal, local_pos);
  }
  return RotatedBoxHit(INFINITY, vec3f(0.0), vec3f(0.0));
}

// Scene Intersection
var<private> rubiks_local_pos: vec3f;

fn intersect(r: Ray) -> Hit {
  var h = Hit(INFINITY, vec3f(0.0), 0, vec2f(0.0));
  var t: f32 = 0.0;

  // Walls
  t = iPlane(r, vec3f(1.0, 0.0, 0.0), -1.0);
  if (t < h.t) { h.t = t; h.n = vec3f(1.0, 0.0, 0.0); h.id = 1; }
  t = iPlane(r, vec3f(-1.0, 0.0, 0.0), -1.0);
  if (t < h.t) { h.t = t; h.n = vec3f(-1.0, 0.0, 0.0); h.id = 2; }
  t = iPlane(r, vec3f(0.0, 1.0, 0.0), 0.0);
  if (t < h.t) { h.t = t; h.n = vec3f(0.0, 1.0, 0.0); h.id = 3; }
  t = iPlane(r, vec3f(0.0, -1.0, 0.0), -2.0);
  if (t < h.t) { h.t = t; h.n = vec3f(0.0, -1.0, 0.0); h.id = 4; }
  t = iPlane(r, vec3f(0.0, 0.0, 1.0), -1.0);
  if (t < h.t) { h.t = t; h.n = vec3f(0.0, 0.0, 1.0); h.id = 5; }

  // Light
  t = iPlane(r, vec3f(0.0, -1.0, 0.0), -1.99);
  if (t < h.t) {
    let p = r.o + r.d * t;
    if (abs(p.x) < 0.25 && abs(p.z) < 0.25) {
      h.t = t; h.n = vec3f(0.0, -1.0, 0.0); h.id = 6;
    }
  }

  // Metal Sphere
  t = iSphere(r, vec3f(-0.4, 0.3, -0.4), 0.3);
  if (t < h.t) {
    h.t = t;
    h.n = normalize((r.o + r.d * t) - vec3f(-0.4, 0.3, -0.4));
    h.id = 7;
  }

  // Rubik's Cube
  let rbh = iBoxRotated(r, vec3f(0.4, 0.3, 0.2), vec3f(0.3), -0.5);
  if (rbh.t < h.t) {
    h.t = rbh.t; h.n = rbh.normal; h.id = 8;
    rubiks_local_pos = rbh.local_pos;
  }

  return h;
}

// Rubik's Cube helpers
fn rotate2d(v: vec2f, angle: f32) -> vec2f {
  let c = cos(angle);
  let s = sin(angle);
  return mat2x2f(vec2f(c, s), vec2f(-s, c)) * v;
}

fn getRubiksColor(local_pos: vec3f, normal: vec3f) -> vec3f {
  var p = local_pos;
  var n = normal;

  // Twist 1: Top Layer
  if (p.y > 0.1) {
    let r1 = rotate2d(vec2f(p.x, p.z), PI * 0.5);
    p = vec3f(r1.x, p.y, r1.y);
    let n1 = rotate2d(vec2f(n.x, n.z), PI * 0.5);
    n = vec3f(n1.x, n.y, n1.y);
  }

  // Twist 2: Right Layer
  if (p.x > 0.1) {
    let r2 = rotate2d(vec2f(p.y, p.z), -PI * 0.5);
    p = vec3f(p.x, r2.x, r2.y);
    let n2 = rotate2d(vec2f(n.y, n.z), -PI * 0.5);
    n = vec3f(n.x, n2.x, n2.y);
  }

  // Twist 3: Front Layer
  if (p.z > 0.1) {
    let r3 = rotate2d(vec2f(p.x, p.y), PI * 0.5);
    p = vec3f(r3.x, r3.y, p.z);
    let n3 = rotate2d(vec2f(n.x, n.y), PI * 0.5);
    n = vec3f(n3.x, n3.y, n.z);
  }

  // Twist 4: Bottom Layer
  if (p.y < -0.1) {
    let r4 = rotate2d(vec2f(p.x, p.z), PI);
    p = vec3f(r4.x, p.y, r4.y);
    let n4 = rotate2d(vec2f(n.x, n.z), PI);
    n = vec3f(n4.x, n.y, n4.y);
  }

  let norm_p = (p + 0.3) / 0.6;
  let f = fract(norm_p * 3.0);
  let thickness: f32 = 0.04;
  let abs_n = abs(n);

  var is_gap = false;
  if (abs_n.x > 0.5) {
    is_gap = (f.y < thickness || f.y > 1.0 - thickness) ||
             (f.z < thickness || f.z > 1.0 - thickness);
  } else if (abs_n.y > 0.5) {
    is_gap = (f.x < thickness || f.x > 1.0 - thickness) ||
             (f.z < thickness || f.z > 1.0 - thickness);
  } else {
    is_gap = (f.x < thickness || f.x > 1.0 - thickness) ||
             (f.y < thickness || f.y > 1.0 - thickness);
  }

  if (is_gap) { return vec3f(0.01); }

  var sticker = vec3f(0.0);
  if (abs(n.x) > 0.5) {
    if (n.x > 0.0) { sticker = vec3f(1.0, 0.3, 0.0); }
    else { sticker = vec3f(0.8, 0.0, 0.0); }
  } else if (abs(n.y) > 0.5) {
    if (n.y > 0.0) { sticker = vec3f(1.0, 1.0, 1.0); }
    else { sticker = vec3f(1.0, 1.0, 0.0); }
  } else {
    if (n.z > 0.0) { sticker = vec3f(0.0, 0.2, 1.0); }
    else { sticker = vec3f(0.0, 0.6, 0.0); }
  }

  return sticker;
}

fn cosineSampleHemisphere(n: vec3f) -> vec3f {
  let r1 = rand();
  let r2 = rand();
  let r = sqrt(r1);
  let theta = 2.0 * PI * r2;
  let v = vec3f(r * cos(theta), r * sin(theta), sqrt(1.0 - r1));

  var up = vec3f(0.0, 0.0, 1.0);
  if (abs(n.z) >= 0.999) { up = vec3f(1.0, 0.0, 0.0); }
  let x = normalize(cross(up, n));
  let y = cross(n, x);
  return x * v.x + y * v.y + n * v.z;
}

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4f {
  // Flip Y for consistent coordinate system with original GLSL
  let frag_coord = vec2f(in.position.x, u.resolution.y - in.position.y);

  seed = u32(frag_coord.x) * 1973u + u32(frag_coord.y) * 9277u + u.frame * 26699u;

  // Antialiasing jitter
  let jitter = vec2f(rand(), rand()) - 0.5;
  let p = frag_coord + jitter;
  let uv = (p * 2.0 - u.resolution) / u.resolution.y;

  // Camera
  let cam_fwd = normalize(u.camera_target - u.camera_pos);
  let cam_right = normalize(cross(cam_fwd, vec3f(0.0, 1.0, 0.0)));
  let cam_up = cross(cam_right, cam_fwd);

  var rd = normalize(uv.x * cam_right + uv.y * cam_up + 2.0 * cam_fwd);
  var ro = u.camera_pos;

  var throughput = vec3f(1.0);
  var radiance = vec3f(0.0);
  var last_specular = true;

  for (var i: i32 = 0; i < MAX_BOUNCES; i++) {
    let h = intersect(Ray(ro, rd));

    if (h.t == INFINITY) {
      radiance += throughput * vec3f(0.01);
      break;
    }

    let hit_p = ro + rd * h.t;
    let n = h.n;

    // Emissive
    if (h.id == 6) {
      if (last_specular) {
        radiance += throughput * vec3f(15.0);
      }
      break;
    }

    // Material
    var albedo = vec3f(0.8);
    var metal: f32 = 0.0;
    var rough: f32 = 1.0;

    if (h.id == 1) { albedo = vec3f(0.8, 0.1, 0.1); }
    else if (h.id == 2) { albedo = vec3f(0.1, 0.8, 0.1); }
    else if (h.id == 7) {
      albedo = vec3f(0.9);
      metal = 1.0;
      rough = 0.1;
    } else if (h.id == 8) {
      let center = vec3f(0.4, 0.3, 0.2);
      let ang: f32 = -0.5;
      let c = cos(ang);
      let s = sin(ang);
      let rot = mat3x3f(vec3f(c, 0.0, s), vec3f(0.0, 1.0, 0.0), vec3f(-s, 0.0, c));
      let local_p = (hit_p - center) * rot;
      albedo = getRubiksColor(local_p, n * rot);
      metal = 0.0;
      rough = 0.1;
    }

    let next_ro = hit_p + n * EPSILON;
    var next_rd = vec3f(0.0);

    if (metal > 0.5) {
      let reflected = reflect(rd, n);
      let random_dir = cosineSampleHemisphere(n);
      next_rd = normalize(mix(reflected, random_dir, rough * rough));
      throughput *= albedo;
      last_specular = true;
    } else {
      last_specular = false;

      // NEE: Direct light sampling
      let light_area: f32 = 0.5 * 0.5;
      let light_emission = vec3f(15.0);
      let light_n = vec3f(0.0, -1.0, 0.0);

      let r_light = vec2f(rand(), rand()) - 0.5;
      let light_pos = vec3f(r_light.x * 0.5, 1.99, r_light.y * 0.5);

      var L = light_pos - hit_p;
      let dist_sq = dot(L, L);
      let dist = sqrt(dist_sq);
      L = L / dist;

      let shadow_ray = Ray(next_ro, L);
      let sh = intersect(shadow_ray);

      var visible = true;
      if (sh.t < dist - 0.01) { visible = false; }

      if (visible) {
        let cos_theta = max(0.0, dot(n, L));
        let cos_light = max(0.0, dot(light_n, -L));

        if (cos_theta > 0.0 && cos_light > 0.0) {
          let direct_light = (albedo / PI) * light_emission * (cos_theta * cos_light / dist_sq) * light_area;
          radiance += throughput * direct_light;
        }
      }

      // Indirect ray
      next_rd = cosineSampleHemisphere(n);
      throughput *= albedo;
    }

    rd = next_rd;
    ro = next_ro;

    // Russian Roulette
    if (i > 3) {
      let rr_p = max(throughput.r, max(throughput.g, throughput.b));
      if (rand() > rr_p) { break; }
      throughput /= rr_p;
    }
  }

  // Temporal accumulation
  let pixel = vec2u(in.position.xy);
  let prev = textureLoad(prev_frame, pixel, 0).rgb;
  let weight = 1.0 / (f32(u.frame) + 1.0);
  let final_color = mix(prev, radiance, vec3f(weight));

  return vec4f(final_color, 1.0);
}

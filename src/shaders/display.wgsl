// Display Shader with HDR10 Output (BT.2020 + PQ OETF)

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

@group(0) @binding(0) var accumulated: texture_2d<f32>;

// sRGB (Rec.709) to BT.2020 color space conversion
fn srgb_to_bt2020(c: vec3f) -> vec3f {
  let m = mat3x3f(
    vec3f(0.6274, 0.0691, 0.0164),
    vec3f(0.3293, 0.9195, 0.0880),
    vec3f(0.0433, 0.0113, 0.8956),
  );
  return m * c;
}

// PQ (ST 2084) OETF constants
const PQ_M1: f32 = 0.1593017578125;
const PQ_M2: f32 = 78.84375;
const PQ_C1: f32 = 0.8359375;
const PQ_C2: f32 = 18.8515625;
const PQ_C3: f32 = 18.6875;

// ITU-R BT.2408 reference white
const SDR_WHITE_NITS: f32 = 203.0;
const PQ_MAX_NITS: f32 = 10000.0;

fn pq_oetf(linear: f32) -> f32 {
  let y = pow(max(linear, 0.0), PQ_M1);
  return pow((PQ_C1 + PQ_C2 * y) / (1.0 + PQ_C3 * y), PQ_M2);
}

fn pq_oetf_vec3(c: vec3f) -> vec3f {
  return vec3f(pq_oetf(c.x), pq_oetf(c.y), pq_oetf(c.z));
}

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4f {
  let pixel = vec2u(in.position.xy);
  let color = textureLoad(accumulated, pixel, 0).rgb;
  let clamped = max(color, vec3f(0.0));

  // Linear sRGB -> Linear BT.2020
  let bt2020 = srgb_to_bt2020(clamped);

  // Scale to PQ normalized range (1.0 = SDR_WHITE_NITS cd/m²)
  let scaled = bt2020 * (SDR_WHITE_NITS / PQ_MAX_NITS);

  // Apply PQ OETF
  let pq = pq_oetf_vec3(scaled);

  return vec4f(pq, 1.0);
}

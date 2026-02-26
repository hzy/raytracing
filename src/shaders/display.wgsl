// Display Shader — HDR10 Output
// Canvas is rgba16float + toneMapping: extended
// Output linear light in BT.2020 gamut; browser/OS handles PQ encoding for HDR displays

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

// Linear Rec.709 (sRGB primaries) -> Linear BT.2020
fn srgb_to_bt2020(c: vec3f) -> vec3f {
  let m = mat3x3f(
    vec3f(0.6274, 0.0691, 0.0164),
    vec3f(0.3293, 0.9195, 0.0880),
    vec3f(0.0433, 0.0113, 0.8956),
  );
  return m * c;
}

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4f {
  let pixel = vec2u(in.position.xy);
  let color = textureLoad(accumulated, pixel, 0).rgb;
  let linear = max(color, vec3f(0.0));

  // Convert gamut: linear sRGB -> linear BT.2020
  let bt2020 = srgb_to_bt2020(linear);

  // Output linear light directly.
  // With rgba16float + toneMapping: extended, values > 1.0 are HDR highlights.
  // 1.0 = SDR reference white. The path tracer's light (15.0) will appear
  // as bright HDR specular. Browser/OS applies PQ for HDR10 displays.
  return vec4f(bt2020, 1.0);
}

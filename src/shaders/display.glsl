#version 300 es
precision highp float;

in vec2 vUv;
out vec4 fragColor;

uniform sampler2D uTexture;

void main() {
    vec4 color = texture(uTexture, vUv);
    // Simple Gamma Correction
    color.rgb = pow(color.rgb, vec3(1.0 / 2.2));
    fragColor = vec4(color.rgb, 1.0);
}

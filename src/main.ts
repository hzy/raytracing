import './style.css'
import vertexShaderSource from './shaders/vertex.glsl?raw'
import fragmentShaderSource from './shaders/fragment.glsl?raw'
import displayFragmentSource from './shaders/display.glsl?raw'

const canvas = document.getElementById('gl-canvas') as HTMLCanvasElement
const gl = canvas.getContext('webgl2', { antialias: false }) as WebGL2RenderingContext
const sampleCountEl = document.getElementById('sample-count') as HTMLSpanElement

if (!gl) {
  alert('WebGL2 not supported')
  throw new Error('WebGL2 not supported')
}

// Extensions
const ext = gl.getExtension('EXT_color_buffer_float')
if (!ext) {
  alert('EXT_color_buffer_float not supported')
  throw new Error('EXT_color_buffer_float not supported')
}

// Shader Utils
function createShader(gl: WebGL2RenderingContext, type: number, source: string) {
  const shader = gl.createShader(type)!
  gl.shaderSource(shader, source)
  gl.compileShader(shader)
  if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
    console.error(gl.getShaderInfoLog(shader))
    gl.deleteShader(shader)
    return null
  }
  return shader
}

function createProgram(gl: WebGL2RenderingContext, vsSource: string, fsSource: string) {
  const vs = createShader(gl, gl.VERTEX_SHADER, vsSource)
  const fs = createShader(gl, gl.FRAGMENT_SHADER, fsSource)
  if (!vs || !fs) return null

  const program = gl.createProgram()!
  gl.attachShader(program, vs)
  gl.attachShader(program, fs)
  gl.linkProgram(program)
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
    console.error(gl.getProgramInfoLog(program))
    return null
  }
  return program
}

// Programs
const traceProgram = createProgram(gl, vertexShaderSource, fragmentShaderSource)!
const displayProgram = createProgram(gl, vertexShaderSource, displayFragmentSource)!

// Fullscreen Quad
const quadVao = gl.createVertexArray()
const quadVbo = gl.createBuffer()
gl.bindVertexArray(quadVao)
gl.bindBuffer(gl.ARRAY_BUFFER, quadVbo)
gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([
  -1, -1,
   1, -1,
  -1,  1,
  -1,  1,
   1, -1,
   1,  1,
]), gl.STATIC_DRAW)
gl.enableVertexAttribArray(0)
gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0)

// Textures & Framebuffers (Ping-Pong)
let width = canvas.clientWidth
let height = canvas.clientHeight
let frameCount = 0
let pingPong = 0
const textures: WebGLTexture[] = []
const framebuffers: WebGLFramebuffer[] = []

function createFramebufferTexture(w: number, h: number) {
  const tex = gl.createTexture()!
  gl.bindTexture(gl.TEXTURE_2D, tex)
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA32F, w, h, 0, gl.RGBA, gl.FLOAT, null)
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST)
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST)
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)

  const fb = gl.createFramebuffer()!
  gl.bindFramebuffer(gl.FRAMEBUFFER, fb)
  gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, tex, 0)
  
  return { tex, fb }
}

function resize() {
  const dpr = Math.min(window.devicePixelRatio || 1, 2); // Cap at 2x for performance
  width = canvas.clientWidth * dpr
  height = canvas.clientHeight * dpr
  canvas.width = width
  canvas.height = height
  
  // Recreate buffers
  textures.forEach(t => gl.deleteTexture(t))
  framebuffers.forEach(f => gl.deleteFramebuffer(f))
  textures.length = 0
  framebuffers.length = 0

  for (let i = 0; i < 2; i++) {
    const { tex, fb } = createFramebufferTexture(width, height)
    textures.push(tex)
    framebuffers.push(fb)
  }
  
  frameCount = 0
}

window.addEventListener('resize', resize)
resize()

// Camera State
const camera = {
  phi: 1.5,
  theta: 0.0,
  radius: 6.0,
  target: [0, 1.0, 0], // Looking at center of cornell box (usually box is 0-2 height)
  pos: [0, 0, 0]
}

let dragging = false
let lastX = 0
let lastY = 0

canvas.addEventListener('mousedown', e => { dragging = true; lastX = e.clientX; lastY = e.clientY })
window.addEventListener('mouseup', () => dragging = false)
canvas.addEventListener('mousemove', e => {
  if (!dragging) return
  const dx = e.clientX - lastX
  const dy = e.clientY - lastY
  lastX = e.clientX
  lastY = e.clientY

  camera.theta -= dx * 0.01
  camera.phi += dy * 0.01
  camera.phi = Math.max(0.1, Math.min(Math.PI - 0.1, camera.phi))
  
  frameCount = 0 // Reset accumulation
})

canvas.addEventListener('wheel', e => {
  e.preventDefault()
  camera.radius += e.deltaY * 0.01
  camera.radius = Math.max(2.0, Math.min(20.0, camera.radius))
  frameCount = 0
}, { passive: false })

function updateCamera() {
  const y = camera.radius * Math.cos(camera.phi)
  const r = camera.radius * Math.sin(camera.phi)
  const x = r * Math.sin(camera.theta)
  const z = r * Math.cos(camera.theta)
  camera.pos = [x, y + camera.target[1], z]
}

// Rendering Loop
function render(time: number) {
  updateCamera()
  
  // 1. Path Tracing Pass
  gl.useProgram(traceProgram)
  gl.bindFramebuffer(gl.FRAMEBUFFER, framebuffers[pingPong])
  gl.viewport(0, 0, width, height)
  
  // Uniforms
  const uTime = gl.getUniformLocation(traceProgram, 'uTime')
  const uResolution = gl.getUniformLocation(traceProgram, 'uResolution')
  const uFrame = gl.getUniformLocation(traceProgram, 'uFrame')
  const uTexture = gl.getUniformLocation(traceProgram, 'uTexture')
  const uCameraPos = gl.getUniformLocation(traceProgram, 'uCameraPos')
  const uCameraTarget = gl.getUniformLocation(traceProgram, 'uCameraTarget')
  
  gl.uniform1f(uTime, time * 0.001)
  gl.uniform2f(uResolution, width, height)
  gl.uniform1i(uFrame, frameCount)
  gl.uniform3fv(uCameraPos, camera.pos)
  gl.uniform3fv(uCameraTarget, camera.target)
  
  // Bind previous frame texture
  gl.activeTexture(gl.TEXTURE0)
  gl.bindTexture(gl.TEXTURE_2D, textures[1 - pingPong])
  gl.uniform1i(uTexture, 0)
  
  gl.bindVertexArray(quadVao)
  gl.drawArrays(gl.TRIANGLES, 0, 6)
  
  // 2. Display Pass
  gl.bindFramebuffer(gl.FRAMEBUFFER, null)
  gl.viewport(0, 0, width, height)
  gl.useProgram(displayProgram)
  
  gl.activeTexture(gl.TEXTURE0)
  gl.bindTexture(gl.TEXTURE_2D, textures[pingPong])
  gl.uniform1i(gl.getUniformLocation(displayProgram, 'uTexture'), 0)
  
  gl.drawArrays(gl.TRIANGLES, 0, 6)
  
  // Update State
  pingPong = 1 - pingPong
  frameCount++
  sampleCountEl.innerText = frameCount.toString()
  
  requestAnimationFrame(render)
}

requestAnimationFrame(render)

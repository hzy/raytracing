import './style.css'
import pathtraceWGSL from './shaders/pathtrace.wgsl?raw'
import displayWGSL from './shaders/display.wgsl?raw'

const canvas = document.getElementById('gl-canvas') as HTMLCanvasElement
const sampleCountEl = document.getElementById('sample-count') as HTMLSpanElement

// WebGPU Init
const adapter = await navigator.gpu.requestAdapter()
if (!adapter) {
  alert('WebGPU not supported')
  throw new Error('WebGPU not supported')
}

const device = await adapter.requestDevice()
const context = canvas.getContext('webgpu') as GPUCanvasContext

const presentationFormat: GPUTextureFormat = 'rgba16float'

context.configure({
  device,
  format: presentationFormat,
  alphaMode: 'opaque',
  toneMapping: { mode: 'extended' },
})

// Uniform Buffer (48 bytes)
const uniformBuffer = device.createBuffer({
  size: 48,
  usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST,
})
const uniformData = new ArrayBuffer(48)
const uniformF32 = new Float32Array(uniformData)
const uniformU32 = new Uint32Array(uniformData)

// Bind Group Layouts
const traceBindGroupLayout = device.createBindGroupLayout({
  entries: [
    { binding: 0, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'uniform' } },
    { binding: 1, visibility: GPUShaderStage.FRAGMENT, texture: { sampleType: 'unfilterable-float' } },
  ],
})

const displayBindGroupLayout = device.createBindGroupLayout({
  entries: [
    { binding: 0, visibility: GPUShaderStage.FRAGMENT, texture: { sampleType: 'unfilterable-float' } },
  ],
})

// Shader Modules
const traceModule = device.createShaderModule({ code: pathtraceWGSL })
const displayModule = device.createShaderModule({ code: displayWGSL })

// Render Pipelines
const tracePipeline = device.createRenderPipeline({
  layout: device.createPipelineLayout({ bindGroupLayouts: [traceBindGroupLayout] }),
  vertex: { module: traceModule, entryPoint: 'vs_main' },
  fragment: {
    module: traceModule,
    entryPoint: 'fs_main',
    targets: [{ format: 'rgba32float' }],
  },
  primitive: { topology: 'triangle-list' },
})

const displayPipeline = device.createRenderPipeline({
  layout: device.createPipelineLayout({ bindGroupLayouts: [displayBindGroupLayout] }),
  vertex: { module: displayModule, entryPoint: 'vs_main' },
  fragment: {
    module: displayModule,
    entryPoint: 'fs_main',
    targets: [{ format: presentationFormat }],
  },
  primitive: { topology: 'triangle-list' },
})

// State
let width = canvas.clientWidth
let height = canvas.clientHeight
let frameCount = 0
let pingPong = 0
const accumulationTextures: GPUTexture[] = []
let traceBindGroups: GPUBindGroup[] = []
let displayBindGroups: GPUBindGroup[] = []

function createResources(w: number, h: number) {
  accumulationTextures.forEach(t => t.destroy())
  accumulationTextures.length = 0

  for (let i = 0; i < 2; i++) {
    accumulationTextures.push(device.createTexture({
      size: [w, h],
      format: 'rgba32float',
      usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.TEXTURE_BINDING,
    }))
  }

  traceBindGroups = [0, 1].map(i =>
    device.createBindGroup({
      layout: traceBindGroupLayout,
      entries: [
        { binding: 0, resource: { buffer: uniformBuffer } },
        { binding: 1, resource: accumulationTextures[1 - i].createView() },
      ],
    })
  )

  displayBindGroups = [0, 1].map(i =>
    device.createBindGroup({
      layout: displayBindGroupLayout,
      entries: [
        { binding: 0, resource: accumulationTextures[i].createView() },
      ],
    })
  )
}

function resize() {
  const dpr = Math.min(devicePixelRatio || 1, 2)
  width = canvas.clientWidth * dpr
  height = canvas.clientHeight * dpr
  canvas.width = width
  canvas.height = height
  createResources(width, height)
  frameCount = 0
}

window.addEventListener('resize', resize)
resize()

// Camera
const camera = {
  phi: 1.5,
  theta: 0.0,
  radius: 6.0,
  target: [0, 1.0, 0] as number[],
  pos: [0, 0, 0] as number[],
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
  frameCount = 0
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

function writeUniforms(time: number) {
  uniformF32[0] = time
  uniformU32[1] = frameCount
  uniformF32[2] = width
  uniformF32[3] = height
  uniformF32[4] = camera.pos[0]
  uniformF32[5] = camera.pos[1]
  uniformF32[6] = camera.pos[2]
  // [7] padding
  uniformF32[8] = camera.target[0]
  uniformF32[9] = camera.target[1]
  uniformF32[10] = camera.target[2]
  // [11] padding
  device.queue.writeBuffer(uniformBuffer, 0, uniformData)
}

// Render Loop
function render(time: number) {
  updateCamera()
  writeUniforms(time * 0.001)

  const commandEncoder = device.createCommandEncoder()

  // Pass 1: Path Trace
  const tracePass = commandEncoder.beginRenderPass({
    colorAttachments: [{
      view: accumulationTextures[pingPong].createView(),
      loadOp: 'clear' as const,
      storeOp: 'store' as const,
      clearValue: { r: 0, g: 0, b: 0, a: 1 },
    }],
  })
  tracePass.setPipeline(tracePipeline)
  tracePass.setBindGroup(0, traceBindGroups[pingPong])
  tracePass.draw(3)
  tracePass.end()

  // Pass 2: Display (HDR10)
  const displayPass = commandEncoder.beginRenderPass({
    colorAttachments: [{
      view: context.getCurrentTexture().createView(),
      loadOp: 'clear' as const,
      storeOp: 'store' as const,
      clearValue: { r: 0, g: 0, b: 0, a: 1 },
    }],
  })
  displayPass.setPipeline(displayPipeline)
  displayPass.setBindGroup(0, displayBindGroups[pingPong])
  displayPass.draw(3)
  displayPass.end()

  device.queue.submit([commandEncoder.finish()])

  pingPong = 1 - pingPong
  frameCount++
  sampleCountEl.innerText = frameCount.toString()

  requestAnimationFrame(render)
}

requestAnimationFrame(render)

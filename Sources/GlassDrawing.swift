import MetalKit
import SwiftUI

/// No animation loop at rest. During dictation the GPU draws the entire field
/// in one pass, without invalidating the transcript, history or playback views.
@available(macOS 26.0, *)
struct GlassVoiceField: NSViewRepresentable {
  let recorder: Recorder
  let live: Bool
  let responding: Bool
  @Environment(\.colorScheme) var scheme
  @Environment(\.accessibilityReduceMotion) var reduce

  func makeNSView(context: Context) -> GlassInkView { GlassInkView() }
  func updateNSView(_ view: GlassInkView, context: Context) {
    view.recorder = recorder
    view.configure(live: live && !reduce, settling: responding && !reduce, night: scheme == .dark)
  }
}

@available(macOS 26.0, *)
final class GlassInkView: MTKView, MTKViewDelegate {
  weak var recorder: Recorder?
  private var pipeline: MTLRenderPipelineState?
  private var queue: MTLCommandQueue?
  private var phase: Float = 0
  private var lastCount = 0
  private var lastBuffer: CFTimeInterval = 0
  private var last = CACurrentMediaTime()
  private var activity: Float = 0
  private var volume: Float = 0
  private var active = false
  private var settling = false
  private var dark = false
  private var configured = false
  init() {
    let gpu = MTLCreateSystemDefaultDevice()
    super.init(frame: .zero, device: gpu)
    isPaused = true
    enableSetNeedsDisplay = false
    preferredFramesPerSecond = 60
    colorPixelFormat = .bgra8Unorm
    clearColor = MTLClearColorMake(0, 0, 0, 0)
    layer?.isOpaque = false
    guard let gpu else { return }
    do {
      let file = Paths.resources.appendingPathComponent("Ink.metal")
      let source = try String(contentsOf: file, encoding: .utf8)
      let library = try gpu.makeLibrary(source: source, options: nil)
      let spec = MTLRenderPipelineDescriptor()
      spec.vertexFunction = library.makeFunction(name: "inkVertex")
      spec.fragmentFunction = library.makeFunction(name: "inkFragment")
      let color = spec.colorAttachments[0]!
      color.pixelFormat = colorPixelFormat
      color.isBlendingEnabled = true
      color.sourceRGBBlendFactor = .one
      color.sourceAlphaBlendFactor = .one
      color.destinationRGBBlendFactor = .oneMinusSourceAlpha
      color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
      pipeline = try gpu.makeRenderPipelineState(descriptor: spec)
      queue = gpu.makeCommandQueue()
      delegate = self
    } catch { log("Could not load voice field: " + error.localizedDescription) }
  }
  required init(coder: NSCoder) { fatalError("GlassInkView has no storyboard") }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func configure(live: Bool, settling: Bool, night: Bool) {
    guard !configured || live != active || settling != self.settling || night != dark else {
      return
    }
    configured = true
    if live && !active {
      phase = 0
      lastCount = 0
      lastBuffer = 0
    }
    active = live
    self.settling = settling
    dark = night
    isPaused = false
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { isPaused = false } else { isPaused = true }
  }
  func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
    if size.width > 0 && size.height > 0 { isPaused = false }
  }
  func draw(in view: MTKView) {
    guard bounds.width > 0, let pipeline, let queue, let descriptor = currentRenderPassDescriptor,
      let drawable = currentDrawable, let command = queue.makeCommandBuffer(),
      let encoder = command.makeRenderCommandEncoder(descriptor: descriptor)
    else { return }
    let now = CACurrentMediaTime()
    let dt = Float(min(0.05, now - last))
    last = now
    let count = active ? recorder?.total ?? 0 : 0
    if count != lastCount {
      lastCount = count
      lastBuffer = now
    }
    let signal = active && now - lastBuffer < 0.35 ? recorder?.audioLevel ?? 0 : 0
    let meter = min(1, max(0, (signal - 0.025) * 1.9))
    let requested: Float = active ? min(1, meter * 5) : settling ? 0.28 : 0
    phase += dt * min(1, requested * 3 + volume)
    activity += (requested - activity) * (1 - exp(-dt * 10))
    volume += (meter - volume) * (1 - exp(-dt * (meter > volume ? 25 : 9)))
    let still = requested == 0 && activity < 0.002
    if still {
      activity = 0
      volume = 0
    }
    let columns = max(2, Int(bounds.width / 3.5))
    var uniforms = SIMD8<Float>(
      Float(bounds.width), Float(drawableSize.width / bounds.width),
      phase, activity, volume, dark ? 1 : 0, Float(columns), Float(bounds.height))
    encoder.setRenderPipelineState(pipeline)
    encoder.setVertexBytes(&uniforms, length: MemoryLayout<SIMD8<Float>>.stride, index: 0)
    encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: columns * 79)
    encoder.endEncoding()
    command.present(drawable)
    command.commit()
    if still && !active { isPaused = true }
  }
}

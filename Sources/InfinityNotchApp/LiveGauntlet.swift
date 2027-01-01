import AppKit
import SceneKit
import MetalKit
import SwiftUI
import InfinityCore

/// Native Metal-backed view. SwiftUI controls the clock so hidden panels and static poses do not render continuously.
final class GauntletViewport: MTKView, MTKViewDelegate {
    let handScene = GauntletScene()
    private let renderer: SCNRenderer
    private let queue: MTLCommandQueue?
    var cadence: RenderCadence?
    private var dissolve: GauntletDissolve?
    private lazy var ash: GauntletAsh? = {
        guard let device else { return nil }
        do { return try GauntletAsh(device: device) }
        catch {
            if cadence != nil { print("ashShaderError=\(error)") }
            return nil
        }
    }()

    func display(_ sample: HandSample) {
        dissolve = sample.frame?.dissolve
        let useAsh = sample.emerges && !sample.reduced && ash != nil
        handScene?.update(sample, erodesSurface: useAsh)
        needsDisplay = true
    }

    init() {
        let gpu = MTLCreateSystemDefaultDevice()
        queue = gpu?.makeCommandQueue()
        renderer = SCNRenderer(device: gpu, options: nil)
        super.init(frame: .zero, device: gpu)
        renderer.scene = handScene?.scene
        renderer.pointOfView = handScene?.camera
        colorPixelFormat = .bgra8Unorm_srgb
        depthStencilPixelFormat = .depth32Float_stencil8
        sampleCount = gpu?.supportsTextureSampleCount(4) == true ? 4 : 1
        clearColor = MTLClearColorMake(0,0,0,0)
        framebufferOnly = false
        layer?.isOpaque = false
        isPaused = true
        enableSetNeedsDisplay = true
        delegate = self
    }
    required init(coder: NSCoder) { fatalError("Programmatic viewport") }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { needsDisplay = true }
    func draw(in view: MTKView) { _ = drawFrame(copyPixels: false) }

    /// Read back only this view's own drawable for isolated diagnostics.
    func captureDrawable() -> CGImage? { drawFrame(copyPixels: true) }
    private func drawFrame(copyPixels: Bool) -> CGImage? {
        guard drawableSize.width > 0,drawableSize.height > 0,let command = queue?.makeCommandBuffer(),
              let descriptor = currentRenderPassDescriptor, let drawable = currentDrawable else { return nil }
        let w = drawable.texture.width, h = drawable.texture.height
        renderer.render(atTime: ProcessInfo.processInfo.systemUptime,
                        viewport: CGRect(x:0,y:0,width:w,height:h), commandBuffer:command, passDescriptor:descriptor)
        if let dissolve, dissolve.particleLimit > 0, let ash {
            if !ash.draw(dissolve, over: drawable.texture, command: command), cadence != nil {
                print("ashRenderFailed=true")
            }
        }
        let stride = (w*4+255)/256*256
        var pixels: MTLBuffer?
        if copyPixels, let buffer = device?.makeBuffer(length:stride*h,options:.storageModeShared),
           let blit = command.makeBlitCommandEncoder() {
            blit.copy(from: drawable.texture,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOrigin(x:0,y:0,z:0),
                      sourceSize:MTLSize(width:w,height:h,depth:1),to:buffer,destinationOffset:0,
                      destinationBytesPerRow:stride,destinationBytesPerImage:stride*h)
            blit.endEncoding()
            pixels = buffer
        }
        if let probe = cadence {
            let progress = dissolve?.progress
            command.addCompletedHandler { buffer in
                if buffer.status == .completed {
                    probe.record(progress: progress, gpuMS: (buffer.gpuEndTime - buffer.gpuStartTime) * 1000)
                }
            }
        }
        command.present(drawable)
        command.commit()
        guard let pixels else { return nil }
        command.waitUntilCompleted()
        guard command.status == .completed,let provider = CGDataProvider(data:Data(bytes:pixels.contents(),count:stride*h) as CFData)
        else { return nil }
        return CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:stride,
                       space:CGColorSpace(name:CGColorSpace.sRGB)!,
                       bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedFirst.rawValue).union(.byteOrder32Little),
                       provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent)
    }
}

struct NativeGauntlet: NSViewRepresentable {
    let sample: HandSample
    var cadence: RenderCadence?
    func makeNSView(context: Context) -> GauntletViewport { GauntletViewport() }
    func updateNSView(_ view: GauntletViewport, context: Context) {
        view.cadence = cadence
        view.display(sample)
    }
}

struct LiveGauntlet: View {
    let sequence: SnapSequence?
    let states: [Stone: StoneState]
    var height: CGFloat = 132
    var yaw: Float = 0
    var pitch: Float = 0
    var outside = false
    var rehearsal = false
    var cadence: RenderCadence?
    @Environment(\.visualTime) private var diagnosticClock
    @ReducedVisualMotion private var reduced

    var body: some View {
        if GauntletScene.available && diagnosticClock == nil {
            let loose = states.values.contains { $0 == .active || $0 == .collecting }
            VisualClock(moving: sequence != nil || loose, fps: sequence == nil ? 12 : 30,
                        allowOpacityFade: outside && sequence?.outcome == .verified) { time in
                let frame = outside ? sequence?.actionFrame(at: time, reduced: reduced) : sequence?.frame(at: time, reduced: reduced)
                VStack(spacing: 0) {
                    NativeGauntlet(sample: HandSample(frame: frame, participants: sequence?.participants ?? [],
                                                    states: states, yaw: yaw, pitch: pitch, reduced: reduced,
                                                    emerges: outside, time: time), cadence: cadence)
                    if rehearsal { actionLabel("동작 미리보기") }
                    else if let frame { actionLabel(frame.displayTitle) }
                }
            }.frame(height: height)
        } else {
            SnapStage(sequence: sequence, states: states, height: height, outside: outside, rehearsal: rehearsal)
        }
    }
    private func actionLabel(_ text: String) -> some View {
        Text(text).font(.caption.weight(.medium)).foregroundStyle(.white)
            .padding(.horizontal,8).padding(.vertical,3)
            .background(.black.opacity(outside ? 0.74 : 0), in: Capsule())
    }
}

struct SnapSizeControl: View {
    @ObservedObject var model: PanelModel
    var body: some View {
        HStack(spacing: 8) {
            Text("스냅 크기").font(.caption)
            Slider(value: Binding(get: { Double(model.snapSize.points) },
                                  set: { model.setSnapSize(SnapActionSize(Int($0.rounded()))) }),
                   in: Double(SnapActionSize.range.lowerBound)...Double(SnapActionSize.range.upperBound), step: 16)
                .controlSize(.small).accessibilityLabel("스냅 크기")
                .accessibilityValue(model.snapSize.fitsScreen ? "화면에 맞춤" : "\(model.snapSize.points)포인트")
            Menu {
                Button("160 pt") { model.setSnapSize(SnapActionSize(160)) }
                Button("384 pt · 기본") { model.setSnapSize(.standard) }
                Button("800 pt") { model.setSnapSize(SnapActionSize(800)) }
                Divider()
                Button("화면에 맞춤") { model.setSnapSize(.fitScreen) }
            } label: {
                Text(model.snapSize.fitsScreen ? "화면 맞춤" : "\(model.snapSize.points) pt")
                    .font(.caption.monospacedDigit())
            }.fixedSize().controlSize(.small).accessibilityLabel("스냅 크기 선택")
            Button("동작 보기") { model.previewAction?() }.controlSize(.small)
                .disabled(model.busy || model.sequence?.outcome == nil && model.sequence != nil)
        }
    }
}

final class RenderCadence {
    private let lock = NSLock()
    private var times: [TimeInterval] = []
    private var gpu: [Double] = []
    func record(progress: Double?, gpuMS: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        defer { lock.unlock() }
        times.append(now)
        if let progress, progress > 0, progress < 1, gpuMS > 0 { gpu.append(gpuMS) }
    }
    var dissolveGPU: [Double] {
        lock.lock()
        defer { lock.unlock() }
        return gpu
    }
    var intervals: [Double] {
        lock.lock()
        defer { lock.unlock() }
        return zip(times.dropFirst(),times).map { ($0-$1)*1000 }
    }
}

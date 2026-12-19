import CameraCore
import MetalKit
import Monitoring
import SwiftUI

/// What one view shows of the pictures held by `MonitorRenderer`.
struct ViewLook: Equatable {
    enum Output { case monitor, clean }
    var output = Output.monitor
    var settings = ViewerSettings()
    var pan = CGSize.zero
    /// Share of the picture covered by the reference still, from the left. `nil` without comparison.
    var wipe: Double?
}

/// Draws the newest pictures into any number of views.
@MainActor
final class MonitorRenderer: NSObject, MTKViewDelegate {
    let device: any MTLDevice
    private(set) var reference: (any MTLTexture)?
    private var monitor: (any MTLTexture)?
    private var clean: (any MTLTexture)?
    /// A copy of what the main viewer shows, for tests.
    var monitorPicture: PixelFrame? { monitor.map { PixelFrame($0) } }
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState
    private let views = NSHashTable<MonitorMTKView>.weakObjects()

    private struct Quad {
        var rect: SIMD4<Float>
        var flip: SIMD2<Float>
        /// Metal reads 32 bytes, the alignment of `rect` included.
        var padding = SIMD2<Float>.zero
    }

    init(processor: MonitorProcessor) throws {
        device = processor.device
        guard let queue = device.makeCommandQueue() else { throw MonitorError.metalUnavailable }
        self.queue = queue
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = processor.library.makeFunction(name: "quadVertex")
        descriptor.fragmentFunction = processor.library.makeFunction(name: "quadFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    func makeView() -> MonitorMTKView {
        let view = MonitorMTKView(frame: .zero, device: device)
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0.03, green: 0.03, blue: 0.03, alpha: 1)
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.delegate = self
        views.add(view)
        return view
    }

    func show(monitor texture: (any MTLTexture)?) {
        monitor = texture
        redraw(.monitor)
    }

    func show(clean texture: (any MTLTexture)?) {
        clean = texture
        redraw(.clean)
    }

    func setReference(_ texture: (any MTLTexture)?) {
        reference = texture
        redraw(.monitor)
    }

    private func redraw(_ output: ViewLook.Output) {
        for view in views.allObjects where view.look.output == output { view.needsDisplay = true }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { view.needsDisplay = true }

    func draw(in view: MTKView) {
        guard let view = view as? MonitorMTKView, view.bounds.width > 0, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let commands = encode(pass, viewSize: view.bounds.size, backingScale: view.drawableSize.width / view.bounds.width, look: view.look) else { return }
        commands.present(drawable)
        commands.commit()
    }

    func encode(_ pass: MTLRenderPassDescriptor, viewSize: CGSize, backingScale: Double, look: ViewLook = ViewLook()) -> (any MTLCommandBuffer)? {
        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        defer { encoder.endEncoding() }
        guard viewSize.width > 0, viewSize.height > 0 else { return commands }
        encoder.setRenderPipelineState(pipeline)

        func draw(_ texture: any MTLTexture, in rect: CGRect) {
            let settings = look.settings
            var quad = Quad(rect: SIMD4(Float(rect.midX / viewSize.width * 2 - 1), Float(1 - rect.midY / viewSize.height * 2),
                                        Float(rect.width / viewSize.width), Float(rect.height / viewSize.height)),
                            flip: SIMD2(settings.mirrored ? 1 : 0, settings.upsideDown ? 1 : 0))
            encoder.setVertexBytes(&quad, length: MemoryLayout<Quad>.stride, index: 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        func place(_ texture: any MTLTexture) -> CGRect {
            look.settings.imageRect(image: CGSize(width: texture.width, height: texture.height), view: viewSize, backingScale: backingScale, pan: look.pan)
        }

        if let texture = look.output == .clean ? clean : monitor {
            let rect = place(texture)
            draw(texture, in: rect)
            if let wipe = look.wipe, let reference {
                let edge = rect.minX + rect.width * min(1, max(0, wipe))
                let width = Int(min(viewSize.width, max(0, edge)) * backingScale), height = Int(viewSize.height * backingScale)
                if width > 0 {
                    encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: width, height: height))
                    draw(reference, in: place(reference))
                }
            }
        }
        return commands
    }
}

final class MonitorMTKView: MTKView {
    var look = ViewLook() { didSet { if look != oldValue { needsDisplay = true } } }
}

struct MonitorView: NSViewRepresentable {
    let renderer: MonitorRenderer
    let look: ViewLook

    func makeNSView(context: Context) -> MonitorMTKView {
        let view = renderer.makeView()
        view.look = look
        return view
    }

    func updateNSView(_ view: MonitorMTKView, context: Context) { view.look = look }
}

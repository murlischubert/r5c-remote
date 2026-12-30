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
    /// Strength of a picture laid over this one, from 0 to 1. `nil` without one.
    var overlay: Double?
}

/// Draws the newest pictures into any number of views.
@MainActor
final class MonitorRenderer: NSObject, MTKViewDelegate {
    let device: any MTLDevice
    private(set) var reference: (any MTLTexture)?
    /// A layout, or the last frame of an animation. Can be transparent.
    private(set) var overlay: (any MTLTexture)?
    private var monitor: (any MTLTexture)?
    private var clean: (any MTLTexture)?
    /// A copy of what the main viewer shows, for tests.
    var monitorPicture: PixelFrame? { monitor.map { PixelFrame($0) } }
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState
    private let overlayPipeline: any MTLRenderPipelineState
    private let views = NSHashTable<MonitorMTKView>.weakObjects()

    private struct Quad {
        var rect: SIMD4<Float>
        var flip: SIMD2<Float>
        /// Only the first number counts. Metal reads 32 bytes, the alignment of `rect` included.
        var strength = SIMD2<Float>.zero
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
        descriptor.fragmentFunction = processor.library.makeFunction(name: "overlayFragment")
        let color = descriptor.colorAttachments[0]!
        color.isBlendingEnabled = true
        (color.sourceRGBBlendFactor, color.destinationRGBBlendFactor) = (.one, .oneMinusSourceAlpha)
        (color.sourceAlphaBlendFactor, color.destinationAlphaBlendFactor) = (.zero, .one)
        overlayPipeline = try device.makeRenderPipelineState(descriptor: descriptor)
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

    func setOverlay(_ texture: (any MTLTexture)?) {
        overlay = texture
        redraw(.monitor)
    }

    /// Somebody types in the window of the main viewer, also while another app is in front.
    var isTyping: Bool { views.allObjects.contains { $0.look.output == .monitor && $0.window?.firstResponder is NSText } }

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

        func draw(_ texture: any MTLTexture, in rect: CGRect, strength: Double = 1) {
            let settings = look.settings
            var quad = Quad(rect: SIMD4(Float(rect.midX / viewSize.width * 2 - 1), Float(1 - rect.midY / viewSize.height * 2),
                                        Float(rect.width / viewSize.width), Float(rect.height / viewSize.height)),
                            flip: SIMD2(settings.mirrored ? 1 : 0, settings.upsideDown ? 1 : 0), strength: SIMD2(Float(strength), 0))
            encoder.setVertexBytes(&quad, length: MemoryLayout<Quad>.stride, index: 0)
            encoder.setFragmentBytes(&quad, length: MemoryLayout<Quad>.stride, index: 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        func place(_ texture: any MTLTexture) -> CGRect {
            look.settings.imageRect(image: CGSize(width: texture.width, height: texture.height), view: viewSize, backingScale: backingScale, pan: look.pan)
        }

        if let texture = look.output == .clean ? clean : monitor {
            let rect = place(texture)
            draw(texture, in: rect)
            if let strength = look.overlay, strength > 0, let overlay {
                encoder.setRenderPipelineState(overlayPipeline)
                draw(overlay, in: Self.cover(overlay, over: rect, desqueeze: look.settings.desqueeze), strength: min(1, strength))
                encoder.setRenderPipelineState(pipeline)
            }
            if let wipe = look.wipe, let reference {
                let edge = rect.minX + rect.width * min(1, max(0, wipe))
                let width = Int(min(viewSize.width, max(0, edge)) * backingScale), height = Int(viewSize.height * backingScale)
                if width > 0 {
                    encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: width, height: height))
                    draw(reference, in: Self.cover(reference, over: rect, desqueeze: look.settings.desqueeze))
                }
            }
        }
        return commands
    }
}

extension MonitorRenderer {
    /// A photo has many more pixels than the live picture, and often another shape. The same thing has to be in the same place in both, so the width counts.
    /// An upright picture over a wide one is only fitted in, because then nobody can say what belongs where.
    /// `desqueeze` widens what comes from an anamorphic lens, like the live picture.
    static func cover(_ texture: any MTLTexture, over rect: CGRect, desqueeze: Double = 1) -> CGRect {
        let shape = Double(texture.width) * desqueeze / Double(max(1, texture.height)), isAlike = (shape >= 1) == (rect.width >= rect.height)
        let width = isAlike ? rect.width : min(rect.width, rect.height * shape), height = width / shape
        return CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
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

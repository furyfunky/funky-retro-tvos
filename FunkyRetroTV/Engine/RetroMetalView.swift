import Foundation
import Metal
import MetalKit
import UIKit

enum RetroVideoFilter: Int, CaseIterable, Identifiable, Codable {
    case sharp = 0
    case nearest = 1
    case crt = 2
    case smooth = 3

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .sharp: return "Sharp 4K"
        case .nearest: return "Pixel Gốc"
        case .crt: return "CRT Cổ Điển"
        case .smooth: return "Mịn (Bilinear)"
        }
    }
}

enum RetroAspectMode: Int, CaseIterable, Identifiable, Codable {
    case native = 0
    case fill16x9 = 1
    case integer = 2

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .native: return "Tỉ lệ gốc"
        case .fill16x9: return "Toàn màn 16:9"
        case .integer: return "Nguyên pixel"
        }
    }
}

private struct RetroUniformsCPU {
    var scale: SIMD2<Float>
    var sourceSize: SIMD2<Float>
    var outputSize: SIMD2<Float>
    var rotation: UInt32
    var filterMode: UInt32
}

/// High-performance Metal renderer for all CPU-rendered libretro cores (NES, SNES, GB/GBC/GBA,
/// Genesis/SMS/GG, PCE, Atari, PS1, Arcade/Neo Geo, NDS).
final class RetroMetalView: MTKView, MTKViewDelegate {
    private var commandQueue: MTLCommandQueue?
    private var pipelineState: MTLRenderPipelineState?

    private let frameLock = NSLock()
    private var texture: MTLTexture?
    private var frameWidth: Int = 0
    private var frameHeight: Int = 0
    private var frameAspect: Float = 4.0 / 3.0
    private var frameRotation: UInt32 = 0
    private var hasValidFrame = false
    private var drawScheduled = false

    var filterMode: RetroVideoFilter = .sharp
    var aspectMode: RetroAspectMode = .native

    override init(frame frameRect: CGRect, device: MTLDevice?) {
        let dev = device ?? MTLCreateSystemDefaultDevice()
        super.init(frame: frameRect, device: dev)
        configureMetal(device: dev)
    }

    convenience init(frame: CGRect) {
        self.init(frame: frame, device: MTLCreateSystemDefaultDevice())
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        let dev = MTLCreateSystemDefaultDevice()
        self.device = dev
        configureMetal(device: dev)
    }

    private func configureMetal(device: MTLDevice?) {
        backgroundColor = .black
        isOpaque = true
        isUserInteractionEnabled = false
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        colorPixelFormat = .bgra8Unorm
        framebufferOnly = true
        isPaused = true
        enableSetNeedsDisplay = false
        delegate = self

        guard let device else { return }
        commandQueue = device.makeCommandQueue()

        guard let library = device.makeDefaultLibrary(),
              let vertFn = library.makeFunction(name: "retro_vertex"),
              let fragFn = library.makeFunction(name: "retro_fragment") else {
            return
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertFn
        desc.fragmentFunction = fragFn
        desc.colorAttachments[0].pixelFormat = colorPixelFormat
        pipelineState = try? device.makeRenderPipelineState(descriptor: desc)
    }

    /// Called on the emulation thread when a new BGRA8888 frame arrives.
    func updateFrame(bgraData: UnsafePointer<UInt8>, width: Int, height: Int, aspectRatio: Float, rotation: UInt32) {
        guard width > 0, height > 0, let device else { return }

        frameLock.lock()
        if texture == nil || frameWidth != width || frameHeight != height {
            let td = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: width,
                height: height,
                mipmapped: false
            )
            td.usage = [.shaderRead]
            td.storageMode = .shared
            texture = device.makeTexture(descriptor: td)
            frameWidth = width
            frameHeight = height
        }

        var shouldSchedule = false
        if let tex = texture {
            let region = MTLRegionMake2D(0, 0, width, height)
            tex.replace(region: region, mipmapLevel: 0, withBytes: bgraData, bytesPerRow: width * 4)
            frameAspect = aspectRatio > 0.1 ? aspectRatio : Float(width) / Float(height)
            frameRotation = rotation
            hasValidFrame = true
            if !drawScheduled {
                drawScheduled = true
                shouldSchedule = true
            }
        }
        frameLock.unlock()

        if shouldSchedule {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.frameLock.lock()
                self.drawScheduled = false
                self.frameLock.unlock()
                self.draw()
            }
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let commandQueue,
              let pipelineState,
              let drawable = currentDrawable,
              let rpd = currentRenderPassDescriptor else {
            return
        }

        frameLock.lock()
        guard hasValidFrame, let tex = texture, frameWidth > 0, frameHeight > 0 else {
            frameLock.unlock()
            return
        }
        let w = Float(frameWidth)
        let h = Float(frameHeight)
        let targetAR = frameAspect
        let rot = frameRotation
        frameLock.unlock()

        let outW = max(Float(drawableSize.width), 1)
        let outH = max(Float(drawableSize.height), 1)
        let screenAR = outW / outH

        var sx: Float = 1.0
        var sy: Float = 1.0
        switch aspectMode {
        case .native:
            if targetAR > screenAR {
                sy = screenAR / targetAR
            } else {
                sx = targetAR / screenAR
            }
        case .fill16x9:
            sx = 1.0
            sy = 1.0
        case .integer:
            let srcW = (rot == 1 || rot == 3) ? h : w
            let srcH = (rot == 1 || rot == 3) ? w : h
            let scale = floor(min(outW / srcW, outH / srcH))
            if scale >= 1.0 {
                let targetW = srcH * scale * targetAR
                let targetH = srcH * scale
                sx = min(1.0, targetW / outW)
                sy = min(1.0, targetH / outH)
            } else if targetAR > screenAR {
                sy = screenAR / targetAR
            } else {
                sx = targetAR / screenAR
            }
        }

        var uniforms = RetroUniformsCPU(
            scale: SIMD2<Float>(sx, sy),
            sourceSize: SIMD2<Float>(w, h),
            outputSize: SIMD2<Float>(outW, outH),
            rotation: rot,
            filterMode: UInt32(filterMode.rawValue)
        )

        guard let cmdBuf = commandQueue.makeCommandBuffer(),
              let enc = cmdBuf.makeRenderCommandEncoder(descriptor: rpd) else {
            return
        }
        enc.setRenderPipelineState(pipelineState)
        enc.setVertexBytes(&uniforms, length: MemoryLayout<RetroUniformsCPU>.stride, index: 0)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<RetroUniformsCPU>.stride, index: 0)
        enc.setFragmentTexture(tex, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()

        cmdBuf.present(drawable)
        cmdBuf.commit()
    }
}

import CoreGraphics
import Foundation
import ImageIO
import Metal
import os

/// The world rectangle a picture shows (skeleton units, y up): x, y the bottom-left corner.
struct MascotWorldRect: Equatable {
    var x: Double
    var y: Double
    var w: Double
    var h: Double
}

/**
 * Her figure through Metal: the TS SpineRenderer's one draw call (premultiplied
 * alpha, the figure texture with mipmaps) into a transparent target, the world
 * rectangle mapped onto the whole target, y up. Owns its vertex / index buffers and
 * holds the shared device objects (``MascotGPU``).
 *
 * Main thread only. The buffers are a ring of three so the CPU never writes a
 * slot the GPU may still read. A picture takes a slot first (``reserveSlot()``,
 * which never waits: with all three in flight the picture is dropped and
 * ``onSlotFreed`` asks for it again once one frees), then encodes into it; every
 * command buffer `encode` returns must be committed (its completion frees the
 * slot), and a slot taken but never encoded goes back through ``releaseSlot(_:)``.
 * Metal keeps a buffer a committed command buffer uses alive until it completes,
 * so dropping the renderer while a picture is in flight is safe.
 */
final class MascotRenderer {
    static let pixelFormat = MTLPixelFormat.bgra8Unorm
    static let ringSize = 3

    /// A ring slot taken for one picture (``reserveSlot()``).
    struct Slot {
        fileprivate let index: Int
    }

    let gpu: MascotGPU
    var device: MTLDevice { gpu.device }
    private let ring: [MTLBuffer]
    private var slot = 0
    private let inFlight = DispatchSemaphore(value: MascotRenderer.ringSize)
    /// A picture was dropped for want of a slot: the next freed slot calls ``onSlotFreed``.
    private let dropped = OSAllocatedUnfairLock(initialState: false)
    /// Called on the main queue when a slot frees after a dropped picture (redraw it then).
    var onSlotFreed: (() -> Void)?
    private let uvOffset: Int
    private let colorOffset: Int
    private let indexOffset: Int

    struct SetupError: Error, CustomStringConvertible {
        let description: String
    }

    convenience init(device: MTLDevice, image: CGImage, vertexCapacity: Int, indexCapacity: Int) throws {
        try self.init(gpu: MascotGPU(device: device, image: image), vertexCapacity: vertexCapacity, indexCapacity: indexCapacity)
    }

    /// Buffers for a figure of `vertexCapacity` / `indexCapacity` (the mesh's).
    init(gpu: MascotGPU, vertexCapacity: Int, indexCapacity: Int) throws {
        self.gpu = gpu
        // One buffer per ring slot: positions | uvs | colours | indices (each section 256-aligned).
        func align(_ n: Int) -> Int { (n + 255) & ~255 }
        let vcap = max(1, vertexCapacity)
        uvOffset = align(vcap * 8)
        colorOffset = uvOffset + align(vcap * 8)
        indexOffset = colorOffset + align(vcap * 4)
        let length = indexOffset + align(max(1, indexCapacity) * 2)
        var ring: [MTLBuffer] = []
        for i in 0..<Self.ringSize {
            guard let b = gpu.device.makeBuffer(length: length, options: .storageModeShared) else {
                throw SetupError(description: "no vertex buffer")
            }
            b.label = "NanahoMascot mesh \(i)"
            ring.append(b)
        }
        self.ring = ring
    }

    /// Decodes her figure image (WebP: CGImageSource reads it on iOS 14+ / macOS 11+), fully, off the caller's frame.
    static func decodeImage(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        return CGImageSourceCreateImageAtIndex(src, 0, opts)
    }

    /**
     * Takes a ring slot for one picture without waiting (the main thread never blocks
     * on the GPU). nil when all three are still in flight: the picture is dropped,
     * and ``onSlotFreed`` fires once one frees. Take it before the drawable, so a
     * dropped picture holds no drawable either.
     */
    func reserveSlot() -> Slot? {
        if inFlight.wait(timeout: .now()) != .success {
            // Mark the drop, then look once more: a slot freed in between found no mark.
            dropped.withLock { $0 = true }
            guard inFlight.wait(timeout: .now()) == .success else { return nil }
            dropped.withLock { $0 = false }
        }
        defer { slot = (slot + 1) % Self.ringSize }
        return Slot(index: slot)
    }

    /// Gives back a slot no committed command buffer will free (the picture was not encoded).
    func releaseSlot(_ slot: Slot) {
        if Self.free(inFlight, dropped) { DispatchQueue.main.async { [weak self] in self?.onSlotFreed?() } }
    }

    /// Frees a slot; true when a picture was dropped meanwhile (ask for it again).
    /// Runs on the GPU's completion thread too.
    private static func free(_ sem: DispatchSemaphore, _ dropped: OSAllocatedUnfairLock<Bool>) -> Bool {
        sem.signal()
        return dropped.withLock { d -> Bool in
            defer { d = false }
            return d
        }
    }

    /// One picture in a slot it takes itself (``reserveSlot()``): nil when none is free.
    func encode(_ mesh: MascotMesh?, world: MascotWorldRect, pass: MTLRenderPassDescriptor) -> MTLCommandBuffer? {
        guard let slot = reserveSlot() else { return nil }
        return encode(mesh, world: world, pass: pass, slot: slot)
    }

    /**
     * Encodes one picture into `slot`: clears `pass`'s target to transparent and draws the mesh
     * (nil: nothing, a transparent picture) with `world` mapped onto it. Returns the command buffer, not yet committed
     * (the caller presents a drawable on it, or waits for it); its completion frees the slot.
     * nil when the GPU gave none, and the slot is free again.
     */
    func encode(_ mesh: MascotMesh?, world: MascotWorldRect, pass: MTLRenderPassDescriptor, slot: Slot) -> MTLCommandBuffer? {
        let target = pass.colorAttachments[0]!
        target.loadAction = .clear
        target.storeAction = .store
        target.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let cb = gpu.queue.makeCommandBuffer() else {
            releaseSlot(slot)
            return nil
        }
        cb.label = "NanahoMascot picture"
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else {
            releaseSlot(slot)
            return nil
        }
        // The last failable step is behind us: the completion frees the slot from here.
        let sem = inFlight, dropped = dropped
        cb.addCompletedHandler { [weak self] _ in
            if MascotRenderer.free(sem, dropped) { DispatchQueue.main.async { self?.onSlotFreed?() } }
        }
        if let mesh, mesh.vertexCount > 0, mesh.indexCount > 0, world.w > 0, world.h > 0 {
            let vn = min(mesh.vertexCount, mesh.vertexCapacity)
            let ixn = min(mesh.indexCount, mesh.indexCapacity)
            let buf = ring[slot.index]
            let base = buf.contents()
            mesh.positions.withUnsafeBytes { base.copyMemory(from: $0.baseAddress!, byteCount: vn * 8) }
            mesh.uvs.withUnsafeBytes { (base + uvOffset).copyMemory(from: $0.baseAddress!, byteCount: vn * 8) }
            mesh.rgba.withUnsafeBytes { (base + colorOffset).copyMemory(from: $0.baseAddress!, byteCount: vn * 4) }
            mesh.indices.withUnsafeBytes { (base + indexOffset).copyMemory(from: $0.baseAddress!, byteCount: ixn * 2) }
            var view = SIMD4<Float>(Float(world.x), Float(world.y), Float(2 / world.w), Float(2 / world.h))
            enc.setRenderPipelineState(gpu.pipeline)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.setVertexBuffer(buf, offset: uvOffset, index: 1)
            enc.setVertexBuffer(buf, offset: colorOffset, index: 2)
            enc.setVertexBytes(&view, length: MemoryLayout<SIMD4<Float>>.size, index: 3)
            enc.setFragmentTexture(gpu.texture, index: 0)
            enc.setFragmentSamplerState(gpu.sampler, index: 0)
            enc.drawIndexedPrimitives(
                type: .triangle, indexCount: ixn, indexType: .uint16, indexBuffer: buf, indexBufferOffset: indexOffset
            )
        }
        enc.endEncoding()
        return cb
    }
}

/**
 * Her device objects no picture changes: the command queue, the pipeline, the sampler and
 * the figure texture. Making them is the slow part of her start (the shader is compiled from
 * source at runtime, so the build needs no offline Metal toolchain; the texture is 4 MB), so
 * ``MascotShared`` makes them once off the main thread. Every Metal object here may be used
 * from any thread.
 */
/// 1-byte-per-pixel alpha map of her figure texture, built once from the
/// decoded RGBA8 buffer uploaded to Metal so event-time posed hit tests need
/// zero GPU readback and zero per-frame work.
struct MascotAlphaMap: Sendable {
    let width: Int
    let height: Int
    let alpha: [UInt8]

    init(rgbaPixels: [UInt8], width: Int, height: Int) {
        self.width = width
        self.height = height
        let count = width * height
        var a = [UInt8](repeating: 0, count: count)
        var i = 0
        while i < count {
            a[i] = rgbaPixels[i * 4 + 3]
            i += 1
        }
        self.alpha = a
    }

    init?(image: CGImage) {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0 else { return nil }
        let rowBytes = w * 4
        var pixels = [UInt8](repeating: 0, count: rowBytes * h)
        let ok: Bool = pixels.withUnsafeMutableBytes { raw in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(
                      data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: rowBytes,
                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }
            ctx.setBlendMode(.copy)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        self.init(rgbaPixels: pixels, width: w, height: h)
    }

    func alphaAt(u: Float, v: Float) -> UInt8 {
        guard width > 0, height > 0 else { return 0 }
        let x = min(width - 1, max(0, Int((u * Float(width)).rounded(.down))))
        let y = min(height - 1, max(0, Int((v * Float(height)).rounded(.down))))
        return alpha[y * width + x]
    }
}

final class MascotGPU: @unchecked Sendable {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    let sampler: MTLSamplerState
    let texture: MTLTexture
    let alphaMap: MascotAlphaMap

    init(device: MTLDevice, image: CGImage) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw MascotRenderer.SetupError(description: "no command queue") }
        queue.label = "NanahoMascot"
        self.queue = queue

        let library = try device.makeLibrary(source: Self.shaderSource, options: nil)
        let pd = MTLRenderPipelineDescriptor()
        pd.label = "NanahoMascot"
        pd.vertexFunction = library.makeFunction(name: "mascot_vertex")
        pd.fragmentFunction = library.makeFunction(name: "mascot_fragment")
        let vd = MTLVertexDescriptor()
        vd.attributes[0].format = .float2
        vd.attributes[0].bufferIndex = 0
        vd.attributes[1].format = .float2
        vd.attributes[1].bufferIndex = 1
        vd.attributes[2].format = .uchar4Normalized
        vd.attributes[2].bufferIndex = 2
        vd.layouts[0].stride = 8
        vd.layouts[1].stride = 8
        vd.layouts[2].stride = 4
        pd.vertexDescriptor = vd
        let color = pd.colorAttachments[0]!
        color.pixelFormat = MascotRenderer.pixelFormat
        // Premultiplied colour and texture: ONE, ONE_MINUS_SRC_ALPHA, as the TS and GLES renderers.
        color.isBlendingEnabled = true
        color.rgbBlendOperation = .add
        color.alphaBlendOperation = .add
        color.sourceRGBBlendFactor = .one
        color.sourceAlphaBlendFactor = .one
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try device.makeRenderPipelineState(descriptor: pd)

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear
        sd.magFilter = .linear
        sd.mipFilter = .linear
        sd.sAddressMode = .clampToEdge
        sd.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: sd) else { throw MascotRenderer.SetupError(description: "no sampler") }
        self.sampler = sampler

        let built = try Self.makeTexture(device: device, queue: queue, image: image)
        texture = built.texture
        alphaMap = built.alphaMap
    }

    /// Her figure texture as premultiplied RGBA8 with a full mip chain, plus its 1-byte alpha map.
    private static func makeTexture(device: MTLDevice, queue: MTLCommandQueue, image: CGImage) throws -> (texture: MTLTexture, alphaMap: MascotAlphaMap) {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0 else { throw MascotRenderer.SetupError(description: "empty figure image") }
        let rowBytes = w * 4
        var pixels = [UInt8](repeating: 0, count: rowBytes * h)
        let drawn: Bool = pixels.withUnsafeMutableBytes { raw in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(
                      data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: rowBytes,
                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }
            ctx.setBlendMode(.copy)
            // A bitmap context's first row in memory is the image's top row: v = 0 at the top, as the atlas.
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { throw MascotRenderer.SetupError(description: "figure image not drawable") }
        let alphaMap = MascotAlphaMap(rgbaPixels: pixels, width: w, height: h)
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: true)
        td.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: td) else { throw MascotRenderer.SetupError(description: "no texture") }
        tex.label = "NanahoMascot figure"
        pixels.withUnsafeBytes { raw in
            tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: rowBytes)
        }
        if tex.mipmapLevelCount > 1 {
            guard let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() else {
                throw MascotRenderer.SetupError(description: "no blit encoder")
            }
            blit.generateMipmaps(for: tex)
            blit.endEncoding()
            cb.commit()
            // iOS refuses GPU work in the background: without its mipmaps she would stay
            // blurred, so she keeps the full-size level alone (uploaded by the CPU).
            cb.waitUntilCompleted()
            if cb.status == .error, let plain = tex.makeTextureView(
                pixelFormat: .rgba8Unorm, textureType: .type2D, levels: 0..<1, slices: 0..<1
            ) { return (plain, alphaMap) }
        }
        return (tex, alphaMap)
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct MascotIn {
        float2 pos [[attribute(0)]];
        float2 uv [[attribute(1)]];
        float4 color [[attribute(2)]];
    };

    struct MascotOut {
        float4 position [[position]];
        float2 uv;
        float4 color;
    };

    // view: the world rectangle's origin (xy) and 2 / its size (zw); y up, as clip space.
    vertex MascotOut mascot_vertex(MascotIn in [[stage_in]], constant float4 &view [[buffer(3)]]) {
        MascotOut out;
        out.position = float4((in.pos - view.xy) * view.zw - 1.0, 0.0, 1.0);
        out.uv = in.uv;
        out.color = in.color;
        return out;
    }

    fragment float4 mascot_fragment(MascotOut in [[stage_in]], texture2d<float> tex [[texture(0)]], sampler s [[sampler(0)]]) {
        return tex.sample(s, in.uv) * in.color;
    }
    """
}

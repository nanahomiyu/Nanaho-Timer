import Foundation

/**
 * Her posed skeleton as one triangle mesh (the TS SpineRenderer's buffers, the
 * Android MascotMesh): world positions (skeleton units, y up), texture uvs 0...1,
 * a premultiplied colour per vertex (RGBA bytes, little-endian in one UInt32) and
 * 16-bit indices, in draw order. Buffers are sized once from the figure; `build`
 * allocates nothing.
 */
final class MascotMesh {
    private(set) var positions: [Float]
    private(set) var uvs: [Float]
    /// Premultiplied RGBA bytes (r in the low byte), the renderer's `uchar4` colour.
    private(set) var rgba: [UInt32]
    private(set) var indices: [UInt16]
    private(set) var vertexCount = 0
    private(set) var indexCount = 0
    let vertexCapacity: Int
    let indexCapacity: Int
    private let world: UnsafeMutablePointer<Float>

    init(_ data: SpineSkeletonData) {
        vertexCapacity = data.totalVertices
        indexCapacity = data.totalIndices
        positions = [Float](repeating: 0, count: data.totalVertices * 2)
        uvs = [Float](repeating: 0, count: data.totalVertices * 2)
        rgba = [UInt32](repeating: 0, count: data.totalVertices)
        indices = [UInt16](repeating: 0, count: data.totalIndices)
        let n = max(1, data.maxSlotVertices * 2)
        world = UnsafeMutablePointer<Float>.allocate(capacity: n)
        world.initialize(repeating: 0, count: n)
    }

    deinit {
        world.deallocate()
    }

    private static func byte(_ x: Double) -> UInt32 {
        UInt32(min(255, max(0, (x * 255).rounded())))
    }

    func build(_ sk: SpineSkeleton) {
        var v = 0
        var ix = 0
        let skc = sk.color
        let order = sk.drawOrder
        var s = 0
        while s < order.count {
            let slot = order[s]
            s += 1
            guard Spine.slotVisible(sk, slot), let att = slot.attachment else { continue }
            let n = Spine.slotVertices(sk, slot, into: world)
            let sc = slot.color
            let ac = att.color
            let a = skc.a * sc.a * ac.a
            let r = skc.r * sc.r * ac.r
            let g = skc.g * sc.g * ac.g
            let b = skc.b * sc.b * ac.b
            let packed = (Self.byte(a) << 24) | (Self.byte(b * a) << 16) | (Self.byte(g * a) << 8) | Self.byte(r * a)
            let u = att.uvs
            var i = 0
            while i < n {
                positions[(v + i) * 2] = world[i * 2]
                positions[(v + i) * 2 + 1] = world[i * 2 + 1]
                uvs[(v + i) * 2] = u[i * 2]
                uvs[(v + i) * 2 + 1] = u[i * 2 + 1]
                rgba[v + i] = packed
                i += 1
            }
            if att.isMesh {
                let t = att.triangles
                var k = 0
                while k < t.count {
                    indices[ix + k] = UInt16(v) + t[k]
                    k += 1
                }
                ix += t.count
            } else if !att.corners.isEmpty {
                let q = Spine.quad
                var k = 0
                while k < q.count {
                    indices[ix + k] = UInt16(v) + q[k]
                    k += 1
                }
                ix += q.count
            }
            v += n
        }
        vertexCount = v
        indexCount = ix
    }

    /// Event-time posed hit test against the currently built triangle mesh in
    /// skeleton world coordinates (y up). Zero per-frame work: runs only when a
    /// press or click arrives, testing vertex alpha and the figure texture's
    /// alpha map at the interpolated UV.
    func hitTest(worldX: Float, worldY: Float, alphaMap: MascotAlphaMap?, threshold: UInt8 = 24) -> Bool {
        let n = indexCount
        guard n >= 3 else { return false }
        let minAlpha = Float(threshold)
        var i = 0
        while i + 2 < n {
            let i0 = Int(indices[i])
            let i1 = Int(indices[i + 1])
            let i2 = Int(indices[i + 2])
            i += 3
            let x0 = positions[i0 * 2], y0 = positions[i0 * 2 + 1]
            let x1 = positions[i1 * 2], y1 = positions[i1 * 2 + 1]
            let x2 = positions[i2 * 2], y2 = positions[i2 * 2 + 1]
            if worldX < min(x0, min(x1, x2)) || worldX > max(x0, max(x1, x2))
                || worldY < min(y0, min(y1, y2)) || worldY > max(y0, max(y1, y2)) {
                continue
            }
            let denom = (y1 - y2) * (x0 - x2) + (x2 - x1) * (y0 - y2)
            if abs(denom) < 1e-6 { continue }
            let inv = 1.0 / denom
            let w0 = ((y1 - y2) * (worldX - x2) + (x2 - x1) * (worldY - y2)) * inv
            let w1 = ((y2 - y0) * (worldX - x2) + (x0 - x2) * (worldY - y2)) * inv
            let w2 = 1.0 - w0 - w1
            if w0 < -1e-4 || w1 < -1e-4 || w2 < -1e-4 { continue }
            let a0 = Float((rgba[i0] >> 24) & 0xFF)
            let a1 = Float((rgba[i1] >> 24) & 0xFF)
            let a2 = Float((rgba[i2] >> 24) & 0xFF)
            let va = w0 * a0 + w1 * a1 + w2 * a2
            if va < minAlpha { continue }
            if let alphaMap {
                let u = w0 * uvs[i0 * 2] + w1 * uvs[i1 * 2] + w2 * uvs[i2 * 2]
                let v = w0 * uvs[i0 * 2 + 1] + w1 * uvs[i1 * 2 + 1] + w2 * uvs[i2 * 2 + 1]
                let ta = Float(alphaMap.alphaAt(u: u, v: v))
                if (va * ta / 255.0) >= minAlpha { return true }
            } else {
                return true
            }
        }
        return false
    }
}

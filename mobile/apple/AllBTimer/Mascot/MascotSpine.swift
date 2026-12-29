import Foundation

/*
 * Swift port of the clean-room Spine 3.6 player in `packages/shared/src/mascot/spine`.
 * Math, atlas, data, animation, skeleton and geometry live here. Crossfades live
 * in `MascotSpineState.swift`. Rendering and pixel hit testing are platform-specific.
 * The JSON implementation is independent of the Esoteric runtimes.
 *
 * Parity with the TS player: key data (times, values, curves, mesh weights,
 * region corners, uvs) is float32 (Math.fround there), widened to Double before
 * any arithmetic; bone math is Double; wrapDeg rounds half up like JS
 * Math.round; bones, slots and constraints keep their array order and the
 * constraints sort by their `order` (IK before transform at equal order).
 *
 * Per frame nothing is allocated: poses write into preallocated bones, timelines
 * hold their attachments resolved at load, the vertex writers fill a caller's
 * buffer. The per-frame paths use `while` loops (an unoptimised `for in`
 * allocates its iterator in Debug).
 */

struct SpineFormatError: Error, CustomStringConvertible {
    let message: String
    init(_ message: String) { self.message = "spine: " + message }
    var description: String { message }
}

/// A colour with straight (not premultiplied) channels in 0..1.
struct SpineRgba: Equatable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double
    static let white = SpineRgba(r: 1, g: 1, b: 1, a: 1)
}

/// The player's math and per-frame functions (a namespace).
enum Spine {
    /// Curve table per segment: [type, x1, y1 ... x9, y9]; type 0 linear, 1 stepped, 2 Bezier.
    static let curveStride = 19
    /// Triangle indices of a region attachment's quad.
    static let quad: [UInt16] = [0, 1, 2, 2, 3, 0]

    @inline(__always) static func cosDeg(_ deg: Double) -> Double { cos(deg * (Double.pi / 180)) }
    @inline(__always) static func sinDeg(_ deg: Double) -> Double { sin(deg * (Double.pi / 180)) }
    @inline(__always) static func toDeg(_ rad: Double) -> Double { rad / (Double.pi / 180) }
    @inline(__always) static func toRad(_ deg: Double) -> Double { deg * (Double.pi / 180) }

    /// [-180, 180]; half turns round toward +180 as JS Math.round does.
    @inline(__always) static func wrapDeg(_ deg: Double) -> Double {
        deg - 360 * (deg / 360 + 0.5).rounded(.down)
    }

    /// An angle in radians brought into [-pi, pi].
    @inline(__always) static func wrapRad(_ rad: Double) -> Double {
        if rad > Double.pi { return rad - 2 * Double.pi }
        if rad < -Double.pi { return rad + 2 * Double.pi }
        return rad
    }

    /// -1, 0 or 1.
    @inline(__always) static func sign(_ v: Double) -> Double { v > 0 ? 1 : v < 0 ? -1 : 0 }

    /// "rrggbbaa" (the format's colour notation) to channels in 0..1; absent is white.
    static func parseColor(_ value: MascotJSON.Value?) throws -> SpineRgba {
        guard let value else { return .white }
        guard case .string(let hex) = value else { throw SpineFormatError("colour is not rrggbbaa") }
        let bytes = Array(hex.utf8)
        guard bytes.count == 8, bytes.allSatisfy({ isHexDigit($0) }) else {
            throw SpineFormatError("colour \"\(hex)\" is not rrggbbaa")
        }
        func ch(_ i: Int) -> Double { Double(hexValue(bytes[i * 2]) * 16 + hexValue(bytes[i * 2 + 1])) / 255 }
        return SpineRgba(r: ch(0), g: ch(1), b: ch(2), a: ch(3))
    }

    private static func isHexDigit(_ c: UInt8) -> Bool {
        (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x46) || (c >= 0x61 && c <= 0x66)
    }

    private static func hexValue(_ c: UInt8) -> Int {
        if c <= 0x39 { return Int(c) - 0x30 }
        if c <= 0x46 { return Int(c) - 0x41 + 10 }
        return Int(c) - 0x61 + 10
    }
}

/* ------------------------------------------------------------------ atlas */

struct SpineAtlasRegion {
    let name: String
    /// Texture coordinates of the packed rectangle (v grows downward, as in the image).
    let u: Double
    let v: Double
    let u2: Double
    let v2: Double
    /// Packed size in atlas pixels.
    let width: Int
    let height: Int
    /// Size of the image before whitespace was stripped.
    let originalWidth: Int
    let originalHeight: Int
    /// Where the packed rectangle sits inside the original image: from the left, from the bottom.
    let offsetX: Int
    let offsetY: Int
}

/**
 * The texture-atlas text that accompanies the skeleton (the libGDX layout: a
 * page header, then one block per region). Supported, as this character's
 * atlas uses: one page, unrotated regions, whitespace stripping (orig /
 * offset). Anything else fails loudly.
 */
struct SpineAtlas {
    /// Declared page size in pixels: UVs are relative to it, so any texture resolution can be bound.
    let pageWidth: Int
    let pageHeight: Int
    let regions: [String: SpineAtlasRegion]

    static func parse(_ text: String) throws -> SpineAtlas {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        func blank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespaces).isEmpty }
        var i = 0
        while i < lines.count, blank(lines[i]) { i += 1 }
        if i >= lines.count { throw SpineFormatError("atlas: empty") }
        i += 1 // page image name (the texture is bound by the caller)

        var pageWidth = 0
        var pageHeight = 0
        // Page fields: "key: value" lines right after the page name.
        while i < lines.count {
            let line = lines[i]
            guard let f = field(line, indented: false) else { break }
            let (key, value) = f
            if key == "size" {
                (pageWidth, pageHeight) = try pair(value, "page size")
            } else if key == "repeat", value.trimmingCharacters(in: .whitespaces) != "none" {
                throw SpineFormatError("atlas: repeating pages are not implemented")
            }
            i += 1
        }
        guard pageWidth > 0, pageHeight > 0 else { throw SpineFormatError("atlas: page without a size") }

        var regions: [String: SpineAtlasRegion] = [:]
        var name: String?
        var fields: [String: String] = [:]
        func finish() throws {
            guard let n = name else { return }
            func get(_ k: String) throws -> String {
                guard let v = fields[k] else { throw SpineFormatError("atlas: region \"\(n)\" has no \(k)") }
                return v
            }
            if (fields["rotate"] ?? "false").trimmingCharacters(in: .whitespaces) != "false" {
                throw SpineFormatError("atlas: region \"\(n)\" is rotated (not implemented)")
            }
            let (x, y) = try pair(get("xy"), "xy")
            let (w, h) = try pair(get("size"), "size")
            let (ow, oh) = try fields["orig"] != nil ? pair(get("orig"), "orig") : (w, h)
            let (ox, oy) = try fields["offset"] != nil ? pair(get("offset"), "offset") : (0, 0)
            regions[n] = SpineAtlasRegion(
                name: n,
                u: Double(x) / Double(pageWidth), v: Double(y) / Double(pageHeight),
                u2: Double(x + w) / Double(pageWidth), v2: Double(y + h) / Double(pageHeight),
                width: w, height: h, originalWidth: ow, originalHeight: oh, offsetX: ox, offsetY: oy
            )
            name = nil
        }

        while i < lines.count {
            let line = lines[i]
            if blank(line) {
                try finish()
                // A blank line followed by more content would start a second page.
                if lines[(i + 1)...].contains(where: { !blank($0) }) {
                    throw SpineFormatError("atlas: more than one page (one draw call needs one texture)")
                }
                break
            }
            if let f = field(line, indented: true) {
                guard name != nil else { throw SpineFormatError("atlas: field outside a region: \"\(line)\"") }
                fields[f.0] = f.1
            } else {
                try finish()
                name = line.trimmingCharacters(in: .whitespaces)
                fields = [:]
            }
            i += 1
        }
        try finish()
        return SpineAtlas(pageWidth: pageWidth, pageHeight: pageHeight, regions: regions)
    }

    private static func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0B || c == 0x0C }
    private static func isWord(_ c: UInt8) -> Bool {
        (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F
    }

    /// `^(\w+)\s*:\s*(.*)$` (page field: no indent) or `^\s+(\w+)\s*:\s*(.*)$` (region field).
    private static func field(_ line: String, indented: Bool) -> (String, String)? {
        let b = Array(line.utf8)
        var i = 0
        while i < b.count, isSpace(b[i]) { i += 1 }
        if indented != (i > 0) { return nil }
        let k0 = i
        while i < b.count, isWord(b[i]) { i += 1 }
        if i == k0 { return nil }
        let key = String(decoding: b[k0..<i], as: UTF8.self)
        while i < b.count, isSpace(b[i]) { i += 1 }
        guard i < b.count, b[i] == UInt8(ascii: ":") else { return nil }
        i += 1
        while i < b.count, isSpace(b[i]) { i += 1 }
        return (key, String(decoding: b[i...], as: UTF8.self))
    }

    /// `^\s*(-?\d+)\s*,\s*(-?\d+)\s*$`.
    private static func pair(_ value: String, _ what: String) throws -> (Int, Int) {
        let parts = value.split(separator: ",", omittingEmptySubsequences: false)
        func int(_ s: Substring) -> Int? {
            let t = s.trimmingCharacters(in: .whitespaces)
            let digits = t.hasPrefix("-") ? t.dropFirst() : Substring(t)
            guard !digits.isEmpty, digits.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
            return Int(t)
        }
        guard parts.count == 2, let a = int(parts[0]), let b = int(parts[1]) else {
            throw SpineFormatError("atlas: \(what) \"\(value)\" is not \"a,b\"")
        }
        return (a, b)
    }
}

/* ------------------------------------------------------------------- data */

enum SpineTransformMode: String {
    case normal
    case noScale
    case noScaleOrReflection
    case noRotationOrReflection
}

final class SpineBoneData {
    let index: Int
    let name: String
    let parent: SpineBoneData?
    let length: Double
    let x: Double
    let y: Double
    let rotation: Double
    let scaleX: Double
    let scaleY: Double
    let shearX: Double
    let shearY: Double
    let mode: SpineTransformMode

    init(index: Int, name: String, parent: SpineBoneData?, length: Double, x: Double, y: Double, rotation: Double,
         scaleX: Double, scaleY: Double, shearX: Double, shearY: Double, mode: SpineTransformMode) {
        self.index = index
        self.name = name
        self.parent = parent
        self.length = length
        self.x = x
        self.y = y
        self.rotation = rotation
        self.scaleX = scaleX
        self.scaleY = scaleY
        self.shearX = shearX
        self.shearY = shearY
        self.mode = mode
    }
}

final class SpineSlotData {
    let index: Int
    let name: String
    let bone: SpineBoneData
    let color: SpineRgba
    /// The setup attachment's name, and the skin's attachment of that name (resolved once the skin loads).
    let attachmentName: String?
    fileprivate(set) var setupAttachment: SpineAttachment?

    init(index: Int, name: String, bone: SpineBoneData, color: SpineRgba, attachmentName: String?) {
        self.index = index
        self.name = name
        self.bone = bone
        self.color = color
        self.attachmentName = attachmentName
    }
}

/// A region (four bone-local corners: bottom-left, top-left, top-right, bottom-right; none for a
/// zero-size placeholder) or a weighted mesh.
final class SpineAttachment {
    let name: String
    let isMesh: Bool
    /// Region: bone-local corners (x, y pairs); empty for a placeholder.
    let corners: [Float]
    let vertexCount: Int
    /// Mesh: influences per vertex.
    let counts: [UInt8]
    /// Mesh: per influence bone index, x, y, weight.
    let weights: [Float]
    let uvs: [Float]
    /// Triangle indices into the attachment's own vertices (the quad for a region).
    let triangles: [UInt16]
    let color: SpineRgba

    init(name: String, isMesh: Bool, corners: [Float], vertexCount: Int, counts: [UInt8], weights: [Float],
         uvs: [Float], triangles: [UInt16], color: SpineRgba) {
        self.name = name
        self.isMesh = isMesh
        self.corners = corners
        self.vertexCount = vertexCount
        self.counts = counts
        self.weights = weights
        self.uvs = uvs
        self.triangles = triangles
        self.color = color
    }
}

final class SpineIkData {
    let name: String
    let order: Double
    let parent: SpineBoneData
    let child: SpineBoneData
    let target: SpineBoneData
    let mix: Double
    /// +1 bends counter-clockwise ("bendPositive"), -1 clockwise.
    let bend: Double

    init(name: String, order: Double, parent: SpineBoneData, child: SpineBoneData, target: SpineBoneData, mix: Double, bend: Double) {
        self.name = name
        self.order = order
        self.parent = parent
        self.child = child
        self.target = target
        self.mix = mix
        self.bend = bend
    }
}

final class SpineTransformConstraintData {
    let name: String
    let order: Double
    let bones: [SpineBoneData]
    let target: SpineBoneData
    let rotateMix: Double
    let translateMix: Double
    let offsetRotation: Double
    let offsetX: Double
    let offsetY: Double

    init(name: String, order: Double, bones: [SpineBoneData], target: SpineBoneData, rotateMix: Double,
         translateMix: Double, offsetRotation: Double, offsetX: Double, offsetY: Double) {
        self.name = name
        self.order = order
        self.bones = bones
        self.target = target
        self.rotateMix = rotateMix
        self.translateMix = translateMix
        self.offsetRotation = offsetRotation
        self.offsetX = offsetX
        self.offsetY = offsetY
    }
}

final class SpineTimeline {
    enum Kind {
        case rotate
        case translate
        case scale
        case attachment
        case drawOrder
    }

    let kind: Kind
    /// Bone index (rotate / translate / scale), else -1.
    let bone: Int
    /// Slot index (attachment), else -1.
    let slot: Int
    /// rotate: time, angle; translate / scale: time, x, y; attachment / draw order: one time per key.
    let frames: [Float]
    /// `Spine.curveStride` numbers per segment (bone timelines).
    let curves: [Float]
    /// attachment: per key the attachment name and the skin's attachment (nil hides).
    let names: [String?]
    let attachments: [SpineAttachment?]
    /// draw order: per key the setup slot index drawn at each position, or nil for the setup order.
    let orders: [[Int]?]
    /// What a crossfade treats as "the same thing".
    let propertyId: Int

    init(kind: Kind, bone: Int = -1, slot: Int = -1, frames: [Float], curves: [Float] = [],
         names: [String?] = [], attachments: [SpineAttachment?] = [], orders: [[Int]?] = []) {
        self.kind = kind
        self.bone = bone
        self.slot = slot
        self.frames = frames
        self.curves = curves
        self.names = names
        self.attachments = attachments
        self.orders = orders
        switch kind {
        case .rotate: propertyId = bone
        case .translate: propertyId = 0x10000 + bone
        case .scale: propertyId = 0x20000 + bone
        case .attachment: propertyId = 0x30000 + slot
        case .drawOrder: propertyId = 0x40000
        }
    }
}

final class SpineAnimation {
    let name: String
    let duration: Double
    let timelines: [SpineTimeline]
    let propertyIds: [Int]
    let propertySet: Set<Int>

    init(name: String, duration: Double, timelines: [SpineTimeline]) {
        self.name = name
        self.duration = duration
        self.timelines = timelines
        propertyIds = timelines.map(\.propertyId)
        propertySet = Set(propertyIds)
    }
}

/**
 * Immutable, typed setup data and compiled animations, implemented exactly as
 * this character's data needs it and checked at load (anything else throws
 * instead of rendering wrong): transform modes normal / noScale /
 * noScaleOrReflection / noRotationOrReflection; slot colour, setup attachment,
 * normal blending; region and weighted mesh attachments, one skin; two-bone IK;
 * absolute world-space transform constraints with rotate and translate mixes
 * only; bone rotate / translate / scale, slot attachment and draw order
 * timelines with linear, stepped and Bezier curves.
 */
final class SpineSkeletonData {
    let version: String
    let bones: [SpineBoneData]
    let slots: [SpineSlotData]
    /// Per slot index: attachment name -> attachment.
    let skin: [[String: SpineAttachment]]
    let ik: [SpineIkData]
    let transforms: [SpineTransformConstraintData]
    let animations: [String: SpineAnimation]
    /// Animation names in the file's order.
    let animationNames: [String]
    /// Most vertices any one slot can hold, and all slots together.
    let maxSlotVertices: Int
    let totalVertices: Int
    let totalIndices: Int

    private init(version: String, bones: [SpineBoneData], slots: [SpineSlotData], skin: [[String: SpineAttachment]],
                 ik: [SpineIkData], transforms: [SpineTransformConstraintData], animations: [String: SpineAnimation],
                 animationNames: [String], maxSlotVertices: Int, totalVertices: Int, totalIndices: Int) {
        self.version = version
        self.bones = bones
        self.slots = slots
        self.skin = skin
        self.ik = ik
        self.transforms = transforms
        self.animations = animations
        self.animationNames = animationNames
        self.maxSlotVertices = maxSlotVertices
        self.totalVertices = totalVertices
        self.totalIndices = totalIndices
    }

    /// A zero-size placeholder region becomes an empty attachment that draws nothing.
    static func load(_ json: MascotJSON.Value, atlas: SpineAtlas) throws -> SpineSkeletonData {
        guard let root = json.object else { throw SpineFormatError("skeleton JSON is not an object") }
        try onlyKeys(root, ["skeleton", "bones", "slots", "ik", "transform", "path", "skins", "events", "animations"], "skeleton file")
        let head = root["skeleton"]?.object
        let version = head?["spine"]?.string ?? ""
        guard version.hasPrefix("3.6.") else { throw SpineFormatError("version \"\(version)\" (only 3.6 is implemented)") }
        if !isEmpty(root["path"]) { throw SpineFormatError("path constraints are not implemented") }
        if !isEmpty(root["events"]) { throw SpineFormatError("events are not implemented") }

        /* bones */
        var bones: [SpineBoneData] = []
        var boneByName: [String: SpineBoneData] = [:]
        for raw in try list(root, "bones") {
            guard let b = raw.object else { throw SpineFormatError("bone is not an object") }
            try onlyKeys(b, ["name", "parent", "length", "x", "y", "rotation", "scaleX", "scaleY", "shearX", "shearY", "transform", "color"], "bone")
            let name = try str(b, "name")
            var parent: SpineBoneData?
            if b["parent"] != nil {
                let parentName = try str(b, "parent")
                guard let p = boneByName[parentName] else {
                    throw SpineFormatError("bone \"\(name)\": parent \"\(parentName)\" not defined before it")
                }
                parent = p
            } else if !bones.isEmpty {
                throw SpineFormatError("bone \"\(name)\" has no parent (only the first bone may be a root)")
            }
            let modeName = b["transform"].map { $0.string ?? "" } ?? "normal"
            guard let mode = SpineTransformMode(rawValue: modeName) else {
                throw SpineFormatError("bone \"\(name)\": transform mode \"\(modeName)\" is not implemented")
            }
            let bone = SpineBoneData(
                index: bones.count, name: name, parent: parent, length: try num(b, "length", 0),
                x: try num(b, "x", 0), y: try num(b, "y", 0), rotation: try num(b, "rotation", 0),
                scaleX: try num(b, "scaleX", 1), scaleY: try num(b, "scaleY", 1),
                shearX: try num(b, "shearX", 0), shearY: try num(b, "shearY", 0), mode: mode
            )
            bones.append(bone)
            boneByName[name] = bone
        }
        if bones.isEmpty { throw SpineFormatError("no bones") }
        func boneNamed(_ v: MascotJSON.Value?, _ where_: String) throws -> SpineBoneData {
            guard let n = v?.string, let b = boneByName[n] else {
                throw SpineFormatError("\(where_): unknown bone \"\(v?.string ?? "?")\"")
            }
            return b
        }

        /* slots */
        var slots: [SpineSlotData] = []
        var slotByName: [String: SpineSlotData] = [:]
        for raw in try list(root, "slots") {
            guard let s = raw.object else { throw SpineFormatError("slot is not an object") }
            try onlyKeys(s, ["name", "bone", "color", "attachment", "blend"], "slot")
            let name = try str(s, "name")
            if let blend = s["blend"], blend.string != "normal" {
                throw SpineFormatError("slot \"\(name)\": blend is not implemented")
            }
            let slot = SpineSlotData(
                index: slots.count, name: name, bone: try boneNamed(s["bone"], "slot \"\(name)\""),
                color: try Spine.parseColor(s["color"]), attachmentName: s["attachment"]?.string
            )
            slots.append(slot)
            slotByName[name] = slot
        }

        /* constraints */
        var ik: [SpineIkData] = []
        for raw in try list(root, "ik") {
            guard let c = raw.object else { throw SpineFormatError("ik constraint is not an object") }
            try onlyKeys(c, ["name", "order", "bones", "target", "mix", "bendPositive"], "ik constraint")
            let name = try str(c, "name")
            let names = try list(c, "bones")
            guard names.count == 2 else {
                throw SpineFormatError("ik \"\(name)\": \(names.count)-bone IK is not implemented (two-bone only)")
            }
            let parent = try boneNamed(names[0], "ik \"\(name)\"")
            let child = try boneNamed(names[1], "ik \"\(name)\"")
            guard child.parent === parent else {
                throw SpineFormatError("ik \"\(name)\": \"\(child.name)\" is not a child of \"\(parent.name)\"")
            }
            guard parent.parent != nil else { throw SpineFormatError("ik \"\(name)\": the IK parent needs a parent bone") }
            ik.append(SpineIkData(
                name: name, order: try num(c, "order", 0), parent: parent, child: child,
                target: try boneNamed(c["target"], "ik \"\(name)\""), mix: try num(c, "mix", 1),
                bend: c["bendPositive"]?.bool == false ? -1 : 1
            ))
        }
        var transforms: [SpineTransformConstraintData] = []
        for raw in try list(root, "transform") {
            guard let c = raw.object else { throw SpineFormatError("transform constraint is not an object") }
            try onlyKeys(
                c,
                ["name", "order", "bones", "target", "local", "relative", "rotation", "x", "y", "scaleX", "scaleY", "shearY",
                 "rotateMix", "translateMix", "scaleMix", "shearMix"],
                "transform constraint"
            )
            let name = try str(c, "name")
            if c["local"]?.bool == true || c["relative"]?.bool == true {
                throw SpineFormatError("transform \"\(name)\": local or relative mode is not implemented")
            }
            let scaleMix = try num(c, "scaleMix", 1)
            let shearMix = try num(c, "shearMix", 1)
            if scaleMix != 0 || shearMix != 0 {
                throw SpineFormatError("transform \"\(name)\": scale and shear mixes are not implemented (must be 0)")
            }
            transforms.append(SpineTransformConstraintData(
                name: name, order: try num(c, "order", 0),
                bones: try list(c, "bones").map { try boneNamed($0, "transform \"\(name)\"") },
                target: try boneNamed(c["target"], "transform \"\(name)\""),
                rotateMix: try num(c, "rotateMix", 1), translateMix: try num(c, "translateMix", 1),
                offsetRotation: try num(c, "rotation", 0), offsetX: try num(c, "x", 0), offsetY: try num(c, "y", 0)
            ))
        }

        /* skin */
        var skin = [[String: SpineAttachment]](repeating: [:], count: slots.count)
        guard let skins = root["skins"]?.object else {
            throw SpineFormatError("skins must be an object of skins (3.6 layout)")
        }
        // The figure has a single skin, so its name does not matter.
        if skins.count > 1 { throw SpineFormatError("\(skins.count) skins: only one skin is implemented") }
        if let first = skins.keys.first, let defRaw = skins[first] {
            guard let def = defRaw.object else { throw SpineFormatError("skin is not an object") }
            for slotName in def.keys {
                guard let slot = slotByName[slotName] else { throw SpineFormatError("skin: unknown slot \"\(slotName)\"") }
                guard let atts = def[slotName]?.object else { throw SpineFormatError("skin slot \"\(slotName)\" is not an object") }
                for attName in atts.keys {
                    guard let a = atts[attName]?.object else { throw SpineFormatError("attachment \"\(attName)\" is not an object") }
                    skin[slot.index][attName] = try readAttachment(attName, a, atlas, bones.count)
                }
            }
        }
        for slot in slots {
            slot.setupAttachment = slot.attachmentName.flatMap { skin[slot.index][$0] }
        }

        /* animations */
        var animations: [String: SpineAnimation] = [:]
        var animationNames: [String] = []
        if let ra = root["animations"] {
            guard let anims = ra.object else { throw SpineFormatError("animations is not an object") }
            for name in anims.keys {
                guard let a = anims[name]?.object else { throw SpineFormatError("animation \"\(name)\" is not an object") }
                animations[name] = try readAnimation(name, a, boneByName, slotByName, skin, slots.count)
                animationNames.append(name)
            }
        }

        var maxSlotVertices = 0
        var totalVertices = 0
        var totalIndices = 0
        for atts in skin {
            var slotMax = 0
            var slotIdx = 0
            for a in atts.values {
                slotMax = max(slotMax, a.vertexCount)
                slotIdx = max(slotIdx, a.triangles.count)
            }
            maxSlotVertices = max(maxSlotVertices, slotMax)
            totalVertices += slotMax
            totalIndices += slotIdx
        }
        if totalVertices > 65535 { throw SpineFormatError("more than 65535 vertices (16-bit indices)") }

        return SpineSkeletonData(
            version: version, bones: bones, slots: slots, skin: skin, ik: ik, transforms: transforms,
            animations: animations, animationNames: animationNames, maxSlotVertices: maxSlotVertices,
            totalVertices: totalVertices, totalIndices: totalIndices
        )
    }

    /* ------------------------------------------------------------ JSON helpers */

    private static func num(_ o: MascotJSON.Object, _ k: String, _ fallback: Double) throws -> Double {
        guard let v = o[k] else { return fallback }
        guard case .number(let d) = v, d.isFinite else { throw SpineFormatError("\"\(k)\" is not a finite number") }
        return d
    }

    private static func str(_ o: MascotJSON.Object, _ k: String) throws -> String {
        guard let s = o[k]?.string else { throw SpineFormatError("\"\(k)\" is missing or not a string") }
        return s
    }

    private static func list(_ o: MascotJSON.Object, _ k: String) throws -> [MascotJSON.Value] {
        guard let v = o[k] else { return [] }
        guard let a = v.array else { throw SpineFormatError("\"\(k)\" is not a list") }
        return a
    }

    private static func numbers(_ o: MascotJSON.Object, _ k: String, _ where_: String) throws -> [Double] {
        try list(o, k).map {
            guard case .number(let d) = $0 else { throw SpineFormatError("\(where_): \"\(k)\" holds a non-number") }
            return d
        }
    }

    private static func isEmpty(_ v: MascotJSON.Value?) -> Bool {
        guard let v else { return true }
        if let a = v.array { return a.isEmpty }
        if let o = v.object { return o.count == 0 }
        return false
    }

    private static func onlyKeys(_ o: MascotJSON.Object, _ allowed: Set<String>, _ where_: String) throws {
        for k in o.keys where !allowed.contains(k) {
            throw SpineFormatError("\(where_): \"\(k)\" is not implemented")
        }
    }

    /* ------------------------------------------------------------ attachments */

    private static func readAttachment(_ name: String, _ raw: MascotJSON.Object, _ atlas: SpineAtlas, _ boneCount: Int) throws -> SpineAttachment {
        let type = raw["type"]?.string ?? "region"
        // The atlas region: "path", else the attachment's "name", else its key.
        let regionName = raw["path"]?.string ?? raw["name"]?.string ?? name
        guard let region = atlas.regions[regionName] else {
            throw SpineFormatError("attachment \"\(name)\": region \"\(regionName)\" is not in the atlas")
        }
        let color = try Spine.parseColor(raw["color"])
        if type == "region" {
            try onlyKeys(raw, ["type", "name", "path", "x", "y", "rotation", "scaleX", "scaleY", "width", "height", "color"], "region \"\(name)\"")
            return try regionAttachment(name, raw, region, color)
        }
        if type == "mesh" {
            try onlyKeys(raw, ["type", "name", "path", "uvs", "triangles", "vertices", "hull", "edges", "width", "height", "color"], "mesh \"\(name)\"")
            if region.width != region.originalWidth || region.height != region.originalHeight {
                throw SpineFormatError("mesh \"\(name)\": whitespace-stripped regions are not implemented for meshes")
            }
            let uvsIn = try numbers(raw, "uvs", "mesh \"\(name)\"")
            let vertexCount = uvsIn.count / 2
            let verts = try numbers(raw, "vertices", "mesh \"\(name)\"")
            if verts.count == uvsIn.count { throw SpineFormatError("mesh \"\(name)\": unweighted meshes are not implemented") }
            var counts = [UInt8](repeating: 0, count: vertexCount)
            var w: [Float] = []
            var p = 0
            for v in 0..<vertexCount {
                guard p < verts.count else { throw SpineFormatError("mesh \"\(name)\": vertex data length does not match its uvs") }
                let n = verts[p]
                p += 1
                guard n >= 1, n <= 255, n == n.rounded() else { throw SpineFormatError("mesh \"\(name)\": bad influence count \(n)") }
                counts[v] = UInt8(n)
                for _ in 0..<Int(n) {
                    guard p + 3 < verts.count else { throw SpineFormatError("mesh \"\(name)\": vertex data length does not match its uvs") }
                    let bone = verts[p]
                    guard bone >= 0, bone < Double(boneCount), bone == bone.rounded() else {
                        throw SpineFormatError("mesh \"\(name)\": bone index \(bone) out of range")
                    }
                    w.append(Float(bone))
                    w.append(Float(verts[p + 1]))
                    w.append(Float(verts[p + 2]))
                    w.append(Float(verts[p + 3]))
                    p += 4
                }
            }
            if p != verts.count { throw SpineFormatError("mesh \"\(name)\": vertex data length does not match its uvs") }
            // As the TS: the region's Double uvs, the result stored at float32.
            let du = region.u2 - region.u
            let dv = region.v2 - region.v
            var uvs = [Float](repeating: 0, count: uvsIn.count)
            var i = 0
            while i + 1 < uvsIn.count {
                uvs[i] = Float(region.u + uvsIn[i] * du)
                uvs[i + 1] = Float(region.v + uvsIn[i + 1] * dv)
                i += 2
            }
            let tris = try numbers(raw, "triangles", "mesh \"\(name)\"")
            if tris.count % 3 != 0 || tris.contains(where: { !($0 >= 0 && $0 < Double(vertexCount)) || $0 != $0.rounded() }) {
                throw SpineFormatError("mesh \"\(name)\": bad triangles")
            }
            return SpineAttachment(
                name: name, isMesh: true, corners: [], vertexCount: vertexCount, counts: counts, weights: w,
                uvs: uvs, triangles: tris.map { UInt16($0) }, color: color
            )
        }
        throw SpineFormatError("attachment \"\(name)\": type \"\(type)\" is not implemented")
    }

    /// A region is a width x height rectangle centred on (x, y), rotated and scaled; it stands for the
    /// whole original image, of which the packed (whitespace-stripped) rectangle covers only a part.
    private static func regionAttachment(_ name: String, _ raw: MascotJSON.Object, _ region: SpineAtlasRegion, _ color: SpineRgba) throws -> SpineAttachment {
        if region.originalWidth == 0 || region.originalHeight == 0 {
            return SpineAttachment(name: name, isMesh: false, corners: [], vertexCount: 0, counts: [], weights: [],
                                   uvs: [], triangles: [], color: color)
        }
        let width = try num(raw, "width", 32)
        let height = try num(raw, "height", 32)
        let scaleX = try num(raw, "scaleX", 1)
        let scaleY = try num(raw, "scaleY", 1)
        let perPixelX = (width / Double(region.originalWidth)) * scaleX
        let perPixelY = (height / Double(region.originalHeight)) * scaleY
        let left = (-width / 2) * scaleX + Double(region.offsetX) * perPixelX
        let bottom = (-height / 2) * scaleY + Double(region.offsetY) * perPixelY
        let right = left + Double(region.width) * perPixelX
        let top = bottom + Double(region.height) * perPixelY
        let rot = try num(raw, "rotation", 0)
        let c = Spine.cosDeg(rot)
        let s = Spine.sinDeg(rot)
        let ox = try num(raw, "x", 0)
        let oy = try num(raw, "y", 0)
        let local = [left, bottom, left, top, right, top, right, bottom]
        var corners = [Float](repeating: 0, count: 8)
        var i = 0
        while i < 8 {
            corners[i] = Float(ox + local[i] * c - local[i + 1] * s)
            corners[i + 1] = Float(oy + local[i] * s + local[i + 1] * c)
            i += 2
        }
        let uvs = [region.u, region.v2, region.u, region.v, region.u2, region.v, region.u2, region.v2].map { Float($0) }
        return SpineAttachment(name: name, isMesh: false, corners: corners, vertexCount: 4, counts: [], weights: [],
                               uvs: uvs, triangles: Spine.quad, color: color)
    }

    /* ------------------------------------------------------------ animations */

    /// Bezier keys are evaluated on a 10-segment polyline of the curve (the 3.6 convention).
    private static func writeCurve(_ curves: inout [Float], _ segment: Int, _ curve: MascotJSON.Value?) throws {
        let o = segment * Spine.curveStride
        guard let curve else { return }
        if curve.string == "linear" { return }
        if curve.string == "stepped" {
            curves[o] = 1
            return
        }
        guard let c = curve.array, c.count == 4,
              case .number(let cx1) = c[0], case .number(let cy1) = c[1],
              case .number(let cx2) = c[2], case .number(let cy2) = c[3],
              cx1.isFinite, cy1.isFinite, cx2.isFinite, cy2.isFinite else {
            throw SpineFormatError("curve is not \"stepped\" or [cx1, cy1, cx2, cy2]")
        }
        curves[o] = 2
        for i in 1...9 {
            let t = Double(i) / 10
            let mt = 1 - t
            let k1 = 3 * mt * mt * t
            let k2 = 3 * mt * t * t
            let k3 = t * t * t
            curves[o + 2 * i - 1] = Float(k1 * cx1 + k2 * cx2 + k3)
            curves[o + 2 * i] = Float(k1 * cy1 + k2 * cy2 + k3)
        }
    }

    private static func keyList(_ raw: MascotJSON.Value?, _ where_: String) throws -> [MascotJSON.Object] {
        guard let l = raw?.array, !l.isEmpty else { throw SpineFormatError("\(where_): no keys") }
        var last = -Double.infinity
        return try l.map {
            guard let k = $0.object else { throw SpineFormatError("\(where_): key is not an object") }
            let t = try num(k, "time", 0)
            if t < last { throw SpineFormatError("\(where_): keys out of order") }
            last = t
            return k
        }
    }

    private static func fround(_ d: Double) -> Double { Double(Float(d)) }

    private static func readAnimation(
        _ name: String, _ raw: MascotJSON.Object, _ boneByName: [String: SpineBoneData],
        _ slotByName: [String: SpineSlotData], _ skin: [[String: SpineAttachment]], _ slotCount: Int
    ) throws -> SpineAnimation {
        try onlyKeys(raw, ["bones", "slots", "drawOrder", "draworder", "ik", "transform", "paths", "deform", "events"], "animation \"\(name)\"")
        for k in ["ik", "transform", "paths", "deform", "events"] where !isEmpty(raw[k]) {
            throw SpineFormatError("animation \"\(name)\": \(k) timelines are not implemented")
        }
        var timelines: [SpineTimeline] = []
        var duration = 0.0

        if let bonesRaw = raw["bones"] {
            guard let bonesObj = bonesRaw.object else { throw SpineFormatError("animation \"\(name)\": bones is not an object") }
            for boneName in bonesObj.keys {
                guard let bone = boneByName[boneName] else { throw SpineFormatError("animation \"\(name)\": unknown bone \"\(boneName)\"") }
                guard let tls = bonesObj[boneName]?.object else {
                    throw SpineFormatError("animation \"\(name)\": bone \"\(boneName)\" is not an object")
                }
                for type in tls.keys {
                    let where_ = "animation \"\(name)\" bone \"\(boneName)\" \(type)"
                    let keys = try keyList(tls[type], where_)
                    var curves = [Float](repeating: 0, count: (keys.count - 1) * Spine.curveStride)
                    for i in 0..<(keys.count - 1) { try writeCurve(&curves, i, keys[i]["curve"]) }
                    if type == "rotate" {
                        var frames = [Float](repeating: 0, count: keys.count * 2)
                        for (i, k) in keys.enumerated() {
                            frames[i * 2] = Float(try num(k, "time", 0))
                            frames[i * 2 + 1] = Float(try num(k, "angle", 0))
                        }
                        timelines.append(SpineTimeline(kind: .rotate, bone: bone.index, frames: frames, curves: curves))
                    } else if type == "translate" || type == "scale" {
                        let scale = type == "scale"
                        let d: Double = scale ? 1 : 0
                        var frames = [Float](repeating: 0, count: keys.count * 3)
                        for (i, k) in keys.enumerated() {
                            frames[i * 3] = Float(try num(k, "time", 0))
                            frames[i * 3 + 1] = Float(try num(k, "x", d))
                            frames[i * 3 + 2] = Float(try num(k, "y", d))
                            if scale, frames[i * 3 + 1] < 0 || frames[i * 3 + 2] < 0 {
                                throw SpineFormatError("\(where_): negative scale keys are not implemented")
                            }
                        }
                        timelines.append(SpineTimeline(kind: scale ? .scale : .translate, bone: bone.index, frames: frames, curves: curves))
                    } else {
                        throw SpineFormatError("\(where_): timeline type is not implemented")
                    }
                    duration = max(duration, fround(try num(keys[keys.count - 1], "time", 0)))
                }
            }
        }

        if let slotsRaw = raw["slots"] {
            guard let slotsObj = slotsRaw.object else { throw SpineFormatError("animation \"\(name)\": slots is not an object") }
            for slotName in slotsObj.keys {
                guard let slot = slotByName[slotName] else { throw SpineFormatError("animation \"\(name)\": unknown slot \"\(slotName)\"") }
                guard let tls = slotsObj[slotName]?.object else {
                    throw SpineFormatError("animation \"\(name)\": slot \"\(slotName)\" is not an object")
                }
                for type in tls.keys {
                    let where_ = "animation \"\(name)\" slot \"\(slotName)\" \(type)"
                    guard type == "attachment" else { throw SpineFormatError("\(where_): timeline type is not implemented") }
                    let keys = try keyList(tls[type], where_)
                    var names: [String?] = []
                    var attachments: [SpineAttachment?] = []
                    for k in keys {
                        let n = k["name"]
                        if n == nil || n?.isNull == true {
                            names.append(nil)
                            attachments.append(nil)
                            continue
                        }
                        guard let s = n?.string, let a = skin[slot.index][s] else {
                            throw SpineFormatError("\(where_): unknown attachment")
                        }
                        names.append(s)
                        attachments.append(a)
                    }
                    let times = try keys.map { Float(try num($0, "time", 0)) }
                    timelines.append(SpineTimeline(kind: .attachment, slot: slot.index, frames: times, names: names, attachments: attachments))
                    duration = max(duration, fround(try num(keys[keys.count - 1], "time", 0)))
                }
            }
        }

        if let drawRaw = raw["drawOrder"] ?? raw["draworder"] {
            let keys = try keyList(drawRaw, "animation \"\(name)\" draw order")
            let orders: [[Int]?] = try keys.map { k in
                try onlyKeys(k, ["time", "offsets"], "animation \"\(name)\" draw order key")
                let offsets = try list(k, "offsets")
                if offsets.isEmpty { return nil }
                return try drawOrderFromOffsets(offsets, slotByName, slotCount, name)
            }
            let times = try keys.map { Float(try num($0, "time", 0)) }
            timelines.append(SpineTimeline(kind: .drawOrder, frames: times, orders: orders))
            duration = max(duration, fround(try num(keys[keys.count - 1], "time", 0)))
        }

        return SpineAnimation(name: name, duration: duration, timelines: timelines)
    }

    /// A key lists the slots that move, each by an offset from its setup position; every other
    /// slot keeps its setup order in the gaps left.
    private static func drawOrderFromOffsets(_ offsets: [MascotJSON.Value], _ slotByName: [String: SpineSlotData], _ slotCount: Int, _ anim: String) throws -> [Int] {
        var order = [Int](repeating: -1, count: slotCount)
        var rest: [Int] = []
        var next = 0
        for raw in offsets {
            guard let o = raw.object else { throw SpineFormatError("animation \"\(anim)\": draw order offset is not an object") }
            guard let slot = slotByName[try str(o, "slot")] else {
                throw SpineFormatError("animation \"\(anim)\": draw order names an unknown slot")
            }
            if slot.index < next { throw SpineFormatError("animation \"\(anim)\": draw order offsets out of setup order") }
            while next < slot.index {
                rest.append(next)
                next += 1
            }
            let offset = try num(o, "offset", 0)
            guard offset == offset.rounded() else { throw SpineFormatError("animation \"\(anim)\": draw order offset collides") }
            let at = next + Int(offset)
            if at < 0 || at >= slotCount || order[at] != -1 {
                throw SpineFormatError("animation \"\(anim)\": draw order offset collides")
            }
            order[at] = next
            next += 1
        }
        while next < slotCount {
            rest.append(next)
            next += 1
        }
        for i in stride(from: slotCount - 1, through: 0, by: -1) where order[i] == -1 {
            order[i] = rest.removeLast()
        }
        return order
    }
}

/* -------------------------------------------------------------- animation */

/**
 * How a keyed value blends into the skeleton: from the setup pose, from the
 * value already there (current), or, on a layered track, from the value there
 * with nothing reset before the first key (layered).
 */
enum SpineBase {
    case setup
    case current
    case layered
}

extension Spine {
    /// Index of the last key at or before `time` (-1 before the first key). `stride` numbers per key, time first.
    static func keyAt(_ frames: [Float], _ stride: Int, _ time: Double) -> Int {
        let n = frames.count / stride
        if time < Double(frames[0]) { return -1 }
        if time >= Double(frames[(n - 1) * stride]) { return n - 1 }
        var lo = 0
        var hi = n - 1
        // Invariant: frames[lo] <= time < frames[hi].
        while hi - lo > 1 {
            let mid = (lo + hi) >> 1
            if Double(frames[mid * stride]) <= time { lo = mid } else { hi = mid }
        }
        return lo
    }

    /// Eased progress through segment `segment` for linear progress `p0` (0..1).
    static func curvePercent(_ curves: [Float], _ segment: Int, _ p0: Double) -> Double {
        let o = segment * curveStride
        let type = curves[o]
        if type == 0 { return p0 }
        if type == 1 { return 0 }
        let p = p0 < 0 ? 0 : p0 > 1 ? 1 : p0
        var px = 0.0
        var py = 0.0
        var i = 1
        while i <= 9 {
            let x = Double(curves[o + 2 * i - 1])
            let y = Double(curves[o + 2 * i])
            if x >= p { return py + ((y - py) * (p - px)) / (x - px) }
            px = x
            py = y
            i += 1
        }
        return py + ((1 - py) * (p - px)) / (1 - px)
    }

    /// The keyed rotation at `time` (degrees, relative to setup), nil before the first key.
    /// Between keys it turns the short way.
    static func rotationAt(_ tl: SpineTimeline, _ time: Double) -> Double? {
        let f = tl.frames
        if time < Double(f[0]) { return nil }
        let last = f.count - 2
        if time >= Double(f[last]) { return Double(f[last + 1]) }
        let k = keyAt(f, 2, time)
        let t0 = Double(f[k * 2])
        let t1 = Double(f[(k + 1) * 2])
        let p = curvePercent(tl.curves, k, (time - t0) / (t1 - t0))
        let from = Double(f[k * 2 + 1])
        return wrapDeg(from + wrapDeg(Double(f[k * 2 + 3]) - from) * p)
    }

    /// The keyed x, y at `time` (`has` false before the first key).
    static func vectorAt(_ tl: SpineTimeline, _ time: Double) -> (has: Bool, x: Double, y: Double) {
        let f = tl.frames
        if time < Double(f[0]) { return (false, 0, 0) }
        let last = f.count - 3
        if time >= Double(f[last]) { return (true, Double(f[last + 1]), Double(f[last + 2])) }
        let k = keyAt(f, 3, time)
        let t0 = Double(f[k * 3])
        let t1 = Double(f[(k + 1) * 3])
        let p = curvePercent(tl.curves, k, (time - t0) / (t1 - t0))
        let o = k * 3
        let x0 = Double(f[o + 1])
        let y0 = Double(f[o + 2])
        return (true, x0 + (Double(f[o + 4]) - x0) * p, y0 + (Double(f[o + 5]) - y0) * p)
    }

    /**
     * Applies one timeline. Every keyed value is relative to the setup pose
     * (rotation and translation add, scale multiplies); `alpha` blends it in from
     * `base`. `out` marks the side of a crossfade that is leaving: blending from the
     * setup pose, its attachment and draw-order keys hand the slots back to setup.
     */
    static func applyTimeline(_ tl: SpineTimeline, _ sk: SpineSkeleton, _ time: Double, _ alpha: Double, _ base: SpineBase, out: Bool = false) {
        switch tl.kind {
        case .rotate:
            let bone = sk.bones[tl.bone]
            let setup = bone.data.rotation
            guard let r = rotationAt(tl, time) else {
                if base == .setup {
                    bone.rotation = setup
                } else if base == .current {
                    bone.rotation += wrapDeg(setup - bone.rotation) * alpha
                }
                return
            }
            if base == .setup {
                bone.rotation = setup + r * alpha
            } else {
                bone.rotation += wrapDeg(setup + r - bone.rotation) * alpha
            }
        case .translate:
            let bone = sk.bones[tl.bone]
            let sx = bone.data.x
            let sy = bone.data.y
            let v = vectorAt(tl, time)
            if !v.has {
                if base == .setup {
                    bone.x = sx
                    bone.y = sy
                } else if base == .current {
                    bone.x += (sx - bone.x) * alpha
                    bone.y += (sy - bone.y) * alpha
                }
                return
            }
            if base == .setup {
                bone.x = sx + v.x * alpha
                bone.y = sy + v.y * alpha
            } else {
                bone.x += (sx + v.x - bone.x) * alpha
                bone.y += (sy + v.y - bone.y) * alpha
            }
        case .scale:
            let bone = sk.bones[tl.bone]
            let sx = bone.data.scaleX
            let sy = bone.data.scaleY
            let v = vectorAt(tl, time)
            if !v.has {
                if base == .setup {
                    bone.scaleX = sx
                    bone.scaleY = sy
                } else if base == .current {
                    bone.scaleX += (sx - bone.scaleX) * alpha
                    bone.scaleY += (sy - bone.scaleY) * alpha
                }
                return
            }
            let tx = v.x * sx
            let ty = v.y * sy
            if alpha == 1 {
                bone.scaleX = tx
                bone.scaleY = ty
                return
            }
            let fx = base == .setup ? sx : bone.scaleX
            let fy = base == .setup ? sy : bone.scaleY
            bone.scaleX = fx + (tx - fx) * alpha
            bone.scaleY = fy + (ty - fy) * alpha
        case .attachment:
            let slot = sk.slots[tl.slot]
            if out && base == .setup {
                slot.attachment = slot.data.setupAttachment
                return
            }
            let k = keyAt(tl.frames, 1, time)
            if k < 0 {
                if base == .setup { slot.attachment = slot.data.setupAttachment }
                return
            }
            slot.attachment = tl.attachments[k]
        case .drawOrder:
            if out && base == .setup {
                sk.resetDrawOrder()
                return
            }
            let k = keyAt(tl.frames, 1, time)
            if k < 0 {
                if base == .setup { sk.resetDrawOrder() }
                return
            }
            guard let order = tl.orders[k] else {
                sk.resetDrawOrder()
                return
            }
            var i = 0
            while i < order.count {
                sk.drawOrder[i] = sk.slots[order[i]]
                i += 1
            }
        }
    }
}

/* --------------------------------------------------------------- skeleton */

final class SpineBone {
    let data: SpineBoneData
    /// The skeleton owns every bone (its `bones` array), so the parent outlives the child.
    unowned let parent: SpineBone?
    fileprivate(set) var children: [SpineBone] = []
    /// The local pose, written by animations and by hand.
    var x = 0.0
    var y = 0.0
    var rotation = 0.0
    var scaleX = 1.0
    var scaleY = 1.0
    var shearX = 0.0
    var shearY = 0.0
    /// The local transform the world transform was last built from (constraints change it).
    var ax = 0.0
    var ay = 0.0
    var arotation = 0.0
    var ascaleX = 1.0
    var ascaleY = 1.0
    var ashearX = 0.0
    var ashearY = 0.0
    /// World transform: x' = a x + b y + worldX, y' = c x + d y + worldY.
    var a = 1.0
    var b = 0.0
    var c = 0.0
    var d = 1.0
    var worldX = 0.0
    var worldY = 0.0

    init(data: SpineBoneData, parent: SpineBone?) {
        self.data = data
        self.parent = parent
        setToSetupPose()
    }

    func setToSetupPose() {
        x = data.x
        y = data.y
        rotation = data.rotation
        scaleX = data.scaleX
        scaleY = data.scaleY
        shearX = data.shearX
        shearY = data.shearY
    }

    /// World position of a bone-local point.
    func localToWorld(_ lx: Double, _ ly: Double) -> (x: Double, y: Double) {
        (a * lx + b * ly + worldX, c * lx + d * ly + worldY)
    }

    /// Bone-local position of a world point.
    func worldToLocal(_ wx: Double, _ wy: Double) -> (x: Double, y: Double) {
        let det = a * d - b * c
        let dx = wx - worldX
        let dy = wy - worldY
        return ((dx * d - dy * b) / det, (dy * a - dx * c) / det)
    }
}

final class SpineSlot {
    let data: SpineSlotData
    let bone: SpineBone
    var attachment: SpineAttachment?
    var color = SpineRgba.white

    init(data: SpineSlotData, bone: SpineBone) {
        self.data = data
        self.bone = bone
    }
}

/**
 * A posable skeleton instance: local bone poses, world transforms (with the 3.6
 * inheritance modes), constraints in their data order, slots, draw order.
 */
final class SpineSkeleton {
    /// One step of the per-frame update: a bone from its local pose, or a constraint.
    private enum Step {
        case bone(SpineBone)
        case ik(SpineIkData)
        case transform(SpineTransformConstraintData)
    }

    let data: SpineSkeletonData
    let bones: [SpineBone]
    let slots: [SpineSlot]
    var drawOrder: [SpineSlot]
    /// Skeleton origin in world units.
    var x = 0.0
    var y = 0.0
    /// Tint applied to every slot (straight alpha).
    var color = SpineRgba.white
    private let steps: [Step]
    private let boneIndex: [String: SpineBone]
    private let slotIndex: [String: Int]

    init(_ data: SpineSkeletonData) {
        self.data = data
        var bones: [SpineBone] = []
        var boneIndex: [String: SpineBone] = [:]
        for bd in data.bones {
            let parent = bd.parent.map { bones[$0.index] }
            let bone = SpineBone(data: bd, parent: parent)
            parent?.children.append(bone)
            bones.append(bone)
            boneIndex[bd.name] = bone
        }
        self.bones = bones
        self.boneIndex = boneIndex
        slots = data.slots.map { SpineSlot(data: $0, bone: bones[$0.bone.index]) }
        var slotIndex: [String: Int] = [:]
        for (i, s) in data.slots.enumerated() where slotIndex[s.name] == nil { slotIndex[s.name] = i }
        self.slotIndex = slotIndex
        drawOrder = slots
        steps = Self.schedule(bones, data.ik, data.transforms)
        setToSetupPose()
    }

    func findBone(_ name: String) -> SpineBone? { boneIndex[name] }
    func findSlot(_ name: String) -> SpineSlot? { slotIndex[name].map { slots[$0] } }
    /// The slot's index, -1 when there is none.
    func findSlotIndex(_ name: String) -> Int { slotIndex[name] ?? -1 }

    /// The skin's attachment `name` for a slot, or nil.
    func attachment(_ slotIndex: Int, _ name: String) -> SpineAttachment? {
        guard slotIndex >= 0, slotIndex < data.skin.count else { return nil }
        return data.skin[slotIndex][name]
    }

    /// Shows `attachment` (by name; nil hides) on the slot `slot`.
    func setAttachment(_ slot: String, _ attachment: String?) throws {
        guard let s = findSlot(slot) else { throw SpineFormatError("no slot \"\(slot)\"") }
        guard let attachment else {
            s.attachment = nil
            return
        }
        guard let a = self.attachment(s.data.index, attachment) else {
            throw SpineFormatError("no attachment \"\(attachment)\" on slot \"\(slot)\"")
        }
        s.attachment = a
    }

    func setToSetupPose() {
        setBonesToSetupPose()
        setSlotsToSetupPose()
    }

    func setBonesToSetupPose() {
        var i = 0
        while i < bones.count {
            bones[i].setToSetupPose()
            i += 1
        }
    }

    func setSlotsToSetupPose() {
        var i = 0
        while i < slots.count {
            let s = slots[i]
            drawOrder[i] = s
            s.color = s.data.color
            s.attachment = s.data.setupAttachment
            i += 1
        }
    }

    func resetDrawOrder() {
        var i = 0
        while i < slots.count {
            drawOrder[i] = slots[i]
            i += 1
        }
    }

    /// Recomputes every world transform from the local poses, constraints included.
    func updateWorldTransform() {
        // A bone not yet updated this frame (the IK child) reads its own local pose.
        var i = 0
        while i < bones.count {
            let b = bones[i]
            b.ax = b.x
            b.ay = b.y
            b.arotation = b.rotation
            b.ascaleX = b.scaleX
            b.ascaleY = b.scaleY
            b.ashearX = b.shearX
            b.ashearY = b.shearY
            i += 1
        }
        i = 0
        while i < steps.count {
            switch steps[i] {
            case .bone(let b):
                pose(b, b.x, b.y, b.rotation, b.scaleX, b.scaleY, b.shearX, b.shearY)
            case .ik(let c):
                solveIk(c)
            case .transform(let c):
                applyTransform(c)
            }
            i += 1
        }
    }

    /**
     * Builds `bone`'s world transform from a local transform. The local matrix is
     * rotation (+ shear) times scale; the parent's matrix applies in full (normal),
     * or, for the noScale modes, only its rotation: the bone's own x axis is carried
     * through the parent and renormalised, the y axis set perpendicular (mirrored
     * with a reflecting parent unless the mode also drops reflection);
     * noRotationOrReflection the other way round (poseUnrotated).
     */
    private func pose(_ bone: SpineBone, _ x: Double, _ y: Double, _ rotation: Double, _ scaleX: Double, _ scaleY: Double,
                      _ shearX: Double, _ shearY: Double) {
        bone.ax = x
        bone.ay = y
        bone.arotation = rotation
        bone.ascaleX = scaleX
        bone.ascaleY = scaleY
        bone.ashearX = shearX
        bone.ashearY = shearY
        guard let p = bone.parent else {
            bone.a = Spine.cosDeg(rotation + shearX) * scaleX
            bone.b = Spine.cosDeg(rotation + 90 + shearY) * scaleY
            bone.c = Spine.sinDeg(rotation + shearX) * scaleX
            bone.d = Spine.sinDeg(rotation + 90 + shearY) * scaleY
            bone.worldX = x + self.x
            bone.worldY = y + self.y
            return
        }
        bone.worldX = p.a * x + p.b * y + p.worldX
        bone.worldY = p.c * x + p.d * y + p.worldY
        switch bone.data.mode {
        case .normal:
            let la = Spine.cosDeg(rotation + shearX) * scaleX
            let lb = Spine.cosDeg(rotation + 90 + shearY) * scaleY
            let lc = Spine.sinDeg(rotation + shearX) * scaleX
            let ld = Spine.sinDeg(rotation + 90 + shearY) * scaleY
            bone.a = p.a * la + p.b * lc
            bone.b = p.a * lb + p.b * ld
            bone.c = p.c * la + p.d * lc
            bone.d = p.c * lb + p.d * ld
        case .noRotationOrReflection:
            poseUnrotated(bone, p, rotation, scaleX, scaleY, shearX, shearY)
        case .noScale, .noScaleOrReflection:
            // x axis: the local rotation direction carried through the parent, unit length.
            var ux = p.a * Spine.cosDeg(rotation) + p.b * Spine.sinDeg(rotation)
            var uy = p.c * Spine.cosDeg(rotation) + p.d * Spine.sinDeg(rotation)
            let len = hypot(ux, uy)
            let k = len > 0.00001 ? 1 / len : len
            ux *= k
            uy *= k
            var vx = -uy
            var vy = ux
            if bone.data.mode == .noScale && p.a * p.d - p.b * p.c < 0 {
                vx = -vx
                vy = -vy
            }
            let la = Spine.cosDeg(shearX) * scaleX
            let lb = Spine.cosDeg(90 + shearY) * scaleY
            let lc = Spine.sinDeg(shearX) * scaleX
            let ld = Spine.sinDeg(90 + shearY) * scaleY
            bone.a = ux * la + vx * lc
            bone.b = ux * lb + vx * ld
            bone.c = uy * la + vy * lc
            bone.d = uy * lb + vy * ld
        }
    }

    /**
     * noRotationOrReflection: the parent's scale reaches the bone, its rotation and
     * any reflection do not. The parent's matrix is split into its rotation r and a
     * stretch along its own axes (x by the length of its x axis, y by |det| / that
     * length, which drops the reflection); the bone's local matrix is stretched the
     * same way along those axes and keeps its own angle in world space:
     * R(r) S R(-r) times the local matrix. A degenerate parent x axis takes its
     * rotation from the y axis.
     */
    private func poseUnrotated(_ bone: SpineBone, _ p: SpineBone, _ rotation: Double, _ scaleX: Double, _ scaleY: Double,
                               _ shearX: Double, _ shearY: Double) {
        let det = abs(p.a * p.d - p.b * p.c)
        var sx = hypot(p.a, p.c)
        let cr: Double
        let sr: Double
        let sy: Double
        if sx > 0.0001 {
            cr = p.a / sx
            sr = p.c / sx
            sy = det / sx
        } else {
            sy = hypot(p.b, p.d)
            sx = 0
            // The y axis sits 90 degrees after the x axis.
            cr = sy > 0 ? p.d / sy : 1
            sr = sy > 0 ? -p.b / sy : 0
        }
        let k = (sx - sy) * cr * sr
        let m00 = sx * cr * cr + sy * sr * sr
        let m11 = sx * sr * sr + sy * cr * cr
        let la = Spine.cosDeg(rotation + shearX) * scaleX
        let lb = Spine.cosDeg(rotation + 90 + shearY) * scaleY
        let lc = Spine.sinDeg(rotation + shearX) * scaleX
        let ld = Spine.sinDeg(rotation + 90 + shearY) * scaleY
        bone.a = m00 * la + k * lc
        bone.b = m00 * lb + k * ld
        bone.c = k * la + m11 * lc
        bone.d = k * lb + m11 * ld
    }

    /**
     * Two-bone IK, solved analytically (law of cosines) in the space of the parent
     * bone's parent, where the parent's local transform lives. The child's origin
     * may sit off the parent's x axis; that angle is taken out of the parent and
     * given back to the child, so the chain still reaches the target. Both bones
     * keep their scale; the parent loses its shear.
     *
     * The TS player rejects non-uniform or non-positive scales.
     * The per-frame path here cannot throw, so such a frame leaves the constraint
     * out (the child posed from its own local pose, as with mix 0).
     */
    private func solveIk(_ c: SpineIkData) {
        let parent = bones[c.parent.index]
        let child = bones[c.child.index]
        let target = bones[c.target.index]
        guard let grand = parent.parent else { return }
        let mix = c.mix
        let px = parent.ax
        let py = parent.ay
        let psx = parent.ascaleX
        let psy = parent.ascaleY
        let csx = child.ascaleX
        let uniform = psx > 0 && psy > 0 && csx > 0 && abs(psx - psy) <= 0.0001
        if mix == 0 || !uniform {
            pose(child, child.ax, child.ay, child.arotation, child.ascaleX, child.ascaleY, child.ashearX, child.ashearY)
            return
        }
        let cx = child.ax
        let cy = child.ay
        // Into the grandparent's local space, relative to the parent's joint.
        let det = grand.a * grand.d - grand.b * grand.c
        let dx0 = target.worldX - grand.worldX
        let dy0 = target.worldY - grand.worldY
        let tx = (dx0 * grand.d - dy0 * grand.b) / det - px
        let ty = (dy0 * grand.a - dx0 * grand.c) / det - py
        let dx1 = parent.a * cx + parent.b * cy + parent.worldX - grand.worldX
        let dy1 = parent.c * cx + parent.d * cy + parent.worldY - grand.worldY
        let jx = (dx1 * grand.d - dy1 * grand.b) / det - px
        let jy = (dy1 * grand.a - dx1 * grand.c) / det - py
        let l1 = hypot(jx, jy)
        let l2 = child.data.length * csx * psx
        if !(l1 > 0 && l2 > 0) { return }
        var cosBend = (tx * tx + ty * ty - l1 * l1 - l2 * l2) / (2 * l1 * l2)
        cosBend = cosBend < -1 ? -1 : cosBend > 1 ? 1 : cosBend
        let bend = acos(cosBend) * c.bend
        let reach = atan2(ty, tx) - atan2(l2 * sin(bend), l1 + l2 * cosBend)
        let offset = atan2(cy, cx)

        let pr = parent.arotation + Spine.wrapDeg(Spine.toDeg(reach - offset) - parent.arotation) * mix
        pose(parent, px, py, pr, psx, psy, 0, 0)
        let cr = child.arotation + Spine.wrapDeg(Spine.toDeg(bend + offset) - child.ashearX - child.arotation) * mix
        pose(child, cx, cy, cr, csx, child.ascaleY, child.ashearX, child.ashearY)
    }

    /**
     * World-space transform constraint: each bone's world rotation turns toward the
     * target's (plus an offset, mirrored for a reflecting target) and its origin
     * moves toward a point in the target's space.
     */
    private func applyTransform(_ c: SpineTransformConstraintData) {
        let t = bones[c.target.index]
        let reflect: Double = t.a * t.d - t.b * t.c > 0 ? 1 : -1
        let offsetRotation = Spine.toRad(c.offsetRotation) * reflect
        let o = t.localToWorld(c.offsetX, c.offsetY)
        let list = c.bones
        var i = 0
        while i < list.count {
            let bone = bones[list[i].index]
            if c.rotateMix != 0 {
                let r = Spine.wrapRad(atan2(t.c, t.a) - atan2(bone.c, bone.a) + offsetRotation) * c.rotateMix
                let cs = cos(r)
                let sn = sin(r)
                let a = bone.a
                let b = bone.b
                let cc = bone.c
                let d = bone.d
                bone.a = cs * a - sn * cc
                bone.b = cs * b - sn * d
                bone.c = sn * a + cs * cc
                bone.d = sn * b + cs * d
            }
            if c.translateMix != 0 {
                bone.worldX += (o.x - bone.worldX) * c.translateMix
                bone.worldY += (o.y - bone.worldY) * c.translateMix
            }
            if c.rotateMix != 0 || c.translateMix != 0 { Self.appliedFromWorld(bone) }
            i += 1
        }
    }

    /**
     * The local transform that reproduces a bone's current world transform under its
     * parent (after a constraint moved it), so a later IK step reads true values: the
     * parent's inverse times the world matrix, split into rotation, scale and a y shear.
     */
    private static func appliedFromWorld(_ bone: SpineBone) {
        guard let p = bone.parent else { return } // constraints never target the root here
        let det = p.a * p.d - p.b * p.c
        let ia = p.d / det
        let ib = -p.b / det
        let ic = -p.c / det
        let id = p.a / det
        let dx = bone.worldX - p.worldX
        let dy = bone.worldY - p.worldY
        bone.ax = ia * dx + ib * dy
        bone.ay = ic * dx + id * dy
        let ra = ia * bone.a + ib * bone.c
        let rb = ia * bone.b + ib * bone.d
        let rc = ic * bone.a + id * bone.c
        let rd = ic * bone.b + id * bone.d
        bone.ashearX = 0
        bone.ascaleX = hypot(ra, rc)
        if bone.ascaleX > 0.0001 {
            let ldet = ra * rd - rb * rc
            bone.ascaleY = ldet / bone.ascaleX
            bone.ashearY = Spine.toDeg(atan2(ra * rb + rc * rd, ldet))
            bone.arotation = Spine.toDeg(atan2(rc, ra))
        } else {
            bone.ascaleX = 0
            bone.ascaleY = hypot(rb, rd)
            bone.ashearY = 0
            bone.arotation = 90 - Spine.toDeg(atan2(rd, rb))
        }
    }

    /**
     * The per-frame update order. Bones update parent first. Constraints run in their
     * data order, each as soon as what it reads is up to date (its target, and the
     * constrained bones or their parents); the descendants of a constrained bone are
     * then scheduled again after it, so they follow the constrained result. A
     * constrained bone itself is not recomputed from its local pose afterwards.
     */
    private static func schedule(_ bones: [SpineBone], _ ik: [SpineIkData], _ transforms: [SpineTransformConstraintData]) -> [Step] {
        var steps: [Step] = []
        var done = [Bool](repeating: false, count: bones.count)
        func ensure(_ b: SpineBone) {
            if done[b.data.index] { return }
            if let p = b.parent { ensure(p) }
            steps.append(.bone(b))
            done[b.data.index] = true
        }
        func forget(_ list: [SpineBone]) {
            for b in list where done[b.data.index] {
                forget(b.children)
                done[b.data.index] = false
            }
        }
        // The TS sorts IK then transforms (concatenated) by order, stably: equal orders keep that sequence.
        var constraints: [(order: Double, seq: Int, step: Step)] = []
        for c in ik { constraints.append((c.order, constraints.count, .ik(c))) }
        for c in transforms { constraints.append((c.order, constraints.count, .transform(c))) }
        constraints.sort { $0.order != $1.order ? $0.order < $1.order : $0.seq < $1.seq }
        for k in constraints {
            switch k.step {
            case .ik(let c):
                let parent = bones[c.parent.index]
                let child = bones[c.child.index]
                ensure(bones[c.target.index])
                ensure(parent)
                steps.append(k.step)
                forget(parent.children)
                done[child.data.index] = true
            case .transform(let c):
                let constrained = c.bones.map { bones[$0.index] }
                ensure(bones[c.target.index])
                for b in constrained { ensure(b) }
                steps.append(k.step)
                for b in constrained { forget(b.children) }
                for b in constrained { done[b.data.index] = true }
            case .bone:
                break
            }
        }
        for b in bones { ensure(b) }
        return steps
    }
}

/* --------------------------------------------------------------- geometry */

extension Spine {
    /// Writes the slot's attachment vertices (world x, y pairs) at `out`; returns the vertex count.
    /// `out` holds at least `2 * data.maxSlotVertices` values.
    @discardableResult
    static func slotVertices(_ sk: SpineSkeleton, _ slot: SpineSlot, into out: UnsafeMutablePointer<Float>) -> Int {
        guard let att = slot.attachment else { return 0 }
        if !att.isMesh {
            let c = att.corners
            let b = slot.bone
            var i = 0
            while i < c.count {
                let x = Double(c[i])
                let y = Double(c[i + 1])
                out[i] = Float(b.a * x + b.b * y + b.worldX)
                out[i + 1] = Float(b.c * x + b.d * y + b.worldY)
                i += 2
            }
            return c.count / 2
        }
        let bones = sk.bones
        let w = att.weights
        let counts = att.counts
        var p = 0
        var v = 0
        while v < att.vertexCount {
            var x = 0.0
            var y = 0.0
            var n = Int(counts[v])
            while n > 0 {
                let b = bones[Int(w[p])]
                let vx = Double(w[p + 1])
                let vy = Double(w[p + 2])
                let weight = Double(w[p + 3])
                x += (b.a * vx + b.b * vy + b.worldX) * weight
                y += (b.c * vx + b.d * vy + b.worldY) * weight
                n -= 1
                p += 4
            }
            out[v * 2] = Float(x)
            out[v * 2 + 1] = Float(y)
            v += 1
        }
        return att.vertexCount
    }

    /// Use Double precision for bounds, hit tests and vertex sums.
    @discardableResult
    static func slotVertices(_ sk: SpineSkeleton, _ slot: SpineSlot, into out: UnsafeMutablePointer<Double>) -> Int {
        guard let att = slot.attachment else { return 0 }
        if !att.isMesh {
            let c = att.corners
            let b = slot.bone
            var i = 0
            while i < c.count {
                let x = Double(c[i])
                let y = Double(c[i + 1])
                out[i] = b.a * x + b.b * y + b.worldX
                out[i + 1] = b.c * x + b.d * y + b.worldY
                i += 2
            }
            return c.count / 2
        }
        let bones = sk.bones
        let w = att.weights
        let counts = att.counts
        var p = 0
        var v = 0
        while v < att.vertexCount {
            var x = 0.0
            var y = 0.0
            var n = Int(counts[v])
            while n > 0 {
                let b = bones[Int(w[p])]
                let vx = Double(w[p + 1])
                let vy = Double(w[p + 2])
                let weight = Double(w[p + 3])
                x += (b.a * vx + b.b * vy + b.worldX) * weight
                y += (b.c * vx + b.d * vy + b.worldY) * weight
                n -= 1
                p += 4
            }
            out[v * 2] = x
            out[v * 2 + 1] = y
            v += 1
        }
        return att.vertexCount
    }

    /// Triangle indices (into the attachment's own vertices).
    static func trianglesOf(_ att: SpineAttachment) -> [UInt16] { att.triangles }

    /// A slot draws when it has geometry and a visible colour.
    static func slotVisible(_ sk: SpineSkeleton, _ slot: SpineSlot) -> Bool {
        guard let att = slot.attachment else { return false }
        if !att.isMesh && att.corners.isEmpty { return false }
        return sk.color.a * slot.color.a * att.color.a > 0
    }
}

/* -------------------------------------------------------------------- json */

/**
 * A small strict JSON reader: objects keep their key order (the TS iterates
 * `Object.entries`), numbers are Double parsed with correct rounding, null is a
 * value distinct from an absent key, booleans are not numbers. The figure (about
 * 490 KB) parses in one pass.
 */
enum MascotJSON {
    enum Value {
        case null
        case bool(Bool)
        case number(Double)
        case string(String)
        case array([Value])
        case object(Object)

        var object: Object? { if case .object(let o) = self { return o }; return nil }
        var array: [Value]? { if case .array(let a) = self { return a }; return nil }
        var string: String? { if case .string(let s) = self { return s }; return nil }
        var number: Double? { if case .number(let d) = self { return d }; return nil }
        var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
        var isNull: Bool { if case .null = self { return true }; return false }
        subscript(key: String) -> Value? { object?[key] }
    }

    /// An object: its keys in order and their values (a repeated key keeps its first place, last value).
    struct Object {
        private(set) var keys: [String] = []
        private var values: [String: Value] = [:]
        var count: Int { keys.count }
        subscript(key: String) -> Value? { values[key] }

        fileprivate mutating func set(_ key: String, _ value: Value) {
            if values.updateValue(value, forKey: key) == nil { keys.append(key) }
        }
    }

    static func parse(_ data: Data) throws -> Value {
        var p = Parser(b: [UInt8](data))
        p.ws()
        let v = try p.value(depth: 0)
        p.ws()
        if p.i != p.b.count { throw SpineFormatError("json: trailing data at \(p.i)") }
        return v
    }

    static func parse(_ text: String) throws -> Value { try parse(Data(text.utf8)) }

    private struct Parser {
        let b: [UInt8]
        var i = 0

        init(b: [UInt8]) { self.b = b }

        mutating func ws() {
            while i < b.count, b[i] == 0x20 || b[i] == 0x0A || b[i] == 0x0D || b[i] == 0x09 { i += 1 }
        }

        func fail() -> SpineFormatError { SpineFormatError("json: unexpected input at \(i)") }

        mutating func expect(_ c: UInt8) throws {
            guard i < b.count, b[i] == c else { throw fail() }
            i += 1
        }

        mutating func value(depth: Int) throws -> Value {
            guard depth < 256, i < b.count else { throw fail() }
            switch b[i] {
            case UInt8(ascii: "{"):
                i += 1
                var o = Object()
                ws()
                if i < b.count, b[i] == UInt8(ascii: "}") {
                    i += 1
                    return .object(o)
                }
                while true {
                    ws()
                    guard i < b.count, b[i] == UInt8(ascii: "\"") else { throw fail() }
                    let k = try string()
                    ws()
                    try expect(UInt8(ascii: ":"))
                    ws()
                    o.set(k, try value(depth: depth + 1))
                    ws()
                    guard i < b.count else { throw fail() }
                    let c = b[i]
                    i += 1
                    if c == UInt8(ascii: ",") { continue }
                    if c == UInt8(ascii: "}") { return .object(o) }
                    throw fail()
                }
            case UInt8(ascii: "["):
                i += 1
                var l: [Value] = []
                ws()
                if i < b.count, b[i] == UInt8(ascii: "]") {
                    i += 1
                    return .array(l)
                }
                while true {
                    ws()
                    l.append(try value(depth: depth + 1))
                    ws()
                    guard i < b.count else { throw fail() }
                    let c = b[i]
                    i += 1
                    if c == UInt8(ascii: ",") { continue }
                    if c == UInt8(ascii: "]") { return .array(l) }
                    throw fail()
                }
            case UInt8(ascii: "\""):
                return .string(try string())
            case UInt8(ascii: "t"):
                try word("true")
                return .bool(true)
            case UInt8(ascii: "f"):
                try word("false")
                return .bool(false)
            case UInt8(ascii: "n"):
                try word("null")
                return .null
            default:
                return .number(try number())
            }
        }

        mutating func word(_ w: StaticString) throws {
            let n = w.utf8CodeUnitCount
            guard i + n <= b.count else { throw fail() }
            let p = w.utf8Start
            for k in 0..<n where b[i + k] != p[k] { throw fail() }
            i += n
        }

        mutating func number() throws -> Double {
            let start = i
            if i < b.count, b[i] == UInt8(ascii: "-") { i += 1 }
            while i < b.count {
                let c = b[i]
                if (c >= 0x30 && c <= 0x39) || c == UInt8(ascii: ".") || c == UInt8(ascii: "e") || c == UInt8(ascii: "E")
                    || c == UInt8(ascii: "+") || c == UInt8(ascii: "-") {
                    i += 1
                } else {
                    break
                }
            }
            guard i > start, let d = Double(String(decoding: b[start..<i], as: UTF8.self)), d.isFinite else { throw fail() }
            return d
        }

        mutating func hex4() throws -> UInt32 {
            guard i + 4 <= b.count else { throw fail() }
            var v: UInt32 = 0
            for k in 0..<4 {
                let c = b[i + k]
                let d: UInt32
                switch c {
                case 0x30...0x39: d = UInt32(c - 0x30)
                case 0x41...0x46: d = UInt32(c - 0x41 + 10)
                case 0x61...0x66: d = UInt32(c - 0x61 + 10)
                default: throw fail()
                }
                v = v * 16 + d
            }
            i += 4
            return v
        }

        mutating func string() throws -> String {
            i += 1
            let start = i
            while i < b.count, b[i] != UInt8(ascii: "\""), b[i] != UInt8(ascii: "\\") { i += 1 }
            guard i < b.count else { throw fail() }
            if b[i] == UInt8(ascii: "\"") {
                let s = String(decoding: b[start..<i], as: UTF8.self)
                i += 1
                return s
            }
            var out = [UInt8](b[start..<i])
            while true {
                guard i < b.count else { throw fail() }
                let c = b[i]
                i += 1
                if c == UInt8(ascii: "\"") { return String(decoding: out, as: UTF8.self) }
                if c != UInt8(ascii: "\\") {
                    out.append(c)
                    continue
                }
                guard i < b.count else { throw fail() }
                let e = b[i]
                i += 1
                switch e {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): out.append(e)
                case UInt8(ascii: "b"): out.append(0x08)
                case UInt8(ascii: "f"): out.append(0x0C)
                case UInt8(ascii: "n"): out.append(0x0A)
                case UInt8(ascii: "r"): out.append(0x0D)
                case UInt8(ascii: "t"): out.append(0x09)
                case UInt8(ascii: "u"):
                    var cp = try hex4()
                    if cp >= 0xD800, cp <= 0xDBFF, i + 1 < b.count, b[i] == UInt8(ascii: "\\"), b[i + 1] == UInt8(ascii: "u") {
                        let save = i
                        i += 2
                        let lo = try hex4()
                        if lo >= 0xDC00, lo <= 0xDFFF {
                            cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00)
                        } else {
                            i = save
                        }
                    }
                    let scalar = Unicode.Scalar(cp) ?? "\u{FFFD}"
                    out.append(contentsOf: String(Character(scalar)).utf8)
                default:
                    throw fail()
                }
            }
        }
    }
}

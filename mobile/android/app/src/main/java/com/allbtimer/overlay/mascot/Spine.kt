package com.allbtimer.overlay.mascot

import kotlin.math.abs
import kotlin.math.acos
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.sin

/*
 * The clean-room Spine 3.6 player, Kotlin port of packages/shared/src/mascot/spine
 * (data, animation, skeleton, geometry; the crossfades are in SpineState.kt;
 * the hit test is not used by her figure and is not ported). Original
 * implementation of the JSON format, not derived from Esoteric runtimes.
 *
 * To match the TypeScript player, key data (times, values,
 * curves, mesh weights, region corners, uvs) is float32, bone math is double;
 * wrapDeg rounds half up like JS Math.round.
 *
 * Per frame nothing is allocated: poses write into preallocated bones, the
 * vertex writer into a caller's array.
 */

class SpineFormatException(message: String) : IllegalArgumentException("spine: $message")

private const val RAD = Math.PI / 180

internal fun cosDeg(deg: Double): Double = cos(deg * RAD)
internal fun sinDeg(deg: Double): Double = sin(deg * RAD)
internal fun toDeg(rad: Double): Double = rad / RAD
internal fun toRad(deg: Double): Double = deg * RAD

/** [-180, 180]; half turns round toward +180 as JS Math.round does. */
internal fun wrapDeg(deg: Double): Double = deg - 360 * floor(deg / 360 + 0.5)

internal fun wrapRad(rad: Double): Double = when {
    rad > Math.PI -> rad - 2 * Math.PI
    rad < -Math.PI -> rad + 2 * Math.PI
    else -> rad
}

internal fun signOf(v: Double): Double = if (v > 0) 1.0 else if (v < 0) -1.0 else 0.0

/** Straight colour channels in 0..1. */
class Rgba(@JvmField var r: Double = 1.0, @JvmField var g: Double = 1.0, @JvmField var b: Double = 1.0, @JvmField var a: Double = 1.0)

internal fun parseColor(hex: Any?): Rgba {
    if (hex == null) return Rgba()
    if (hex !is String || !Regex("^[0-9a-fA-F]{8}$").matches(hex)) throw SpineFormatException("colour \"$hex\" is not rrggbbaa")
    fun ch(i: Int) = hex.substring(i * 2, i * 2 + 2).toInt(16) / 255.0
    return Rgba(ch(0), ch(1), ch(2), ch(3))
}

/* ------------------------------------------------------------------ atlas */

class AtlasRegion(
    val name: String,
    val u: Double, val v: Double, val u2: Double, val v2: Double,
    val width: Int, val height: Int,
    val originalWidth: Int, val originalHeight: Int,
    val offsetX: Int, val offsetY: Int,
)

class Atlas(val pageWidth: Int, val pageHeight: Int, val regions: Map<String, AtlasRegion>)

private val PAIR = Regex("^\\s*(-?\\d+)\\s*,\\s*(-?\\d+)\\s*$")
private val PAGE_FIELD = Regex("^(\\w+)\\s*:\\s*(.*)$")
private val REGION_FIELD = Regex("^\\s+(\\w+)\\s*:\\s*(.*)$")

private fun pair(value: String, what: String): IntArray {
    val m = PAIR.find(value) ?: throw SpineFormatException("atlas: $what \"$value\" is not \"a,b\"")
    return intArrayOf(m.groupValues[1].toInt(), m.groupValues[2].toInt())
}

fun parseAtlas(text: String): Atlas {
    val lines = text.replace("\r\n", "\n").replace('\r', '\n').split('\n')
    var i = 0
    while (i < lines.size && lines[i].isBlank()) i++
    if (i >= lines.size) throw SpineFormatException("atlas: empty")
    i++
    var pw = 0
    var ph = 0
    while (i < lines.size) {
        val line = lines[i]
        val m = PAGE_FIELD.find(line)
        if (m == null || line.firstOrNull()?.isWhitespace() == true) break
        if (m.groupValues[1] == "size") pair(m.groupValues[2], "page size").let { pw = it[0]; ph = it[1] }
        else if (m.groupValues[1] == "repeat" && m.groupValues[2].trim() != "none") throw SpineFormatException("atlas: repeating pages are not implemented")
        i++
    }
    if (!(pw > 0 && ph > 0)) throw SpineFormatException("atlas: page without a size")
    val regions = LinkedHashMap<String, AtlasRegion>()
    var name: String? = null
    var fields = HashMap<String, String>()
    fun finish() {
        val n = name ?: return
        fun get(k: String) = fields[k] ?: throw SpineFormatException("atlas: region \"$n\" has no $k")
        if ((fields["rotate"] ?: "false").trim() != "false") throw SpineFormatException("atlas: region \"$n\" is rotated (not implemented)")
        val xy = pair(get("xy"), "xy")
        val size = pair(get("size"), "size")
        val orig = if (fields.containsKey("orig")) pair(get("orig"), "orig") else size
        val off = if (fields.containsKey("offset")) pair(get("offset"), "offset") else intArrayOf(0, 0)
        regions[n] = AtlasRegion(
            n,
            xy[0].toDouble() / pw, xy[1].toDouble() / ph,
            (xy[0] + size[0]).toDouble() / pw, (xy[1] + size[1]).toDouble() / ph,
            size[0], size[1], orig[0], orig[1], off[0], off[1],
        )
        name = null
    }
    while (i < lines.size) {
        val line = lines[i]
        if (line.isBlank()) {
            finish()
            if (lines.subList(i + 1, lines.size).any { it.isNotBlank() }) {
                throw SpineFormatException("atlas: more than one page (one draw call needs one texture)")
            }
            break
        }
        val f = REGION_FIELD.find(line)
        if (f != null) {
            if (name == null) throw SpineFormatException("atlas: field outside a region: \"$line\"")
            fields[f.groupValues[1]] = f.groupValues[2]
        } else {
            finish()
            name = line.trim()
            fields = HashMap()
        }
        i++
    }
    finish()
    return Atlas(pw, ph, regions)
}

/* ------------------------------------------------------------------- data */

enum class TransformMode { NORMAL, NO_SCALE, NO_SCALE_OR_REFLECTION, NO_ROTATION_OR_REFLECTION }

class BoneData(
    val index: Int, val name: String, val parent: BoneData?, val length: Double,
    val x: Double, val y: Double, val rotation: Double, val scaleX: Double, val scaleY: Double,
    val shearX: Double, val shearY: Double, val mode: TransformMode,
)

class SlotData(val index: Int, val name: String, val bone: BoneData, val color: Rgba, val attachment: String?)

/**
 * A region (corners: bone-local bottom-left, top-left, top-right, bottom-right; empty for a
 * zero-size placeholder) or a weighted mesh.
 */
class Attachment(
    val name: String,
    val isMesh: Boolean,
    val corners: FloatArray,
    val vertexCount: Int,
    val counts: IntArray,
    /** Per influence: bone index, x, y, weight. */
    val weights: FloatArray,
    val uvs: FloatArray,
    val triangles: ShortArray,
    val color: Rgba,
)

class IkData(val name: String, val order: Int, val parent: BoneData, val child: BoneData, val target: BoneData, val mix: Double, val bend: Int)

class TransformConstraintData(
    val name: String, val order: Int, val bones: List<BoneData>, val target: BoneData,
    val rotateMix: Double, val translateMix: Double, val offsetRotation: Double, val offsetX: Double, val offsetY: Double,
)

/** Curve table per segment: [type, x1, y1 .. x9, y9]; type 0 linear, 1 stepped, 2 Bezier. */
const val CURVE_STRIDE = 19

sealed class Timeline
class RotateTimeline(val bone: Int, val frames: FloatArray, val curves: FloatArray) : Timeline()
class VectorTimeline(val scale: Boolean, val bone: Int, val frames: FloatArray, val curves: FloatArray) : Timeline()
class AttachmentTimeline(val slot: Int, val times: FloatArray, val names: Array<String?>) : Timeline()
class DrawOrderTimeline(val times: FloatArray, val orders: Array<IntArray?>) : Timeline()

class Animation(val name: String, val duration: Double, val timelines: Array<Timeline>) {
    /** One id per animated property (what a crossfade treats as "the same thing"). */
    val propertyIds: IntArray = IntArray(timelines.size) { propertyId(timelines[it]) }
    val propertySet: Set<Int> = propertyIds.toHashSet()
}

fun propertyId(t: Timeline): Int = when (t) {
    is RotateTimeline -> t.bone
    is VectorTimeline -> (if (t.scale) 0x20000 else 0x10000) + t.bone
    is AttachmentTimeline -> 0x30000 + t.slot
    is DrawOrderTimeline -> 0x40000
}

class SkeletonData(
    val version: String,
    val bones: List<BoneData>,
    val slots: List<SlotData>,
    val skin: List<Map<String, Attachment>>,
    val ik: List<IkData>,
    val transforms: List<TransformConstraintData>,
    val animations: Map<String, Animation>,
    val maxSlotVertices: Int,
    val totalVertices: Int,
    val totalIndices: Int,
)

private typealias Json = Map<String, Any?>

@Suppress("UNCHECKED_CAST")
private fun obj(v: Any?): Json? = v as? Map<String, Any?>
private fun num(o: Json, k: String, fallback: Double): Double {
    val v = o[k] ?: return fallback
    if (v !is Double || !v.isFinite()) throw SpineFormatException("\"$k\" is not a finite number")
    return v
}
private fun str(o: Json, k: String): String = o[k] as? String ?: throw SpineFormatException("\"$k\" is missing or not a string")
private fun list(o: Json, k: String): List<Any?> {
    val v = o[k] ?: return emptyList()
    return v as? List<Any?> ?: throw SpineFormatException("\"$k\" is not a list")
}
private fun isEmpty(v: Any?): Boolean = v == null || (v is List<*> && v.isEmpty()) || (v is Map<*, *> && v.isEmpty())
private fun onlyKeys(o: Json, allowed: Set<String>, where: String) {
    for (k in o.keys) if (k !in allowed) throw SpineFormatException("$where: \"$k\" is not implemented")
}
private fun f32(d: Double): Float = d.toFloat()

private val MODES = mapOf(
    "normal" to TransformMode.NORMAL,
    "noScale" to TransformMode.NO_SCALE,
    "noScaleOrReflection" to TransformMode.NO_SCALE_OR_REFLECTION,
    "noRotationOrReflection" to TransformMode.NO_ROTATION_OR_REFLECTION,
)

fun loadSkeletonData(json: Any?, atlas: Atlas): SkeletonData {
    val root = obj(json) ?: throw SpineFormatException("skeleton JSON is not an object")
    onlyKeys(root, setOf("skeleton", "bones", "slots", "ik", "transform", "path", "skins", "events", "animations"), "skeleton file")
    val head = obj(root["skeleton"]) ?: emptyMap()
    val version = head["spine"] as? String ?: ""
    if (!version.startsWith("3.6.")) throw SpineFormatException("version \"$version\" (only 3.6 is implemented)")
    if (!isEmpty(root["path"])) throw SpineFormatException("path constraints are not implemented")
    if (!isEmpty(root["events"])) throw SpineFormatException("events are not implemented")

    val bones = ArrayList<BoneData>()
    val boneByName = HashMap<String, BoneData>()
    for (raw in list(root, "bones")) {
        val b = obj(raw) ?: throw SpineFormatException("bone is not an object")
        onlyKeys(b, setOf("name", "parent", "length", "x", "y", "rotation", "scaleX", "scaleY", "shearX", "shearY", "transform", "color"), "bone")
        val name = str(b, "name")
        var parent: BoneData? = null
        if (b["parent"] != null) {
            parent = boneByName[str(b, "parent")] ?: throw SpineFormatException("bone \"$name\": parent not defined before it")
        } else if (bones.isNotEmpty()) {
            throw SpineFormatException("bone \"$name\" has no parent (only the first bone may be a root)")
        }
        val mode = MODES[(b["transform"] ?: "normal") as? String ?: ""]
            ?: throw SpineFormatException("bone \"$name\": transform mode \"${b["transform"]}\" is not implemented")
        val bone = BoneData(
            bones.size, name, parent, num(b, "length", 0.0), num(b, "x", 0.0), num(b, "y", 0.0),
            num(b, "rotation", 0.0), num(b, "scaleX", 1.0), num(b, "scaleY", 1.0),
            num(b, "shearX", 0.0), num(b, "shearY", 0.0), mode,
        )
        bones.add(bone)
        boneByName[name] = bone
    }
    if (bones.isEmpty()) throw SpineFormatException("no bones")
    fun boneNamed(name: Any?, where: String): BoneData =
        (name as? String)?.let { boneByName[it] } ?: throw SpineFormatException("$where: unknown bone \"$name\"")

    val slots = ArrayList<SlotData>()
    val slotByName = HashMap<String, SlotData>()
    for (raw in list(root, "slots")) {
        val s = obj(raw) ?: throw SpineFormatException("slot is not an object")
        onlyKeys(s, setOf("name", "bone", "color", "attachment", "blend"), "slot")
        val name = str(s, "name")
        if ((s["blend"] ?: "normal") != "normal") throw SpineFormatException("slot \"$name\": blend is not implemented")
        val slot = SlotData(slots.size, name, boneNamed(s["bone"], "slot \"$name\""), parseColor(s["color"]), s["attachment"] as? String)
        slots.add(slot)
        slotByName[name] = slot
    }

    val ik = ArrayList<IkData>()
    for (raw in list(root, "ik")) {
        val c = obj(raw) ?: throw SpineFormatException("ik constraint is not an object")
        onlyKeys(c, setOf("name", "order", "bones", "target", "mix", "bendPositive"), "ik constraint")
        val name = str(c, "name")
        val names = list(c, "bones")
        if (names.size != 2) throw SpineFormatException("ik \"$name\": ${names.size}-bone IK is not implemented (two-bone only)")
        val parent = boneNamed(names[0], "ik \"$name\"")
        val child = boneNamed(names[1], "ik \"$name\"")
        if (child.parent !== parent) throw SpineFormatException("ik \"$name\": \"${child.name}\" is not a child of \"${parent.name}\"")
        if (parent.parent == null) throw SpineFormatException("ik \"$name\": the IK parent needs a parent bone")
        ik.add(IkData(name, num(c, "order", 0.0).toInt(), parent, child, boneNamed(c["target"], "ik \"$name\""), num(c, "mix", 1.0), if (c["bendPositive"] == false) -1 else 1))
    }
    val transforms = ArrayList<TransformConstraintData>()
    for (raw in list(root, "transform")) {
        val c = obj(raw) ?: throw SpineFormatException("transform constraint is not an object")
        onlyKeys(
            c,
            setOf("name", "order", "bones", "target", "local", "relative", "rotation", "x", "y", "scaleX", "scaleY", "shearY", "rotateMix", "translateMix", "scaleMix", "shearMix"),
            "transform constraint",
        )
        val name = str(c, "name")
        if (c["local"] == true || c["relative"] == true) throw SpineFormatException("transform \"$name\": local or relative mode is not implemented")
        if (num(c, "scaleMix", 1.0) != 0.0 || num(c, "shearMix", 1.0) != 0.0) {
            throw SpineFormatException("transform \"$name\": scale and shear mixes are not implemented (must be 0)")
        }
        transforms.add(
            TransformConstraintData(
                name, num(c, "order", 0.0).toInt(), list(c, "bones").map { boneNamed(it, "transform \"$name\"") },
                boneNamed(c["target"], "transform \"$name\""), num(c, "rotateMix", 1.0), num(c, "translateMix", 1.0),
                num(c, "rotation", 0.0), num(c, "x", 0.0), num(c, "y", 0.0),
            ),
        )
    }

    val skin = List(slots.size) { HashMap<String, Attachment>() }
    val skins = obj(root["skins"]) ?: throw SpineFormatException("skins must be an object of skins (3.6 layout)")
    if (skins.size > 1) throw SpineFormatException("${skins.size} skins: only one skin is implemented")
    skins.values.firstOrNull()?.let { defRaw ->
        val def = obj(defRaw) ?: throw SpineFormatException("skin is not an object")
        for ((slotName, attsRaw) in def) {
            val slot = slotByName[slotName] ?: throw SpineFormatException("skin: unknown slot \"$slotName\"")
            val atts = obj(attsRaw) ?: throw SpineFormatException("skin slot \"$slotName\" is not an object")
            for ((attName, a) in atts) {
                val o = obj(a) ?: throw SpineFormatException("attachment \"$attName\" is not an object")
                skin[slot.index][attName] = readAttachment(attName, o, atlas, bones.size)
            }
        }
    }

    val animations = LinkedHashMap<String, Animation>()
    root["animations"]?.let { ra ->
        val anims = obj(ra) ?: throw SpineFormatException("animations is not an object")
        for ((name, a) in anims) {
            val o = obj(a) ?: throw SpineFormatException("animation \"$name\" is not an object")
            animations[name] = readAnimation(name, o, boneByName, slotByName, skin, slots.size)
        }
    }

    var maxSlot = 0
    var totalV = 0
    var totalI = 0
    for (atts in skin) {
        var sMax = 0
        var sIdx = 0
        for (a in atts.values) {
            val n = if (a.isMesh) a.vertexCount else a.corners.size / 2
            val t = if (a.isMesh) a.triangles.size else if (a.corners.isNotEmpty()) 6 else 0
            sMax = max(sMax, n)
            sIdx = max(sIdx, t)
        }
        maxSlot = max(maxSlot, sMax)
        totalV += sMax
        totalI += sIdx
    }
    if (totalV > 65535) throw SpineFormatException("more than 65535 vertices (16-bit indices)")
    return SkeletonData(version, bones, slots, skin, ik, transforms, animations, maxSlot, totalV, totalI)
}

private fun readAttachment(name: String, raw: Json, atlas: Atlas, boneCount: Int): Attachment {
    val type = raw["type"] ?: "region"
    val regionName = raw["path"] as? String ?: raw["name"] as? String ?: name
    val region = atlas.regions[regionName] ?: throw SpineFormatException("attachment \"$name\": region \"$regionName\" is not in the atlas")
    val color = parseColor(raw["color"])
    if (type == "region") {
        onlyKeys(raw, setOf("type", "name", "path", "x", "y", "rotation", "scaleX", "scaleY", "width", "height", "color"), "region \"$name\"")
        if (region.originalWidth == 0 || region.originalHeight == 0) {
            return Attachment(name, false, FloatArray(0), 0, IntArray(0), FloatArray(0), FloatArray(0), ShortArray(0), color)
        }
        val width = num(raw, "width", 32.0)
        val height = num(raw, "height", 32.0)
        val scaleX = num(raw, "scaleX", 1.0)
        val scaleY = num(raw, "scaleY", 1.0)
        val perPixelX = (width / region.originalWidth) * scaleX
        val perPixelY = (height / region.originalHeight) * scaleY
        val left = (-width / 2) * scaleX + region.offsetX * perPixelX
        val bottom = (-height / 2) * scaleY + region.offsetY * perPixelY
        val right = left + region.width * perPixelX
        val top = bottom + region.height * perPixelY
        val rot = num(raw, "rotation", 0.0)
        val c = cosDeg(rot)
        val s = sinDeg(rot)
        val ox = num(raw, "x", 0.0)
        val oy = num(raw, "y", 0.0)
        val local = doubleArrayOf(left, bottom, left, top, right, top, right, bottom)
        val corners = FloatArray(8)
        var i = 0
        while (i < 8) {
            corners[i] = f32(ox + local[i] * c - local[i + 1] * s)
            corners[i + 1] = f32(oy + local[i] * s + local[i + 1] * c)
            i += 2
        }
        val uv = floatArrayOf(f32(region.u), f32(region.v2), f32(region.u), f32(region.v), f32(region.u2), f32(region.v), f32(region.u2), f32(region.v2))
        return Attachment(name, false, corners, 4, IntArray(0), FloatArray(0), uv, QUAD, color)
    }
    if (type == "mesh") {
        onlyKeys(raw, setOf("type", "name", "path", "uvs", "triangles", "vertices", "hull", "edges", "width", "height", "color"), "mesh \"$name\"")
        if (region.width != region.originalWidth || region.height != region.originalHeight) {
            throw SpineFormatException("mesh \"$name\": whitespace-stripped regions are not implemented for meshes")
        }
        val uvsIn = list(raw, "uvs").map { it as Double }
        val vertexCount = uvsIn.size / 2
        val verts = list(raw, "vertices").map { it as Double }
        if (verts.size == uvsIn.size) throw SpineFormatException("mesh \"$name\": unweighted meshes are not implemented")
        val counts = IntArray(vertexCount)
        val w = ArrayList<Double>()
        var p = 0
        for (v in 0 until vertexCount) {
            val n = verts[p++]
            if (!(n >= 1 && n <= 255)) throw SpineFormatException("mesh \"$name\": bad influence count $n")
            counts[v] = n.toInt()
            for (k in 0 until n.toInt()) {
                val bone = verts[p]
                if (!(bone >= 0 && bone < boneCount)) throw SpineFormatException("mesh \"$name\": bone index $bone out of range")
                w.add(bone); w.add(verts[p + 1]); w.add(verts[p + 2]); w.add(verts[p + 3])
                p += 4
            }
        }
        if (p != verts.size) throw SpineFormatException("mesh \"$name\": vertex data length does not match its uvs")
        // The TS computes the mesh uvs in double from float32 region uvs and stores float32.
        val du = region.u2 - region.u
        val dv = region.v2 - region.v
        val uvs = FloatArray(uvsIn.size)
        var i = 0
        while (i < uvsIn.size) {
            uvs[i] = f32(region.u + uvsIn[i] * du)
            uvs[i + 1] = f32(region.v + uvsIn[i + 1] * dv)
            i += 2
        }
        val tris = list(raw, "triangles").map { it as Double }
        if (tris.size % 3 != 0 || tris.any { !(it >= 0 && it < vertexCount) }) throw SpineFormatException("mesh \"$name\": bad triangles")
        return Attachment(
            name, true, FloatArray(0), vertexCount, counts, FloatArray(w.size) { f32(w[it]) }, uvs,
            ShortArray(tris.size) { tris[it].toInt().toShort() }, color,
        )
    }
    throw SpineFormatException("attachment \"$name\": type \"$type\" is not implemented")
}

private val QUAD = shortArrayOf(0, 1, 2, 2, 3, 0)

/** Bezier keys on a 10-segment polyline (the 3.6 convention). */
private fun writeCurve(curves: FloatArray, segment: Int, curve: Any?) {
    val o = segment * CURVE_STRIDE
    if (curve == null || curve == "linear") return
    if (curve == "stepped") {
        curves[o] = 1f
        return
    }
    val c = curve as? List<*>
    if (c == null || c.size != 4 || c.any { it !is Double || !it.isFinite() }) throw SpineFormatException("curve $curve is not \"stepped\" or [cx1, cy1, cx2, cy2]")
    val cx1 = c[0] as Double
    val cy1 = c[1] as Double
    val cx2 = c[2] as Double
    val cy2 = c[3] as Double
    curves[o] = 2f
    for (i in 1..9) {
        val t = i / 10.0
        val mt = 1 - t
        val k1 = 3 * mt * mt * t
        val k2 = 3 * mt * t * t
        val k3 = t * t * t
        curves[o + 2 * i - 1] = f32(k1 * cx1 + k2 * cx2 + k3)
        curves[o + 2 * i] = f32(k1 * cy1 + k2 * cy2 + k3)
    }
}

private fun keyList(raw: Any?, where: String): List<Json> {
    val l = raw as? List<*>
    if (l == null || l.isEmpty()) throw SpineFormatException("$where: no keys")
    var last = Double.NEGATIVE_INFINITY
    return l.map {
        val k = obj(it) ?: throw SpineFormatException("$where: key is not an object")
        val t = num(k, "time", 0.0)
        if (t < last) throw SpineFormatException("$where: keys out of order")
        last = t
        k
    }
}

private fun fround(d: Double): Double = d.toFloat().toDouble()

private fun readAnimation(
    name: String, raw: Json, boneByName: Map<String, BoneData>, slotByName: Map<String, SlotData>,
    skin: List<Map<String, Attachment>>, slotCount: Int,
): Animation {
    onlyKeys(raw, setOf("bones", "slots", "drawOrder", "draworder", "ik", "transform", "paths", "deform", "events"), "animation \"$name\"")
    for (k in listOf("ik", "transform", "paths", "deform", "events")) {
        if (!isEmpty(raw[k])) throw SpineFormatException("animation \"$name\": $k timelines are not implemented")
    }
    val timelines = ArrayList<Timeline>()
    var duration = 0.0
    val bonesRaw = obj(raw["bones"] ?: emptyMap<String, Any?>()) ?: throw SpineFormatException("animation \"$name\": bones is not an object")
    for ((boneName, tlsRaw) in bonesRaw) {
        val bone = boneByName[boneName] ?: throw SpineFormatException("animation \"$name\": unknown bone \"$boneName\"")
        val tls = obj(tlsRaw) ?: throw SpineFormatException("animation \"$name\": bone \"$boneName\" is not an object")
        for ((type, keysRaw) in tls) {
            val where = "animation \"$name\" bone \"$boneName\" $type"
            val keys = keyList(keysRaw, where)
            val curves = FloatArray((keys.size - 1) * CURVE_STRIDE)
            for (i in 0 until keys.size - 1) writeCurve(curves, i, keys[i]["curve"])
            when (type) {
                "rotate" -> {
                    val frames = FloatArray(keys.size * 2)
                    keys.forEachIndexed { i, k ->
                        frames[i * 2] = f32(num(k, "time", 0.0))
                        frames[i * 2 + 1] = f32(num(k, "angle", 0.0))
                    }
                    timelines.add(RotateTimeline(bone.index, frames, curves))
                }
                "translate", "scale" -> {
                    val d = if (type == "scale") 1.0 else 0.0
                    val frames = FloatArray(keys.size * 3)
                    keys.forEachIndexed { i, k ->
                        frames[i * 3] = f32(num(k, "time", 0.0))
                        frames[i * 3 + 1] = f32(num(k, "x", d))
                        frames[i * 3 + 2] = f32(num(k, "y", d))
                        if (type == "scale" && (frames[i * 3 + 1] < 0 || frames[i * 3 + 2] < 0)) {
                            throw SpineFormatException("$where: negative scale keys are not implemented")
                        }
                    }
                    timelines.add(VectorTimeline(type == "scale", bone.index, frames, curves))
                }
                else -> throw SpineFormatException("$where: timeline type is not implemented")
            }
            duration = max(duration, fround(num(keys.last(), "time", 0.0)))
        }
    }
    val slotsRaw = obj(raw["slots"] ?: emptyMap<String, Any?>()) ?: throw SpineFormatException("animation \"$name\": slots is not an object")
    for ((slotName, tlsRaw) in slotsRaw) {
        val slot = slotByName[slotName] ?: throw SpineFormatException("animation \"$name\": unknown slot \"$slotName\"")
        val tls = obj(tlsRaw) ?: throw SpineFormatException("animation \"$name\": slot \"$slotName\" is not an object")
        for ((type, keysRaw) in tls) {
            val where = "animation \"$name\" slot \"$slotName\" $type"
            if (type != "attachment") throw SpineFormatException("$where: timeline type is not implemented")
            val keys = keyList(keysRaw, where)
            val names = Array(keys.size) { i ->
                val n = keys[i]["name"] ?: return@Array null
                if (n !is String || !skin[slot.index].containsKey(n)) throw SpineFormatException("$where: unknown attachment \"$n\"")
                n
            }
            timelines.add(AttachmentTimeline(slot.index, FloatArray(keys.size) { f32(num(keys[it], "time", 0.0)) }, names))
            duration = max(duration, fround(num(keys.last(), "time", 0.0)))
        }
    }
    (raw["drawOrder"] ?: raw["draworder"])?.let { drawRaw ->
        val keys = keyList(drawRaw, "animation \"$name\" draw order")
        val orders = Array(keys.size) { i ->
            val k = keys[i]
            onlyKeys(k, setOf("time", "offsets"), "animation \"$name\" draw order key")
            val offsets = list(k, "offsets")
            if (offsets.isEmpty()) null else drawOrderFromOffsets(offsets, slotByName, slotCount, name)
        }
        timelines.add(DrawOrderTimeline(FloatArray(keys.size) { f32(num(keys[it], "time", 0.0)) }, orders))
        duration = max(duration, fround(num(keys.last(), "time", 0.0)))
    }
    return Animation(name, duration, timelines.toTypedArray())
}

private fun drawOrderFromOffsets(offsets: List<Any?>, slotByName: Map<String, SlotData>, slotCount: Int, anim: String): IntArray {
    val order = IntArray(slotCount) { -1 }
    val rest = ArrayList<Int>()
    var next = 0
    for (raw in offsets) {
        val o = obj(raw) ?: throw SpineFormatException("animation \"$anim\": draw order offset is not an object")
        val slot = slotByName[str(o, "slot")] ?: throw SpineFormatException("animation \"$anim\": draw order names an unknown slot")
        if (slot.index < next) throw SpineFormatException("animation \"$anim\": draw order offsets out of setup order")
        while (next < slot.index) rest.add(next++)
        val at = next + num(o, "offset", 0.0).toInt()
        if (at < 0 || at >= slotCount || order[at] != -1) throw SpineFormatException("animation \"$anim\": draw order offset collides")
        order[at] = next++
    }
    while (next < slotCount) rest.add(next++)
    for (i in slotCount - 1 downTo 0) if (order[i] == -1) order[i] = rest.removeAt(rest.size - 1)
    return order
}

/* -------------------------------------------------------------- animation */

/**
 * How a keyed value blends into the skeleton: from the setup pose, from the
 * value there (CURRENT), or, on a layered track, from the value there with
 * nothing reset before the first key (LAYERED).
 */
enum class Base { SETUP, CURRENT, LAYERED }

/** Index of the last key at or before `time` (-1 before the first). */
internal fun keyAt(frames: FloatArray, stride: Int, time: Double): Int {
    val n = frames.size / stride
    if (time < frames[0]) return -1
    if (time >= frames[(n - 1) * stride]) return n - 1
    var lo = 0
    var hi = n - 1
    while (hi - lo > 1) {
        val mid = (lo + hi) ushr 1
        if (frames[mid * stride] <= time) lo = mid else hi = mid
    }
    return lo
}

internal fun curvePercent(curves: FloatArray, segment: Int, p0: Double): Double {
    val o = segment * CURVE_STRIDE
    val type = curves[o]
    if (type == 0f) return p0
    if (type == 1f) return 0.0
    val p = if (p0 < 0) 0.0 else if (p0 > 1) 1.0 else p0
    var px = 0.0
    var py = 0.0
    for (i in 1..9) {
        val x = curves[o + 2 * i - 1].toDouble()
        val y = curves[o + 2 * i].toDouble()
        if (x >= p) return py + ((y - py) * (p - px)) / (x - px)
        px = x
        py = y
    }
    return py + ((1 - py) * (p - px)) / (1 - px)
}

/** Keyed rotation at `time` (degrees from setup), NaN before the first key. */
internal fun rotationAt(tl: RotateTimeline, time: Double): Double {
    val f = tl.frames
    if (time < f[0]) return Double.NaN
    val last = f.size - 2
    if (time >= f[last]) return f[last + 1].toDouble()
    val k = keyAt(f, 2, time)
    val t0 = f[k * 2].toDouble()
    val t1 = f[(k + 1) * 2].toDouble()
    val p = curvePercent(tl.curves, k, (time - t0) / (t1 - t0))
    val from = f[k * 2 + 1].toDouble()
    return wrapDeg(from + wrapDeg(f[k * 2 + 3] - from) * p)
}

/** Keyed x, y at `time` into out[0..1]; false before the first key. */
internal fun vectorAt(tl: VectorTimeline, time: Double, out: DoubleArray): Boolean {
    val f = tl.frames
    if (time < f[0]) return false
    val last = f.size - 3
    if (time >= f[last]) {
        out[0] = f[last + 1].toDouble()
        out[1] = f[last + 2].toDouble()
        return true
    }
    val k = keyAt(f, 3, time)
    val t0 = f[k * 3].toDouble()
    val t1 = f[(k + 1) * 3].toDouble()
    val p = curvePercent(tl.curves, k, (time - t0) / (t1 - t0))
    val o = k * 3
    out[0] = f[o + 1] + (f[o + 4] - f[o + 1].toDouble()) * p
    out[1] = f[o + 2] + (f[o + 5] - f[o + 2].toDouble()) * p
    return true
}

/**
 * Applies one timeline. `out` marks the side of a crossfade that is leaving:
 * its attachment and draw-order keys then hand back to setup.
 */
fun applyTimeline(tl: Timeline, sk: Skeleton, time: Double, alpha: Double, base: Base, out: Boolean = false) {
    when (tl) {
        is RotateTimeline -> {
            val bone = sk.bones[tl.bone]
            val setup = bone.data.rotation
            val r = rotationAt(tl, time)
            if (r.isNaN()) {
                if (base == Base.SETUP) bone.rotation = setup
                else if (base == Base.CURRENT) bone.rotation += wrapDeg(setup - bone.rotation) * alpha
                return
            }
            if (base == Base.SETUP) bone.rotation = setup + r * alpha
            else bone.rotation += wrapDeg(setup + r - bone.rotation) * alpha
        }
        is VectorTimeline -> {
            val bone = sk.bones[tl.bone]
            val v = sk.scratch
            val has = vectorAt(tl, time, v)
            if (!tl.scale) {
                val sx = bone.data.x
                val sy = bone.data.y
                if (!has) {
                    if (base == Base.SETUP) { bone.x = sx; bone.y = sy } else if (base == Base.CURRENT) { bone.x += (sx - bone.x) * alpha; bone.y += (sy - bone.y) * alpha }
                    return
                }
                if (base == Base.SETUP) { bone.x = sx + v[0] * alpha; bone.y = sy + v[1] * alpha } else {
                    bone.x += (sx + v[0] - bone.x) * alpha
                    bone.y += (sy + v[1] - bone.y) * alpha
                }
            } else {
                val sx = bone.data.scaleX
                val sy = bone.data.scaleY
                if (!has) {
                    if (base == Base.SETUP) { bone.scaleX = sx; bone.scaleY = sy } else if (base == Base.CURRENT) {
                        bone.scaleX += (sx - bone.scaleX) * alpha
                        bone.scaleY += (sy - bone.scaleY) * alpha
                    }
                    return
                }
                val tx = v[0] * sx
                val ty = v[1] * sy
                if (alpha == 1.0) { bone.scaleX = tx; bone.scaleY = ty; return }
                val fx = if (base == Base.SETUP) sx else bone.scaleX
                val fy = if (base == Base.SETUP) sy else bone.scaleY
                bone.scaleX = fx + (tx - fx) * alpha
                bone.scaleY = fy + (ty - fy) * alpha
            }
        }
        is AttachmentTimeline -> {
            val slot = sk.slots[tl.slot]
            if (out && base == Base.SETUP) {
                slot.attachment = slot.data.attachment?.let { sk.attachment(tl.slot, it) }
                return
            }
            val k = keyAt(tl.times, 1, time)
            if (k < 0) {
                if (base == Base.SETUP) slot.attachment = slot.data.attachment?.let { sk.attachment(tl.slot, it) }
                return
            }
            slot.attachment = tl.names[k]?.let { sk.attachment(tl.slot, it) }
        }
        is DrawOrderTimeline -> {
            if (out && base == Base.SETUP) return sk.resetDrawOrder()
            val k = keyAt(tl.times, 1, time)
            if (k < 0) {
                if (base == Base.SETUP) sk.resetDrawOrder()
                return
            }
            val order = tl.orders[k] ?: return sk.resetDrawOrder()
            for (i in order.indices) sk.drawOrder[i] = sk.slots[order[i]]
        }
    }
}

/* --------------------------------------------------------------- skeleton */

class Bone(val data: BoneData, val parent: Bone?) {
    val children = ArrayList<Bone>()
    @JvmField var x = 0.0
    @JvmField var y = 0.0
    @JvmField var rotation = 0.0
    @JvmField var scaleX = 1.0
    @JvmField var scaleY = 1.0
    @JvmField var shearX = 0.0
    @JvmField var shearY = 0.0
    @JvmField var ax = 0.0
    @JvmField var ay = 0.0
    @JvmField var arotation = 0.0
    @JvmField var ascaleX = 1.0
    @JvmField var ascaleY = 1.0
    @JvmField var ashearX = 0.0
    @JvmField var ashearY = 0.0
    @JvmField var a = 1.0
    @JvmField var b = 0.0
    @JvmField var c = 0.0
    @JvmField var d = 1.0
    @JvmField var worldX = 0.0
    @JvmField var worldY = 0.0

    init { setToSetupPose() }

    fun setToSetupPose() {
        x = data.x; y = data.y; rotation = data.rotation
        scaleX = data.scaleX; scaleY = data.scaleY; shearX = data.shearX; shearY = data.shearY
    }
}

class Slot(val data: SlotData, val bone: Bone) {
    @JvmField var attachment: Attachment? = null
    val color = Rgba()
}

private class Step(val kind: Int, val bone: Bone?, val ik: IkData?, val tc: TransformConstraintData?)

class Skeleton(val data: SkeletonData) {
    val bones: Array<Bone>
    val slots: Array<Slot>
    val drawOrder: Array<Slot>
    val color = Rgba()
    @JvmField var x = 0.0
    @JvmField var y = 0.0
    internal val scratch = DoubleArray(2)
    private val steps: Array<Step>
    private val boneIndex = HashMap<String, Bone>()

    init {
        val bs = ArrayList<Bone>()
        for (bd in data.bones) {
            val parent = bd.parent?.let { bs[it.index] }
            val bone = Bone(bd, parent)
            parent?.children?.add(bone)
            bs.add(bone)
            boneIndex[bd.name] = bone
        }
        bones = bs.toTypedArray()
        slots = Array(data.slots.size) { Slot(data.slots[it], bones[data.slots[it].bone.index]) }
        drawOrder = slots.copyOf()
        steps = schedule()
        setToSetupPose()
    }

    fun findBone(name: String): Bone? = boneIndex[name]
    fun findSlotIndex(name: String): Int = slots.indexOfFirst { it.data.name == name }
    fun attachment(slotIndex: Int, name: String): Attachment? = data.skin[slotIndex][name]

    fun setToSetupPose() {
        for (b in bones) b.setToSetupPose()
        for (i in slots.indices) {
            val s = slots[i]
            drawOrder[i] = s
            val c = s.data.color
            s.color.r = c.r; s.color.g = c.g; s.color.b = c.b; s.color.a = c.a
            s.attachment = s.data.attachment?.let { attachment(i, it) }
        }
    }

    internal fun resetDrawOrder() {
        for (i in slots.indices) drawOrder[i] = slots[i]
    }

    fun updateWorldTransform() {
        for (b in bones) {
            b.ax = b.x; b.ay = b.y; b.arotation = b.rotation
            b.ascaleX = b.scaleX; b.ascaleY = b.scaleY; b.ashearX = b.shearX; b.ashearY = b.shearY
        }
        for (s in steps) {
            when (s.kind) {
                0 -> { val b = s.bone!!; pose(b, b.x, b.y, b.rotation, b.scaleX, b.scaleY, b.shearX, b.shearY) }
                1 -> solveIk(s.ik!!)
                else -> applyTransform(s.tc!!)
            }
        }
    }

    private fun pose(bone: Bone, x: Double, y: Double, rotation: Double, scaleX: Double, scaleY: Double, shearX: Double, shearY: Double) {
        bone.ax = x; bone.ay = y; bone.arotation = rotation
        bone.ascaleX = scaleX; bone.ascaleY = scaleY; bone.ashearX = shearX; bone.ashearY = shearY
        val p = bone.parent
        if (p == null) {
            bone.a = cosDeg(rotation + shearX) * scaleX
            bone.b = cosDeg(rotation + 90 + shearY) * scaleY
            bone.c = sinDeg(rotation + shearX) * scaleX
            bone.d = sinDeg(rotation + 90 + shearY) * scaleY
            bone.worldX = x + this.x
            bone.worldY = y + this.y
            return
        }
        bone.worldX = p.a * x + p.b * y + p.worldX
        bone.worldY = p.c * x + p.d * y + p.worldY
        when (bone.data.mode) {
            TransformMode.NORMAL -> {
                val la = cosDeg(rotation + shearX) * scaleX
                val lb = cosDeg(rotation + 90 + shearY) * scaleY
                val lc = sinDeg(rotation + shearX) * scaleX
                val ld = sinDeg(rotation + 90 + shearY) * scaleY
                bone.a = p.a * la + p.b * lc
                bone.b = p.a * lb + p.b * ld
                bone.c = p.c * la + p.d * lc
                bone.d = p.c * lb + p.d * ld
            }
            TransformMode.NO_ROTATION_OR_REFLECTION -> poseUnrotated(bone, p, rotation, scaleX, scaleY, shearX, shearY)
            else -> {
                var ux = p.a * cosDeg(rotation) + p.b * sinDeg(rotation)
                var uy = p.c * cosDeg(rotation) + p.d * sinDeg(rotation)
                val len = hypot(ux, uy)
                val k = if (len > 0.00001) 1 / len else len
                ux *= k
                uy *= k
                var vx = -uy
                var vy = ux
                if (bone.data.mode == TransformMode.NO_SCALE && p.a * p.d - p.b * p.c < 0) {
                    vx = -vx
                    vy = -vy
                }
                val la = cosDeg(shearX) * scaleX
                val lb = cosDeg(90 + shearY) * scaleY
                val lc = sinDeg(shearX) * scaleX
                val ld = sinDeg(90 + shearY) * scaleY
                bone.a = ux * la + vx * lc
                bone.b = ux * lb + vx * ld
                bone.c = uy * la + vy * lc
                bone.d = uy * lb + vy * ld
            }
        }
    }

    private fun poseUnrotated(bone: Bone, p: Bone, rotation: Double, scaleX: Double, scaleY: Double, shearX: Double, shearY: Double) {
        val det = abs(p.a * p.d - p.b * p.c)
        var sx = hypot(p.a, p.c)
        val cr: Double
        val sr: Double
        val sy: Double
        if (sx > 0.0001) {
            cr = p.a / sx
            sr = p.c / sx
            sy = det / sx
        } else {
            sy = hypot(p.b, p.d)
            sx = 0.0
            cr = if (sy > 0) p.d / sy else 1.0
            sr = if (sy > 0) -p.b / sy else 0.0
        }
        val k = (sx - sy) * cr * sr
        val m00 = sx * cr * cr + sy * sr * sr
        val m11 = sx * sr * sr + sy * cr * cr
        val la = cosDeg(rotation + shearX) * scaleX
        val lb = cosDeg(rotation + 90 + shearY) * scaleY
        val lc = sinDeg(rotation + shearX) * scaleX
        val ld = sinDeg(rotation + 90 + shearY) * scaleY
        bone.a = m00 * la + k * lc
        bone.b = m00 * lb + k * ld
        bone.c = k * la + m11 * lc
        bone.d = k * lb + m11 * ld
    }

    private fun solveIk(c: IkData) {
        val parent = bones[c.parent.index]
        val child = bones[c.child.index]
        val target = bones[c.target.index]
        val grand = parent.parent!!
        val mix = c.mix
        if (mix == 0.0) {
            pose(child, child.ax, child.ay, child.arotation, child.ascaleX, child.ascaleY, child.ashearX, child.ashearY)
            return
        }
        val px = parent.ax
        val py = parent.ay
        val psx = parent.ascaleX
        val psy = parent.ascaleY
        val csx = child.ascaleX
        check((psx > 0 && psy > 0 && csx > 0) && abs(psx - psy) <= 0.0001) { "spine: IK \"${c.name}\" needs uniform positive scales" }
        val cx = child.ax
        val cy = child.ay
        val det = grand.a * grand.d - grand.b * grand.c
        val wx0 = target.worldX - grand.worldX
        val wy0 = target.worldY - grand.worldY
        val tx = (wx0 * grand.d - wy0 * grand.b) / det - px
        val ty = (wy0 * grand.a - wx0 * grand.c) / det - py
        val wx1 = parent.a * cx + parent.b * cy + parent.worldX - grand.worldX
        val wy1 = parent.c * cx + parent.d * cy + parent.worldY - grand.worldY
        val jx = (wx1 * grand.d - wy1 * grand.b) / det - px
        val jy = (wy1 * grand.a - wx1 * grand.c) / det - py
        val l1 = hypot(jx, jy)
        val l2 = child.data.length * csx * psx
        if (!(l1 > 0 && l2 > 0)) return
        var cosBend = (tx * tx + ty * ty - l1 * l1 - l2 * l2) / (2 * l1 * l2)
        cosBend = if (cosBend < -1) -1.0 else if (cosBend > 1) 1.0 else cosBend
        val bend = acos(cosBend) * c.bend
        val reach = atan2(ty, tx) - atan2(l2 * sin(bend), l1 + l2 * cosBend)
        val offset = atan2(cy, cx)
        val pr = parent.arotation + wrapDeg(toDeg(reach - offset) - parent.arotation) * mix
        pose(parent, px, py, pr, psx, psy, 0.0, 0.0)
        val cr = child.arotation + wrapDeg(toDeg(bend + offset) - child.ashearX - child.arotation) * mix
        pose(child, cx, cy, cr, csx, child.ascaleY, child.ashearX, child.ashearY)
    }

    private fun applyTransform(c: TransformConstraintData) {
        val t = bones[c.target.index]
        val reflect = if (t.a * t.d - t.b * t.c > 0) 1 else -1
        val offsetRotation = toRad(c.offsetRotation) * reflect
        val ox = t.a * c.offsetX + t.b * c.offsetY + t.worldX
        val oy = t.c * c.offsetX + t.d * c.offsetY + t.worldY
        for (bd in c.bones) {
            val bone = bones[bd.index]
            if (c.rotateMix != 0.0) {
                val r = wrapRad(atan2(t.c, t.a) - atan2(bone.c, bone.a) + offsetRotation) * c.rotateMix
                val cs = cos(r)
                val sn = sin(r)
                val a = bone.a
                val b = bone.b
                val cc = bone.c
                val d = bone.d
                bone.a = cs * a - sn * cc
                bone.b = cs * b - sn * d
                bone.c = sn * a + cs * cc
                bone.d = sn * b + cs * d
            }
            if (c.translateMix != 0.0) {
                bone.worldX += (ox - bone.worldX) * c.translateMix
                bone.worldY += (oy - bone.worldY) * c.translateMix
            }
            if (c.rotateMix != 0.0 || c.translateMix != 0.0) appliedFromWorld(bone)
        }
    }

    private fun appliedFromWorld(bone: Bone) {
        val p = bone.parent ?: return
        val det = p.a * p.d - p.b * p.c
        val ia = p.d / det
        val ib = -p.b / det
        val ic = -p.c / det
        val id = p.a / det
        val dx = bone.worldX - p.worldX
        val dy = bone.worldY - p.worldY
        bone.ax = ia * dx + ib * dy
        bone.ay = ic * dx + id * dy
        val ra = ia * bone.a + ib * bone.c
        val rb = ia * bone.b + ib * bone.d
        val rc = ic * bone.a + id * bone.c
        val rd = ic * bone.b + id * bone.d
        bone.ashearX = 0.0
        bone.ascaleX = hypot(ra, rc)
        if (bone.ascaleX > 0.0001) {
            val ldet = ra * rd - rb * rc
            bone.ascaleY = ldet / bone.ascaleX
            bone.ashearY = toDeg(atan2(ra * rb + rc * rd, ldet))
            bone.arotation = toDeg(atan2(rc, ra))
        } else {
            bone.ascaleX = 0.0
            bone.ascaleY = hypot(rb, rd)
            bone.ashearY = 0.0
            bone.arotation = 90 - toDeg(atan2(rd, rb))
        }
    }

    private fun schedule(): Array<Step> {
        val steps = ArrayList<Step>()
        val done = HashSet<Bone>()
        fun ensure(b: Bone) {
            if (b in done) return
            b.parent?.let { ensure(it) }
            steps.add(Step(0, b, null, null))
            done.add(b)
        }
        fun forget(list: List<Bone>) {
            for (b in list) {
                if (b !in done) continue
                forget(b.children)
                done.remove(b)
            }
        }
        // Stable sort by order, IK before transform at equal order (the TS concatenates ik then transforms).
        val all = data.ik.map { Triple(it.order, it as Any, 0) } + data.transforms.map { Triple(it.order, it as Any, 1) }
        for ((_, c, kind) in all.sortedBy { it.first }) {
            if (kind == 0) {
                c as IkData
                val parent = bones[c.parent.index]
                val child = bones[c.child.index]
                ensure(bones[c.target.index])
                ensure(parent)
                steps.add(Step(1, null, c, null))
                forget(parent.children)
                done.add(child)
            } else {
                c as TransformConstraintData
                val constrained = c.bones.map { bones[it.index] }
                ensure(bones[c.target.index])
                for (b in constrained) ensure(b)
                steps.add(Step(2, null, null, c))
                for (b in constrained) forget(b.children)
                for (b in constrained) done.add(b)
            }
        }
        for (b in bones) ensure(b)
        return steps.toTypedArray()
    }
}

/* --------------------------------------------------------------- geometry */

/** Writes the slot's attachment vertices (world x, y pairs) into `out` at `offset`; returns the count. */
fun slotVertices(sk: Skeleton, slot: Slot, out: FloatArray, offset: Int = 0): Int {
    val att = slot.attachment ?: return 0
    if (!att.isMesh) {
        val c = att.corners
        val b = slot.bone
        var i = 0
        while (i < c.size) {
            out[offset + i] = (b.a * c[i] + b.b * c[i + 1] + b.worldX).toFloat()
            out[offset + i + 1] = (b.c * c[i] + b.d * c[i + 1] + b.worldY).toFloat()
            i += 2
        }
        return c.size / 2
    }
    val bones = sk.bones
    val w = att.weights
    val counts = att.counts
    var p = 0
    for (v in 0 until att.vertexCount) {
        var x = 0.0
        var y = 0.0
        var n = counts[v]
        while (n > 0) {
            val b = bones[w[p].toInt()]
            val vx = w[p + 1].toDouble()
            val vy = w[p + 2].toDouble()
            val weight = w[p + 3].toDouble()
            x += (b.a * vx + b.b * vy + b.worldX) * weight
            y += (b.c * vx + b.d * vy + b.worldY) * weight
            n--
            p += 4
        }
        out[offset + v * 2] = x.toFloat()
        out[offset + v * 2 + 1] = y.toFloat()
    }
    return att.vertexCount
}

/** Use double precision for vertex sums. */
fun slotVerticesD(sk: Skeleton, slot: Slot, out: DoubleArray): Int {
    val att = slot.attachment ?: return 0
    if (!att.isMesh) {
        val c = att.corners
        val b = slot.bone
        var i = 0
        while (i < c.size) {
            out[i] = b.a * c[i] + b.b * c[i + 1] + b.worldX
            out[i + 1] = b.c * c[i] + b.d * c[i + 1] + b.worldY
            i += 2
        }
        return c.size / 2
    }
    val w = att.weights
    var p = 0
    for (v in 0 until att.vertexCount) {
        var x = 0.0
        var y = 0.0
        var n = att.counts[v]
        while (n > 0) {
            val b = sk.bones[w[p].toInt()]
            x += (b.a * w[p + 1] + b.b * w[p + 2] + b.worldX) * w[p + 3]
            y += (b.c * w[p + 1] + b.d * w[p + 2] + b.worldY) * w[p + 3]
            n--
            p += 4
        }
        out[v * 2] = x
        out[v * 2 + 1] = y
    }
    return att.vertexCount
}

/** A slot draws when it has geometry and a visible colour. */
fun slotVisible(sk: Skeleton, slot: Slot): Boolean {
    val att = slot.attachment ?: return false
    if (!att.isMesh && att.corners.isEmpty()) return false
    return sk.color.a * slot.color.a * att.color.a > 0
}

/* -------------------------------------------------------------------- json */

/**
 * A small strict JSON reader (objects keep their key order, numbers are Double): the
 * figure parses in one pass with the same numeric precision on every platform.
 */
object MiniJson {
    fun parse(text: String): Any? {
        val r = Reader(text)
        r.ws()
        val v = r.value()
        r.ws()
        if (r.i != text.length) throw SpineFormatException("json: trailing data at ${r.i}")
        return v
    }

    private class Reader(val s: String) {
        var i = 0
        fun ws() {
            while (i < s.length && (s[i] == ' ' || s[i] == '\n' || s[i] == '\r' || s[i] == '\t')) i++
        }
        fun fail(): Nothing = throw SpineFormatException("json: unexpected input at $i")
        fun value(): Any? {
            if (i >= s.length) fail()
            return when (s[i]) {
                '{' -> {
                    i++
                    val m = LinkedHashMap<String, Any?>()
                    ws()
                    if (s[i] == '}') { i++; return m }
                    while (true) {
                        ws()
                        if (s[i] != '"') fail()
                        val k = string()
                        ws()
                        if (s[i++] != ':') fail()
                        ws()
                        m[k] = value()
                        ws()
                        when (s[i++]) {
                            ',' -> continue
                            '}' -> return m
                            else -> fail()
                        }
                    }
                    @Suppress("UNREACHABLE_CODE") m
                }
                '[' -> {
                    i++
                    val l = ArrayList<Any?>()
                    ws()
                    if (s[i] == ']') { i++; return l }
                    while (true) {
                        ws()
                        l.add(value())
                        ws()
                        when (s[i++]) {
                            ',' -> continue
                            ']' -> return l
                            else -> fail()
                        }
                    }
                    @Suppress("UNREACHABLE_CODE") l
                }
                '"' -> string()
                't' -> word("true", true)
                'f' -> word("false", false)
                'n' -> word("null", null)
                else -> number()
            }
        }
        fun word(w: String, v: Any?): Any? {
            if (!s.startsWith(w, i)) fail()
            i += w.length
            return v
        }
        fun number(): Double {
            val start = i
            if (i < s.length && s[i] == '-') i++
            while (i < s.length && (s[i].isDigit() || s[i] == '.' || s[i] == 'e' || s[i] == 'E' || s[i] == '+' || s[i] == '-')) i++
            if (i == start) fail()
            return s.substring(start, i).toDoubleOrNull() ?: fail()
        }
        fun string(): String {
            i++
            val sb = StringBuilder()
            while (true) {
                if (i >= s.length) fail()
                val c = s[i++]
                when (c) {
                    '"' -> return sb.toString()
                    '\\' -> {
                        when (val e = s[i++]) {
                            '"', '\\', '/' -> sb.append(e)
                            'b' -> sb.append('\b')
                            'f' -> sb.append('\u000C')
                            'n' -> sb.append('\n')
                            'r' -> sb.append('\r')
                            't' -> sb.append('\t')
                            'u' -> { sb.append(s.substring(i, i + 4).toInt(16).toChar()); i += 4 }
                            else -> fail()
                        }
                    }
                    else -> sb.append(c)
                }
            }
        }
    }
}

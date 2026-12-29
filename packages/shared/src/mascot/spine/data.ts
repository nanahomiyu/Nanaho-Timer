/**
 * The clean-room Spine player: original implementation of the Spine 3.6 JSON
 * format, not derived from Esoteric runtimes. This module turns the
 * skeleton JSON (as documented for the 3.6 editor export) and an atlas
 * into immutable, typed setup data and compiled animations.
 *
 * Implemented exactly as this character's data needs it, and checked at
 * load (anything else throws SpineFormatError instead of rendering wrong):
 * - bones: transform modes normal, noScale, noScaleOrReflection,
 *   noRotationOrReflection;
 * - slots: colour, setup attachment, normal blending (no tint black);
 * - attachments: region and weighted mesh, one skin;
 * - constraints: two-bone IK; transform constraints in world space,
 *   absolute, rotate and translate mixes only (scale / shear mixes 0);
 * - timelines: bone rotate / translate / scale, slot attachment, draw
 *   order; linear, stepped and Bezier curves.
 */
import { type Atlas, type AtlasRegion } from "./atlas";
import {
  SpineFormatError,
  cosDeg,
  parseColor,
  sinDeg,
  type Rgba,
} from "./math";

export type TransformMode =
  | "normal"
  | "noScale"
  | "noScaleOrReflection"
  | "noRotationOrReflection";

export interface BoneData {
  readonly index: number;
  readonly name: string;
  readonly parent: BoneData | null;
  readonly length: number;
  readonly x: number;
  readonly y: number;
  readonly rotation: number;
  readonly scaleX: number;
  readonly scaleY: number;
  readonly shearX: number;
  readonly shearY: number;
  readonly mode: TransformMode;
}

export interface SlotData {
  readonly index: number;
  readonly name: string;
  readonly bone: BoneData;
  readonly color: Readonly<Rgba>;
  readonly attachment: string | null;
}

export interface RegionAttachment {
  readonly kind: "region";
  readonly name: string;
  /** Bone-local corners: bottom-left, top-left, top-right, bottom-right (x, y pairs). Empty for a zero-size placeholder. */
  readonly corners: Float32Array;
  readonly uvs: Float32Array;
  readonly color: Readonly<Rgba>;
}

export interface MeshAttachment {
  readonly kind: "mesh";
  readonly name: string;
  readonly vertexCount: number;
  /** Influences per vertex. */
  readonly counts: Uint8Array;
  /** Per influence: bone index, x, y, weight. */
  readonly weights: Float32Array;
  readonly uvs: Float32Array;
  readonly triangles: Uint16Array;
  readonly color: Readonly<Rgba>;
}

export type Attachment = RegionAttachment | MeshAttachment;

export interface IkData {
  readonly name: string;
  readonly order: number;
  readonly parent: BoneData;
  readonly child: BoneData;
  readonly target: BoneData;
  readonly mix: number;
  /** +1 bends counter-clockwise ("bendPositive"), -1 clockwise. */
  readonly bend: 1 | -1;
}

export interface TransformConstraintData {
  readonly name: string;
  readonly order: number;
  readonly bones: readonly BoneData[];
  readonly target: BoneData;
  readonly rotateMix: number;
  readonly translateMix: number;
  readonly offsetRotation: number;
  readonly offsetX: number;
  readonly offsetY: number;
}

/**
 * Curve table per segment: [type, x1, y1, ... x9, y9]; type 0 linear, 1
 * stepped, 2 Bezier. Key data (times, values, curves, mesh weights,
 * region corners) is held at float32, the precision of the format's binary
 * form and of the editor, so poses at exact key times match it.
 */
export const CURVE_STRIDE = 19;

export interface RotateTimeline {
  readonly kind: "rotate";
  readonly bone: number;
  /** time, angle */
  readonly frames: Float32Array;
  readonly curves: Float32Array;
}

export interface VectorTimeline {
  readonly kind: "translate" | "scale";
  readonly bone: number;
  /** time, x, y */
  readonly frames: Float32Array;
  readonly curves: Float32Array;
}

export interface AttachmentTimeline {
  readonly kind: "attachment";
  readonly slot: number;
  readonly times: Float32Array;
  readonly names: readonly (string | null)[];
}

export interface DrawOrderTimeline {
  readonly kind: "drawOrder";
  readonly times: Float32Array;
  /** Per key: the setup slot index drawn at each position, or null for the setup order. */
  readonly orders: readonly (Int32Array | null)[];
}

export type Timeline =
  | RotateTimeline
  | VectorTimeline
  | AttachmentTimeline
  | DrawOrderTimeline;

export interface Animation {
  readonly name: string;
  readonly duration: number;
  readonly timelines: readonly Timeline[];
  /** One id per animated property (what a crossfade treats as "the same thing"). */
  readonly propertyIds: Int32Array;
  readonly propertySet: ReadonlySet<number>;
}

export interface SkeletonData {
  readonly version: string;
  readonly bones: readonly BoneData[];
  readonly slots: readonly SlotData[];
  /** Per slot index: attachment name -> attachment. */
  readonly skin: readonly ReadonlyMap<string, Attachment>[];
  readonly ik: readonly IkData[];
  readonly transforms: readonly TransformConstraintData[];
  readonly animations: ReadonlyMap<string, Animation>;
  /** Most vertices any one slot can hold, and all slots together. */
  readonly maxSlotVertices: number;
  readonly totalVertices: number;
  readonly totalIndices: number;
}

export function propertyId(t: Timeline): number {
  switch (t.kind) {
    case "rotate":
      return t.bone;
    case "translate":
      return 0x10000 + t.bone;
    case "scale":
      return 0x20000 + t.bone;
    case "attachment":
      return 0x30000 + t.slot;
    case "drawOrder":
      return 0x40000;
  }
}

/* ------------------------------------------------------------------ JSON */

type Json = Record<string, unknown>;

const isObj = (v: unknown): v is Json =>
  typeof v === "object" && v !== null && !Array.isArray(v);
const num = (o: Json, k: string, fallback: number): number => {
  const v = o[k];
  if (v === undefined) return fallback;
  if (typeof v !== "number" || !Number.isFinite(v))
    throw new SpineFormatError(`"${k}" is not a finite number`);
  return v;
};
const str = (o: Json, k: string): string => {
  const v = o[k];
  if (typeof v !== "string")
    throw new SpineFormatError(`"${k}" is missing or not a string`);
  return v;
};
const list = (o: Json, k: string): unknown[] => {
  const v = o[k];
  if (v === undefined) return [];
  if (!Array.isArray(v)) throw new SpineFormatError(`"${k}" is not a list`);
  return v;
};
const empty = (v: unknown): boolean =>
  v === undefined ||
  (Array.isArray(v) && v.length === 0) ||
  (isObj(v) && Object.keys(v).length === 0);

function onlyKeys(o: Json, allowed: readonly string[], where: string): void {
  for (const k of Object.keys(o)) {
    if (!allowed.includes(k))
      throw new SpineFormatError(`${where}: "${k}" is not implemented`);
  }
}

const MODES: readonly TransformMode[] = [
  "normal",
  "noScale",
  "noScaleOrReflection",
  "noRotationOrReflection",
];

/**
 * Builds the setup data. `atlas` supplies the regions attachments name;
 * a region of size 0 x 0 becomes an empty
 * attachment that draws nothing and is never hit.
 */
export function loadSkeletonData(json: unknown, atlas: Atlas): SkeletonData {
  if (!isObj(json))
    throw new SpineFormatError("skeleton JSON is not an object");
  onlyKeys(
    json,
    [
      "skeleton",
      "bones",
      "slots",
      "ik",
      "transform",
      "path",
      "skins",
      "events",
      "animations",
    ],
    "skeleton file",
  );
  const head = isObj(json.skeleton) ? json.skeleton : {};
  const version = typeof head.spine === "string" ? head.spine : "";
  if (!version.startsWith("3.6."))
    throw new SpineFormatError(
      `version "${version}" (only 3.6 is implemented)`,
    );
  if (!empty(json.path))
    throw new SpineFormatError("path constraints are not implemented");
  if (!empty(json.events))
    throw new SpineFormatError("events are not implemented");

  /* bones */
  const bones: BoneData[] = [];
  const boneByName = new Map<string, BoneData>();
  for (const raw of list(json, "bones")) {
    if (!isObj(raw)) throw new SpineFormatError("bone is not an object");
    onlyKeys(
      raw,
      [
        "name",
        "parent",
        "length",
        "x",
        "y",
        "rotation",
        "scaleX",
        "scaleY",
        "shearX",
        "shearY",
        "transform",
        "color",
      ],
      "bone",
    );
    const name = str(raw, "name");
    let parent: BoneData | null = null;
    if (raw.parent !== undefined) {
      parent = boneByName.get(str(raw, "parent")) ?? null;
      if (!parent)
        throw new SpineFormatError(
          `bone "${name}": parent "${String(raw.parent)}" not defined before it`,
        );
    } else if (bones.length > 0) {
      throw new SpineFormatError(
        `bone "${name}" has no parent (only the first bone may be a root)`,
      );
    }
    const mode = (raw.transform ?? "normal") as TransformMode;
    if (!MODES.includes(mode))
      throw new SpineFormatError(
        `bone "${name}": transform mode "${String(raw.transform)}" is not implemented`,
      );
    const bone: BoneData = {
      index: bones.length,
      name,
      parent,
      length: num(raw, "length", 0),
      x: num(raw, "x", 0),
      y: num(raw, "y", 0),
      rotation: num(raw, "rotation", 0),
      scaleX: num(raw, "scaleX", 1),
      scaleY: num(raw, "scaleY", 1),
      shearX: num(raw, "shearX", 0),
      shearY: num(raw, "shearY", 0),
      mode,
    };
    bones.push(bone);
    boneByName.set(name, bone);
  }
  if (bones.length === 0) throw new SpineFormatError("no bones");
  const boneNamed = (name: unknown, where: string): BoneData => {
    const b = typeof name === "string" ? boneByName.get(name) : undefined;
    if (!b)
      throw new SpineFormatError(`${where}: unknown bone "${String(name)}"`);
    return b;
  };

  /* slots */
  const slots: SlotData[] = [];
  const slotByName = new Map<string, SlotData>();
  for (const raw of list(json, "slots")) {
    if (!isObj(raw)) throw new SpineFormatError("slot is not an object");
    onlyKeys(raw, ["name", "bone", "color", "attachment", "blend"], "slot");
    const name = str(raw, "name");
    if ((raw.blend ?? "normal") !== "normal")
      throw new SpineFormatError(
        `slot "${name}": blend "${String(raw.blend)}" is not implemented`,
      );
    const slot: SlotData = {
      index: slots.length,
      name,
      bone: boneNamed(raw.bone, `slot "${name}"`),
      color: parseColor(raw.color as string | undefined),
      attachment: typeof raw.attachment === "string" ? raw.attachment : null,
    };
    slots.push(slot);
    slotByName.set(name, slot);
  }

  /* constraints */
  const ik: IkData[] = [];
  for (const raw of list(json, "ik")) {
    if (!isObj(raw))
      throw new SpineFormatError("ik constraint is not an object");
    onlyKeys(
      raw,
      ["name", "order", "bones", "target", "mix", "bendPositive"],
      "ik constraint",
    );
    const name = str(raw, "name");
    const names = list(raw, "bones");
    if (names.length !== 2)
      throw new SpineFormatError(
        `ik "${name}": ${names.length}-bone IK is not implemented (two-bone only)`,
      );
    const parent = boneNamed(names[0], `ik "${name}"`);
    const child = boneNamed(names[1], `ik "${name}"`);
    if (child.parent !== parent)
      throw new SpineFormatError(
        `ik "${name}": "${child.name}" is not a child of "${parent.name}"`,
      );
    if (!parent.parent)
      throw new SpineFormatError(
        `ik "${name}": the IK parent needs a parent bone`,
      );
    ik.push({
      name,
      order: num(raw, "order", 0),
      parent,
      child,
      target: boneNamed(raw.target, `ik "${name}"`),
      mix: num(raw, "mix", 1),
      bend: raw.bendPositive === false ? -1 : 1,
    });
  }
  const transforms: TransformConstraintData[] = [];
  for (const raw of list(json, "transform")) {
    if (!isObj(raw))
      throw new SpineFormatError("transform constraint is not an object");
    onlyKeys(
      raw,
      [
        "name",
        "order",
        "bones",
        "target",
        "local",
        "relative",
        "rotation",
        "x",
        "y",
        "scaleX",
        "scaleY",
        "shearY",
        "rotateMix",
        "translateMix",
        "scaleMix",
        "shearMix",
      ],
      "transform constraint",
    );
    const name = str(raw, "name");
    if (raw.local === true || raw.relative === true)
      throw new SpineFormatError(
        `transform "${name}": local or relative mode is not implemented`,
      );
    if (num(raw, "scaleMix", 1) !== 0 || num(raw, "shearMix", 1) !== 0) {
      throw new SpineFormatError(
        `transform "${name}": scale and shear mixes are not implemented (must be 0)`,
      );
    }
    transforms.push({
      name,
      order: num(raw, "order", 0),
      bones: list(raw, "bones").map((b) => boneNamed(b, `transform "${name}"`)),
      target: boneNamed(raw.target, `transform "${name}"`),
      rotateMix: num(raw, "rotateMix", 1),
      translateMix: num(raw, "translateMix", 1),
      offsetRotation: num(raw, "rotation", 0),
      offsetX: num(raw, "x", 0),
      offsetY: num(raw, "y", 0),
    });
  }

  /* skin */
  const skin: Map<string, Attachment>[] = slots.map(() => new Map());
  const skins = json.skins;
  if (!isObj(skins))
    throw new SpineFormatError("skins must be an object of skins (3.6 layout)");
  // The rig uses one skin regardless of its name.
  const skinNames = Object.keys(skins);
  if (skinNames.length > 1)
    throw new SpineFormatError(
      `${skinNames.length} skins: only one skin is implemented`,
    );
  const def = skinNames.length ? skins[skinNames[0]] : undefined;
  if (def !== undefined) {
    if (!isObj(def)) throw new SpineFormatError("skin is not an object");
    for (const [slotName, atts] of Object.entries(def)) {
      const slot = slotByName.get(slotName);
      if (!slot) throw new SpineFormatError(`skin: unknown slot "${slotName}"`);
      if (!isObj(atts))
        throw new SpineFormatError(`skin slot "${slotName}" is not an object`);
      for (const [attName, raw] of Object.entries(atts)) {
        if (!isObj(raw))
          throw new SpineFormatError(
            `attachment "${attName}" is not an object`,
          );
        skin[slot.index].set(
          attName,
          readAttachment(attName, raw, atlas, bones.length),
        );
      }
    }
  }

  /* animations */
  const animations = new Map<string, Animation>();
  const rawAnims = json.animations;
  if (rawAnims !== undefined) {
    if (!isObj(rawAnims))
      throw new SpineFormatError("animations is not an object");
    for (const [name, raw] of Object.entries(rawAnims)) {
      if (!isObj(raw))
        throw new SpineFormatError(`animation "${name}" is not an object`);
      animations.set(
        name,
        readAnimation(name, raw, boneByName, slotByName, skin, slots.length),
      );
    }
  }

  let maxSlotVertices = 0;
  let totalVertices = 0;
  let totalIndices = 0;
  for (const atts of skin) {
    let slotMax = 0;
    let slotIdx = 0;
    for (const a of atts.values()) {
      const n = a.kind === "region" ? a.corners.length / 2 : a.vertexCount;
      const t =
        a.kind === "region" ? (a.corners.length ? 6 : 0) : a.triangles.length;
      slotMax = Math.max(slotMax, n);
      slotIdx = Math.max(slotIdx, t);
    }
    maxSlotVertices = Math.max(maxSlotVertices, slotMax);
    totalVertices += slotMax;
    totalIndices += slotIdx;
  }
  if (totalVertices > 65535)
    throw new SpineFormatError("more than 65535 vertices (16-bit indices)");

  return {
    version,
    bones,
    slots,
    skin,
    ik,
    transforms,
    animations,
    maxSlotVertices,
    totalVertices,
    totalIndices,
  };
}

function readAttachment(
  name: string,
  raw: Json,
  atlas: Atlas,
  boneCount: number,
): Attachment {
  const type = raw.type ?? "region";
  // The atlas region: "path", else the attachment's "name", else its key.
  const regionName =
    typeof raw.path === "string"
      ? raw.path
      : typeof raw.name === "string"
        ? raw.name
        : name;
  const region = atlas.regions.get(regionName);
  if (!region)
    throw new SpineFormatError(
      `attachment "${name}": region "${regionName}" is not in the atlas`,
    );
  const color = parseColor(raw.color as string | undefined);
  if (type === "region") {
    onlyKeys(
      raw,
      [
        "type",
        "name",
        "path",
        "x",
        "y",
        "rotation",
        "scaleX",
        "scaleY",
        "width",
        "height",
        "color",
      ],
      `region "${name}"`,
    );
    return { kind: "region", name, color, ...regionGeometry(raw, region) };
  }
  if (type === "mesh") {
    onlyKeys(
      raw,
      [
        "type",
        "name",
        "path",
        "uvs",
        "triangles",
        "vertices",
        "hull",
        "edges",
        "width",
        "height",
        "color",
      ],
      `mesh "${name}"`,
    );
    if (
      region.width !== region.originalWidth ||
      region.height !== region.originalHeight
    ) {
      throw new SpineFormatError(
        `mesh "${name}": whitespace-stripped regions are not implemented for meshes`,
      );
    }
    const uvsIn = list(raw, "uvs") as number[];
    const vertexCount = uvsIn.length / 2;
    const verts = list(raw, "vertices") as number[];
    if (verts.length === uvsIn.length)
      throw new SpineFormatError(
        `mesh "${name}": unweighted meshes are not implemented`,
      );
    const counts = new Uint8Array(vertexCount);
    const w: number[] = [];
    let p = 0;
    for (let v = 0; v < vertexCount; v++) {
      const n = verts[p++];
      if (!(n >= 1 && n <= 255))
        throw new SpineFormatError(`mesh "${name}": bad influence count ${n}`);
      counts[v] = n;
      for (let k = 0; k < n; k++, p += 4) {
        const bone = verts[p];
        if (!(bone >= 0 && bone < boneCount))
          throw new SpineFormatError(
            `mesh "${name}": bone index ${bone} out of range`,
          );
        w.push(bone, verts[p + 1], verts[p + 2], verts[p + 3]);
      }
    }
    if (p !== verts.length)
      throw new SpineFormatError(
        `mesh "${name}": vertex data length does not match its uvs`,
      );
    const uvs = new Float32Array(uvsIn.length);
    const du = region.u2 - region.u;
    const dv = region.v2 - region.v;
    for (let i = 0; i < uvsIn.length; i += 2) {
      uvs[i] = region.u + uvsIn[i] * du;
      uvs[i + 1] = region.v + uvsIn[i + 1] * dv;
    }
    const tris = list(raw, "triangles") as number[];
    if (tris.length % 3 || tris.some((t) => !(t >= 0 && t < vertexCount)))
      throw new SpineFormatError(`mesh "${name}": bad triangles`);
    return {
      kind: "mesh",
      name,
      vertexCount,
      counts,
      weights: Float32Array.from(w),
      uvs,
      triangles: Uint16Array.from(tris),
      color,
    };
  }
  throw new SpineFormatError(
    `attachment "${name}": type "${String(type)}" is not implemented`,
  );
}

/**
 * A region attachment is a width x height rectangle centred on (x, y),
 * rotated and scaled; it stands for the whole original image, of which
 * the packed (whitespace-stripped) rectangle covers only a part.
 */
function regionGeometry(
  raw: Json,
  region: AtlasRegion,
): { corners: Float32Array; uvs: Float32Array } {
  if (region.originalWidth === 0 || region.originalHeight === 0) {
    return { corners: new Float32Array(0), uvs: new Float32Array(0) };
  }
  const width = num(raw, "width", 32);
  const height = num(raw, "height", 32);
  const scaleX = num(raw, "scaleX", 1);
  const scaleY = num(raw, "scaleY", 1);
  const perPixelX = (width / region.originalWidth) * scaleX;
  const perPixelY = (height / region.originalHeight) * scaleY;
  const left = (-width / 2) * scaleX + region.offsetX * perPixelX;
  const bottom = (-height / 2) * scaleY + region.offsetY * perPixelY;
  const right = left + region.width * perPixelX;
  const top = bottom + region.height * perPixelY;
  const rot = num(raw, "rotation", 0);
  const cos = cosDeg(rot);
  const sin = sinDeg(rot);
  const ox = num(raw, "x", 0);
  const oy = num(raw, "y", 0);
  const corners = new Float32Array(8);
  const local = [left, bottom, left, top, right, top, right, bottom];
  for (let i = 0; i < 8; i += 2) {
    corners[i] = ox + local[i] * cos - local[i + 1] * sin;
    corners[i + 1] = oy + local[i] * sin + local[i + 1] * cos;
  }
  const { u, v, u2, v2 } = region;
  return { corners, uvs: Float32Array.from([u, v2, u, v, u2, v, u2, v2]) };
}

/* ------------------------------------------------------------ animations */

/**
 * Approximate each Bezier curve with ten segments to keep interpolation
 * consistent with the Spine 3.6 editor.
 */
function writeCurve(
  curves: Float32Array,
  segment: number,
  curve: unknown,
): void {
  const o = segment * CURVE_STRIDE;
  if (curve === undefined || curve === "linear") return; // type 0
  if (curve === "stepped") {
    curves[o] = 1;
    return;
  }
  if (
    !Array.isArray(curve) ||
    curve.length !== 4 ||
    curve.some((c) => typeof c !== "number" || !Number.isFinite(c))
  ) {
    throw new SpineFormatError(
      `curve ${JSON.stringify(curve)} is not "stepped" or [cx1, cy1, cx2, cy2]`,
    );
  }
  const [cx1, cy1, cx2, cy2] = curve as number[];
  curves[o] = 2;
  for (let i = 1; i <= 9; i++) {
    const t = i / 10;
    const mt = 1 - t;
    const k1 = 3 * mt * mt * t;
    const k2 = 3 * mt * t * t;
    const k3 = t * t * t;
    curves[o + 2 * i - 1] = k1 * cx1 + k2 * cx2 + k3;
    curves[o + 2 * i] = k1 * cy1 + k2 * cy2 + k3;
  }
}

function keyList(raw: unknown, where: string): Json[] {
  if (!Array.isArray(raw) || raw.length === 0)
    throw new SpineFormatError(`${where}: no keys`);
  let last = -Infinity;
  return raw.map((k) => {
    if (!isObj(k)) throw new SpineFormatError(`${where}: key is not an object`);
    const t = num(k, "time", 0);
    if (t < last) throw new SpineFormatError(`${where}: keys out of order`);
    last = t;
    return k;
  });
}

function readAnimation(
  name: string,
  raw: Json,
  boneByName: ReadonlyMap<string, BoneData>,
  slotByName: ReadonlyMap<string, SlotData>,
  skin: readonly ReadonlyMap<string, Attachment>[],
  slotCount: number,
): Animation {
  onlyKeys(
    raw,
    [
      "bones",
      "slots",
      "drawOrder",
      "draworder",
      "ik",
      "transform",
      "paths",
      "deform",
      "events",
    ],
    `animation "${name}"`,
  );
  for (const k of ["ik", "transform", "paths", "deform", "events"]) {
    if (!empty(raw[k]))
      throw new SpineFormatError(
        `animation "${name}": ${k} timelines are not implemented`,
      );
  }
  const timelines: Timeline[] = [];
  let duration = 0;

  const bonesRaw = raw.bones ?? {};
  if (!isObj(bonesRaw))
    throw new SpineFormatError(`animation "${name}": bones is not an object`);
  for (const [boneName, tls] of Object.entries(bonesRaw)) {
    const bone = boneByName.get(boneName);
    if (!bone)
      throw new SpineFormatError(
        `animation "${name}": unknown bone "${boneName}"`,
      );
    if (!isObj(tls))
      throw new SpineFormatError(
        `animation "${name}": bone "${boneName}" is not an object`,
      );
    for (const [type, keysRaw] of Object.entries(tls)) {
      const where = `animation "${name}" bone "${boneName}" ${type}`;
      const keys = keyList(keysRaw, where);
      const curves = new Float32Array((keys.length - 1) * CURVE_STRIDE);
      keys.forEach((k, i) => {
        if (i < keys.length - 1) writeCurve(curves, i, k.curve);
      });
      if (type === "rotate") {
        const frames = new Float32Array(keys.length * 2);
        keys.forEach((k, i) => {
          frames[i * 2] = num(k, "time", 0);
          frames[i * 2 + 1] = num(k, "angle", 0);
        });
        timelines.push({ kind: "rotate", bone: bone.index, frames, curves });
      } else if (type === "translate" || type === "scale") {
        const d = type === "scale" ? 1 : 0;
        const frames = new Float32Array(keys.length * 3);
        keys.forEach((k, i) => {
          frames[i * 3] = num(k, "time", 0);
          frames[i * 3 + 1] = num(k, "x", d);
          frames[i * 3 + 2] = num(k, "y", d);
          if (
            type === "scale" &&
            (frames[i * 3 + 1] < 0 || frames[i * 3 + 2] < 0)
          ) {
            throw new SpineFormatError(
              `${where}: negative scale keys are not implemented`,
            );
          }
        });
        timelines.push({ kind: type, bone: bone.index, frames, curves });
      } else {
        throw new SpineFormatError(
          `${where}: timeline type is not implemented`,
        );
      }
      duration = Math.max(
        duration,
        Math.fround(num(keys[keys.length - 1], "time", 0)),
      );
    }
  }

  const slotsRaw = raw.slots ?? {};
  if (!isObj(slotsRaw))
    throw new SpineFormatError(`animation "${name}": slots is not an object`);
  for (const [slotName, tls] of Object.entries(slotsRaw)) {
    const slot = slotByName.get(slotName);
    if (!slot)
      throw new SpineFormatError(
        `animation "${name}": unknown slot "${slotName}"`,
      );
    if (!isObj(tls))
      throw new SpineFormatError(
        `animation "${name}": slot "${slotName}" is not an object`,
      );
    for (const [type, keysRaw] of Object.entries(tls)) {
      const where = `animation "${name}" slot "${slotName}" ${type}`;
      if (type !== "attachment")
        throw new SpineFormatError(
          `${where}: timeline type is not implemented`,
        );
      const keys = keyList(keysRaw, where);
      const names = keys.map((k) => {
        const n = k.name;
        if (n === null || n === undefined) return null;
        if (typeof n !== "string" || !skin[slot.index].has(n))
          throw new SpineFormatError(
            `${where}: unknown attachment "${String(n)}"`,
          );
        return n;
      });
      timelines.push({
        kind: "attachment",
        slot: slot.index,
        times: Float32Array.from(keys, (k) => num(k, "time", 0)),
        names,
      });
      duration = Math.max(
        duration,
        Math.fround(num(keys[keys.length - 1], "time", 0)),
      );
    }
  }

  const drawRaw = raw.drawOrder ?? raw.draworder;
  if (drawRaw !== undefined) {
    const keys = keyList(drawRaw, `animation "${name}" draw order`);
    const orders = keys.map((k) => {
      onlyKeys(k, ["time", "offsets"], `animation "${name}" draw order key`);
      const offsets = list(k, "offsets");
      if (offsets.length === 0) return null;
      return drawOrderFromOffsets(offsets, slotByName, slotCount, name);
    });
    timelines.push({
      kind: "drawOrder",
      times: Float32Array.from(keys, (k) => num(k, "time", 0)),
      orders,
    });
    duration = Math.max(
      duration,
      Math.fround(num(keys[keys.length - 1], "time", 0)),
    );
  }

  const propertyIds = Int32Array.from(timelines, propertyId);
  return {
    name,
    duration,
    timelines,
    propertyIds,
    propertySet: new Set(propertyIds),
  };
}

/**
 * A key lists the slots that move, each by an offset from its setup
 * position; every other slot keeps its setup order in the gaps left.
 */
function drawOrderFromOffsets(
  offsets: unknown[],
  slotByName: ReadonlyMap<string, SlotData>,
  slotCount: number,
  anim: string,
): Int32Array {
  const order = new Int32Array(slotCount).fill(-1);
  const rest: number[] = [];
  let next = 0;
  for (const raw of offsets) {
    if (!isObj(raw))
      throw new SpineFormatError(
        `animation "${anim}": draw order offset is not an object`,
      );
    const slot = slotByName.get(str(raw, "slot"));
    if (!slot)
      throw new SpineFormatError(
        `animation "${anim}": draw order names an unknown slot`,
      );
    if (slot.index < next)
      throw new SpineFormatError(
        `animation "${anim}": draw order offsets out of setup order`,
      );
    while (next < slot.index) rest.push(next++);
    const at = next + num(raw, "offset", 0);
    if (at < 0 || at >= slotCount || order[at] !== -1)
      throw new SpineFormatError(
        `animation "${anim}": draw order offset collides`,
      );
    order[at] = next++;
  }
  while (next < slotCount) rest.push(next++);
  for (let i = slotCount - 1; i >= 0; i--)
    if (order[i] === -1) order[i] = rest.pop()!;
  return order;
}

/**
 * The clean-room Spine player: original implementation of the Spine 3.6 JSON
 * format, not derived from Esoteric runtimes. A posable skeleton instance:
 * local bone poses, world transforms (with the 3.6 inheritance modes),
 * constraints in their data order, slots, draw order and vertices.
 */
import type {
  Attachment,
  BoneData,
  IkData,
  SkeletonData,
  SlotData,
  TransformConstraintData,
} from "./data";
import {
  cosDeg,
  sinDeg,
  toDeg,
  toRad,
  wrapDeg,
  wrapRad,
  type Rgba,
} from "./math";

export class Bone {
  readonly data: BoneData;
  readonly parent: Bone | null;
  readonly children: Bone[] = [];
  /** The local pose, written by animations and by hand. */
  x = 0;
  y = 0;
  rotation = 0;
  scaleX = 1;
  scaleY = 1;
  shearX = 0;
  shearY = 0;
  /** The local transform the world transform was last built from (constraints change it). */
  ax = 0;
  ay = 0;
  arotation = 0;
  ascaleX = 1;
  ascaleY = 1;
  ashearX = 0;
  ashearY = 0;
  /** World transform: x' = a x + b y + worldX, y' = c x + d y + worldY. */
  a = 1;
  b = 0;
  c = 0;
  d = 1;
  worldX = 0;
  worldY = 0;

  constructor(data: BoneData, parent: Bone | null) {
    this.data = data;
    this.parent = parent;
    this.setToSetupPose();
  }

  setToSetupPose(): void {
    const d = this.data;
    this.x = d.x;
    this.y = d.y;
    this.rotation = d.rotation;
    this.scaleX = d.scaleX;
    this.scaleY = d.scaleY;
    this.shearX = d.shearX;
    this.shearY = d.shearY;
  }

  /** World position of a bone-local point. */
  localToWorld(lx: number, ly: number): [number, number] {
    return [
      this.a * lx + this.b * ly + this.worldX,
      this.c * lx + this.d * ly + this.worldY,
    ];
  }

  /** Bone-local position of a world point. */
  worldToLocal(wx: number, wy: number): [number, number] {
    const det = this.a * this.d - this.b * this.c;
    const dx = wx - this.worldX;
    const dy = wy - this.worldY;
    return [
      (dx * this.d - dy * this.b) / det,
      (dy * this.a - dx * this.c) / det,
    ];
  }
}

export class Slot {
  readonly data: SlotData;
  readonly bone: Bone;
  attachment: Attachment | null = null;
  readonly color: Rgba = { r: 1, g: 1, b: 1, a: 1 };

  constructor(data: SlotData, bone: Bone) {
    this.data = data;
    this.bone = bone;
  }
}

/** One step of the per-frame update: a bone from its local pose, or a constraint. */
type Step =
  | { kind: "bone"; bone: Bone }
  | { kind: "ik"; c: IkData }
  | { kind: "transform"; c: TransformConstraintData };

export class Skeleton {
  readonly data: SkeletonData;
  readonly bones: Bone[];
  readonly slots: Slot[];
  drawOrder: Slot[];
  /** Skeleton origin in world units. */
  x = 0;
  y = 0;
  /** Tint applied to every slot (straight alpha). */
  readonly color: Rgba = { r: 1, g: 1, b: 1, a: 1 };
  private readonly steps: Step[];
  private readonly boneIndex = new Map<string, Bone>();
  private readonly slotIndex = new Map<string, Slot>();

  constructor(data: SkeletonData) {
    this.data = data;
    this.bones = [];
    for (const bd of data.bones) {
      const parent = bd.parent ? this.bones[bd.parent.index] : null;
      const bone = new Bone(bd, parent);
      parent?.children.push(bone);
      this.bones.push(bone);
      this.boneIndex.set(bd.name, bone);
    }
    this.slots = data.slots.map((sd) => {
      const slot = new Slot(sd, this.bones[sd.bone.index]);
      this.slotIndex.set(sd.name, slot);
      return slot;
    });
    this.drawOrder = this.slots.slice();
    this.steps = schedule(this.bones, data.ik, data.transforms);
    this.setToSetupPose();
  }

  findBone(name: string): Bone | null {
    return this.boneIndex.get(name) ?? null;
  }

  findSlot(name: string): Slot | null {
    return this.slotIndex.get(name) ?? null;
  }

  /** The skin's attachment `name` for a slot, or null. */
  attachment(slotIndex: number, name: string): Attachment | null {
    return this.data.skin[slotIndex].get(name) ?? null;
  }

  /** Shows `attachment` (by name; null hides) on the slot `slot`. */
  setAttachment(slot: string, attachment: string | null): void {
    const s = this.findSlot(slot);
    if (!s) throw new Error(`spine: no slot "${slot}"`);
    s.attachment =
      attachment === null ? null : this.attachment(s.data.index, attachment);
    if (attachment !== null && !s.attachment)
      throw new Error(`spine: no attachment "${attachment}" on slot "${slot}"`);
  }

  setToSetupPose(): void {
    this.setBonesToSetupPose();
    this.setSlotsToSetupPose();
  }

  setBonesToSetupPose(): void {
    for (const b of this.bones) b.setToSetupPose();
  }

  setSlotsToSetupPose(): void {
    for (let i = 0; i < this.slots.length; i++) {
      const s = this.slots[i];
      this.drawOrder[i] = s;
      const c = s.data.color;
      s.color.r = c.r;
      s.color.g = c.g;
      s.color.b = c.b;
      s.color.a = c.a;
      s.attachment =
        s.data.attachment === null
          ? null
          : this.attachment(i, s.data.attachment);
    }
  }

  /** Recomputes every world transform from the local poses, constraints included. */
  updateWorldTransform(): void {
    // A bone not yet updated this frame (the IK child) reads its own local pose.
    for (const b of this.bones) {
      b.ax = b.x;
      b.ay = b.y;
      b.arotation = b.rotation;
      b.ascaleX = b.scaleX;
      b.ascaleY = b.scaleY;
      b.ashearX = b.shearX;
      b.ashearY = b.shearY;
    }
    for (const step of this.steps) {
      if (step.kind === "bone") {
        const b = step.bone;
        this.pose(
          b,
          b.x,
          b.y,
          b.rotation,
          b.scaleX,
          b.scaleY,
          b.shearX,
          b.shearY,
        );
      } else if (step.kind === "ik") {
        this.solveIk(step.c);
      } else {
        this.applyTransform(step.c);
      }
    }
  }

  /**
   * Builds `bone`'s world transform from a local transform. The local
   * matrix is rotation (+ shear) times scale; the parent's matrix applies
   * in full ("normal"), or, for noScale modes, only its rotation: the
   * bone's own x axis is carried through the parent and renormalised, the
   * y axis set perpendicular (mirrored with a reflecting parent unless the
   * mode also drops reflection), so the parent's scale and shear never reach it;
   * noRotationOrReflection the other way round (poseUnrotated).
   */
  private pose(
    bone: Bone,
    x: number,
    y: number,
    rotation: number,
    scaleX: number,
    scaleY: number,
    shearX: number,
    shearY: number,
  ): void {
    bone.ax = x;
    bone.ay = y;
    bone.arotation = rotation;
    bone.ascaleX = scaleX;
    bone.ascaleY = scaleY;
    bone.ashearX = shearX;
    bone.ashearY = shearY;
    const p = bone.parent;
    if (!p) {
      bone.a = cosDeg(rotation + shearX) * scaleX;
      bone.b = cosDeg(rotation + 90 + shearY) * scaleY;
      bone.c = sinDeg(rotation + shearX) * scaleX;
      bone.d = sinDeg(rotation + 90 + shearY) * scaleY;
      bone.worldX = x + this.x;
      bone.worldY = y + this.y;
      return;
    }
    bone.worldX = p.a * x + p.b * y + p.worldX;
    bone.worldY = p.c * x + p.d * y + p.worldY;
    if (bone.data.mode === "normal") {
      const la = cosDeg(rotation + shearX) * scaleX;
      const lb = cosDeg(rotation + 90 + shearY) * scaleY;
      const lc = sinDeg(rotation + shearX) * scaleX;
      const ld = sinDeg(rotation + 90 + shearY) * scaleY;
      bone.a = p.a * la + p.b * lc;
      bone.b = p.a * lb + p.b * ld;
      bone.c = p.c * la + p.d * lc;
      bone.d = p.c * lb + p.d * ld;
      return;
    }
    if (bone.data.mode === "noRotationOrReflection") {
      this.poseUnrotated(bone, p, rotation, scaleX, scaleY, shearX, shearY);
      return;
    }
    // x axis: the local rotation direction carried through the parent, unit length.
    let ux = p.a * cosDeg(rotation) + p.b * sinDeg(rotation);
    let uy = p.c * cosDeg(rotation) + p.d * sinDeg(rotation);
    const len = Math.hypot(ux, uy);
    const k = len > 0.00001 ? 1 / len : len;
    ux *= k;
    uy *= k;
    let vx = -uy;
    let vy = ux;
    if (bone.data.mode === "noScale" && p.a * p.d - p.b * p.c < 0) {
      vx = -vx;
      vy = -vy;
    }
    const la = cosDeg(shearX) * scaleX;
    const lb = cosDeg(90 + shearY) * scaleY;
    const lc = sinDeg(shearX) * scaleX;
    const ld = sinDeg(90 + shearY) * scaleY;
    bone.a = ux * la + vx * lc;
    bone.b = ux * lb + vx * ld;
    bone.c = uy * la + vy * lc;
    bone.d = uy * lb + vy * ld;
  }

  /**
   * noRotationOrReflection: the parent's scale reaches the bone, its
   * rotation and any reflection do not. The parent's matrix is split into
   * its rotation r and a stretch along its own axes (x by the length of its
   * x axis, y by |det| / that length, which drops the reflection); the
   * bone's local matrix is stretched the same way along those axes and
   * then keeps its own angle in world space: R(r) S R(-r) times the local
   * matrix. A degenerate parent x axis takes its rotation from the y axis.
   */
  private poseUnrotated(
    bone: Bone,
    p: Bone,
    rotation: number,
    scaleX: number,
    scaleY: number,
    shearX: number,
    shearY: number,
  ): void {
    const det = Math.abs(p.a * p.d - p.b * p.c);
    let sx = Math.hypot(p.a, p.c);
    let cr: number;
    let sr: number;
    let sy: number;
    if (sx > 0.0001) {
      cr = p.a / sx;
      sr = p.c / sx;
      sy = det / sx;
    } else {
      sy = Math.hypot(p.b, p.d);
      sx = 0;
      // The y axis sits 90 degrees after the x axis.
      cr = sy > 0 ? p.d / sy : 1;
      sr = sy > 0 ? -p.b / sy : 0;
    }
    const k = (sx - sy) * cr * sr;
    const m00 = sx * cr * cr + sy * sr * sr;
    const m11 = sx * sr * sr + sy * cr * cr;
    const la = cosDeg(rotation + shearX) * scaleX;
    const lb = cosDeg(rotation + 90 + shearY) * scaleY;
    const lc = sinDeg(rotation + shearX) * scaleX;
    const ld = sinDeg(rotation + 90 + shearY) * scaleY;
    bone.a = m00 * la + k * lc;
    bone.b = m00 * lb + k * ld;
    bone.c = k * la + m11 * lc;
    bone.d = k * lb + m11 * ld;
  }

  /**
   * Two-bone IK, solved analytically (law of cosines) in the space of the
   * parent bone's parent, where the parent's local transform lives. The
   * child's origin may sit off the parent's x axis; that angle is taken
   * out of the parent and given back to the child, so the chain still
   * reaches the target. Both bones keep their scale; the parent loses its shear.
   */
  private solveIk(c: IkData): void {
    const parent = this.bones[c.parent.index];
    const child = this.bones[c.child.index];
    const target = this.bones[c.target.index];
    const grand = parent.parent!;
    const mix = c.mix;
    if (mix === 0) {
      this.pose(
        child,
        child.ax,
        child.ay,
        child.arotation,
        child.ascaleX,
        child.ascaleY,
        child.ashearX,
        child.ashearY,
      );
      return;
    }
    const px = parent.ax;
    const py = parent.ay;
    const psx = parent.ascaleX;
    const psy = parent.ascaleY;
    const csx = child.ascaleX;
    if (!(psx > 0 && psy > 0 && csx > 0) || Math.abs(psx - psy) > 0.0001) {
      throw new Error(
        `spine: IK "${c.name}" needs uniform positive scales (not implemented otherwise)`,
      );
    }
    const cx = child.ax;
    const cy = child.ay;
    // Into the grandparent's local space, relative to the parent's joint.
    const det = grand.a * grand.d - grand.b * grand.c;
    const local = (wx: number, wy: number): [number, number] => {
      const dx = wx - grand.worldX;
      const dy = wy - grand.worldY;
      return [
        (dx * grand.d - dy * grand.b) / det - px,
        (dy * grand.a - dx * grand.c) / det - py,
      ];
    };
    const [tx, ty] = local(target.worldX, target.worldY);
    const [jx, jy] = local(
      parent.a * cx + parent.b * cy + parent.worldX,
      parent.c * cx + parent.d * cy + parent.worldY,
    );
    const l1 = Math.hypot(jx, jy);
    const l2 = child.data.length * csx * psx;
    if (!(l1 > 0 && l2 > 0)) return;
    let cosBend = (tx * tx + ty * ty - l1 * l1 - l2 * l2) / (2 * l1 * l2);
    cosBend = cosBend < -1 ? -1 : cosBend > 1 ? 1 : cosBend;
    const bend = Math.acos(cosBend) * c.bend;
    const reach =
      Math.atan2(ty, tx) - Math.atan2(l2 * Math.sin(bend), l1 + l2 * cosBend);
    const offset = Math.atan2(cy, cx);

    const pr =
      parent.arotation +
      wrapDeg(toDeg(reach - offset) - parent.arotation) * mix;
    this.pose(parent, px, py, pr, psx, psy, 0, 0);
    const cr =
      child.arotation +
      wrapDeg(toDeg(bend + offset) - child.ashearX - child.arotation) * mix;
    this.pose(
      child,
      cx,
      cy,
      cr,
      csx,
      child.ascaleY,
      child.ashearX,
      child.ashearY,
    );
  }

  /**
   * World-space transform constraint: each bone's world rotation turns
   * toward the target's (plus an offset, mirrored for a reflecting
   * target) and its origin moves toward a point in the target's space.
   */
  private applyTransform(c: TransformConstraintData): void {
    const t = this.bones[c.target.index];
    const reflect = t.a * t.d - t.b * t.c > 0 ? 1 : -1;
    const offsetRotation = toRad(c.offsetRotation) * reflect;
    const [ox, oy] = t.localToWorld(c.offsetX, c.offsetY);
    for (const bd of c.bones) {
      const bone = this.bones[bd.index];
      if (c.rotateMix !== 0) {
        const r =
          wrapRad(
            Math.atan2(t.c, t.a) - Math.atan2(bone.c, bone.a) + offsetRotation,
          ) * c.rotateMix;
        const cos = Math.cos(r);
        const sin = Math.sin(r);
        const { a, b, c: cc, d } = bone;
        bone.a = cos * a - sin * cc;
        bone.b = cos * b - sin * d;
        bone.c = sin * a + cos * cc;
        bone.d = sin * b + cos * d;
      }
      if (c.translateMix !== 0) {
        bone.worldX += (ox - bone.worldX) * c.translateMix;
        bone.worldY += (oy - bone.worldY) * c.translateMix;
      }
      if (c.rotateMix !== 0 || c.translateMix !== 0) appliedFromWorld(bone);
    }
  }
}

/**
 * The local transform that reproduces a bone's current world transform
 * under its parent (after a constraint moved it), so a later IK step reads
 * true values: the parent's inverse times the world matrix, split into
 * rotation, scale and a y shear.
 */
function appliedFromWorld(bone: Bone): void {
  const p = bone.parent;
  if (!p) return; // constraints never target the root here
  const det = p.a * p.d - p.b * p.c;
  const ia = p.d / det;
  const ib = -p.b / det;
  const ic = -p.c / det;
  const id = p.a / det;
  const dx = bone.worldX - p.worldX;
  const dy = bone.worldY - p.worldY;
  bone.ax = ia * dx + ib * dy;
  bone.ay = ic * dx + id * dy;
  const ra = ia * bone.a + ib * bone.c;
  const rb = ia * bone.b + ib * bone.d;
  const rc = ic * bone.a + id * bone.c;
  const rd = ic * bone.b + id * bone.d;
  bone.ashearX = 0;
  bone.ascaleX = Math.hypot(ra, rc);
  if (bone.ascaleX > 0.0001) {
    const ldet = ra * rd - rb * rc;
    bone.ascaleY = ldet / bone.ascaleX;
    bone.ashearY = toDeg(Math.atan2(ra * rb + rc * rd, ldet));
    bone.arotation = toDeg(Math.atan2(rc, ra));
  } else {
    bone.ascaleX = 0;
    bone.ascaleY = Math.hypot(rb, rd);
    bone.ashearY = 0;
    bone.arotation = 90 - toDeg(Math.atan2(rd, rb));
  }
}

/**
 * The per-frame update order. Bones update parent first. Constraints run
 * in their data order, each as soon as what it reads is up to date (its
 * target, and the constrained bones or their parents); the descendants of
 * a constrained bone are then scheduled again after it, so they follow
 * the constrained result. A constrained bone itself is not recomputed
 * from its local pose afterwards.
 */
function schedule(
  bones: readonly Bone[],
  ik: readonly IkData[],
  transforms: readonly TransformConstraintData[],
): Step[] {
  const steps: Step[] = [];
  const done = new Set<Bone>();
  const ensure = (b: Bone): void => {
    if (done.has(b)) return;
    if (b.parent) ensure(b.parent);
    steps.push({ kind: "bone", bone: b });
    done.add(b);
  };
  const forget = (list: readonly Bone[]): void => {
    for (const b of list) {
      if (!done.has(b)) continue;
      forget(b.children);
      done.delete(b);
    }
  };
  const constraints: ({ order: number } & (
    | { kind: "ik"; c: IkData }
    | { kind: "transform"; c: TransformConstraintData }
  ))[] = [
    ...ik.map((c) => ({ order: c.order, kind: "ik" as const, c })),
    ...transforms.map((c) => ({
      order: c.order,
      kind: "transform" as const,
      c,
    })),
  ];
  constraints.sort((a, b) => a.order - b.order);
  for (const k of constraints) {
    if (k.kind === "ik") {
      const parent = bones[k.c.parent.index];
      const child = bones[k.c.child.index];
      ensure(bones[k.c.target.index]);
      ensure(parent);
      steps.push(k);
      forget(parent.children);
      done.add(child);
    } else {
      const constrained = k.c.bones.map((b) => bones[b.index]);
      ensure(bones[k.c.target.index]);
      for (const b of constrained) ensure(b);
      steps.push(k);
      for (const b of constrained) forget(b.children);
      for (const b of constrained) done.add(b);
    }
  }
  for (const b of bones) ensure(b);
  return steps;
}

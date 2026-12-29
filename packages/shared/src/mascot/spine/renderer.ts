/**
 * The clean-room Spine player: original implementation of the Spine 3.6 JSON
 * format, not derived from Esoteric runtimes. Draws a skeleton with WebGL 1
 * in one draw call: every visible slot's triangles go into one vertex
 * buffer in draw order, against the one atlas page.
 *
 * Alpha: the texture arrives straight (unpremultiplied) and is
 * premultiplied on upload, so linear filtering and mipmaps never pull
 * dark or bright fringes from transparent texels; vertex colours are
 * premultiplied too, and blending is ONE, ONE_MINUS_SRC_ALPHA. The canvas
 * should be created with { alpha: true, premultipliedAlpha: true }.
 */
import { slotVertices, slotVisible, trianglesOf } from "./geometry";
import type { Skeleton } from "./skeleton";

/** The world rectangle (y up) the viewport shows. */
export interface View {
  x: number;
  y: number;
  width: number;
  height: number;
}

const VERTEX = `
attribute vec2 aPos;
attribute vec2 aUv;
attribute vec4 aColor;
uniform vec4 uView;
varying vec2 vUv;
varying vec4 vColor;
void main() {
  vUv = aUv;
  vColor = aColor;
  gl_Position = vec4((aPos - uView.xy) * uView.zw - 1.0, 0.0, 1.0);
}`;

const FRAGMENT = `
#ifdef GL_FRAGMENT_PRECISION_HIGH
precision highp float;
#else
precision mediump float;
#endif
uniform sampler2D uTex;
varying vec2 vUv;
varying vec4 vColor;
void main() {
  gl_FragColor = texture2D(uTex, vUv) * vColor;
}`;

/** Bytes per vertex: x, y, u, v (float32) and RGBA (4 x uint8, normalised). */
const STRIDE = 20;

function compile(
  gl: WebGLRenderingContext,
  type: number,
  source: string,
): WebGLShader {
  const s = gl.createShader(type);
  if (!s) throw new Error("spine: createShader failed");
  gl.shaderSource(s, source);
  gl.compileShader(s);
  if (!gl.getShaderParameter(s, gl.COMPILE_STATUS) && !gl.isContextLost()) {
    throw new Error(
      `spine: shader: ${gl.getShaderInfoLog(s) ?? "compile failed"}`,
    );
  }
  return s;
}

export class SpineRenderer {
  readonly gl: WebGLRenderingContext;
  private readonly program: WebGLProgram;
  private readonly vbo: WebGLBuffer;
  private readonly ibo: WebGLBuffer;
  private readonly uView: WebGLUniformLocation | null;
  private readonly locPos: number;
  private readonly locUv: number;
  private readonly locColor: number;
  private texture: WebGLTexture | null = null;
  private bytes: ArrayBuffer;
  private u8: Uint8Array;
  private floats: Float32Array;
  private colors: Uint32Array;
  private indices: Uint16Array;
  private world: Float32Array;
  private vboBytes = 0;
  private iboBytes = 0;

  constructor(gl: WebGLRenderingContext) {
    this.gl = gl;
    const program = gl.createProgram();
    if (!program) throw new Error("spine: createProgram failed");
    const vs = compile(gl, gl.VERTEX_SHADER, VERTEX);
    const fs = compile(gl, gl.FRAGMENT_SHADER, FRAGMENT);
    gl.attachShader(program, vs);
    gl.attachShader(program, fs);
    gl.linkProgram(program);
    // The linked program keeps what it needs; the shader objects go now.
    gl.detachShader(program, vs);
    gl.detachShader(program, fs);
    gl.deleteShader(vs);
    gl.deleteShader(fs);
    if (
      !gl.getProgramParameter(program, gl.LINK_STATUS) &&
      !gl.isContextLost()
    ) {
      throw new Error(
        `spine: program: ${gl.getProgramInfoLog(program) ?? "link failed"}`,
      );
    }
    this.program = program;
    this.uView = gl.getUniformLocation(program, "uView");
    this.locPos = gl.getAttribLocation(program, "aPos");
    this.locUv = gl.getAttribLocation(program, "aUv");
    this.locColor = gl.getAttribLocation(program, "aColor");
    const vbo = gl.createBuffer();
    const ibo = gl.createBuffer();
    if (!vbo || !ibo) throw new Error("spine: createBuffer failed");
    this.vbo = vbo;
    this.ibo = ibo;
    this.bytes = new ArrayBuffer(0);
    this.u8 = new Uint8Array(0);
    this.floats = new Float32Array(0);
    this.colors = new Uint32Array(0);
    this.indices = new Uint16Array(0);
    this.world = new Float32Array(0);
  }

  /**
   * Uploads the atlas page (straight alpha), premultiplying on upload.
   * Use an HTMLImageElement or a canvas: an ImageBitmap ignores the
   * premultiply flag. Mipmaps need a power-of-two size.
   */
  setTexture(
    source: TexImageSource,
    { mipmaps = true }: { mipmaps?: boolean } = {},
  ): void {
    const gl = this.gl;
    if (this.texture) gl.deleteTexture(this.texture);
    const tex = gl.createTexture();
    if (!tex) throw new Error("spine: createTexture failed");
    gl.bindTexture(gl.TEXTURE_2D, tex);
    gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, true);
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, source);
    gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
    if (mipmaps) gl.generateMipmap(gl.TEXTURE_2D);
    gl.texParameteri(
      gl.TEXTURE_2D,
      gl.TEXTURE_MIN_FILTER,
      mipmaps ? gl.LINEAR_MIPMAP_LINEAR : gl.LINEAR,
    );
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    this.texture = tex;
  }

  private reserve(vertices: number, indices: number, perSlot: number): void {
    const gl = this.gl;
    if (this.floats.length < vertices * 5) {
      this.bytes = new ArrayBuffer(vertices * STRIDE);
      this.u8 = new Uint8Array(this.bytes);
      this.floats = new Float32Array(this.bytes);
      this.colors = new Uint32Array(this.bytes);
      this.vboBytes = this.bytes.byteLength;
      gl.bindBuffer(gl.ARRAY_BUFFER, this.vbo);
      gl.bufferData(gl.ARRAY_BUFFER, this.vboBytes, gl.STREAM_DRAW);
    }
    if (this.indices.length < indices) {
      this.indices = new Uint16Array(indices);
      this.iboBytes = this.indices.byteLength;
      gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, this.ibo);
      gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, this.iboBytes, gl.STREAM_DRAW);
    }
    if (this.world.length < perSlot * 2)
      this.world = new Float32Array(perSlot * 2);
  }

  /**
   * Draws `skeleton` (world transforms up to date) so that `view` fills
   * the viewport (default: the whole drawing buffer). Returns the number
   * of draw calls (1, or 0 with nothing visible).
   */
  draw(
    skeleton: Skeleton,
    view: View,
    {
      clear = true,
      viewport,
    }: {
      clear?: boolean;
      viewport?: readonly [number, number, number, number];
    } = {},
  ): number {
    const gl = this.gl;
    const data = skeleton.data;
    this.reserve(data.totalVertices, data.totalIndices, data.maxSlotVertices);
    const floats = this.floats;
    const colors = this.colors;
    const indices = this.indices;
    const world = this.world;
    const sk = skeleton.color;
    let vCount = 0;
    let iCount = 0;
    for (const slot of skeleton.drawOrder) {
      if (!slotVisible(skeleton, slot)) continue;
      const att = slot.attachment!;
      const n = slotVertices(skeleton, slot, world);
      const a = sk.a * slot.color.a * att.color.a;
      const r = sk.r * slot.color.r * att.color.r * a;
      const g = sk.g * slot.color.g * att.color.g * a;
      const b = sk.b * slot.color.b * att.color.b * a;
      const packed =
        ((Math.round(a * 255) << 24) |
          (Math.round(b * 255) << 16) |
          (Math.round(g * 255) << 8) |
          Math.round(r * 255)) >>>
        0;
      const uvs = att.uvs;
      for (let i = 0; i < n; i++) {
        const o = (vCount + i) * 5;
        floats[o] = world[i * 2];
        floats[o + 1] = world[i * 2 + 1];
        floats[o + 2] = uvs[i * 2];
        floats[o + 3] = uvs[i * 2 + 1];
        colors[o + 4] = packed;
      }
      const tris = trianglesOf(att);
      for (let t = 0; t < tris.length; t++)
        indices[iCount + t] = vCount + tris[t];
      iCount += tris.length;
      vCount += n;
    }

    if (viewport) {
      gl.viewport(viewport[0], viewport[1], viewport[2], viewport[3]);
    } else {
      gl.viewport(0, 0, gl.drawingBufferWidth, gl.drawingBufferHeight);
    }
    if (clear) {
      gl.clearColor(0, 0, 0, 0);
      gl.clear(gl.COLOR_BUFFER_BIT);
    }
    if (iCount === 0 || !this.texture) return 0;
    gl.useProgram(this.program);
    gl.uniform4f(this.uView, view.x, view.y, 2 / view.width, 2 / view.height);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, this.texture);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    gl.disable(gl.DEPTH_TEST);
    gl.disable(gl.CULL_FACE);
    gl.bindBuffer(gl.ARRAY_BUFFER, this.vbo);
    const vBytes = vCount * STRIDE;
    if (this.vboBytes < vBytes) {
      this.vboBytes = this.bytes.byteLength;
      gl.bufferData(gl.ARRAY_BUFFER, this.vboBytes, gl.STREAM_DRAW);
    }
    gl.bufferSubData(gl.ARRAY_BUFFER, 0, this.u8.subarray(0, vBytes));
    gl.enableVertexAttribArray(this.locPos);
    gl.vertexAttribPointer(this.locPos, 2, gl.FLOAT, false, STRIDE, 0);
    gl.enableVertexAttribArray(this.locUv);
    gl.vertexAttribPointer(this.locUv, 2, gl.FLOAT, false, STRIDE, 8);
    gl.enableVertexAttribArray(this.locColor);
    gl.vertexAttribPointer(
      this.locColor,
      4,
      gl.UNSIGNED_BYTE,
      true,
      STRIDE,
      16,
    );
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, this.ibo);
    const iBytes = iCount * 2;
    if (this.iboBytes < iBytes) {
      this.iboBytes = this.indices.byteLength;
      gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, this.iboBytes, gl.STREAM_DRAW);
    }
    gl.bufferSubData(gl.ELEMENT_ARRAY_BUFFER, 0, indices.subarray(0, iCount));
    gl.drawElements(gl.TRIANGLES, iCount, gl.UNSIGNED_SHORT, 0);
    return 1;
  }

  dispose(): void {
    const gl = this.gl;
    if (this.texture) gl.deleteTexture(this.texture);
    gl.deleteBuffer(this.vbo);
    gl.deleteBuffer(this.ibo);
    gl.deleteProgram(this.program);
    this.texture = null;
  }
}

/** Sizes a canvas's drawing buffer to its CSS box times the device pixel ratio (capped). Returns true if it changed. */
export function fitCanvas(
  canvas: HTMLCanvasElement,
  cssWidth: number,
  cssHeight: number,
  maxDpr = 2,
  ratio = typeof devicePixelRatio === "number" ? devicePixelRatio : 1,
): boolean {
  const dpr = Math.min(ratio, maxDpr);
  const w = Math.max(1, Math.round(cssWidth * dpr));
  const h = Math.max(1, Math.round(cssHeight * dpr));
  if (canvas.width === w && canvas.height === h) return false;
  canvas.width = w;
  canvas.height = h;
  return true;
}

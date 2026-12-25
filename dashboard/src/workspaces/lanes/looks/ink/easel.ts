/** The paper, the brushes and the water: everything that turns strokes into a picture that can be laid over the sheet. */

import type { Rgb } from '../kit/colour'
import { gpuOn, type Program, type Target } from '../kit/gpu'
import { randomOf } from '../kit/seeds'
import { BLUR_FS, DRY_FS, FIBRE_FS, FULL_VS, PAPER_FS, SHEET_FS, STROKE_FS, STROKE_VS } from './brush-shaders'
import { Strokes, type Point } from './brush'
import { PAPER } from './inks'
import { FRONT_FS, SHAPE_VS, SHOW_FS, SLOPE_FS, SQUARE_VS, WORD_FS } from './live-shaders'

/** CSS pixels of the stage. */
export interface Area { readonly x: number; readonly y: number; readonly w: number; readonly h: number }

/** The outline of a rock from left to right. Behind it nothing shows but the mist at its foot. */
export interface Rocks {
  readonly shapes: readonly { readonly line: readonly (readonly [number, number])[]; readonly foot: number; readonly rock: number }[]
  /** Where the mist begins, and where it hides everything. */
  readonly mist: readonly [number, number]
}

/** A word that is set in a brush face and then inked. */
export interface Word { readonly text: string; readonly font: string; readonly size: number; readonly x: number; readonly base: number; readonly col: Rgb; readonly dry: number }

export interface Art {
  /** Strokes that glaze over each other. */
  readonly add?: Strokes
  /** Strokes of one wet brush, which do not darken where they cross. */
  readonly crossed?: Strokes
  readonly words?: readonly Word[]
  readonly rocks?: Rocks
}

/** A dry picture of a part of the stage. */
export interface Painted { readonly texture: WebGLTexture; readonly frame: WebGLFramebuffer; readonly area: Area }
export interface Mesh { readonly draw: () => void; readonly free: () => void; readonly parameters: WebGLTexture }
type Values = Readonly<Record<string, number | boolean | readonly number[] | WebGLTexture>>

const HALF = 0.5
const TILE = 480
const PAPER_SEED = 'mulberry'

export type Easel = ReturnType<typeof easelOn>

export function easelOn(gl: WebGL2RenderingContext) {
  const gpu = gpuOn(gl), later = gl.getExtension('KHR_parallel_shader_compile')
  gl.disable(gl.DEPTH_TEST)
  const programs: Program[] = []
  const program = (vertex: string, fragment: string): Program => { const made = gpu.program(vertex, fragment); programs.push(made); return made }
  const stroke = program(STROKE_VS, STROKE_FS), fibre = program(STROKE_VS, FIBRE_FS)
  const paperP = program(FULL_VS, PAPER_FS), sheetP = program(FULL_VS, SHEET_FS), blurP = program(FULL_VS, BLUR_FS), dryP = program(FULL_VS, DRY_FS)
  const slopeP = program(FULL_VS, SLOPE_FS), wordP = program(FULL_VS, WORD_FS)
  const frontP = program(SHAPE_VS, FRONT_FS), showP = program(SQUARE_VS, SHOW_FS)

  const noise = gl.createTexture()
  const specks = new Uint8Array(256 * 256 * 4), random = randomOf(PAPER_SEED)
  for (let i = 0; i < specks.length; i++) specks[i] = random() * 256
  gl.bindTexture(gl.TEXTURE_2D, noise)
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, 256, 256, 0, gl.RGBA, gl.UNSIGNED_BYTE, specks)
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
  const nothing = gl.createTexture()
  gl.bindTexture(gl.TEXTURE_2D, nothing)
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(4))

  let paper: Target | null = null, sheet: Target | null = null, stage: readonly [number, number] = [1, 1], scale = 1
  let bench: { readonly w: number; readonly h: number; readonly core: Target; readonly crossed: Target; readonly time: Target; readonly front: Target; readonly wet: Target; readonly near: Target; readonly far: Target; readonly spare: Target } | null = null

  function use(p: Program, values: Values): void {
    gl.useProgram(p.it)
    let unit = 0
    for (const name in values) {
      const value = values[name], at = p.at(name)
      if (at === null || value === undefined) continue
      if (value instanceof WebGLTexture) { gpu.bind(p, name, unit++, value); continue }
      if (typeof value === 'boolean' || name === 'uMode' || name === 'uRocks' || name === 'uPart') gl.uniform1i(at, Number(value))
      else if (typeof value === 'number') gl.uniform1f(at, value)
      else if (value.length === 2) gl.uniform2fv(at, value)
      else if (value.length === 3) gl.uniform3fv(at, value)
      else gl.uniform4fv(at, value)
    }
  }
  const blend = (how: 'add' | 'max' | 'min' | 'glaze' | 'over' | 'none') => {
    if (how === 'none') { gl.disable(gl.BLEND); return }
    gl.enable(gl.BLEND)
    gl.blendEquation(how === 'max' ? gl.MAX : how === 'min' ? gl.MIN : gl.FUNC_ADD)
    if (how === 'glaze') gl.blendFunc(gl.ZERO, gl.SRC_COLOR)
    else if (how === 'over') gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA)
    else gl.blendFunc(gl.ONE, gl.ONE)
  }
  const clear = (target: Target, with_: readonly [number, number, number, number]) => { gpu.into(target); gl.clearColor(...with_); gl.clear(gl.COLOR_BUFFER_BIT) }
  const CLEAR = [0, 0, 0, 0] as const

  function mesh(strokes: Strokes): Mesh {
    const array = gl.createVertexArray(), corners = gl.createBuffer(), order = gl.createBuffer(), parameters = gl.createTexture()
    const { data, width, height } = strokes.parameters, count = strokes.triangles.length
    gl.bindVertexArray(array)
    gl.bindBuffer(gl.ARRAY_BUFFER, corners)
    gl.bufferData(gl.ARRAY_BUFFER, strokes.vertices, gl.STATIC_DRAW)
    gl.enableVertexAttribArray(0)
    gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 24, 0)
    gl.enableVertexAttribArray(1)
    gl.vertexAttribPointer(1, 4, gl.FLOAT, false, 24, 8)
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, order)
    gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, strokes.triangles, gl.STATIC_DRAW)
    gl.bindVertexArray(null)
    gl.bindTexture(gl.TEXTURE_2D, parameters)
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA32F, width, height, 0, gl.RGBA, gl.FLOAT, data)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST)
    return {
      parameters,
      draw() { gl.bindVertexArray(array); gl.drawElements(gl.TRIANGLES, count, gl.UNSIGNED_INT, 0) },
      free() { gl.deleteVertexArray(array); gl.deleteBuffer(corners); gl.deleteBuffer(order); gl.deleteTexture(parameters) },
    }
  }

  function benchFor(w: number, h: number) {
    if (bench !== null && bench.w >= w && bench.h >= h) return bench
    const W = Math.max(w, bench?.w ?? 0), H = Math.max(h, bench?.h ?? 0), hw = Math.ceil(W * HALF) + 1, hh = Math.ceil(H * HALF) + 1
    if (bench !== null) for (const t of [bench.core, bench.crossed, bench.time, bench.front, bench.wet, bench.near, bench.far, bench.spare]) gpu.drop(t)
    const half = () => gpu.target(hw, hh, true)
    return bench = { w: W, h: H, core: gpu.target(W, H, true), crossed: gpu.target(W, H, true), time: gpu.target(W, H, false), front: gpu.target(W, H, false), wet: half(), near: half(), far: half(), spare: half() }
  }

  function fill(p: Program, to: Target, w: number, h: number, values: Values): void {
    gpu.into(to, [0, 0, w, h])
    use(p, values)
    gpu.quad()
  }

  /** Fibres are many and short, or few and long. The short ones are made once for a tile. */
  function* fibresOf(w: number, h: number, kinds: readonly (readonly [count: number, length: () => number, width: () => number, up: () => number, water: () => number, bark: () => number, curl: number])[], r: () => number): Generator<Strokes> {
    for (const [count, length, width, up, water, bark, curl] of kinds) {
      for (let done = 0; done < count; done += 600) {
        const some = new Strokes()
        for (let i = done; i < Math.min(count, done + 600); i++) {
          const long = length(), points: Point[] = []
          let x = (r() * 1.1 - 0.05) * w, y = (r() * 1.1 - 0.05) * h, a = r() * Math.PI * 2, bend = (r() - 0.5) * 0.1 * curl
          const n = long < 18 ? 2 : Math.max(4, Math.round(long / 11))
          for (let k = 0; k <= n; k++) {
            points.push([x, y])
            x += Math.cos(a) * long / n; y += Math.sin(a) * long / n
            bend = (bend + (r() - 0.5) * 0.16 * curl) * 0.9
            a += bend * long / n / 7
          }
          some.add(points, { w: width(), shape: 'flat', wet: 0, col: [up(), water(), bark()], seed: r() * 90 })
        }
        yield some
      }
    }
  }

  /** Makes the sheet in short steps. The old one stays until the new one is there. */
  function* makePaper(width: number, height: number, dpr: number): Generator<void> {
    const w = Math.round(width * dpr), h = Math.round(height * dpr), r = randomOf(PAPER_SEED), area = width * height / 1586500, some = TILE * TILE / 1586500
    const from = (a: number, b: number) => () => a + r() * b, none = () => 0
    const long = gpu.target(w, h, false), short = gpu.target(Math.round(TILE * dpr), Math.round(TILE * dpr), false)
    gl.bindTexture(gl.TEXTURE_2D, short.texture)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.REPEAT)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.REPEAT)
    for (const [target, tw, th, kinds] of [
      [long, width, height, [
        [1500 * area, () => 60 + r() * r() * 380, from(0.35, 0.4), from(0.14, 0.3), from(0.22, 0.5), none, 1],
        [120 * area, from(90, 330), from(0.7, 0.75), from(0.45, 0.5), from(0.7, 0.3), () => r() < 0.2 ? 0.2 : 0, 1.3],
        [80 * area, from(4, 14), from(0.5, 1), () => 0.4, () => 0.5, from(0.4, 0.6), 1],
      ]],
      [short, TILE, TILE, [
        [3800 * some, from(12, 60), from(0.3, 0.3), from(0.08, 0.22), from(0.12, 0.32), none, 1],
        [26000 * some, from(3, 13), from(0.45, 0.5), from(0.1, 0.34), from(0.02, 0.08), none, 2],
      ]],
    ] as const) {
      clear(target, CLEAR)
      for (const strokes of fibresOf(tw, th, kinds, r)) {
        const made = mesh(strokes)
        gpu.into(target)
        blend('add')
        use(fibre, { uNoise: noise, uPar: made.parameters, uView: [0, 0, tw, th] })
        made.draw()
        made.free()
        yield
      }
    }
    const nextPaper = gpu.target(w, h, false), nextSheet = gpu.target(w, h, false)
    blend('none')
    fill(paperP, nextPaper, w, h, { uLong: long.texture, uShort: short.texture, uNoise: noise, uStage: [width, height], uTile: [TILE, TILE] })
    fill(sheetP, nextSheet, w, h, { uPaper: nextPaper.texture, uNoise: noise, uStage: [width, height], uTone: PAPER })
    for (const t of [long, short, paper, sheet]) gpu.drop(t)
    paper = nextPaper; sheet = nextSheet; stage = [width, height]; scale = dpr
    yield
  }

  function blur(from: Target, to: Target, w: number, h: number, reach: readonly number[]): void {
    const { spare } = benchFor(1, 1), fit = [w / to.w, h / to.h]
    let source = from
    for (const k of reach) {
      fill(blurP, spare, w, h, { uT: source.texture, uD: [k / to.w, 0], uFit: fit })
      fill(blurP, to, w, h, { uT: spare.texture, uD: [0, k / to.h], uFit: fit })
      source = to
    }
  }

  function markOf(words: readonly Word[], area: Area, w: number, h: number): WebGLTexture {
    const canvas = new OffscreenCanvas(w, h), g = canvas.getContext('2d')
    if (g === null) throw new Error('no 2d context')
    g.scale(w / area.w, h / area.h)
    g.translate(-area.x, -area.y)
    for (const word of words) {
      g.font = word.font
      g.fillStyle = `rgb(${word.col.map((v) => Math.round(Math.min(1, v / 4) * 255)).join()})`
      g.fillText(word.text, word.x, word.base)
    }
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, true)
    gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, true)
    const mark = gpu.picture(canvas)
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false)
    gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false)
    return mark
  }

  /** Paints a part of the stage and lets it dry. Null while there is no paper yet. */
  function paint(area: Area, art: Art, fine = scale): Painted | null {
    if (paper === null) return null
    const w = Math.max(2, Math.round(area.w * fine)), h = Math.max(2, Math.round(area.h * fine)), hw = Math.ceil(w * HALF), hh = Math.ceil(h * HALF)
    const { core, crossed, time, front, wet, near, far, spare, w: bw, h: bh } = benchFor(w, h), view = [area.x, area.y, area.w, area.h]
    blend('none')
    for (const t of [core, crossed, wet, near, far, spare]) clear(t, CLEAR)
    clear(time, [1, 1, 1, 1])
    const { rocks, words } = art
    if (rocks !== undefined) {
      clear(front, CLEAR)
      const corners: number[] = []
      for (const { line, foot, rock } of rocks.shapes) for (const [i, a] of line.entries()) {
        const b = line[i + 1]
        if (b !== undefined) corners.push(a[0], a[1], rock, b[0], b[1], rock, a[0], foot, rock, b[0], b[1], rock, b[0], foot, rock, a[0], foot, rock)
      }
      const array = gl.createVertexArray(), buffer = gl.createBuffer()
      gl.bindVertexArray(array)
      gl.bindBuffer(gl.ARRAY_BUFFER, buffer)
      gl.bufferData(gl.ARRAY_BUFFER, new Float32Array(corners), gl.STATIC_DRAW)
      gl.enableVertexAttribArray(0)
      gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 0, 0)
      gpu.into(front, [0, 0, w, h])
      use(frontP, { uView: view })
      gl.drawArrays(gl.TRIANGLES, 0, corners.length / 3)
      gl.deleteVertexArray(array)
      gl.deleteBuffer(buffer)
    }
    if (words !== undefined && words.length > 0) {
      const mark = markOf(words, area, w, h), k = hw / area.w, first = words[0]
      fill(blurP, wet, hw, hh, { uT: mark, uD: [0, 0], uFit: [1, 1] })
      blur(wet, near, hw, hh, [k])
      fill(slopeP, far, hw, hh, { uT: near.texture, uE: [1.6 * k / near.w, 1.6 * k / near.h], uFit: [hw / near.w, hh / near.h] })
      blur(far, near, hw, hh, [1.3 * k, 1.9 * k])
      blend('none')
      clear(wet, CLEAR)
      blend('add')
      const values = { uMark: mark, uSlope: near.texture, uPaper: paper.texture, uNoise: noise, uView: view, uStage: stage, uFit: [hw / near.w, hh / near.h], uPx: [1 / (fine * area.w), 1 / (fine * area.h)], uDry: first?.dry ?? 0.3, uRough: (first?.size ?? 30) / 50 }
      fill(wordP, core, w, h, { ...values, uPart: 0 })
      fill(wordP, wet, hw, hh, { ...values, uPart: 1 })
      blend('min')
      fill(wordP, time, w, h, { ...values, uPart: 2 })
      gl.deleteTexture(mark)
    }
    const meshes = [art.add, art.crossed].map((s) => s === undefined || s.empty ? null : mesh(s))
    const values = { uNoise: noise, uPaper: paper.texture, uFront: front.texture, uStage: stage, uView: view, uRocks: rocks === undefined ? 0 : 2, uMist: rocks?.mist ?? [0, 1], uPx: 1 / fine, uOn: 1, uRun: [0, 0], uTint: [0, 0, 0] }
    for (const [i, one] of meshes.entries()) {
      if (one === null) continue
      for (const [target, mode, how] of [[i === 0 ? core : crossed, 0, i === 0 ? 'add' : 'max'], [wet, 1, 'add'], [time, 2, 'min']] as const) {
        const small = target === wet
        gpu.into(target, small ? [0, 0, hw, hh] : [0, 0, w, h])
        blend(how)
        use(stroke, { ...values, uPar: one.parameters, uMode: mode, ...(small ? { uPx: 1 / (fine * HALF), uRocks: rocks === undefined ? 0 : 1 } : {}) })
        one.draw()
      }
      one.free()
    }
    blend('none')
    const k = hw / area.w
    blur(wet, near, hw, hh, [1.6 * k])
    blur(near, far, hw, hh, [2.8 * k, 5.2 * k])
    const { texture, frame } = gpu.target(w, h, false)
    fill(dryP, { texture, frame, w, h }, w, h, {
      uCore: core.texture, uCrossed: crossed.texture, uNear: near.texture, uFar: far.texture, uTime: time.texture, uPaper: paper.texture, uNoise: noise,
      uView: view, uStage: stage, uFit: [w / bw, h / bh], uHalf: [hw / near.w, hh / near.h], uDot: [fine / bw, fine / bh],
    })
    return { texture, frame, area }
  }

  return {
    gl, gpu, noise, nothing, program, show: showP, use, blend, mesh, stroke, makePaper, paint,
    /** Whether the browser has built every program. Asking earlier would hold the page. */
    ready: () => later === null || programs.every((p) => gl.getProgramParameter(p.it, later.COMPLETION_STATUS_KHR) === true),
    /** Lays a dry picture over the sheet for good. */
    stain({ texture, area }: Painted) {
      if (sheet === null) return
      gpu.into(sheet)
      blend('glaze')
      use(showP, { uT: texture, uView: [0, 0, ...stage], uBox: [area.x, area.y, area.w, area.h], uNow: 1, uOn: 1 })
      gpu.quad()
    },
    drop(painted: Painted) { gl.deleteTexture(painted.texture); gl.deleteFramebuffer(painted.frame) },
    get paper() { return paper },
    get sheet() { return sheet },
  }
}

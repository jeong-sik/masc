/** The few things this look needs from WebGL2: programs, textures to draw into, and pictures from a canvas. */

import { NoGpu } from '../look'

export interface Program {
  readonly it: WebGLProgram
  readonly at: (uniform: string) => WebGLUniformLocation | null
}

export interface Target {
  readonly texture: WebGLTexture
  readonly frame: WebGLFramebuffer
  readonly w: number
  readonly h: number
}

export interface Gpu {
  readonly gl: WebGL2RenderingContext
  readonly program: (vertex: string, fragment: string) => Program
  readonly target: (w: number, h: number, bright: boolean) => Target
  readonly drop: (target: Target | null) => void
  readonly picture: (canvas: OffscreenCanvas) => WebGLTexture
  /** Draws into a target, or on the screen, or into a part of a target (in its own pixels). */
  readonly into: (target: Target | null, part?: readonly [x: number, y: number, w: number, h: number]) => void
  readonly bind: (program: Program, uniform: string, unit: number, texture: WebGLTexture) => void
  readonly quad: () => void
  /** A buffer of vec4s, `per` to a vertex or (with `instanced`) to an instance, at locations 1, 2, 3 … */
  readonly strip: (per: number, instanced: boolean) => { readonly array: WebGLVertexArrayObject; readonly fill: (data: Float32Array) => void }
}

export function gpuOn(gl: WebGL2RenderingContext): Gpu {
  // Light brighter than white is what makes the glass glow. Without this the picture is flatter, not wrong.
  const deep = gl.getExtension('EXT_color_buffer_float') ?? gl.getExtension('EXT_color_buffer_half_float')
  const nothing = gl.createVertexArray()

  const shader = (kind: GLenum, source: string): WebGLShader => {
    const made = gl.createShader(kind)
    if (made === null) throw new NoGpu('shader')
    gl.shaderSource(made, source)
    gl.compileShader(made)
    return made
  }
  const smooth = (wrap: GLenum) => {
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, wrap)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, wrap)
  }

  return {
    gl,
    program(vertex, fragment) {
      const it = gl.createProgram(), parts = [shader(gl.VERTEX_SHADER, vertex), shader(gl.FRAGMENT_SHADER, fragment)]
      for (const part of parts) gl.attachShader(it, part)
      gl.linkProgram(it)
      const places = new Map<string, WebGLUniformLocation | null>()
      let checked = false
      return {
        it,
        at(uniform) {
          // Asked at first use, so that the browser can build all programs beside each other.
          if (!checked) {
            checked = true
            if (!gl.getProgramParameter(it, gl.LINK_STATUS) && !gl.isContextLost()) {
              throw new Error(gl.getProgramInfoLog(it) || parts.map((part) => gl.getShaderInfoLog(part)).join('\n'))
            }
          }
          let place = places.get(uniform)
          if (place === undefined) places.set(uniform, place = gl.getUniformLocation(it, uniform))
          return place
        },
      }
    },
    target(w, h, bright) {
      const texture = gl.createTexture(), frame = gl.createFramebuffer()
      gl.bindTexture(gl.TEXTURE_2D, texture)
      if (bright && deep !== null) gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA16F, w, h)
      else gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA8, w, h)
      smooth(gl.CLAMP_TO_EDGE)
      gl.bindFramebuffer(gl.FRAMEBUFFER, frame)
      gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0)
      return { texture, frame, w, h }
    },
    drop(target) {
      if (target === null) return
      gl.deleteTexture(target.texture)
      gl.deleteFramebuffer(target.frame)
    },
    picture(canvas) {
      const texture = gl.createTexture()
      gl.bindTexture(gl.TEXTURE_2D, texture)
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, canvas)
      smooth(gl.CLAMP_TO_EDGE)
      return texture
    },
    into(target, part) {
      gl.bindFramebuffer(gl.FRAMEBUFFER, target?.frame ?? null)
      if (part !== undefined) gl.viewport(...part)
      else gl.viewport(0, 0, target?.w ?? gl.drawingBufferWidth, target?.h ?? gl.drawingBufferHeight)
    },
    bind(program, uniform, unit, texture) {
      gl.activeTexture(gl.TEXTURE0 + unit)
      gl.bindTexture(gl.TEXTURE_2D, texture)
      gl.uniform1i(program.at(uniform), unit)
    },
    quad() {
      gl.bindVertexArray(nothing)
      gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4)
    },
    strip(per, instanced) {
      const array = gl.createVertexArray(), buffer = gl.createBuffer()
      gl.bindVertexArray(array)
      gl.bindBuffer(gl.ARRAY_BUFFER, buffer)
      for (let i = 0; i < per; i++) {
        gl.enableVertexAttribArray(i + 1)
        gl.vertexAttribPointer(i + 1, 4, gl.FLOAT, false, per * 16, i * 16)
        gl.vertexAttribDivisor(i + 1, instanced ? 1 : 0)
      }
      return {
        array,
        fill(data) {
          gl.bindBuffer(gl.ARRAY_BUFFER, buffer)
          gl.bufferData(gl.ARRAY_BUFFER, data, gl.DYNAMIC_DRAW)
        },
      }
    },
  }
}

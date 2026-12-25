/** What several shaders share. Pictures and baked textures have their first row at the top; so has `uv` in them. */

export const NOISE = `
float hash(vec2 p){ vec3 q = fract(vec3(p.xyx) * .1031); q += dot(q, q.yzx + 33.33); return fract((q.x + q.y) * q.z); }
float noise(vec2 p){ vec2 i = floor(p), f = fract(p); f = f*f*f*(f*(f*6.-15.)+10.); return mix(mix(hash(i), hash(i+vec2(1,0)), f.x), mix(hash(i+vec2(0,1)), hash(i+vec2(1,1)), f.x), f.y); }
float fbm(vec2 p){ float s = 0., a = .5; for (int i = 0; i < 4; i++) { s += a*noise(p); p = mat2(1.6,1.2,-1.2,1.6)*p + 7.3; a *= .5; } return s; }
vec3 lin(vec3 c){ return pow(max(c, 0.), vec3(2.2)); }
`
/** Covers whatever is drawn into. */
export const FULL = `#version 300 es
out vec2 uv; void main(){ vec2 c = vec2(gl_VertexID & 1, gl_VertexID >> 1); uv = c; gl_Position = vec4(c * 2. - 1., 0, 1); }`

const ON_PAGE = `vec4 onPage(vec2 p){ return vec4(p / uPage * 2. - 1., 0, 1) * vec4(1, -1, 1, 1); }`

/** One rectangle of the page, showing a part of a texture. */
export const RECT = `#version 300 es
out vec2 uv; out vec2 pos; uniform vec4 uRect, uPart; uniform vec2 uPage; ${ON_PAGE}
void main(){ vec2 c = vec2(gl_VertexID & 1, gl_VertexID >> 1); uv = uPart.xy + c * uPart.zw; pos = uRect.xy + c * uRect.zw; gl_Position = onPage(pos); }`

/** Many small rectangles: a middle, half a width and half a height; then four numbers of their own. */
export const SPOTS = `#version 300 es
layout(location=1) in vec4 aBox; layout(location=2) in vec4 aOwn; out vec2 q; out vec2 pos; flat out vec4 own; uniform vec2 uPage; ${ON_PAGE}
void main(){ q = vec2(gl_VertexID & 1, gl_VertexID >> 1) * 2. - 1.; pos = aBox.xy + q * aBox.zw; own = aOwn; gl_Position = onPage(pos); }`

/**
 * The course of a beam, as `beamAt` in beams.ts has it.
 * aY: height of its middle and half its thickness at the glass, then at the Keeper. aX: start, bend, level, end.
 */
export const COURSE = `
layout(location=1) in vec4 aY; layout(location=2) in vec4 aX; layout(location=3) in vec4 aColor; layout(location=4) in vec4 aOwn;
uniform vec2 uPage; ${ON_PAGE}
vec3 course(float x){
  float w = max(aX.z - aX.y, 1.), t = clamp((x - aX.y) / w, 0., 1.), q = t * (1. - t), slope = 30. * q * q * (aY.z - aY.x) / w;
  float y = aY.x + (aY.z - aY.x) * t*t*t*(t*(t*6.-15.)+10.);
  return vec3(x, y, mix(aY.y, aY.w, smoothstep(0., 1., t)) * mix(1., sqrt(1. + slope*slope), .75)); }`

export const fragment = (body: string): string => `#version 300 es
precision highp float; in vec2 uv; out vec4 o;
${NOISE}${body}`

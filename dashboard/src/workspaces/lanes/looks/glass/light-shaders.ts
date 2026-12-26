/** Light on those materials, and the last step from light to a picture. */

import { COURSE, fragment, NOISE } from './shader-parts'

/** The wall in the dark. `uv` runs upwards here: this is the first thing drawn into the page. */
export const NIGHT = fragment(`
uniform sampler2D uWall; uniform vec2 uPage;
void main(){ vec4 wl = texture(uWall, vec2(uv.x, 1. - uv.y)); vec3 n = normalize(vec3(-(wl.xy - .5) * 2.2, .7));
  float up = .5 + .5 * dot(n, normalize(vec3(-.5, -.8, .5)));
  vec3 c = vec3(.0125, .0072, .0165) * (.35 + 1.5 * up * wl.z);
  c *= 1. - .45 * smoothstep(.55, 1.05, length((uv - .5) * vec2(1.1, 1.25)));
  o = vec4(c, 1.); }`)

/** The glow of a candle on the stone beside it. own.x: how strong. */
export const GLOW = `#version 300 es
precision highp float; in vec2 q; in vec2 pos; flat in vec4 own; out vec4 o; uniform sampler2D uWall; uniform vec2 uPage;
void main(){ vec4 wl = texture(uWall, pos / uPage); vec3 n = normalize(vec3(-(wl.xy - .5) * 2.2, .7)); float r = length(q) * 2.;
  vec3 l = normalize(vec3(-q * 160., 60.));
  o = vec4(vec3(1., .42, .13) * own.x * max(exp(-r * r * 1.3) - .0055, 0.) * (.25 + 1.1 * max(dot(n, l), 0.) * wl.z), 0.); }`

const SEGMENTS = 80
export const BEAM_VERTICES = (SEGMENTS + 1) * 2

export const BEAM_COURSE = `#version 300 es
${COURSE} out vec2 q; out vec3 col; out vec2 pos; flat out vec4 w; flat out float soft; flat out float dusk; out float hh;
void main(){ float u = float(gl_VertexID >> 1) / ${SEGMENTS}., v = float(gl_VertexID & 1) * 2. - 1.; vec3 a = course(mix(aX.x, aX.w, u)); hh = a.z; q = vec2(u, v * (a.z + 15.)); pos = vec2(a.x, a.y + q.y); col = aColor.rgb; w = vec4(aColor.a, aOwn.x, aX.w - aX.x, aOwn.y); soft = aOwn.z; dusk = aOwn.w; gl_Position = onPage(pos); }`

/** w: how lit, a seed, the length, and its state: 0 whole, 1 mist, 2 broken, 3 being laid. */
export const BEAM = `#version 300 es
precision highp float; in vec2 q; in vec3 col; in vec2 pos; flat in vec4 w; flat in float soft; flat in float dusk; in float hh; out vec4 o; uniform sampler2D uWall; uniform vec2 uPage;
${NOISE}
void main(){
  float d = abs(q.y), core = smoothstep(hh + 1.6, max(hh - 2.6, 0.), d), halo = exp(-max(d - hh, 0.) * .27) * smoothstep(hh + 15., hh + 3., d);
  vec4 wl = texture(uWall, pos / uPage); vec3 n = normalize(vec3(-(wl.xy - .5) * 2.4, .5));
  float rake = pow(max(dot(n, normalize(vec3(-.86, -.3, .42))), 0.), 1.5) * 2.1, stone = wl.z * (.16 + rake);
  float ray = .62 + .7 * noise(vec2(q.y * .42 + w.y * 40., q.x * 5. + w.y * 9.)), smoke = .4 + 1.15 * fbm(pos * vec2(.006, .012) + 2.);
  float x = q.x * w.z, along = 1.05 + 1.05 * exp(-x / 90.) + .75 * exp(-(w.z - x) / 60.);
  float mid = 1. - .45 * smoothstep(0., 1., d / max(hh, 1.)); float a = (core * mid * (.5 * smoke * ray + .78 * stone) + halo * .13 * smoke) * along * w.x;
  if (w.w > 2.5) a *= smoothstep(.3, .36, abs(fract(x / 26.) - .5)) * 1.7;
  // Nobody knows what went here: light in drifting patches.
  else if (w.w > .5 && w.w < 1.5) a *= .25 + 1.3 * smoothstep(.3, .68, noise(vec2(x / 17., w.y * 90.)));
  vec3 rim = vec3(0);
  if (w.w > 1.5 && w.w < 2.5) {
    // It broke off before it arrived, and what is behind the break is nearly dark. The edges still glow.
    float end = w.z - x, at = w.z > 200. ? 176. : w.z * .45, jag = (noise(vec2(q.y * .5, w.y * 50.)) - .5) * 16., off = end - at + jag;
    a *= mix(.16, 1., smoothstep(0., 3., off)) * smoothstep(3., 9., abs(off + 4.));
    rim = vec3(1., .16, .07) * core * (exp(-abs(off - 5.) * .32) + .5 * exp(-abs(off + 13.) * .4)) * w.x * 1.5; }
  a *= mix(1., smoothstep(0., 40., x), soft) * mix(dusk, 1., smoothstep(0., 640., w.z - x)) * smoothstep(0., 16., w.z - x);
  o = vec4(col * a + rim, 0.); }`

/** aOwn: how lit it was before, where it began, pixels a second (under 0: it goes once), size. aMore.x: how far from the middle. */
export const DUST_COURSE = `#version 300 es
${COURSE} layout(location=5) in vec4 aMore; out vec3 col; flat out float on; uniform float uTime, uMix, uDpr;
void main(){ float len = max(aX.w - aX.x, 1.), once = step(aOwn.z, 0.), gone = (uTime - aOwn.y) * -aOwn.z / len;
  float u = mix(fract(aOwn.y + uTime * aOwn.z / len), gone, once), there = mix(1., step(0., gone) * step(gone, 1.), once);
  vec3 a = course(mix(aX.x, aX.w, clamp(u, 0., 1.))); on = mix(aOwn.x, aColor.a, uMix) * there; gl_PointSize = aOwn.w * uDpr;
  col = aColor.rgb * smoothstep(0., .04, u) * smoothstep(1., .985, u);
  gl_Position = on < .02 ? vec4(2., 2., 2., 1.) : onPage(vec2(a.x, a.y + aMore.x * a.z * .82)); }`

/** Drawn over the finished picture, so it answers in the numbers of the screen. */
export const DUST = `#version 300 es
precision highp float; in vec3 col; flat in float on; out vec4 o; void main(){ float d = length(gl_PointCoord - .5) * 2.; float c = (exp(-d*d*34.) * 3.2 + exp(-d*d*7.) * .34) * smoothstep(1., .7, d) * on;
  o = vec4(pow(clamp((col * .9 + vec3(.32, .28, .22)) * c, 0., 1.), vec3(1. / 2.2)), 0.); }`

/** A baked thing in its place. uLit: how bright it stands now. */
export const PIECE = `#version 300 es
precision highp float; in vec2 uv; out vec4 o; uniform sampler2D uT; uniform float uLit; void main(){ vec4 c = texture(uT, uv); o = vec4(c.rgb * uLit, c.a); }`

/** A pane with its words, which are etched through the colour down to clear glass. uWords: red the shade around them, green the letters. */
export const PANE = `#version 300 es
precision highp float; in vec2 uv; out vec4 o; uniform sampler2D uT, uWords; uniform float uLit, uQuarry; uniform vec4 uPart;
void main(){ vec4 g = texture(uT, uv); vec3 w = texture(uWords, uv).rgb; vec3 c = g.rgb; float m = max(c.r, max(c.g, c.b));
  vec3 clear = mix(vec3(1., .93, .8), pow(c / max(m, 1e-3), vec3(.5)), .2) * (.98 + .12 * clamp(m, 0., 1.));
  float near = max(smoothstep(.01, .2, w.r), w.g), bright = dot(c, vec3(.2126, .7152, .0722));
  // Under words no glass is brighter than this, whatever its colour: that keeps every name readable.
  c *= mix(1., min(.72, .068 / max(bright, 1e-3)), near); c = mix(c, clear, smoothstep(.08, .92, w.g)); o = vec4(c * uLit, g.a);
  // A quarry is a diamond: only that is lit, not the corners around it.
  vec2 q = abs((uv - uPart.xy) / uPart.zw - .5); if (uQuarry > 0.) o *= 1. - smoothstep(.42, .5, q.x + q.y); }`

/** A small candle for each Keeper. own: whether it burns, how lit it is, a seed. */
export const FLAMES = `#version 300 es
precision highp float; in vec2 q; in vec2 pos; flat in vec4 own; out vec4 o;
void main(){
  vec2 p = q * vec2(6.4, 9.6); float on = own.x, lean = (own.z - .5) * 1.6;
  float body = smoothstep(2.5, 1.7, abs(p.x)) * smoothstep(2.4, 3.2, p.y + p.x * p.x * .16) * smoothstep(8.6, 7.8, p.y);
  vec3 wax = mix(vec3(.075, .046, .072), vec3(.55, .25, .085) * (1.25 - smoothstep(2., 8., p.y) * .95), on) * (.72 + .28 * smoothstep(2., -2., p.x));
  vec2 f = vec2(p.x - lean * smoothstep(2., -7., p.y), p.y + 2.); float w = 2.35 * sqrt(max(0., 1. - pow(abs(f.y - .9) / (f.y < .9 ? 6.4 : 3.1), 1.35))) * smoothstep(-6.2, 1.2, f.y);
  float fl = smoothstep(.5, -.5, abs(f.x) - w) * step(.05, w) * on; float heart = smoothstep(1., .1, length((f - vec2(0., 1.2)) / vec2(1.7, 3.4)));
  vec3 fire = mix(vec3(1.5, .5, .075), vec3(1.9, 1.35, .55), heart);
  float halo = exp(-dot(f, f) * .055) * on * .2;
  o = vec4((mix(wax * body, fire, fl) + vec3(1., .42, .12) * halo) * own.y, max(body, fl)); }`

export const DOWN = fragment(`uniform sampler2D uT; uniform vec2 uStep; uniform float uCut; void main(){ vec3 c = vec3(0); for (int x = 0; x < 2; x++) for (int y = 0; y < 2; y++) c += texture(uT, uv + (vec2(x, y) - .5) * uStep * 2.).rgb * .25; float m = max(c.r, max(c.g, c.b)); o = vec4(c * smoothstep(uCut, uCut + .7, m), 1.); }`)
export const BLUR = fragment(`uniform sampler2D uT; uniform vec2 uStep; void main(){ vec3 c = vec3(0); float t = 0.; for (int i = -9; i <= 9; i++) { float w = exp(-float(i*i) / 28.); c += texture(uT, uv + uStep * float(i) * 1.5).rgb * w; t += w; } o = vec4(c / t, 1.); }`)

/** From light to the numbers of a screen, with a grain that hides the steps between dark tones. */
export const DEVELOP = fragment(`uniform sampler2D uT, uNear, uFar; uniform vec2 uPage;
void main(){ vec3 c = texture(uT, uv).rgb + texture(uNear, uv).rgb * .3 + texture(uFar, uv).rgb * .13;
  float m = max(c.r, max(c.g, c.b)); vec3 t = c / max(m, 1e-4); float k = m < .7 ? m : .7 + .3 * (1. - exp(-(m - .7) / .3)); c = mix(t, vec3(1.), clamp((m - 1.) * .16, 0., .45)) * k;
  c = pow(c, vec3(1. / 2.2)); c += (hash(floor(uv * uPage * 1.5)) - .5) * .014; o = vec4(c, 1.); }`)

/** The picture before, the picture now, and the candle a hand carries over stone and glass. */
export const SHOW = `#version 300 es
precision highp float; in vec2 uv; out vec4 o; uniform sampler2D uBefore, uNow, uWall; uniform float uMix; uniform vec2 uPage; uniform vec4 uHand, uWindow; uniform float uShoulder;
// The upper part of the window is an arch, so its edge moves in by this much.
float arch(float y){ float up = max(uShoulder - y, 0.), r = (uShoulder * uShoulder + uWindow.z * uWindow.z * .25) / uWindow.z; return r - sqrt(max(r * r - up * up, 0.)); }
void main(){ vec3 c = texture(uNow, uv).rgb; if (uMix < 1.) c = mix(texture(uBefore, uv).rgb, c, uMix);
  if (uHand.w > 0.) { vec2 p = vec2(uv.x, 1. - uv.y) * uPage, d = uHand.xy - p; float r = length(d) / uHand.z;
    if (r < 1.) { vec2 w = p - uWindow.xy; float edge = w.y < 0. || w.y > uWindow.w ? uWindow.z : arch(w.y); bool glass = w.x > edge && w.x < uWindow.z - edge; c = pow(c, vec3(2.2));
      float fall = uHand.w * max(exp(-r * r * 5.) - .0067, 0.);
      if (glass) c *= 1. + 1.1 * fall;
      else { vec4 wl = texture(uWall, p / uPage); vec3 n = normalize(vec3(-(wl.xy - .5) * 2.2, .7)); c += vec3(1., .42, .13) * .14 * fall * (.25 + 1.1 * max(dot(n, normalize(vec3(d, 60.))), 0.) * wl.z); }
      c = pow(min(c, 1.), vec3(1. / 2.2)); } }
  o = vec4(c, 1.); }`

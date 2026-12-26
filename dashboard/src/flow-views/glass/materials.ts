/** Stone, glass, wax and vellum. Each is baked once, when its shape changes. */

import { fragment, NOISE } from './shader-parts'

/** Slopes of the stone in red and green, how much light it gives back in blue. */
export const WALL = fragment(`
uniform vec2 uSize;
float H(vec2 p){
  float row = floor(p.y / 126.), w = 262.;
  float x = p.x + hash(vec2(row, 3.)) * w;
  vec2 b = vec2(mod(x, w), mod(p.y, 126.)), e = min(b, vec2(w, 126.) - b);
  float j = smoothstep(.5, 6., min(e.x, e.y) + (noise(p * .07) - .5) * 6.);
  float h = j * 1.1 + hash(vec2(row, floor(x / w))) * .25;
  h += fbm(p * .013) * 1.3 + fbm(p * .07 + 3.) * .55 + noise(p * .42) * .1;
  h += (noise(vec2(dot(p, vec2(.8, .6)) * .03, dot(p, vec2(-.6, .8)) * .3)) - .5) * .22;
  h -= smoothstep(.7, .86, noise(p * .13 + 9.)) * .35;
  return h; }
void main(){ vec2 p = uv * uSize; float h = H(p);
  vec2 g = vec2(H(p + vec2(1., 0)) - h, H(p + vec2(0, 1.)) - h);
  o = vec4(clamp(g * 1.6 + .5, 0., 1.), .45 + .5 * fbm(p * .02 + 40.), clamp(h * .3, 0., 1.)); }`)

/** Softens a shape three times at once: as red, green and blue. */
export const SOFTEN = fragment(`
uniform sampler2D uT; uniform vec2 uStep; uniform vec3 uSigma; uniform bool uFirst;
void main(){ vec3 sum = vec3(0), all = vec3(0);
  for (int i = -40; i <= 40; i++) { vec3 w = exp(-float(i*i) / (2. * uSigma * uSigma)); vec4 t = texture(uT, uv + uStep * float(i)); sum += (uFirst ? vec3(t.a) : t.rgb) * w; all += w; }
  o = vec4(sum / all, 1.); }`)

/** uA the colour of each piece, uB the lead (sharp, then soft), uC how each piece was cut. */
export const GLASS = fragment(`
uniform sampler2D uA, uB, uC; uniform vec2 uSize;
float H(vec2 p, vec3 s){
  float a = s.r * 3.1416; vec2 d = vec2(cos(a), sin(a)), q = vec2(dot(p, d), dot(p, vec2(-d.y, d.x)));
  return fbm(q * vec2(.011, .05) + s.b * 37.) * 1.6 + (noise(q * vec2(.018, .5) + s.b * 91.) - .5) * .13 + fbm(p * .1 + s.b * 13.) * .3; }
void main(){
  vec2 p = uv * uSize, px = 1. / uSize;
  vec4 a4 = texture(uA, uv); vec3 alb = lin(a4.rgb), k = texture(uB, uv).rgb, s = texture(uC, uv).rgb;
  float h = H(p, s); vec2 g = vec2(H(p + vec2(1.2, 0), s) - h, H(p + vec2(0, 1.2), s) - h);
  // The evening sky behind the window, seen bent through uneven glass.
  vec2 r = p + g * 340.;
  float sky = .5 + 1.05 * smoothstep(.25, .8, fbm(r * vec2(.011, .015) + 4.)) + .35 * smoothstep(.0, 1., r.x / uSize.x);
  sky *= .82 + 1.5 * clamp(g.x * -1.3 + g.y * -1.6, -.25, .5);
  float thick = clamp(.62 + s.g * .75 + (h - 1.15) * .62, .22, 2.6);
  vec3 c = pow(alb, vec3(thick)) * sky * 1.25;
  // Seeds: bubbles that the glassmaker's breath left, drawn out along the pull.
  float an = s.r * 3.1416; mat2 R = mat2(cos(an), -sin(an), sin(an), cos(an));
  for (int i = 0; i < 2; i++) { float cell = i == 0 ? 21. : 11.; vec2 q = R * p / cell, id = floor(q); float z = hash(id + float(i) * 57.); if (z > .8) { vec2 f = (fract(q) - .5 - (vec2(hash(id + 3.), hash(id + 9.)) - .5) * .5) * cell; float rad = (z - .8) * (i == 0 ? 13. : 7.) + .45; float dd = length(f * vec2(.45, 1.)) / rad; c *= 1. - .5 * smoothstep(1.25, .95, dd) * smoothstep(.45, .85, dd); c += pow(alb, vec3(.35)) * 1.1 * smoothstep(.62, .0, dd); } }
  c *= 1. - .82 * smoothstep(.04, .62, k.g);
  // Lead: a rounded, dull metal that picks up the colour beside it.
  vec2 lg = vec2(texture(uB, uv + vec2(1, 0) * px).g - texture(uB, uv - vec2(1, 0) * px).g, texture(uB, uv + vec2(0, 1) * px).g - texture(uB, uv - vec2(0, 1) * px).g);
  lg += (vec2(noise(p * .5), noise(p * .5 + 50.)) - .5) * .07;
  vec3 n = normalize(vec3(-lg * 2.4, .55)); vec3 near = lin(texture(uA, uv - normalize(lg + 1e-4) * 7. * px).rgb);
  vec3 lead = vec3(.006, .005, .008) + vec3(.42, .37, .33) * pow(max(dot(n, normalize(vec3(.45, -.65, .62))), 0.), 26.) + near * .5 * pow(1. - n.z, 2.4);
  c = mix(c, lead, smoothstep(.35, .65, k.r));
  float al = max(a4.a, smoothstep(.35, .65, k.r));
  o = vec4(c * al, al); }`)

/** uA the colour, uB the shape softened a little, more and much: that is how thick the wax is. */
export const WAX = fragment(`
uniform sampler2D uA, uB; uniform vec2 uSize, uOrigin;
float up(float m){ return sqrt(clamp(m * 2. - 1., 0., 1.)); }
float H(vec2 q){ vec3 b = texture(uB, q).rgb; return up(b.g) * 2.1 + up(b.b) * 4.6; }
void main(){
  vec2 p = uv * uSize + uOrigin, px = 1. / uSize; vec3 b = texture(uB, uv).rgb; float al = smoothstep(.44, .56, b.r); if (al <= 0.) { o = vec4(0); return; }
  float h = H(uv); vec2 g = vec2(H(uv + vec2(1, 0) * px) - H(uv - vec2(1, 0) * px), H(uv + vec2(0, 1) * px) - H(uv - vec2(0, 1) * px)) * .5;
  g += (vec2(noise(p * .22), noise(p * .22 + 31.)) - .5) * .16;
  vec3 n = normalize(vec3(-g, 1.05)), base = lin(texture(uA, uv).rgb);
  vec3 L = normalize(vec3(-.45, -.75, .6)); float wrap = clamp((dot(n, L) + .55) / 1.55, 0., 1.), thin = 1. - smoothstep(0., 5.2, h);
  vec3 c = base * (.1 + 1.12 * wrap * wrap) + pow(base, vec3(.62)) * vec3(1., .62, .42) * thin * .34;
  vec3 hv = normalize(L + vec3(0, 0, 1)); float sp = max(dot(n, hv), 0.);
  c += vec3(1., .92, .8) * (pow(sp, 130.) * 2.4 + pow(sp, 20.) * .2);
  c += base * pow(1. - n.z, 3.) * .6;
  o = vec4(c * al, al); }`)

/** A torn sheet with its shadow. uRect is larger than the sheet by `VELLUM_PAD` on every side. */
export const VELLUM = `#version 300 es
precision highp float; in vec2 pos; out vec4 o; uniform vec4 uRect; uniform float uSeed, uLit;
${NOISE}
float fibre(vec2 p){ return fbm(p * vec2(.03, .05)) * 2.1 + noise(p * vec2(.05, .6)) * .04 + fbm(p * .16) * .34; }
void main(){
  vec2 p = pos - uRect.xy, half_ = uRect.zw * .5 - 12., c = p - uRect.zw * .5, s = p + uSeed * 311.;
  c += (vec2(fbm(s * .045), fbm(s * .045 + 70.)) - .47) * 7. + (vec2(noise(s * .5), noise(s * .5 + 9.)) - .5) * 1.1;
  vec2 q = abs(c) - half_ + 5.; float d = length(max(q, 0.)) + min(max(q.x, q.y), 0.) - 5.;
  float al = smoothstep(.7, -.7, d), h = fibre(s);
  vec2 g = vec2(fibre(s + vec2(1.3, 0)) - h, fibre(s + vec2(0, 1.3)) - h);
  // It was folded twice.
  float third = uRect.z / 3.; float f = min(abs(p.x - third), abs(p.x - 2. * third)); float side = p.x < uRect.z * .5 ? p.x - third : p.x - 2. * third;
  g.x += .16 * exp(-f * .6) * sign(side);
  float light = .8 + dot(g, vec2(-1.6, -2.2)) * .8;
  vec3 sheet = mix(vec3(.63, .43, .205), vec3(.80, .60, .335), smoothstep(.2, .75, fbm(s * .013)));
  sheet *= mix(1., .62, smoothstep(.55, .78, fbm(s * vec2(.012, .03) + 13.)) * .55);
  sheet *= mix(vec3(1.), vec3(.44, .27, .15), exp(min(d, 0.) * .3) * .85);
  sheet += vec3(.5, .38, .2) * smoothstep(-3., -.6, d) * step(d, 0.) * max(0., dot(normalize(c + 1e-3), vec2(-.4, -.9))) * .5;
  float shadow = .75 * exp(-max(length(max(abs(c - vec2(0, 4.)) - half_ + 5., 0.)) - 5., 0.) * .3);
  o = vec4(sheet * light * al * uLit, max(al, shadow)); }`
export const VELLUM_PAD = 12

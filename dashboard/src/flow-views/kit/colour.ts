/** Colours by how light, how strong and which hue they are. */

export type Oklch = readonly [l: number, c: number, h: number]
export type Rgb = readonly [r: number, g: number, b: number]

export const oklch = ([l, c, h]: Oklch, alpha = 1): string => `oklch(${l} ${c} ${h} / ${alpha})`

/** Linear light, for shaders. */
export function linear([l, c, h]: Oklch): Rgb {
  const a = c * Math.cos(h * Math.PI / 180), b = c * Math.sin(h * Math.PI / 180)
  const L = (l + 0.3963377774 * a + 0.2158037573 * b) ** 3
  const M = (l - 0.1055613458 * a - 0.0638541728 * b) ** 3
  const S = (l - 0.0894841775 * a - 1.291485548 * b) ** 3
  return [
    Math.max(0, 4.0767416621 * L - 3.3077115913 * M + 0.2309699292 * S),
    Math.max(0, -1.2684380046 * L + 2.6097574011 * M - 0.3413193965 * S),
    Math.max(0, -0.0041960863 * L - 0.7034186147 * M + 1.707614701 * S),
  ]
}

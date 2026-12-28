/** WCAG 2 relative luminance of opaque sRGB components in [0,1].
 *  https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html */
export type Rgb = readonly [number, number, number]

function relativeLuminance(srgb: Rgb): number {
  const decode = (c: number): number => (c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4)
  return 0.2126 * decode(srgb[0]) + 0.7152 * decode(srgb[1]) + 0.0722 * decode(srgb[2])
}

export function contrastRatio(a: Rgb, b: Rgb): number {
  const la = relativeLuminance(a)
  const lb = relativeLuminance(b)
  return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05)
}

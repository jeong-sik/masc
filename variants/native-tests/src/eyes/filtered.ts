// Not every toolkit for apps knows all that a filter makes of a drawing, or draws
// what is seen through a mask, comes again as a pattern or stands at the end of
// a line. So a drawing with one of those is also told as points.
// Runs inside the laid-out page, so it holds everything it uses.
import type { LayoutBox } from './layout.ts'

/** What a drawing with one of those looks like. Nothing for any other, for one that the browser takes for no drawing where it stands alone, and for one with words, whose fonts are only in the page. */
export async function filteredOf({ drawing = '' }: LayoutBox): Promise<Pick<LayoutBox, 'still'>> {
  // The sharpest phones have three points for a px.
  const SHARP = 3, points = (side: string) => Math.ceil(Number(new RegExp(`^<svg[^>]*\\s${side}="([\\d.]+)"`).exec(drawing)?.[1] ?? 0) * SHARP), width = points('width'), height = points('height')
  if (!width || !height || !/\sfilter="|<(?:mask|pattern|marker)\b/.test(drawing) || drawing.includes('<text')) return {}
  const file = new Image(), sheet = Object.assign(document.createElement('canvas'), { width, height })
  file.src = `data:image/svg+xml,${encodeURIComponent(drawing)}`
  if (!await file.decode().then(() => true, () => false)) return {}
  sheet.getContext('2d')!.drawImage(file, 0, 0, sheet.width, sheet.height)
  return { still: sheet.toDataURL() }
}

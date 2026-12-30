// No toolkit for apps knows all that a filter makes of a drawing, and one that
// has its colours from there would be black. So it is also told as points.
// Runs inside the laid-out page, so it holds everything it uses.
import type { LayoutBox } from './layout.ts'

/** What a drawing with a filter looks like. Nothing for any other, for one that the browser takes for no drawing where it stands alone, and for one with words, whose fonts are only in the page. */
export async function filteredOf({ drawing = '', at }: LayoutBox): Promise<Pick<LayoutBox, 'still'>> {
  if (!at?.w || !at.h || !/\sfilter="/.test(drawing) || drawing.includes('<text')) return {}
  // The sharpest phones have three points for a px.
  const SHARP = 3, file = new Image(), sheet = Object.assign(document.createElement('canvas'), { width: Math.ceil(at.w * SHARP), height: Math.ceil(at.h * SHARP) })
  file.src = `data:image/svg+xml,${encodeURIComponent(drawing)}`
  if (!await file.decode().then(() => true, () => false)) return {}
  sheet.getContext('2d')!.drawImage(file, 0, 0, sheet.width, sheet.height)
  return { still: sheet.toDataURL() }
}

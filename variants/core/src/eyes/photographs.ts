// The colours that a page paints itself. A photograph is given to it, so what
// that shows counts for no colour of the page. The page is drawn once more
// without its photographs, and what comes out otherwise was theirs. Whatever
// lies on a photograph is still the page's own.
import type { Page } from './browser.ts'
import { type Tally, tally } from './palette.ts'
import type { Pixels } from './png.ts'

/** A picture of pixels that a page carries. One of lines is drawn in colours that somebody chose. */
export const PHOTOGRAPH = /data:image\/(?!svg)/

function hidePhotographs(address: string): void {
  const photograph = new RegExp(address), NAME = 'data-photograph'
  const behind = (e: Element, piece?: string) => photograph.test(getComputedStyle(e, piece).backgroundImage)
  for (const e of document.querySelectorAll('html, body, body *')) {
    const shows = photograph.test(e instanceof HTMLImageElement ? e.currentSrc : e instanceof SVGImageElement ? e.href.baseVal : '')
    const at = [...(shows ? ['whole'] : []), ...(behind(e) ? ['ground'] : []), ...(behind(e, '::before') ? ['before'] : []), ...(behind(e, '::after') ? ['after'] : [])]
    if (at.length) e.setAttribute(NAME, at.join(' '))
  }
  const style = Object.assign(document.createElement('style'), { id: NAME })
  // An image is moved out of its box, and the border of that box stays. In a drawing it has none.
  style.textContent = `*, ::before, ::after { transition: none !important }
img[${NAME}~=whole] { object-fit: none !important; object-position: -99999px !important }
image[${NAME}~=whole] { visibility: hidden !important }
[${NAME}~=ground], [${NAME}~=before]::before, [${NAME}~=after]::after { background-image: none !important }`
  document.head.append(style)
}
function showPhotographs(): void {
  document.getElementById('data-photograph')?.remove()
  for (const e of document.querySelectorAll('[data-photograph]')) e.removeAttribute('data-photograph')
}

/** The colours of the pixels that are the same in both pictures. Each covers its share of the whole picture. */
export function alike(shot: Pixels, without: Pixels): Tally {
  const { width, height, channels, data } = shot, kept = new Uint8Array(data.length)
  let end = 0
  for (let at = 0, other = 0; at < width * height * channels; at += channels, other += without.channels) {
    if (data[at] !== without.data[other] || data[at + 1] !== without.data[other + 1] || data[at + 2] !== without.data[other + 2]) continue
    for (let i = 0; i < channels; i++) kept[end++] = data[at + i]!
  }
  return { ...tally({ width: end / channels, height: 1, channels, data: kept }), total: width * height }
}

/** `again` takes the picture of the page as it is then. */
export async function ownColours(page: Page, shot: Pixels, again: () => Promise<Pixels>): Promise<Tally> {
  await page.run(hidePhotographs, PHOTOGRAPH.source)
  const without = await again()
  await page.run(showPhotographs)
  return alike(shot, without)
}

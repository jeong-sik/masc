// A trial: gives a page that is about to be printed finer pictures than the
// ones that Chromium makes by itself of repeated grounds and of gradients that fade.
import { setTimeout as pause } from 'node:timers/promises'
import type { Browser } from '../src/eyes/browser.ts'
import type { Page } from '../src/eyes/browser.ts'

export interface Ground { readonly id: string; readonly pseudo: string; readonly kind: string; readonly layer: number; readonly image: string; readonly width: number; readonly height: number; readonly tiled: boolean; readonly fades: boolean; readonly colour: string }
export interface Found { readonly grounds: Ground[]; readonly shapes: string[]; readonly skipped: string[] }

/** Runs in the page: the layers and shapes that Chromium prints as coarse pictures. */
export async function coarse(): Promise<Found> {
  const doc = document.querySelector<HTMLIFrameElement>('iframe[data-sheet]')?.contentDocument ?? document
  const split = (list: string) => { const all: string[] = []; let depth = 0, from = 0, quoted = ''; for (let i = 0; i < list.length; i++) { const c = list[i]!; if (quoted) { if (c === '\\') i++; else if (c === quoted) quoted = '' } else if (c === '"' || c === "'") quoted = c; else if (c === '(') depth++; else if (c === ')') depth--; else if (c === ',' && !depth) { all.push(list.slice(from, i).trim()); from = i + 1 } } all.push(list.slice(from).trim()); return all }
  const grounds: Ground[] = [], shapes: string[] = [], skipped: string[] = []
  let next = 0
  const name = (e: Element) => { const had = e.getAttribute('data-ground'); if (had) return had; const id = String(++next); e.setAttribute('data-ground', id); return id }
  for (const e of [...doc.querySelectorAll('*')]) {
    const svg = e.namespaceURI === 'http://www.w3.org/2000/svg'
    if (svg && e.localName !== 'svg') {
      if (!/^(path|rect|circle|ellipse|polygon|polyline|line)$/.test(e.localName) || e.closest('defs, clipPath, mask, pattern')) continue
      const style = getComputedStyle(e)
      const coarsely = (paint: string) => {
        const id = /^url\("?#([^")]+)"?\)/.exec(paint)?.[1], server = id ? doc.getElementById(id) : null
        if (!server) return false
        if (server.localName === 'pattern') return true
        const stops = (s: Element | null, deep = 0): Element[] => { if (!s || deep > 5) return []; const own = [...s.querySelectorAll('stop')]; return own.length ? own : stops(doc.getElementById((s.getAttribute('href') ?? s.getAttribute('xlink:href') ?? '').slice(1)), deep + 1) }
        return stops(server).some(s => { const c = getComputedStyle(s); return Number(c.getPropertyValue('stop-opacity')) < 1 || /rgba\(|\/\s*[\d.]+%?\s*\)/.test(c.getPropertyValue('stop-color')) })
      }
      if (!coarsely(style.fill) && !coarsely(style.stroke)) continue
      let filtered = false
      for (let up: Element | null = e; up; up = up.parentElement) if (getComputedStyle(up).filter !== 'none') filtered = true
      if (!filtered) shapes.push(name(e))
      continue
    }
    for (const pseudo of ['', '::before', '::after']) {
      const style = getComputedStyle(e, pseudo || null)
      if (style.display === 'none' || (pseudo && /^(none|normal)$/.test(style.content))) continue
      const n = (property: string) => parseFloat(style.getPropertyValue(property))
      for (const kind of ['background', 'mask']) {
        const images = split(style.getPropertyValue(`${kind}-image`))
        if (images.every(i => i === 'none')) continue
        const sizes = split(style.getPropertyValue(`${kind}-size`)), repeats = split(style.getPropertyValue(`${kind}-repeat`)), origins = split(style.getPropertyValue(`${kind}-origin`)), places = split(style.getPropertyValue(`${kind}-position`))
        const borders = [n('border-left-width') + n('border-right-width'), n('border-top-width') + n('border-bottom-width')], paddings = [n('padding-left') + n('padding-right'), n('padding-top') + n('padding-bottom')]
        const inner = [n('width'), n('height')].map((size, i) => (style.boxSizing === 'border-box' ? size - borders[i]! - paddings[i]! : size))
        for (const [layer, image] of images.entries()) {
          const gradient = /-gradient\(/.test(image), drawing = /^url\("data:image\/svg/.test(image)
          if (!gradient && !drawing) continue
          const origin = origins[layer % origins.length]!, area = inner.map((size, i) => size + (origin === 'content-box' ? 0 : paddings[i]!) + (origin === 'border-box' ? borders[i]! : 0)), whole = inner.map((size, i) => size + paddings[i]! + borders[i]!)
          if (!area.every(a => a > 0)) { skipped.push(`${e.localName}${pseudo} ${kind} ${layer}: no size (${style.width} ${style.height})`); continue }
          const written = sizes[layer % sizes.length]!, [across = 'auto', down = 'auto'] = written.split(/\s+(?![^(]*\))/)
          let natural = area
          if (drawing && /auto|cover|contain/.test(written)) { const i = new Image(); i.src = image.slice(5, -2).replace(/\\(.)/g, '$1'); await i.decode().catch(() => undefined); if (i.naturalWidth) natural = [i.naturalWidth, i.naturalHeight] }
          const length = (text: string, i: number) => (/^[\d.]+px$/.test(text) ? parseFloat(text) : /^[\d.]+%$/.test(text) ? (area[i]! * parseFloat(text)) / 100 : /^(auto|cover|contain)$/.test(text) ? natural[i]! : NaN)
          const width = length(across, 0), height = length(down, 1)
          if (!(width > 0 && height > 0)) { skipped.push(`${e.localName}${pseudo} ${kind} ${layer}: size ${written}`); continue }
          const repeat = repeats[layer % repeats.length]!, place = places[layer % places.length]!, moved = !/^(0px|0%)( (0px|0%))?$/.test(place)
          const tiled = repeat !== 'no-repeat' && (width < whole[0]! - 0.5 || height < whole[1]! - 0.5 || (moved && written !== 'auto')), fades = gradient && /rgba\(|\/\s*[\d.]+%?\s*\)/.test(image)
          if (tiled || fades) grounds.push({ id: name(e), pseudo, kind, layer, image, width, height, tiled, fades, colour: style.color })
        }
      }
    }
  }
  return { grounds, shapes, skipped }
}

/** Runs in the page: puts pictures where the layers were, and lets shapes be drawn as a layer of their own. */
export function wear(grounds: { id: string; pseudo: string; kind: string; layer: number; width: number; height: number; picture: string }[], shapes: string[], alone: string): void {
  const doc = document.querySelector<HTMLIFrameElement>('iframe[data-sheet]')?.contentDocument ?? document
  const split = (list: string) => { const all: string[] = []; let depth = 0, from = 0, quoted = ''; for (let i = 0; i < list.length; i++) { const c = list[i]!; if (quoted) { if (c === '\\') i++; else if (c === quoted) quoted = '' } else if (c === '"' || c === "'") quoted = c; else if (c === '(') depth++; else if (c === ')') depth--; else if (c === ',' && !depth) { all.push(list.slice(from, i).trim()); from = i + 1 } } all.push(list.slice(from).trim()); return all }
  const rules: string[] = []
  for (const [, all] of Map.groupBy(grounds, g => `${g.id}|${g.pseudo}|${g.kind}`)) {
    const { id, pseudo, kind } = all[0]!, e = doc.querySelector(`[data-ground="${id}"]`)!, style = getComputedStyle(e, pseudo || null)
    const images = split(style.getPropertyValue(`${kind}-image`)), given = split(style.getPropertyValue(`${kind}-size`)), sizes = images.map((_, i) => given[i % given.length]!)
    for (const g of all) { images[g.layer] = `url("${g.picture}")`; sizes[g.layer] = `${g.width}px ${g.height}px` }
    rules.push(`[data-ground="${id}"]${pseudo}{${kind}-image:${images.join(',')}!important;${kind}-size:${sizes.join(',')}!important}`)
    if (!pseudo) { const own = (e as HTMLElement).style; own.setProperty(`${kind}-image`, images.join(','), 'important'); own.setProperty(`${kind}-size`, sizes.join(','), 'important') }
  }
  const sheet = doc.createElement('style')
  sheet.textContent = rules.join('\n')
  doc.head.append(sheet)
  for (const id of shapes) (doc.querySelector(`[data-ground="${id}"]`) as SVGElement).style.setProperty('filter', alone, 'important')
}

const PRINT = 300 / 96, MOST = 16_000_000

export async function raise(browser: Browser, page: Page, alone = 'drop-shadow(0 0 0 #0000)'): Promise<{ found: Found; bytes: number; made: number }> {
  const found = await page.run(coarse), pictures = new Map<string, string>()
  if (found.grounds.length) {
    const easel = await browser.open()
    try {
      await easel.call('Emulation.setDefaultBackgroundColorOverride', { color: { r: 0, g: 0, b: 0, a: 0 } })
      for (const { image, width, height, tiled, colour } of found.grounds) {
        const key = `${image}|${width}|${height}|${colour}`
        if (pictures.has(key)) continue
        await easel.run((g: { image: string; width: number; height: number; colour: string }) => {
          document.documentElement.style.background = 'none'
          document.body.style.cssText = 'margin:0;background:none'
          const box = document.createElement('div')
          box.style.cssText = `position:absolute;left:0;top:0;width:${g.width}px;height:${g.height}px;color:${g.colour}`
          box.style.background = `${g.image} 0 0/100% 100% no-repeat`
          document.body.replaceChildren(box)
        }, { image, width, height, colour })
        const scale = Math.min(tiled ? 4 : PRINT, Math.sqrt(MOST / (width * height)))
        const { data } = await easel.call('Page.captureScreenshot', { format: 'png', captureBeyondViewport: true, clip: { x: 0, y: 0, width, height, scale } })
        pictures.set(key, String(data))
      }
    } finally { await easel.close() }
  }
  await page.run(wear, found.grounds.map(({ id, pseudo, kind, layer, image, width, height, colour }) => ({ id, pseudo, kind, layer, width, height, picture: `data:image/png;base64,${pictures.get(`${image}|${width}|${height}|${colour}`)!}` })), found.shapes, alone)
  // A picture in a style is read when it is drawn.
  await page.run(async () => {
    const doc = document.querySelector<HTMLIFrameElement>('iframe[data-sheet]')?.contentDocument ?? document
    const urls = new Set([...doc.querySelectorAll('style')].flatMap(s => [...(s.textContent ?? '').matchAll(/url\("(data:image\/png[^"]+)"\)/g)].map(m => m[1]!)))
    await Promise.all([...urls].map(u => { const i = new Image(); i.src = u; return i.decode().catch(() => undefined) }))
    doc.body.getBoundingClientRect()
  })
  // No timer runs in a page whose scripts are off, so the wait is out here.
  await pause(100)
  return { found, bytes: [...pictures.values()].reduce((sum, p) => sum + (p.length * 3) / 4, 0), made: pictures.size }
}

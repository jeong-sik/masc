/**
 * Colours chosen lines of a picture Pele drew (RFC a-patch-draws-itself-as-a-flowchart D3).
 *
 * Pele draws each flowchart line as a group, `<g class="pele-edge" data-id="…">`, holding the line's path and
 * its arrowhead. The path takes its stroke from the group, and the arrowhead fills with `--_l`, so a colour set
 * on the group as both recolours the whole line. The picture is shown as an image, which page CSS does not
 * reach, so the colour goes into the SVG text itself, the way the theme colours do.
 */

const SVG_NS = 'http://www.w3.org/2000/svg'
const EDGE_CLASS = 'pele-edge'

/**
 * The SVG with each line whose `data-id` is in `colors` drawn in that colour. Lines not named keep Pele's colour.
 * Text that does not parse as an SVG document comes back as it was, as the theme step does.
 */
export function paintPeleEdges(svg: string, colors: ReadonlyMap<string, string>): string {
  if (colors.size === 0 || typeof DOMParser === 'undefined' || typeof XMLSerializer === 'undefined') return svg
  const doc = new DOMParser().parseFromString(svg, 'image/svg+xml')
  const root = doc.documentElement
  if (doc.getElementsByTagName('parsererror').length > 0 || root.localName !== 'svg' || root.namespaceURI !== SVG_NS) {
    return svg
  }
  for (const group of Array.from(doc.getElementsByTagNameNS(SVG_NS, 'g'))) {
    if (!(group.getAttribute('class') ?? '').split(/\s+/u).includes(EDGE_CLASS)) continue
    const color = colors.get(group.getAttribute('data-id') ?? '')
    if (color === undefined) continue
    const prior = (group.getAttribute('style') ?? '').trim().replace(/;+$/u, '')
    const own = `--_l:${color};stroke:${color}`
    group.setAttribute('style', prior ? `${prior};${own}` : own)
  }
  return new XMLSerializer().serializeToString(doc)
}

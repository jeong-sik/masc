// @vitest-environment happy-dom
import { describe, expect, it } from 'vitest'
import { paintPeleEdges } from './pele-edges'

const SVG = [
  '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">',
  '<g class="pele-edges" stroke="var(--_l)">',
  '<g class="pele-edge" data-id="c0"><path d="M0,0L1,1"/><path class="pele-marker" fill="var(--_l)"/></g>',
  '<g class="pele-edge" data-id="c1" style="opacity:0.5;"><path d="M1,1L2,2"/></g>',
  '<g class="pele-edge" data-id="c2"><path d="M2,2L3,3"/></g>',
  '</g>',
  '<g class="pele-node" data-id="c0"><rect/></g>',
  '</svg>',
].join('')

function groups(svg: string): ReadonlyMap<string, string | null> {
  const doc = new DOMParser().parseFromString(svg, 'image/svg+xml')
  return new Map(Array.from(doc.querySelectorAll('g.pele-edge')).map((g) => [g.getAttribute('data-id')!, g.getAttribute('style')]))
}

describe('paintPeleEdges', () => {
  it('sets the stroke and the arrowhead colour on each named line only', () => {
    const painted = paintPeleEdges(SVG, new Map([['c0', '#ff5a26'], ['c1', 'rgb(74,142,255)']]))
    expect(groups(painted)).toEqual(new Map([
      ['c0', '--_l:#ff5a26;stroke:#ff5a26'],
      ['c1', 'opacity:0.5;--_l:rgb(74,142,255);stroke:rgb(74,142,255)'],
      ['c2', null],
    ]))
    // A node that shares an id with a line is not a line.
    const doc = new DOMParser().parseFromString(painted, 'image/svg+xml')
    expect(doc.querySelector('g.pele-node')!.getAttribute('style')).toBeNull()
  })

  it('returns the text as it was when there is nothing to paint or it is not an SVG', () => {
    expect(paintPeleEdges(SVG, new Map())).toBe(SVG)
    expect(paintPeleEdges('<svg><g', new Map([['c0', '#000']]))).toBe('<svg><g')
    const html = '<html xmlns="http://www.w3.org/1999/xhtml"><g class="pele-edge" data-id="c0"/></html>'
    expect(paintPeleEdges(html, new Map([['c0', '#000']]))).toBe(html)
  })
})

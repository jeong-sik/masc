// A drawing written once more in nothing but paths, for a toolkit that reads less
// of SVG than a browser does.
import type { Hex } from '../colour.ts'
import { attributeOf, isElement, nodesOf, partOf } from '../tree.ts'
import { thousandth } from './code.ts'
import { drawnFrom, type Shape, type Shine } from './drawn.ts'
import type { Point } from './strokes.ts'

/** What one sees of a colour is said beside it. Not every reader knows eight digits. */
export const inkOf = (what: 'fill' | 'stroke' | 'stop', colour: Hex): string => `${what === 'stop' ? 'stop-color' : what}="${colour.slice(0, 7)}"${colour.length > 7 ? ` ${what}-opacity="${thousandth(parseInt(colour.slice(7), 16) / 255)}"` : ''}`
const at = ({ x, y }: Point, across: string, down: string): string => `${across}="${thousandth(x)}" ${down}="${thousandth(y)}"`
/** How the drawing lies in a room of another shape stays as it was. */
const LIES = ['width', 'height', 'viewBox', 'preserveAspectRatio']

/** The same drawing, whose lines are in the pieces that one sees of them. None where something of it would be lost. */
export function plainSvg(svg: string): string | undefined {
  const { shapes, begins, isLeftOut, lost } = drawnFrom(svg), root = [...nodesOf(partOf(svg))].find(node => isElement(node) && node.tagName === 'svg')
  if (!root || !isElement(root) || isLeftOut || lost.length) return undefined
  /** What shapes ask for by its name, each of them once. */
  const kept = new Map<string, string>(), keptAs = (written: (id: string) => string): string => { const key = written(''), id = kept.get(key) ?? `s${kept.size + 1}`; kept.set(key, id); return `url(#${id})` }
  const shineOf = (what: 'fill' | 'stroke', shine: Shine): string => {
    if (shine.is === 'colour') return inkOf(what, shine.colour)
    const [tag, lies] = shine.is === 'linear' ? ['linearGradient', `${at(shine.from, 'x1', 'y1')} ${at(shine.to, 'x2', 'y2')}`] : ['radialGradient', `${at(shine.about, 'cx', 'cy')} r="${thousandth(shine.far)}"`], stops = shine.stops.map(stop => `<stop offset="${thousandth(stop.at)}" ${inkOf('stop', stop.colour)}/>`).join('')
    return `${what}="${keptAs(id => `<${tag} id="${id}" gradientUnits="userSpaceOnUse" ${lies}>${stops}</${tag}>`)}"`
  }
  const drawn = ({ path, evenOdd, fill, stroke, clips }: Shape): string => {
    const line = stroke ? ` ${shineOf('stroke', stroke.shine)} stroke-width="${thousandth(stroke.width)}" stroke-linecap="${stroke.cap}" stroke-linejoin="${stroke.join}" stroke-miterlimit="${thousandth(stroke.miter)}"` : ''
    return clips.reduceRight((inside, clip) => `<g clip-path="${keptAs(id => `<clipPath id="${id}"><path d="${clip}"/></clipPath>`)}">${inside}</g>`, `<path d="${path}" ${fill ? shineOf('fill', fill) : 'fill="none"'}${fill && evenOdd ? ' fill-rule="evenodd"' : ''}${line}/>`)
  }
  const all = shapes.map(drawn).join(''), defs = [...kept].map(([text, id]) => text.replace('id=""', `id="${id}"`)).join(''), said = LIES.flatMap(name => { const is = attributeOf(root, name); return is === undefined ? [] : [` ${name}="${is}"`] }).join('')
  return `<svg xmlns="http://www.w3.org/2000/svg"${said}>${defs && `<defs>${defs}</defs>`}${begins.x || begins.y ? `<g transform="translate(${thousandth(-begins.x)} ${thousandth(-begins.y)})">${all}</g>` : all}</svg>`
}

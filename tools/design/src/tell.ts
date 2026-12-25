// What came of a drawing, in the few lines its author needs to read. What is
// wrong comes first, and each line says where.
import type { Fault } from './eyes/checks.ts'
import type { Held } from './promises.ts'
import { nameOf } from './frames.ts'
import { local, type Made, swapped } from './studio.ts'
import type { Stray } from './stray.ts'

const one = (n: number) => String(Math.round(n * 100) / 100)
const MOST_OF_A_KIND = 4

export function sayFault(f: Fault): string {
  switch (f.kind) {
    case 'spill': return f.side === 'right' ? `the page runs ${f.by}px past the right edge${f.at.length ? ` at ${f.at.join(', ')}` : ''}` : `the drawing runs ${f.by}px below its frame`
    case 'clipped': return `its box hides part of "${f.text}" at ${f.at}`
    case 'overlap': return `"${f.text}" lies on "${f.other}" at ${f.at}`
    case 'contrast': return `contrast ${f.ratio}, needs ${f.least}: "${f.text}" ${f.ink} on ${f.under} at ${f.at}`
    case 'cut': return `a line ends inside a word, ${f.places}x: "${f.text}|" at ${f.at}; set word-break: keep-all`
    case 'tiny': return `${f.size}px is too small to read: "${f.text}" at ${f.at}, ${f.chars} characters in all`
    case 'edge': return `"${f.text}" touches the edge of the screen at ${f.at}`
    case 'touch': return `"${f.text}" touches the side of ${f.box}${f.places > 1 ? `, and ${f.places - 1} more there` : ''}`
    case 'sideways': return `${f.at} hides ${f.by}px to its right until it is scrolled`
    case 'loose': return `justified lines leave holes of ${f.space}em between words, ${f.places}x, worst at ${f.at}`
    case 'control': return `${f.at} is ${f.w}x${f.h}px and crowded; a finger needs 24x24`
    case 'picture': return f.broken ? `the picture at ${f.at} did not load` : `the picture at ${f.at} has no alt text`
    case 'lone': return `the last line of a heading is only "${f.text.split(' ').at(-1)}" at ${f.at}`
  }
}

function sayHeld({ promise, measured, frame }: Held): string {
  const value = measured === null ? 'nothing to measure' : `${one(measured)}${promise.unit}`
  return `keep ${promise.text}: ${value}${frame ? ` at ${nameOf(frame)}` : ''}`
}

const SAME_COLOUR = 0.02
function sayStray(s: Stray): string {
  const near = s.nearest, name = near && `var(--${near.name.replaceAll('.', '-')})`
  const hint = !near ? '' : s.sort === 'colour' && near.off < SAME_COLOUR ? `; it looks the same as ${name}` : s.sort !== 'colour' && near.off < 1 ? `; ${name} is the same` : `; nearest is ${name}`
  return `${s.property}: ${s.value} (${s.at}${s.times > 1 ? `, ${s.times}x` : ''})${hint}`
}

/** A list with what is left out told, so that a short one is not read as all. */
const some = (lines: readonly string[], most: number) => [...lines.slice(0, most), ...(lines.length > most ? [`and ${lines.length - most} more`] : [])]
const group = (title: string, lines: readonly string[]) => (lines.length ? [title, ...lines.map(l => `  ${l}`)] : [])

export function tell(made: Made): string {
  const { shown, held, fonts, stray, parts, missing, unnamed, refused, unfetched } = made
  const broken = held.filter(h => !h.kept)
  // The same fault in two frames is told once, with both.
  const faults = new Map<string, { frames: string[]; kind: string }>()
  for (const { seen } of shown) for (const f of seen.faults) {
    const said = sayFault(f), at = faults.get(said) ?? { frames: [], kind: f.kind }
    at.frames.push(nameOf(seen.frame)); faults.set(said, at)
  }
  const kinds = Map.groupBy(faults, ([, { kind }]) => kind)
  const told = [...kinds.values()].flatMap(all => some(all.map(([said, { frames }]) => (frames.length === shown.length ? said : `${frames.join(', ')}: ${said}`)), MOST_OF_A_KIND))
  const outside = (sort: Stray['sort']) => stray.filter(s => s.sort === sort)
  return [
    `drawn at ${shown.map(({ seen }) => `${nameOf(seen.frame)} (${seen.whole.width}x${seen.whole.height}px)`).join(', ')}`,
    ...group(`promises: ${broken.length} of ${held.length} broken`, broken.map(sayHeld)),
    ...(held.length && !broken.length ? [`promises: all ${held.length} kept`] : []),
    ...group('to fix', [
      ...told,
      ...some(unnamed.map(name => `var(${name}) has no value: no line of the foundation decides it`), MOST_OF_A_KIND),
      ...missing.map(name => `there is no asset named ${name}`),
      ...parts.unknown.map(name => `there is no part named ${name}`),
      ...parts.circular.map(name => `the part ${name} contains itself`),
      ...some(refused.map(address => `nothing outside the sheet is loaded: ${address.slice(0, 100)}`), MOST_OF_A_KIND),
    ]),
    ...group('fonts', [
      ...fonts.filter(swapped).map(f => `"${f.asked}" is not here; ${f.drew} drew it`),
      ...fonts.filter(local).filter(f => !swapped(f)).map(f => `"${f.asked}" is only on this machine; elsewhere another font draws it`),
      ...unfetched.map(({ family, why }) => `"${family}" could not be fetched: ${why}`),
    ]),
    ...(held.length || stray.some(s => s.nearest) ? group('written out instead of named', (['colour', 'size', 'face', 'time'] as const).flatMap(sort => some(outside(sort).map(sayStray), MOST_OF_A_KIND))) : []),
  ].join('\n')
}

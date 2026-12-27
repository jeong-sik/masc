// The groups of a PDF, written so that every viewer shows the same of them, in
// the same place. A group is what a browser draws as one, such as all that is
// under an opacity or is cut to a box.
//
// The format gives a group a space of its own. There a gradient or a pattern
// lies (8.7.3.1), and there the reach of a mask is told, which is what a soft
// shadow is made of (11.6.5.3). Preview, Quick Look and Safari on Macs and
// phones read both in the space of the page. Skia draws in 300 dots to an inch
// from the top, and a page has 72 from the bottom, so in those viewers a
// gradient became one flat colour and a soft shadow a full dark box. A group
// that is written in the space of the page has only one place in either reading.
//
// What lies under a mask Skia draws twice: with the mask, and before that with
// one that is turned round and hides all that lies inside of the box of the mask
// (SkPDFDevice::finishContentEntry). The box is as large as the group, so nothing
// of that is to be seen. But Evince does not turn a mask round and shows all of
// it, so gradient letters became a full box there, and Preview shows a thin line
// along its edge. It is left out.
//
// Skia chooses the pattern of a ground before it sets the state that this is
// painted in. What is in a pattern has a state of its own (8.7.3.1), but
// Ghostscript lets through as much of it as was let through where it was chosen
// (pdfi_pattern_gset in pdf_pattern.c). Behind letters of which only the gradient
// is seen, the next ground was gone. So the state comes first. A pattern that says
// of itself that it is opaque would do for Ghostscript too, but Chromium shows one
// that is to be half seen in full then.
import { type Matrix, matrixOf, SAME, times } from './matrix.ts'
import { isDictionary, isReference, type Pdf, put, readerOf, type Value, type Written } from './pdf.ts'

/** As many as leave an error far below a dot on a sheet that is metres wide. */
const DIGITS = 8
/** Numbers as a PDF has them, which knows no 1e-7. */
export const inPdf = (numbers: readonly number[]): string => numbers.map(n => n.toFixed(DIGITS).replace(/\.?0+$/, '')).join(' ')

/** A box from the corner of a group, as Skia draws it: in black, with a state that says how much of it is seen. */
const BOX = /^0 0 0 RG 0 0 0 rg\n(\/\S+) gs\n0 0 (\S+ \S+) re\nf\n$/

/** A pattern, and the state that it is painted in, as Skia writes them. */
const CHOSEN = /(\/Pattern CS\/Pattern cs(\/P\d+) SCN\2 scn\n)(\/G\d+ gs\n)/g

/** What has to stand in the place of the groups of a page, and of what draws them. */
export function inPageSpace(pdf: Pdf): Map<number, Written> {
  const now = new Map<number, Written>(), spaces = new Map<number, Matrix>(), patterns = new Map<string, number>(), { under, numbers } = pdf
  let next = pdf.next

  /** The number of a pattern that lies there. It stays as it was for the page itself, and two groups can share one. */
  const moved = (pattern: number, by: Matrix): number => {
    const key = `${pattern} ${inPdf(by)}`, had = patterns.get(key), it = { object: pattern }
    if (had !== undefined) return had
    const words = put(pdf.words(it), '/Matrix', `[${inPdf(times(matrixOf(numbers(under(it, '/Matrix'))), by))}]`), body = pdf.body(it)
    patterns.set(key, next)
    now.set(next, body ? { words, body } : { words })
    return next++
  }

  /** Where something ends that is drawn outside of a box as large as its group, so that nothing of it is seen: a name, `Do`, and the state that takes the mask away. */
  const unseen = (body: string, from: number, resources: Value | undefined, state: string): number | undefined => {
    const mask = under(resources, '/ExtGState', state, '/SMask'), box = under(mask, '/G'), [, opaque = '', size] = BOX.exec(pdf.body(box)) ?? []
    if (under(mask, '/TR') === undefined || numbers(under(box, '/BBox')).join(' ') !== `0 0 ${size}` || pdf.follow(under(box, '/Resources', '/ExtGState', opaque, '/ca')) !== 1) return undefined
    const words = readerOf(body, from), [, draws, without, sets] = [words.next(), words.next(), words.next(), words.next()]
    return draws === 'Do' && sets === 'gs' && under(resources, '/ExtGState', String(without), '/SMask') === '/None' ? words.at : undefined
  }

  /** What a stream draws, each of its groups drawn from the space of the page. */
  const through = (body: string, resources: Value | undefined, from: Matrix): string => {
    const saved: Matrix[] = []
    let words = readerOf(body), to = from, out = '', kept = 0, behind = 0, given: Value[] = []
    for (let word = words.next(); word !== undefined; word = words.next()) {
      if (typeof word !== 'string' || word === '' || word.startsWith('/')) { given.push(word); continue }
      const name = String(given.at(-1)), end = word === 'gs' ? unseen(body, words.at, resources, name) : undefined
      if (end !== undefined) { out += body.slice(kept, behind); kept = end; words = readerOf(body, end) }
      else if (word === 'q') saved.push(to)
      else if (word === 'Q') to = saved.pop() ?? to
      else if (word === 'cm') to = times(matrixOf(given.filter(n => typeof n === 'number')), to)
      else if (word === 'Do' || word === 'gs') {
        const space = written(word === 'Do' ? under(resources, '/XObject', name) : under(resources, '/ExtGState', name, '/SMask', '/G'), to)
        if (space) {
          const [a, , , d, e, f] = space, back = `${inPdf([1 / a, 0, 0, 1 / d, -e / a, -f / d])} cm`, asked = body.slice(behind, words.at).trim()
          // A mask stays for what is drawn next, and that lies where it lay.
          out += `${body.slice(kept, behind)}\n${word === 'Do' ? `q\n${back}\n${asked}\nQ` : `${back}\n${asked}\n${inPdf(space)} cm`}`
          kept = words.at
        }
      }
      given = []; behind = words.at
    }
    return (out + body.slice(kept)).replace(CHOSEN, '$3$1')
  }

  /** Writes a group in the space of the page, and tells in which space it stood. One that is drawn again somewhere else is moved from there. */
  const written = (group: Value | undefined, at: Matrix): Matrix | undefined => {
    if (!isReference(group) || pdf.follow(under(group, '/Subtype')) !== '/Form') return undefined
    const had = spaces.get(group.object)
    if (had) return had
    // Skia draws every group upright and gives none a matrix of its own. Nothing is seen of one without a size.
    if (at[1] || at[2] || !at[0] || !at[3] || under(group, '/Matrix') !== undefined) return undefined
    spaces.set(group.object, at)
    const resources = under(group, '/Resources'), shared = pdf.follow(under(resources, '/Pattern')), [left = 0, low = 0, right = 0, high = 0] = numbers(under(group, '/BBox')), [a, , , d, e, f] = at
    let words = pdf.words(group)
    if (isDictionary(shared)) for (const [name, pattern] of shared) if (isReference(pattern)) words = words.replace(`${name} ${pattern.object} 0 R`, `${name} ${moved(pattern.object, at)} 0 R`)
    const across = [left * a + e, right * a + e], up = [low * d + f, high * d + f]
    now.set(group.object, {
      words: put(words, '/BBox', `[${inPdf([Math.min(...across), Math.min(...up), Math.max(...across), Math.max(...up)])}]`),
      body: `${inPdf(at)} cm\n${through(pdf.body(group), resources, at)}`,
    })
    return at
  }

  const contents = under(pdf.page, '/Contents')
  if (isReference(contents)) {
    const had = pdf.body(contents), body = through(had, under(pdf.page, '/Resources'), SAME)
    if (body !== had) now.set(contents.object, { words: pdf.words(contents), body })
  }
  return now
}

// The gradients of a PDF that fade, written so that every viewer draws them.
//
// Where some of its colours are not opaque, Skia writes the colours of a gradient
// as a program that gives the colour of any place on the page (shading type 1,
// SkPDFGradientShader.cpp). Evince and Firefox ask such a program at the corners
// of large cells and mix what lies between, so a soft light became one flat colour
// there, or was not seen at all. But all that such a program does with a place is
// to find how far along its line the place lies. For that the format has shadings
// of its own (8.7.4.5.3 and 8.7.4.5.4), which every viewer draws finely. What is
// left of the program gives the colour that far along.
//
// Ghostscript before 10.03, which prints in Debian 12 and Ubuntu 24.04, takes `gt`
// for `ge` (pdf_func.c compares all but the last letter of a word), and so each of
// these gradients came out in the one colour of its end. So it is said without that
// word, and in the others that all viewers read. After `not` everything is true in
// Ghostscript, which turns the bits of a truth round (gsfunc4.c). MuPDF goes no
// further where it comes to `true` or `false` (ps_run in pdf-function.c). And Skia
// found that Preview misreads `ne` and `eq`.
//
// How much is seen of such a colour stands in a mask, as a grey: white is all of
// it. Skia writes that as three numbers alike. In a group Ghostscript 10.02 takes
// them out of another space than it reads them in, so that a third of a light
// became a tenth of it (it is raised to 2.2), and there it takes a grey of one
// number as it is. On the page itself it is the other way round. So a mask gets
// such greys where its colour is chosen in a group, and only there.
//
// Where something is filled with a gradient Skia chooses that for lines as well,
// and says in the state how much is seen of what is filled, but not of lines. By
// the first of these Evince takes the filling for a line (updateFillColorStop in
// CairoOutputDev.cc), and showed all of one that is to be half seen. So a state
// says the same of both. Whatever draws a line has a state that does so already
// (SkPDFGraphicState.cpp).
import { inPdf } from './groups.ts'
import { type Matrix, matrixOf, times } from './matrix.ts'
import { isDictionary, isReference, type Pdf, put, type Value, type Written } from './pdf.ts'

/** How far along a place is: its first number, or how far away it is from the middle. The last words say that nothing comes before the first colour, so the gradient does not repeat itself. */
const FAR_ALONG = /^\{(pop|dup mul exch dup mul add sqrt)\n(?=dup 0 le \{pop )/
/** Skia lays each gradient on a line from 0 to 1, or in a circle around 0,0 with a radius of 1, and says with a matrix where that is. */
const LINE = '/ShadingType 2 /Coords [0 0 1 0]'
/**
 * Of a circle around 0,0 Firefox asks how large it is on the screen, and where its
 * height and its width differ by no more than a rounding it can hear 1 px, so the
 * light became one dot (singularValueDecompose2dScale of pdf.js takes the root of
 * less than nothing). It does not ask that of any other, so the circle lies around
 * 1,1 and is moved back.
 */
const CIRCLE = '/ShadingType 3 /Coords [1 1 0 1 1 1]', BACK: Matrix = [1, 0, 0, 1, -1, -1]

/** What has to stand in the place of the masks in groups, and the gradients that they get. The old ones stay, since something that is seen can have the same greys. */
export function inOneGrey({ next, follow, under, words, body }: Pdf): Map<number, Written> {
  const now = new Map<number, Written>(), named = (where: Value | undefined) => { const all = follow(where); return isDictionary(all) ? [...all] : [] }
  const chosen = Array.from({ length: next }, (_, object) => ({ object })).filter(it => follow(under(it, '/Subtype')) === '/Form').flatMap(it => named(under(it, '/Resources', '/Pattern')))
  let free = next
  for (const [, state] of chosen.flatMap(([, pattern]) => named(under(pattern, '/Resources', '/ExtGState')))) {
    const mask = under(state, '/SMask'), group = under(mask, '/G')
    if (follow(under(mask, '/S')) !== '/Luminosity' || !isReference(group) || now.has(group.object)) continue
    let said = words(group)
    for (const [name, light] of named(under(group, '/Resources', '/Pattern'))) {
      if (!isReference(light) || follow(under(light, '/Shading', '/ColorSpace')) !== '/DeviceRGB') continue
      const grey = words(light).replace(/\/C([01]) \[(\S+) \2 \2\]/g, '/C$1 [$2]').replace('/ColorSpace /DeviceRGB', '/ColorSpace /DeviceGray')
      // A colour is as light as its three numbers together, and a program can give any.
      if (!grey.includes('/C0 [') || /\/C[01] \[\S+ /.test(grey)) continue
      said = said.replace(`${name} ${light.object} 0 R`, `${name} ${free} 0 R`)
      now.set(group.object, { words: said, body: body(group) }).set(free++, { words: grey })
    }
  }
  return now
}

/** What has to stand in the place of the states that tell only of what is filled. */
export function ofLinesToo({ next, follow, under, words }: Pdf): Map<number, Written> {
  const now = new Map<number, Written>()
  for (let object = 1; object < next; object++) {
    const seen = follow(under({ object }, '/ca'))
    if (typeof seen === 'number' && under({ object }, '/CA') === undefined) now.set(object, { words: put(words({ object }), '/CA', inPdf([seen])) })
  }
  return now
}

/** What has to stand in the place of these gradients, and of all programs. */
export function alongLines({ next, under, follow, numbers, words, body }: Pdf): Map<number, Written> {
  const now = new Map<number, Written>(), readable = (program: string) => program.replace(/\bgt\b/g, 'le {0} {1} ifelse 1 ge')
  for (let object = 1; object < next; object++) {
    if (follow(under({ object }, '/FunctionType')) === 4 && !now.has(object)) now.set(object, { words: words({ object }), body: readable(body({ object })) })
    const shading = under({ object }, '/Shading'), program = under(shading, '/Function')
    if (follow(under(shading, '/ShadingType')) !== 1 || follow(under(shading, '/ColorSpace')) !== '/DeviceRGB' || !isReference(program)) continue
    const said = body(program), found = FAR_ALONG.exec(said)
    if (!found) continue
    const line = found[1] === 'pop', filled = put(words({ object }), '/Shading', `<<${line ? LINE : CIRCLE} /Extend [true true] /ColorSpace /DeviceRGB /Function ${program.object} 0 R>>`)
    now.set(object, { words: line ? filled : put(filled, '/Matrix', `[${inPdf(times(BACK, matrixOf(numbers(under({ object }, '/Matrix')))))}]`) })
    now.set(program.object, { words: put(words(program), '/Domain', '[0 1]'), body: `{${readable(said.slice(found[0].length))}` })
  }
  return now
}

// The gradients of a PDF that fade, written so that every viewer draws them.
//
// Where some of its colours are not opaque, Skia writes the colours of a gradient
// as a program that gives the colour of any place on the page (shading type 1,
// SkPDFGradientShader.cpp). Evince and Firefox ask such a program at the corners
// of large cells and mix what lies between, so a soft light became one flat colour
// there, or was not seen at all. But all that such a program does with a place is
// to find how far along its line the place lies. For that the format has shadings
// of its own (8.7.4.5.3 and 8.7.4.5.4), which every viewer draws finely.
import { inPdf } from './groups.ts'
import { type Matrix, matrixOf, times } from './matrix.ts'
import { isReference, type Pdf, put, type Written } from './pdf.ts'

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

/** What has to stand in the place of these gradients, and of their programs. */
export function alongLines({ next, under, follow, numbers, words, body }: Pdf): Map<number, Written> {
  const now = new Map<number, Written>()
  for (let object = 1; object < next; object++) {
    const shading = under({ object }, '/Shading'), program = under(shading, '/Function')
    if (follow(under(shading, '/ShadingType')) !== 1 || follow(under(shading, '/ColorSpace')) !== '/DeviceRGB' || !isReference(program)) continue
    const said = body(program), found = FAR_ALONG.exec(said)
    if (!found) continue
    const line = found[1] === 'pop', filled = put(words({ object }), '/Shading', `<<${line ? LINE : CIRCLE} /Extend [true true] /ColorSpace /DeviceRGB /Function ${program.object} 0 R>>`)
    now.set(object, { words: line ? filled : put(filled, '/Matrix', `[${inPdf(times(BACK, matrixOf(numbers(under({ object }, '/Matrix')))))}]`) })
    now.set(program.object, { words: put(words(program), '/Domain', '[0 1]'), body: `{${said.slice(found[0].length)}` })
  }
  return now
}

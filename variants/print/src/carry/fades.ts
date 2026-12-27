// The gradients of a PDF that fade, written so that every viewer draws them.
//
// Where some of its colours are not opaque, Skia writes the colours of a gradient
// as a program that gives the colour of any place on the page (shading type 1,
// SkPDFGradientShader.cpp). Evince and Firefox ask such a program at the corners
// of large cells and mix what lies between, so a soft light became one flat colour
// there, or was not seen at all. But all that such a program does with a place is
// to find how far along its line the place lies. For that the format has shadings
// of its own (8.7.4.5.3 and 8.7.4.5.4), which every viewer draws finely.
//
// The colours along that line are a program too, and no viewer needs one for them
// either. Ghostscript before 10.03, which prints in Debian 12 and Ubuntu 24.04,
// takes `gt` for `ge` (pdf_func.c compares all but the last letter of a word), and
// so each of these lights came out black. They are written as straight lines from
// one colour to the next.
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

/** A program, in which each part in braces is a program itself. */
type Program = readonly (number | string | Program)[]
function programOf(words: string[]): Program {
  const all: (number | string | Program)[] = []
  for (let word = words.shift(); word !== undefined && word !== '}'; word = words.shift()) all.push(word === '{' ? programOf(words) : Number.isNaN(Number(word)) ? word : Number(word))
  return all
}

/** What a program leaves of these numbers (7.10.5). It knows the words that Skia finds a colour with, and makes no number of any other. */
function leaves(program: Program, stack: number[]): readonly number[] {
  const two = (reckon: (a: number, b: number) => number | boolean) => { const [a = NaN, b = NaN] = stack.splice(-2); stack.push(Number(reckon(a, b))) }
  const run = (part: Program[number] | undefined) => { if (typeof part === 'object') leaves(part, stack) }
  for (const [i, word] of program.entries()) {
    if (typeof word === 'number') stack.push(word)
    else if (typeof word === 'string') switch (word) {
      case 'dup': stack.push(stack.at(-1) ?? NaN); break
      case 'pop': stack.pop(); break
      case 'exch': stack.push(...stack.splice(-2).reverse()); break
      case 'add': two((a, b) => a + b); break
      case 'sub': two((a, b) => a - b); break
      case 'mul': two((a, b) => a * b); break
      case 'le': two((a, b) => a <= b); break
      case 'gt': two((a, b) => a > b); break
      case 'and': two((a, b) => a && b); break
      // A part waits for the word behind it.
      case 'if': if (stack.pop()) run(program[i - 1]); break
      case 'ifelse': run(program[i - (stack.pop() ? 2 : 1)]); break
      default: stack.push(NaN)
    }
  }
  return stack
}

/** Until here a colour is as dark as it is faint. Here Skia undoes that, and makes black of what is not seen. */
const UNDOES = /dup abs \S+ lt\{/
/** Half a step of 255 cannot be told apart. Skia rounds each colour to four digits, so one that is fainter than this is made of what was rounded away. */
const NEAR = 1 / 510
/** With more pieces than these it would only be nearer where hardly anything is seen. */
const MOST = 32

/** The colours along a line, or nothing where the program finds them in another way. */
function straight(said: string): string | undefined {
  const end = said.search(UNDOES), program = programOf(said.slice(0, end).match(/[{}]|[^\s{}]+/g) ?? [])
  const stops = [0, ...[...said.matchAll(/dup (\S+) le \{/g)].map(([, at]) => Number(at)).filter(at => at > 0 && at < 1).sort((a, b) => a - b), 1]
  const parts = stops.slice(1).map((to, i) => { const from = stops[i]!; return { from, wide: to - from, thirds: [1, 2].map(n => leaves(program, [from + ((to - from) * n) / 3])) } })
  if (end < 0 || !parts.every(({ thirds }) => thirds.every(colour => colour.length === 4 && colour.every(Number.isFinite)))) return undefined
  const pieces = parts.flatMap(({ from, wide, thirds: [one = [], two = []] }) => {
    // As dark as it is faint, a colour goes to the next one in a straight line.
    const at = (share: number) => one.map((n, i) => n + (two[i]! - n) * (3 * share - 1))
    const seen = (share: number) => { const [red = 0, green = 0, blue = 0, much = 0] = at(share); return much > NEAR ? [red, green, blue].map(n => Math.min(1, Math.max(0, n / much))) : undefined }
    // As it is seen it does not, where one of the two is fainter: there it bends.
    const [first, last] = [seen(0), seen(1)], [less = 0, more = 0] = [at(0)[3]!, at(1)[3]!].sort((a, b) => a - b), apart = first && last ? Math.max(...first.map((n, i) => Math.abs(n - last[i]!))) : 0
    const count = apart ? Math.min(MOST, Math.max(1, Math.ceil(Math.sqrt((apart * (more / less - 1)) / (4 * NEAR))))) : 1
    return Array.from({ length: count }, (_, i) => ({ from: from + (wide * i) / count, first: seen(i / count), last: seen((i + 1) / count) }))
  })
  // What is not seen has the colour of what lies beside it, so that no edge gets anything of another.
  let colour = pieces.map(piece => piece.first ?? piece.last).find(one => one !== undefined) ?? [0, 0, 0]
  const lines = pieces.map(({ first, last }) => {
    const before = first ?? last ?? colour
    colour = last ?? before
    return `<</FunctionType 2 /Domain [0 1] /C0 [${inPdf(before)}] /C1 [${inPdf(colour)}] /N 1>>`
  })
  return lines.length === 1 ? lines[0] : `<</FunctionType 3 /Domain [0 1] /Bounds [${inPdf(pieces.slice(1).map(piece => piece.from))}] /Encode [${lines.map(() => '0 1').join(' ')}] /Functions [${lines.join(' ')}]>>`
}

/** What has to stand in the place of these gradients, and of their programs. */
export function alongLines({ next, under, follow, numbers, words, body }: Pdf): Map<number, Written> {
  const now = new Map<number, Written>()
  for (let object = 1; object < next; object++) {
    const shading = under({ object }, '/Shading'), program = under(shading, '/Function')
    if (follow(under(shading, '/ShadingType')) !== 1 || follow(under(shading, '/ColorSpace')) !== '/DeviceRGB' || !isReference(program)) continue
    const said = body(program), found = FAR_ALONG.exec(said)
    if (!found) continue
    const line = found[1] === 'pop', filled = put(words({ object }), '/Shading', `<<${line ? LINE : CIRCLE} /Extend [true true] /ColorSpace /DeviceRGB /Function ${program.object} 0 R>>`)
    const rest = said.slice(found[0].length), colours = straight(rest)
    now.set(object, { words: line ? filled : put(filled, '/Matrix', `[${inPdf(times(BACK, matrixOf(numbers(under({ object }, '/Matrix')))))}]`) })
    now.set(program.object, colours ? { words: colours } : { words: put(words(program), '/Domain', '[0 1]'), body: `{${rest}` })
  }
  return now
}

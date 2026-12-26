// How large a picture of a sheet has to be, so that it is sharp on paper.
import { type Frame, TALLEST } from '../eyes/look.ts'

export const MM = 25.4   // In an inch.
/** Dots to an inch. In the hand nobody tells more of them apart. */
const SHARP = 300
/** Times the px of the drawing. A larger print is made from the PDF, whose letters and shapes have no size. */
const MOST = 4
/** A browser takes 25 MB for each million and 1400 for itself, measured on Linux, and a drawing may take 3000. */
const MOST_PIXELS = 50_000_000

/** Of paper, in mm. */
interface Paper { readonly width: number; readonly height: number }
const A3: Paper = { width: 297, height: 420 }, A4: Paper = { width: 210, height: 297 }

/** What was asked for: so many px, or paper with so many dots to an inch, whichever way that lies. The sheet has a place in it as a whole, and keeps its own sides. */
export type Size = ({ readonly unit: 'px' } & Paper) | ({ readonly unit: 'mm'; readonly dots: number } & Paper)

const WRITTEN = /^([1-9]\d{0,4})x([1-9]\d{0,4})(?:(mm)(?:@([1-9]\d{1,3}))?)?$/
/** "4320x5400" in px, "297x420mm" on paper, and "297x420mm@200" for one that is looked at from further away. */
export function readSize(text: string): Size | undefined {
  const m = WRITTEN.exec(text.trim())
  if (!m) return undefined
  const paper = { width: Number(m[1]), height: Number(m[2]) }
  return m[3] ? { unit: 'mm', ...paper, dots: Number(m[4] ?? SHARP) } : { unit: 'px', ...paper }
}
export const written = (size: Size): string => `${size.width}x${size.height}${size.unit === 'mm' ? `mm@${size.dots}` : ''}`

type Sides = Pick<Frame, 'width' | 'height'>
/** Paper lies the way that the sheet does. */
const turned = ({ width, height }: Paper, sheet: Sides): Paper => (sheet.width > sheet.height === width > height ? { width, height } : { width: height, height: width })
const into = (room: Sides, sheet: Sides) => Math.min(room.width / sheet.width, room.height / sheet.height)

export interface Enlarged {
  /** Times the px of the drawing. */
  readonly scale: number
  /** How large the sheet is on the paper that was meant, in mm. */
  readonly paper: Paper
  /** Whether that is as many px as were asked for. */
  readonly enough: boolean
}

/** Without a size the picture is made for A3. */
export function enlarged(sheet: Sides, size: Size | undefined): Enlarged {
  const most = Math.max(1, Math.min(MOST, TALLEST / Math.max(sheet.width, sheet.height), Math.sqrt(MOST_PIXELS / (sheet.width * sheet.height)))), meant = turned(size?.unit === 'mm' ? size : A3, sheet)
  const mm = into(meant, sheet), paper = { width: sheet.width * mm, height: sheet.height * mm }
  const exact = size?.unit === 'px' ? into(size, sheet) : (mm / MM) * (size?.dots ?? SHARP)
  if (size?.unit === 'px') return { scale: Math.max(1, Math.min(most, exact)), paper, enough: exact <= most }
  // A line of one px is as sharp as before when it becomes two or three, and not when it becomes two and a half.
  const NEARLY = 1e-6, whole = Math.ceil(exact - NEARLY)
  return { scale: Math.max(1, Math.min(Math.floor(most), whole)), paper, enough: whole <= most }
}

/** Dots to an inch, when a picture so wide is printed so wide. */
export const dotsOn = (across: number, paper: Paper): number => Math.round((across / paper.width) * MM)

/** How fine a picture is on the paper that people have. */
export function fineOn(across: number, sheet: Sides): string {
  const [a3, a4] = [A3, A4].map(paper => dotsOn(across, { width: sheet.width * into(turned(paper, sheet), sheet), height: 0 }))
  return `${a3} dots to an inch on A3 and ${a4} on A4`
}

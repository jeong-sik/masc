// How large a picture of a sheet has to be, so that it is sharp on paper.
import { type Frame, TALLEST } from '../eyes/look.ts'

export const MM = 25.4   // In an inch.
/** Dots to an inch. In the hand nobody tells more of them apart. */
const SHARP = 300
/** Times the px of the drawing. A larger print is made from the PDF, whose letters and shapes have no size. */
const MOST = 4
/** A browser takes up to 26 MB for each million and 1200 for itself on Linux, and less on a Mac. A drawing may take 3000. */
const MOST_PIXELS = 50_000_000

/** Of paper, in mm. */
interface Paper { readonly width: number; readonly height: number }
/** The sides of A0, A1 and so on (ISO 216). The shorter one of each is the longer one of the next. */
const SIDES = [1189, 841, 594, 420, 297, 210, 148, 105]
function paperOf(name: number): Paper | undefined {
  const [height, width] = SIDES.slice(name)
  return height && width ? { width, height } : undefined
}
const A3 = paperOf(3)!, A4 = paperOf(4)!

/** What was asked for: so many px, or paper with so many dots to an inch, whichever way that lies. The sheet has a place in it as a whole, and keeps its own sides. */
export type Size = ({ readonly unit: 'px' } & Paper) | ({ readonly unit: 'mm'; readonly dots: number } & Paper)

const IN_PX = /^([1-9]\d{0,4})x([1-9]\d{0,4})(?:px)?$/i, ON_PAPER = /^(?:A(\d)|([1-9]\d{0,3})x([1-9]\d{0,3})mm)(?:@([1-9]\d{1,3})(?:dpi)?)?$/i
/** What people write in the place of an x, or around it. */
const plain = (text: string) => text.replace(/\s+/g, '').replace('×', 'x')
/** "4320x5400" in px, "A3" or "297x420mm" on paper, and "A3@200" for one that is looked at from further away. */
export function readSize(text: string): Size | undefined {
  const [, across, down] = IN_PX.exec(plain(text)) ?? [], [, name, width, height, dots = SHARP] = ON_PAPER.exec(plain(text)) ?? []
  if (across && down) return { unit: 'px', width: Number(across), height: Number(down) }
  const paper = name ? paperOf(Number(name)) : width && height ? { width: Number(width), height: Number(height) } : undefined
  return paper && { unit: 'mm', ...paper, dots: Number(dots) }
}
/** "3mm", as much as is cut off around a sheet. */
export function readBleed(text: string): number | undefined {
  const mm = /^(\d{1,2}(?:\.\d+)?)mm$/i.exec(plain(text))?.[1]
  return mm === undefined ? undefined : Number(mm)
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

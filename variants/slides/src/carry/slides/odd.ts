// What a slide shows otherwise than the sheet, and what is said of it.
import type { Loss } from '../../loss.ts'

export const SAYS = {
  gaps: ['approximated', 'The gaps between its words are the usual ones there, so a line can end elsewhere.'],
  features: ['approximated', 'Its letters are set with features of their font, such as figures of one width, and a presentation has no word for these.'],
  drawn: ['approximated', 'Its font is drawn wider, narrower or for its size, and a presentation has no word for that.'],
  weight: ['approximated', 'Its weight has no name in the font, so it has the nearest one that has.'],
  unlisted: ['approximated', 'No font of its list has these letters, so the machine that opens the file looks for one, as it does for emoji.'],
  unnamed: ['approximated', 'Its list names no font that can be looked for, so Arial and Malgun Gothic stand there, or what comes near to them.'],
  raised: ['approximated', 'Raised and lowered letters have the size that the program gives them there.'],
  linked: ['approximated', 'A link among other words is underlined there, and has the colour that the theme has for links.'],
  underlined: ['approximated', 'The program says how thick the line at its words is, and how far away from them.'],
  overlined: ['dropped', 'A presentation has no line above words.'],
  emphasis: ['dropped', 'A presentation has no marks beside letters.'],
  downwards: ['frozen', 'It is written from the top down, so its words are a picture there.'],
  cut: ['frozen', 'Its words are cut off where they have no room, so they are a picture there, as they are seen.'],
  stretched: ['frozen', 'Its letters are stretched or mirrored, so they are a picture there.'],
} as const satisfies Readonly<Record<string, readonly [Loss['outcome'], string]>>
export type Odd = keyof typeof SAYS
/** Takes note of one, with what the sheet calls it. */
export type Tell = (odd: Odd, what: string) => void

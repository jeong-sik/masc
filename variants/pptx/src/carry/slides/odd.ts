// What a slide shows otherwise than the sheet, and what is said of it.
import type { Loss } from '../../loss.ts'
import type { Laid } from './read.ts'

export const SAYS = {
  gaps: ['approximated', 'The gaps between its words are the usual ones there, so a line can end elsewhere.'],
  features: ['approximated', 'Its letters are set with features of their font, such as figures of one width, and a presentation has no word for these.'],
  drawn: ['approximated', 'Its font is drawn wider, narrower or for its size, and a presentation has no word for that.'],
  weight: ['approximated', 'Its weight has no name in the font, so it has the nearest one that has.'],
  unlisted: ['approximated', 'No font of its list has these letters, so the machine that opens the file looks for one, as it does for emoji.'],
  unnamed: ['approximated', 'No font of its list was there to draw it, so Arial and Malgun Gothic stand there, or what comes near to them.'],
  raised: ['approximated', 'Letters that stand above or below their line have the size that the program gives them there, or stand on it.'],
  linked: ['approximated', 'A link among other words is underlined there, and has the colour that the theme has for links.'],
  underlined: ['approximated', 'The program says how thick the line at its words is, and how far away from them.'],
  overlined: ['dropped', 'A presentation has no line above words.'],
  emphasis: ['dropped', 'A presentation has no marks beside letters.'],
  through: ['approximated', 'Each program decides where a gradient in letters begins and ends, and some show one colour in its place.'],
  lined: ['approximated', 'Each program draws a line around letters in its own way, and some give the whole letter its colour.'],
  softened: ['approximated', 'Each program draws a soft shadow in its own way.'],
  dashed: ['approximated', 'The dashes or dots of its line begin elsewhere.'],
  ground: ['frozen', 'Its ground and what is around it are a picture there, since a shape has one colour or straight gradients, and a border without light and shade.'],
  shadow: ['frozen', 'Its shadow is a picture there, since a shape throws one soft shadow alone, and only from a ground that is not clear.'],
  downwards: ['frozen', 'It is written from the top down, so its words are a picture there.'],
  cut: ['frozen', 'Its words are cut off where they have no room, so they are a picture there, as they are seen.'],
  cast: ['frozen', 'The shadow of its words is a picture there, below the words. It stays as it is when somebody changes them.'],
  stretched: ['frozen', 'Its letters are stretched, mirrored or led along a path, so they are a picture there.'],
  patterned: ['frozen', 'Its letters are filled with a pattern, a picture or a gradient that is not straight, so they are a picture there.'],
} as const satisfies Readonly<Record<string, readonly [Loss['outcome'], string]>>
export type Odd = keyof typeof SAYS
/** Takes note of one, with what the sheet calls it. */
export type Tell = (odd: Odd, what: string) => void

/** This of an element as a picture. `shadow` is what its box casts around it, and `inner` what it casts into itself. `words` are these `runs` of them, and `cast` is the shadow of these. */
export type Frozen = { readonly kind: 'picture'; readonly of: Laid } & ({ readonly part: 'ground' | 'shadow' | 'inner' | 'outline' } | { readonly part: 'words' | 'cast'; readonly runs: readonly Laid[] })

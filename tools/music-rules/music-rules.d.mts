/** The proved rules of the music player (proofs/music_timeline, soundfont_reading, music_notes, music_stages). */

/** Events and an end, in frames. Every event comes before the end. */
export interface Line {
  readonly time: ArrayLike<number>
  readonly end: number
}

/** How a song is played. `speed` is in percent, and `from` and `upto` are the part that repeats. */
export interface Asked {
  readonly song: Line
  readonly countIn: Line
  readonly repeats: boolean
  readonly from: number
  readonly upto: number
  readonly speed: number
}

/**
 * The line that plays (0 counts in, 1 is the song), a whole frame and hundredths of one, and how
 * many events of the song lie behind that. Empty once the song is over.
 */
export type Place = readonly [line: number, whole: number, part: number, behind: number] | readonly []

/** From `offset` on, the events `first` up to `last` of a line sound. */
export type Piece = readonly [offset: number, line: number, first: number, last: number]

export interface Refused {
  readonly refused: string
}

/** Another song or another way to play it, for the music that plays. */
export interface Change {
  /** Where it would go on now. */
  place(): Place
  /** Goes on there. */
  follow(): Place
}

export interface Timeline {
  play(frames: number): readonly Piece[]
  place(): Place
  change(asked: Asked): Change | Refused
}

/** What the messages of a song have set by some place. Nothing sounds while they are heard. */
export interface Moment {
  hear(port: number, status: number, first: number, second: number): void
  /** The orders that bring the player there. Notes that are held there go on, if they sound. */
  takeUp(sounding: boolean): number[]
  copy(): Moment
}

export interface Font {
  /** Where its samples begin in the file, in bytes, and how many they are. */
  readonly soundAt: number
  readonly soundSize: number
  /** Steps that teach an instrument. `sound` is the number that the arithmetic gave the samples. */
  prepare(sound: number, bank: number, program: number): ReadonlyArray<() => number[]>
}

/** Lists of numbers are orders for the arithmetic (tools/sound). */
export interface Player {
  read(bytes: Uint8Array): Font | Refused
  hear(port: number, status: number, first: number, second: number): number[]
  pass(frames: number): number[]
  /** All notes end at once. */
  stop(): number[]
  /** All keys are let go. */
  release(): number[]
  moment(): Moment
}

/** Which instruments messages ask for, each as bank and program. */
export interface Uses {
  hear(port: number, status: number, first: number, second: number): void
  list(): ReadonlyArray<readonly [bank: number, program: number]>
}

export const musicRules: {
  start(asked: Asked, from: number): Timeline | Refused
  player(rate: number): Player | Refused
  uses(): Uses
}

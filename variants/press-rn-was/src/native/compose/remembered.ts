// Compose remembers something for as long as the code that says so is on the
// screen. What somebody does in a part of it that closes would be gone with
// that, so the code remembers it before the part.
import type { Code } from '../code.ts'

export interface Remembered {
  /** The lines that remember something, where they stand. There are none in what closes: whoever writes that puts them before it. */
  readonly remember: (lines: Code) => Code
  /** Writes something that somebody can close. `first` stands before it as well, and before all that is remembered in it. */
  readonly closable: <T>(write: () => T, first?: Code) => readonly [before: Code, held: T]
}
export function remembering(): Remembered {
  const closing: string[][] = []
  const remember = (lines: Code): Code => { closing.at(-1)?.push(...lines); return closing.length ? [] : lines }
  return {
    remember,
    closable: (write, first = []) => { closing.push([]); const held = write(); return [remember([...first, ...closing.pop()!]), held] },
  }
}

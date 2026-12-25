/** The faces of this look: three brushes, and print for what is small. Behind each stands what the system has. */

const PRINTED = "'Nanum Myeongjo', AppleMyungjo, 'Batang', serif"
const written = (family: string) => (size: number): string =>
  `400 ${Math.max(12, Math.round(size * 2) / 2)}px '${family}', ${PRINTED}`

export const FONT = {
  brush: written('look-ink-brush'),
  pen: written('look-ink-pen'),
  letter: written('look-ink-letter'),
  /** Cut in stone, so not written. */
  seal: (size: number): string => `800 ${size}px ${PRINTED}`,
} as const

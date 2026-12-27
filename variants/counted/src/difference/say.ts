// Words for elements and numbers, as the outline of a drawing has them.

/** Some letters, such as an emoji, are two units long. A piece of a text begins and ends with whole ones. */
export const piece = (text: string, from: number, to: number): string => text.slice(from, to).replace(/^[\udc00-\udfff]|[\ud800-\udbff]$/g, '')
export const quoted = (text: string, most: number): string => `"${text.length > most ? `${piece(text, 0, most).trimEnd()}…` : text}"`

/** A length, without digits that nobody sees. */
export const px = (n: number): string => String(Math.abs(n) < 10 ? Math.round(n * 10) / 10 : Math.round(n))
export const sized = (w: number, h: number): string => `${px(w)}x${px(h)}px`
export const listed = (all: readonly string[]): string => (all.length < 2 ? all.join('') : `${all.slice(0, -1).join(', ')} and ${all.at(-1)!}`)

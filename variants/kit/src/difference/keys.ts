// What an edit and a difference call what was written and has no mark: the page
// itself, its own styles, and a part, which goes by its name. No name of a
// foundation looks like these.
export const STYLES = '<style>', PAGE = '<page>'
export const partKey = (part: string): string => `<${part}>`
/** What an edit calls an element by its mark. On a sheet of parts the cell stands behind that. */
export const elementKey = (mark: string): string => mark.split('@')[0]!

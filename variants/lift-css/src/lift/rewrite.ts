// What stands beside a declaration in its style sheet.
import type { Span } from '../syntax.ts'

/** What stands after a declaration on its line, when that is nothing but a comment. */
const REST = /^[ \t]*(\/\*[^*\n]*\*\/)?[ \t]*\r?(?=\n|$)/
/** The comment beside a declaration. */
export const noteBeside = (text: string, { to }: Span): string | undefined => REST.exec(text.slice(to))?.[1]

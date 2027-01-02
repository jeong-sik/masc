// Pieces of Swift.
import { block, camel, type Code, indented, UNSEEN } from '../code.ts'

/** What is done to a view stands below it: under its own end, or one step in where it ends in its first line. One of two is a view once it is in a group. */
export const changed = (view: Code, changes: Code): string[] => { const one = changes.length && view[0]?.startsWith('if ') ? block('Group', view) : view; return [...one, ...(one.some(line => /^[})]/.test(line)) ? changes : indented(changes))] }
export const quoted = (text: string): string => `"${text.replaceAll('\\', '\\\\').replaceAll('"', '\\"').replaceAll('\n', '\\n').replace(UNSEEN, space => `\\u{${space.codePointAt(0)!.toString(16).toUpperCase()}}`)}"`

/** Words of Swift, and what every view has. */
export const WORDS: ReadonlySet<string> = new Set(('as associatedtype await break case catch class continue default defer deinit do else enum extension fallthrough false fileprivate for func guard if import in init inout internal is let nil operator precedencegroup private protocol public repeat rethrows return self static struct subscript super switch throw throws true try typealias var where while'
  + ' body').split(' '))
/** What an author called something, as a name in Swift. */
export const nameFor = (called: string): string | undefined => { const name = camel(called); return name !== undefined && WORDS.has(name) ? `${name}View` : name }

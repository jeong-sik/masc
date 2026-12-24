import { getOperationAST } from 'graphql/utilities/getOperationAST.js'
import { Kind } from 'graphql/language/kinds.js'
import { parse } from 'graphql/language/parser.js'
import type { SelectionSetNode } from 'graphql/language/ast.js'
import documents from '../__generated__/persisted-documents.json'

/** Which operations can ask for a given Query field? Walk only the root
 * selection, including fragments and aliases. A document-id request has
 * the same name as its text fallback. */
export function queriesSelecting(field: string) {
  const names = new Set<string>()
  for (const text of Object.values(documents)) {
    const document = parse(text, { noLocation: true })
    const operation = getOperationAST(document)
    if (operation?.operation !== 'query' || !operation.name) continue
    const fragments = new Map<string, SelectionSetNode>()
    for (const definition of document.definitions) {
      if (definition.kind === Kind.FRAGMENT_DEFINITION) {
        fragments.set(definition.name.value, definition.selectionSet)
      }
    }
    function selects(set: SelectionSetNode): boolean {
      return set.selections.some(selection => {
        switch (selection.kind) {
          case Kind.FIELD: return selection.name.value === field
          case Kind.INLINE_FRAGMENT: return selects(selection.selectionSet)
          case Kind.FRAGMENT_SPREAD: {
            const fragment = fragments.get(selection.name.value)
            if (!fragment) throw new Error(`Missing fragment ${selection.name.value}`)
            return selects(fragment)
          }
        }
      })
    }
    if (selects(operation.selectionSet)) names.add(operation.name.value)
  }
  if (names.size === 0) throw new Error(`No Relay query selects Query.${field}`)
  return (operation: string | null) => operation !== null && names.has(operation)
}

import documents from '../__generated__/persisted-documents.json'

const texts: Readonly<Record<string, string>> = documents

/**
 * The text Relay persisted for an operation artifact: the value under the
 * artifact's id in persisted-documents.json (persistConfig in package.json).
 * The artifact itself carries no text.
 */
export function persistedText(artifact: {
  readonly params: { readonly id: string | null; readonly name: string }
}): string {
  const { id, name } = artifact.params
  const text = id === null ? undefined : texts[id]
  if (text === undefined) throw new Error(`persisted-documents.json has no text for ${name}`)
  return text
}

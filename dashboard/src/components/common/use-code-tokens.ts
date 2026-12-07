import { html } from '../../lib/html'
import { useEffect, useState } from 'react'
import type { CodeToken } from './code-highlighter'

export interface CodeTokenRows {
  /** One token row per line of the source. */
  readonly rows: readonly (readonly CodeToken[])[]
  readonly className: (kind: CodeToken['kind']) => string | null
}

interface Loaded {
  readonly source: string
  readonly rawLang: string
  readonly value: CodeTokenRows
}

/**
 * `source` lexed in the language `rawLang` names. The highlighter loads as
 * its own chunk, so this is `null` until it arrives, when `rawLang` is
 * `null`, and when no language owns the tag.
 */
export function useCodeTokens(source: string, rawLang: string | null): CodeTokenRows | null {
  const [loaded, setLoaded] = useState<Loaded | null>(null)
  useEffect(() => {
    if (rawLang === null) return undefined
    let active = true
    void import('./code-highlighter').then((mod) => {
      if (!active) return
      const parsed = mod.parseCodeLanguageTag(rawLang)
      if (parsed === null) return
      setLoaded({
        source,
        rawLang,
        value: { rows: mod.tokenizeCodeLines(source, parsed), className: mod.tokenClassName },
      })
    })
    return () => {
      active = false
    }
  }, [source, rawLang])
  // Tokens lexed for an earlier source or language are not this one's.
  return loaded !== null && loaded.source === source && loaded.rawLang === rawLang ? loaded.value : null
}

/** Line `index` as token spans, or as plain text until its tokens arrive. */
export function codeLineContent(tokens: CodeTokenRows | null, index: number, line: string) {
  const row = tokens === null ? undefined : tokens.rows[index]
  if (tokens === null || row === undefined) return line
  return row.map((token, ti) => {
    const cls = tokens.className(token.kind)
    return cls === null ? token.text : html`<span key=${ti} className=${cls}>${token.text}</span>`
  })
}

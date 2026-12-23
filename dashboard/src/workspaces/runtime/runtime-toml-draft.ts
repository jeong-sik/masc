/**
 * The text of runtime.toml as somebody left it in the raw editor, for as long as the tab and the session last. The editor
 * goes away with every other section of the settings, and the text waits here, as the edits of the fields do in
 * `settings-drafts.ts`. The browser asks before a reload or a closed tab loses it.
 */

import { signal } from '@preact/signals-react'
import type { RuntimeTomlCurrentSource } from '../../api/dashboard-runtime'
import { sessionEpoch } from '../../core/auth'

export interface RuntimeSource extends RuntimeTomlCurrentSource {
  readonly generation: number
}

export interface RuntimeTomlDraft {
  /** The file the text was written on. */
  readonly base: RuntimeSource
  readonly text: string
}

export const runtimeTomlDraft = signal<RuntimeTomlDraft | null>(null)

sessionEpoch.subscribe(() => {
  runtimeTomlDraft.value = null
})

export const isUnsaved = (draft: RuntimeTomlDraft | null): boolean => draft !== null && draft.text !== draft.base.source_text

window.addEventListener('beforeunload', (event) => {
  if (!isUnsaved(runtimeTomlDraft.peek())) return
  event.preventDefault()
  event.returnValue = ''
})

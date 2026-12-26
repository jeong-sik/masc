import { holdUnsaved } from '../../core/unsaved'

// Music Studio drafts kept across shell navigation within the authenticated workspace.
// An unsaved draft lives only in this map, so leaving the page warns while one is held,
// including when another project is open or the Music Studio is not mounted.
const recoverable = new Map<string, unknown>()
const unsaved = new Set<string>()
let lastProject: string | undefined

holdUnsaved({
  isHeld: () => unsaved.size > 0,
  forget: () => {
    recoverable.clear()
    unsaved.clear()
    lastProject = undefined
  },
})

export function rememberMusicDraft(id: string, snapshot: unknown, isUnsaved: boolean): void {
  recoverable.set(id, snapshot)
  if (isUnsaved) unsaved.add(id)
  else unsaved.delete(id)
  lastProject = id
}

export function recallMusicDraft(id: string): unknown {
  return recoverable.get(id)
}

export function lastMusicProject(): string | undefined {
  return lastProject
}

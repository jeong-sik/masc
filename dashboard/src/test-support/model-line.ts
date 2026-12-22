import type { Change } from '../workspaces/models/changes'
import type { ModelSettings } from '../workspaces/models/model-types'
import type { SaveAnswer } from '../workspaces/models/save'

/** What the line of edits of the Models screen asks of the server. It answers what the test tells it, over settings the test can move on. */
export function fakeLineServer(first: ModelSettings) {
  const sent: { readonly revision: string; readonly changes: readonly unknown[] }[] = []
  const answers: (() => SaveAnswer)[] = []
  const server = {
    held: first,
    now: first,
    sent,
    next(answer: () => SaveAnswer) { answers.push(answer) },
    /** Saves what comes next, and has these settings from then on. */
    saves(settings: ModelSettings, undo: readonly unknown[] = []) {
      answers.push(() => {
        server.now = settings
        return { kind: 'saved', revision: settings.revision, undo, warnings: [] }
      })
    },
    stored: () => Promise.resolve(server.held),
    reread: (): Promise<ModelSettings | null> => { server.held = server.now; return Promise.resolve(server.held) },
    save: (revision: string, changes: readonly Change[] | readonly unknown[]) => {
      sent.push({ revision, changes })
      const answer = answers.shift()
      if (!answer) throw new Error('the test did not say how this save is answered')
      return Promise.resolve(answer())
    },
  }
  return server
}

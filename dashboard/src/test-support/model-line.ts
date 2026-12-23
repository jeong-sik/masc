import { signal } from '@preact/signals-react'
import type { Change } from '../workspaces/models/changes'
import type { ModelSettings } from '../workspaces/models/model-types'
import type { SaveAnswer } from '../workspaces/models/save'

type Answer = () => SaveAnswer | Promise<SaveAnswer>

/** What the save line of the Models screen asks of the server. It answers what the test tells it, over settings the test can move on. */
export function fakeLineServer(first: ModelSettings) {
  const answers: Answer[] = []
  const waiting: ((settings: ModelSettings) => void)[] = []
  const server = {
    /** The settings the screen has read. */
    held: signal(first),
    /** The settings the server has. */
    now: first,
    /** Nothing can be read from it. */
    isAway: false,
    sent: [] as { readonly revision: string; readonly changes: readonly unknown[] }[],
    next(answer: Answer) { answers.push(answer) },
    /** Saves what comes next, and has these settings from then on. Without `undo` it cannot be taken back. */
    saves(settings: ModelSettings, undo: readonly unknown[] | null = null) {
      answers.push(() => {
        server.now = settings
        return { kind: 'saved', revision: settings.revision, undo, warnings: [] }
      })
    },
    /** Takes what comes next, and answers it once the test says so. */
    holds() {
      let land = (_: SaveAnswer): void => { throw new Error('nothing was sent') }
      answers.push(() => new Promise<SaveAnswer>((resolve) => { land = resolve }))
      return (answer: SaveAnswer, settings: ModelSettings = server.now) => {
        server.now = settings
        land(answer)
      }
    },
    /** Starts over with these settings. */
    begin(settings: ModelSettings) {
      server.held.value = settings
      server.now = settings
      server.isAway = false
      server.sent = []
      answers.length = 0
    },
    /** It can be read again, and its settings come in. */
    comesBack() {
      server.isAway = false
      server.held.value = server.now
      for (const hear of waiting.splice(0)) hear(server.now)
    },
    stored: () => Promise.resolve(server.held.peek()),
    nextRead: () => new Promise<ModelSettings>((resolve) => { waiting.push(resolve) }),
    reread: (): Promise<ModelSettings | null> => {
      if (server.isAway) return Promise.resolve(null)
      server.held.value = server.now
      return Promise.resolve(server.now)
    },
    save: (revision: string, changes: readonly Change[] | readonly unknown[]): Promise<SaveAnswer> => {
      server.sent.push({ revision, changes })
      const answer = answers.shift()
      if (!answer) throw new Error('the test did not say how this save is answered')
      return Promise.resolve(answer())
    },
  }
  return server
}

/**
 * What the operator typed and sent in Runtime → Prompts, per prompt.
 *
 * - Kept outside the tab. Picking another prompt unmounts the detail, and
 *   leaving Prompts for another Runtime tab unmounts the whole tab; an answer
 *   that arrives then still lands here. Coming back shows the draft, the
 *   request still in flight, or what the server answered.
 * - A draft remembers the text it was typed over. Once the prompt has another
 *   one, the detail shows the two beside each other before the draft is saved.
 * - One request per prompt is in flight at a time, whichever button sent it.
 * - A refusal or an unknown outcome is always told in a toast, and stays on
 *   that prompt's edit view. Whether the operator can see the edit view (a
 *   narrow screen hides one pane, another prompt or tab may be open) is not
 *   guessed.
 * - Scoped to one session epoch, like the preset write state. A new session
 *   starts empty. A request still in flight then has no answer anyone reads,
 *   so the operator is told that, without naming the prompt.
 * - A page reload drops it all, so the browser asks before one while a draft is held.
 */

import { signal } from '@preact/signals-react'
import { sessionEpoch } from '../../core'
import { holdUnsaved } from '../../core/unsaved'
import { pushShellToast } from '../../shell/shell-state'

export interface PromptDraft {
  readonly text: string
  /** `PromptItem.revision` of the text it was typed over. */
  readonly revision: string
}

export type PromptWriteAct = 'save' | 'delete'

/** A request for one prompt: in flight, refused with the reason, or sent with no answer to read. */
export type PromptWrite =
  | { readonly kind: 'sending' }
  | { readonly kind: 'refused'; readonly act: PromptWriteAct; readonly why: string }
  | { readonly kind: 'unknown'; readonly why: string }

export type PromptWriteEnd = Exclude<PromptWrite, { readonly kind: 'sending' }>

/** What the operator reads about a request that wrote nothing, or that nobody knows the end of. */
export function writeEndText(end: PromptWriteEnd): string {
  switch (end.kind) {
    case 'refused':
      return `${end.act === 'save' ? '저장하지' : '저장한 글을 지우지'} 못했습니다: ${end.why}`
    case 'unknown':
      return `결과를 알 수 없습니다 (${end.why}).`
  }
}

export interface PromptEdits {
  readonly epoch: number
  readonly drafts: ReadonlyMap<string, PromptDraft>
  readonly writes: ReadonlyMap<string, PromptWrite>
}

const emptyEdits = (epoch: number): PromptEdits => ({ epoch, drafts: new Map(), writes: new Map() })

const edits = signal<PromptEdits>(emptyEdits(sessionEpoch.peek()))
holdUnsaved({
  isHeld: () => edits.peek().drafts.size > 0,
  forget: () => {
    if ([...edits.peek().writes.values()].some(w => w.kind === 'sending')) {
      pushShellToast('세션이 바뀌어서 보내던 프롬프트 요청의 결과를 확인하지 못했습니다. 목록을 다시 확인해 주세요.', 'warning')
    }
    edits.value = emptyEdits(sessionEpoch.peek())
  },
})

/** The edits of `epoch`, or none when the session moved on. */
export function promptEditsFor(epoch: number): PromptEdits {
  const current = edits.value
  return current.epoch === epoch ? current : emptyEdits(epoch)
}

function withEntry<V>(map: ReadonlyMap<string, V>, key: string, value: V | undefined): ReadonlyMap<string, V> {
  const next = new Map(map)
  if (value === undefined) next.delete(key)
  else next.set(key, value)
  return next
}

export function setPromptDraft(epoch: number, key: string, draft: PromptDraft | undefined): void {
  const current = edits.peek()
  if (current.epoch !== epoch) return
  edits.value = { ...current, drafts: withEntry(current.drafts, key, draft) }
}

/** Marks a request for `key` in flight; false when one already is, or the session moved on. */
export function beginPromptWrite(epoch: number, key: string): boolean {
  const current = edits.peek()
  if (current.epoch !== epoch || current.writes.get(key)?.kind === 'sending') return false
  edits.value = { ...current, writes: withEntry(current.writes, key, { kind: 'sending' }) }
  return true
}

/** Ends the request for `key`: `undefined` leaves no note, and a draft that was saved is dropped. */
export function finishPromptWrite(epoch: number, key: string, end: PromptWriteEnd | undefined, dropDraft: boolean): void {
  const current = edits.peek()
  if (current.epoch !== epoch) return
  edits.value = {
    ...current,
    writes: withEntry(current.writes, key, end),
    drafts: dropDraft ? withEntry(current.drafts, key, undefined) : current.drafts,
  }
}

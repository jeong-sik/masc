/**
 * Shared SSOT wire decoders for HITL tool-approval and Keeper Ask payloads
 * consumed across Shell (`shell-state`), Pulse (`pulse-data`), and Work Inbox (`inbox-tab`).
 */

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function asNonEmptyString(value: unknown): string | null {
  if (typeof value !== 'string') return null
  const trimmed = value.trim()
  return trimmed.length > 0 ? trimmed : null
}

function asFiniteNumber(value: unknown): number | null {
  return typeof value === 'number' && Number.isFinite(value) ? value : null
}

const CLOSED_ASK_STATES = new Set([
  'answered',
  'resolved',
  'closed',
  'withdrawn',
  'expired',
  'cancelled',
])

/**
 * Closed-set SSOT check for whether a raw Keeper Ask row is still open.
 * - If `row.resolution.state` is present, only `'open'` is considered open.
 * - Otherwise, `row.state` is open unless it is in `CLOSED_ASK_STATES`.
 */
export function isOpenKeeperAskRow(row: Record<string, unknown>): boolean {
  if (isRecord(row.resolution) && typeof row.resolution.state === 'string') {
    const normalized = row.resolution.state.trim().toLowerCase()
    return normalized === '' || normalized === 'open'
  }
  if (typeof row.state === 'string') {
    const normalized = row.state.trim().toLowerCase()
    return normalized === '' || normalized === 'open' || !CLOSED_ASK_STATES.has(normalized)
  }
  return true
}

export interface DecodedKeeperAskChoiceWire {
  readonly choiceId: string
  readonly label: string
  readonly description: string | null
}

export interface DecodedKeeperAskQuestionWire {
  readonly questionId: string
  readonly header: string
  readonly prompt: string
  readonly mode: 'single' | 'multi'
  readonly allowFreeText: boolean
  readonly freeTextHint: string | null
  readonly choices: readonly DecodedKeeperAskChoiceWire[]
}

export interface DecodedKeeperAskWire {
  readonly askId: string
  readonly keeper: string
  readonly askedAt: number | null
  readonly context: string | null
  readonly promptSummary: string | null
  readonly questionCount: number
  readonly questions: readonly DecodedKeeperAskQuestionWire[]
  readonly revision: string
}

export type DecodedKeeperAsksResult =
  | { readonly ok: true; readonly asks: readonly DecodedKeeperAskWire[] }
  | { readonly ok: false; readonly error: string }

/**
 * Shared SSOT decoder for `/api/v1/keepers/asks` consumed across Shell, Pulse, and Inbox.
 * Requires `{ asks: [...] }`, filters closed asks via `isOpenKeeperAskRow`, and never
 * fabricates a missing `keeper` identity.
 */
export function decodeKeeperAsksWire(raw: unknown): DecodedKeeperAsksResult {
  if (!isRecord(raw) || !Array.isArray(raw.asks)) {
    return { ok: false, error: 'Keeper 질문 응답에서 질문 목록을 확인할 수 없습니다.' }
  }
  const asks: DecodedKeeperAskWire[] = []
  for (const row of raw.asks) {
    if (!isRecord(row)) continue
    if (!isOpenKeeperAskRow(row)) continue
    const askId = asNonEmptyString(row.ask_id)
    const keeper = asNonEmptyString(row.keeper)
    if (!askId || !keeper) continue

    const rawQuestions = Array.isArray(row.questions) ? row.questions : []
    const questions: DecodedKeeperAskQuestionWire[] = []
    let fallbackQuestionPrompt: string | null = null
    for (const q of rawQuestions) {
      if (!isRecord(q)) continue
      const qPrompt = asNonEmptyString(q.prompt)
      if (!fallbackQuestionPrompt && qPrompt) fallbackQuestionPrompt = qPrompt
      const qid = asNonEmptyString(q.question_id)
      const prompt = asNonEmptyString(q.prompt)
      if (!qid || !prompt) continue
      const mode = q.mode === 'multi' ? 'multi' : q.mode === 'single' ? 'single' : null
      if (mode === null) continue
      const ft = isRecord(q.free_text) ? q.free_text : null
      const choices: DecodedKeeperAskChoiceWire[] = []
      if (Array.isArray(q.choices)) {
        for (const c of q.choices) {
          if (!isRecord(c)) continue
          const cid = asNonEmptyString(c.choice_id)
          const label = asNonEmptyString(c.label)
          if (!cid || !label) continue
          choices.push({ choiceId: cid, label, description: asNonEmptyString(c.description) })
        }
      }
      questions.push({
        questionId: qid,
        header: typeof q.header === 'string' && q.header.trim() ? q.header : qid,
        prompt,
        mode,
        allowFreeText: ft?.allowed === true,
        freeTextHint: ft ? asNonEmptyString(ft.hint) : null,
        choices,
      })
    }

    const askedAt = asFiniteNumber(row.asked_at)
    const revision =
      asNonEmptyString(row.revision)
      ?? (typeof row.revision === 'number' && Number.isFinite(row.revision)
        ? String(row.revision)
        : `a-${askedAt ?? 0}`)
    const promptSummary =
      asNonEmptyString(row.summary)
      ?? asNonEmptyString(row.title)
      ?? asNonEmptyString(row.prompt)
      ?? questions[0]?.prompt
      ?? fallbackQuestionPrompt
    asks.push({
      askId,
      keeper,
      askedAt,
      context: asNonEmptyString(row.context),
      promptSummary,
      questionCount: Math.max(1, rawQuestions.length),
      questions,
      revision,
    })
  }
  return { ok: true, asks }
}

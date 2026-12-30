import { getNodeValue, parseTree, type ParseError } from 'jsonc-parser'
import { hasDuplicateKeys } from '../../components/common/approval-payload-view'
import { isRecord } from '../../lib/type-guards'
import { asNonEmptyString } from '../../lib/json-coerce'

/** A call an `[[outside_text]]` rule of the Patchbay holds. The Gate queues it
 *  under an operation of its own; the tool it holds is inside the request. */
export interface OutsideTextQuestion {
  /** Null when the request could not be read. */
  readonly tool: string | null
  readonly effect: string | null
  /** The held call's own arguments, as the JSON text the request carries. */
  readonly args: string | null
  /** Where the text in the conversation came from, in the reader's words. */
  readonly sources: readonly string[]
}

const sourceLabels: Readonly<Record<string, string>> = {
  slack_account: 'Slack',
  discord_account: 'Discord',
  masc_person: 'masc 사용자',
  operator_console: '운영자 화면',
  bot_app: '봇',
  web_domain: '웹',
  addon_output: 'Add-on',
  workspace: '작업 공간 파일',
  unknown: '글쓴이 미확인',
}

const operations: ReadonlySet<string> = new Set(['outside_text', 'outside_text_auto'])

function parse(inputJson: string | null): unknown {
  if (inputJson === null) return null
  const errors: ParseError[] = []
  const root = parseTree(inputJson, errors, {
    disallowComments: true,
    allowTrailingComma: false,
    allowEmptyContent: false,
  })
  if (!root || errors.length > 0 || root.type !== 'object' || hasDuplicateKeys(root)) return null
  return getNodeValue(root)
}

export function outsideTextQuestion(operation: string, inputJson: string | null): OutsideTextQuestion | null {
  if (!operations.has(operation)) return null
  const input = parse(inputJson)
  if (!isRecord(input)) return { tool: null, effect: null, args: null, sources: [] }
  return {
    tool: asNonEmptyString(input.tool),
    effect: asNonEmptyString(input.effect),
    args: asNonEmptyString(input.arguments),
    sources: Array.isArray(input.sources)
      ? input.sources.flatMap((source: unknown) => {
        const kind = asNonEmptyString(source)
        return kind === null ? [] : [sourceLabels[kind] ?? kind]
      })
      : [],
  }
}

export interface OutsideTextEnvelope {
  readonly held: OutsideTextQuestion | null
  readonly input: string | null
  readonly original: string | null
  readonly whole: { readonly masked: string; readonly original: string | null } | null
}

/** Resolves an `outside_text` / `outside_text_auto` Gate envelope into its held call's
 *  arguments, matching original arguments, and whole envelope for disclosure. */
export function resolveOutsideTextEnvelope(
  operation: string,
  maskedInput: string | null,
  originalInput: string | null,
  preparsed?: OutsideTextQuestion | null,
): OutsideTextEnvelope {
  const held = preparsed !== undefined ? preparsed : outsideTextQuestion(operation, maskedInput)
  const args = held?.args ?? null
  if (args === null || maskedInput === null) {
    return { held, input: maskedInput, original: originalInput, whole: null }
  }
  return {
    held,
    input: args,
    original: outsideTextQuestion(operation, originalInput)?.args ?? originalInput,
    whole: { masked: maskedInput, original: originalInput },
  }
}

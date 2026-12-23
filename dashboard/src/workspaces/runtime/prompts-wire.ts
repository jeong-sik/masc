/**
 * The prompt catalog as the server sends it, and the answer to an override.
 *
 * - `Query.prompts` lists every registered prompt
 *   (`Prompt_registry.list_prompt_items`); `prompts-tab.ts` reads the answer. The server resolves which text is in
 *   force (`source`) and whether the prompt is one an operator writes
 *   (`operator_surface`); the screen reads those words and decides neither.
 * - `POST /api/v1/prompts` with `set` or `clear` answers with the text now in
 *   force for that key.
 *
 * An unknown word is refused: a fourth source or a third surface is a
 * server change the screen has to learn, not a value to show as one it knows.
 */

import type { PromptAuthoringIssuesSchema } from '../../api/schemas/prompt-authoring'
import { Schema } from '../../lib/wire-schema'

const PromptSourceSchema = Schema.Literal('override', 'file', 'missing')

export interface PromptEntry {
  readonly key: string
  readonly category: string
  readonly description: string
  /** `primary`: a prompt an operator writes whole. `fragment`: a piece the server fills into a larger text. */
  readonly operator_surface: 'primary' | 'fragment'
  readonly source: PromptSource
  readonly effective: string
  readonly file_value: string | null
  readonly override_value: string | null
  readonly file_path: string | null
  /** The default this override replaced has changed since the override was saved. */
  readonly override_default_moved: boolean
  readonly required_file: boolean
  /** OCaml `String.length` of the text in force: bytes, not characters. */
  readonly char_count: number
  readonly template_variables: readonly string[]
  readonly authoring_issues: Schema.Schema.Type<typeof PromptAuthoringIssuesSchema>
}

export interface PromptCatalog {
  readonly prompts: readonly PromptEntry[]
  /** The overrides saved on disk that this server process does not apply, and why. */
  readonly held_back: readonly { readonly key: string; readonly bytes: number; readonly reason: string }[]
}

const CuratorRefreshSchema = Schema.Union(
  Schema.Struct({ status: Schema.Literal('queued') }),
  Schema.Struct({ status: Schema.Literal('no_owner') }),
  Schema.Struct({ status: Schema.Literal('unavailable'), detail: Schema.String }),
)

const OverrideAppliedSchema = Schema.Struct({
  ok: Schema.Literal(true),
  message: Schema.String,
  key: Schema.String,
  source: PromptSourceSchema,
  effective: Schema.String,
  /** Present as a value only for a prompt the Workspace Memory curator reads. */
  curator_refresh: Schema.NullOr(CuratorRefreshSchema),
})

export type PromptSource = Schema.Schema.Type<typeof PromptSourceSchema>
export type CuratorRefresh = Schema.Schema.Type<typeof CuratorRefreshSchema>
export type OverrideApplied = Schema.Schema.Type<typeof OverrideAppliedSchema>

export type PromptOverrideRequest =
  | { readonly action: 'set'; readonly key: string; readonly value: string }
  | { readonly action: 'clear'; readonly key: string }

export const decodeOverrideApplied = Schema.decodeUnknownSync(OverrideAppliedSchema)

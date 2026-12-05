/**
 * Runtime → Add-ons: the inputs a declaration file names, beside the inputs its worker runs with, and the one
 * entry an admin puts in, moves or takes out (`POST /api/v1/lane-addons/declaration/edit`,
 * `Lane_addon_binding_edit`).
 *
 * The file is ahead of the worker from a save until the server applies it, and stays ahead when the server
 * refuses the connection. So the two are read separately and matched by the whole entry: an input the file moved
 * to another producer is one the file holds and another the worker still holds.
 *
 * The server edits the text. Nothing here knows TOML, and nothing here decides whether a connection is valid.
 */

import { apiMutate } from '../../core'
import { err, ok, type Result } from '../../lib/result'
import { expectRequiredStringField, expectWireRecord, isJsonRecord } from '../../lib/wire-decode'
import { decodeInput, modulesOf, type Rack, type RackInput } from './addon-rack'

export const DECLARATION_EDIT_PATH = '/api/v1/lane-addons/declaration/edit'

/** Where an input stands: in the file and the worker alike, in the file only, or in the worker only. */
export type InputStanding = 'applied' | 'file_only' | 'worker_only'

export interface InputRow {
  readonly standing: InputStanding
  readonly input: RackInput
}

/** One value with its object keys in order, so two entries with the same fields read the same. */
function canonical(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(canonical)
  if (!isJsonRecord(value)) return value
  return Object.fromEntries(Object.keys(value).sort().map((key) => [key, canonical(value[key])]))
}

function sourcesOf(what: string, binding: unknown): Result<readonly unknown[], string> {
  if (!isJsonRecord(binding)) return err(`${what} binding is not an object`)
  return Array.isArray(binding.sources) ? ok(binding.sources) : err(`${what} binding.sources is not a list`)
}

/**
 * The file's inputs in the file's order, then the inputs only the worker holds. `workerBinding` is null when no
 * worker record states a binding, and then every input of the file is the file's alone.
 */
export function inputRowsOf(fileBinding: unknown, workerBinding: unknown): Result<readonly InputRow[], string> {
  const fileSources = sourcesOf('the file\'s', fileBinding)
  if (!fileSources.ok) return fileSources
  const workerSources = workerBinding === null ? ok<readonly unknown[]>([]) : sourcesOf('the worker\'s', workerBinding)
  if (!workerSources.ok) return workerSources
  const keyOf = (entry: unknown): string => JSON.stringify(canonical(entry))
  const inFile = new Set(fileSources.value.map(keyOf))
  const inWorker = new Set(workerSources.value.map(keyOf))
  const rows: InputRow[] = []
  for (const entry of fileSources.value) {
    const input = decodeInput(entry)
    if (!input.ok) return input
    rows.push({ standing: inWorker.has(keyOf(entry)) ? 'applied' : 'file_only', input: input.value })
  }
  for (const entry of workerSources.value) {
    if (inFile.has(keyOf(entry))) continue
    const input = decodeInput(entry)
    if (!input.ok) return input
    rows.push({ standing: 'worker_only', input: input.value })
  }
  return ok(rows)
}

/** An output a module can be joined to. `outputId` null is the producer's whole completed output. */
export interface InputCandidate {
  readonly installationId: string
  readonly outputId: string | null
}

/**
 * What a module of `runId` can be joined to: every other module of that run with a running worker this dashboard
 * can read, its whole output first and then each named port. The server joins outputs only inside one run.
 */
export function inputCandidatesOf(moduleId: string, runId: string, rack: Rack): readonly InputCandidate[] {
  return modulesOf(rack).flatMap((module): readonly InputCandidate[] => {
    const installationId = module.installationId
    if (module.id === moduleId || module.runId !== runId || !module.live || installationId === null) return []
    if (module.wiring === null || !module.wiring.ok) return []
    return [{ installationId, outputId: null }, ...module.wiring.value.outputs.map((outputId) => ({ installationId, outputId }))]
  })
}

export const candidateKey = (candidate: InputCandidate): string => JSON.stringify([candidate.installationId, candidate.outputId])
export const candidateLabel = (candidate: InputCandidate): string =>
  candidate.outputId === null ? `${candidate.installationId} · 출력 전체` : `${candidate.installationId} / ${candidate.outputId}`

/** A source id for a new wire to the candidate that no input of the file has. The admin may type another. */
export function suggestedSourceId(candidate: InputCandidate, taken: readonly string[]): string {
  const base = candidate.outputId === null ? candidate.installationId : `${candidate.installationId}-${candidate.outputId}`
  if (!taken.includes(base)) return base
  let suffix = 2
  while (taken.includes(`${base}-${suffix}`)) suffix += 1
  return `${base}-${suffix}`
}

export type InputChange =
  /** A new `lane_output` input; the server refuses an id the file holds. */
  | { readonly kind: 'add_source'; readonly sourceId: string; readonly to: InputCandidate }
  /** The input with this id reads the candidate from now on; the server refuses an id the file does not hold. */
  | { readonly kind: 'replace_source'; readonly sourceId: string; readonly to: InputCandidate }
  | { readonly kind: 'remove_source'; readonly sourceId: string }

/** The fields of a `lane_output` source, as `Lane_addon_sources` reads them. */
function laneOutputFields(to: InputCandidate): Record<string, string> {
  return {
    kind: 'lane_output',
    installation_id: to.installationId,
    ...(to.outputId === null ? {} : { output_id: to.outputId }),
    selection: 'latest_completed',
  }
}

export function changeBody(change: InputChange): Record<string, unknown> {
  return change.kind === 'remove_source'
    ? { kind: change.kind, source_id: change.sourceId }
    : { kind: change.kind, source_id: change.sourceId, fields: laneOutputFields(change.to) }
}

/** Why the server did not answer an edited text. `uneditable_form` is a file to edit by hand. */
export interface EditRefusal {
  readonly code: 'source_exists' | 'no_such_source' | 'uneditable_form' | 'other'
  readonly message: string
  /** The request was dropped because the session moved on; nothing is to be shown. */
  readonly stale: boolean
}

const REFUSAL_CODES = ['source_exists', 'no_such_source', 'uneditable_form'] as const

/** The declaration text with the change applied. The server reads no file for this and writes none. */
export async function requestEditedText(sourceText: string, change: InputChange): Promise<Result<string, EditRefusal>> {
  const res = await apiMutate<string>('POST', DECLARATION_EDIT_PATH, { source_text: sourceText, change: changeBody(change) }, {
    decode: (raw) => expectRequiredStringField(expectWireRecord(raw, `POST ${DECLARATION_EDIT_PATH}`), 'source_text', `POST ${DECLARATION_EDIT_PATH}`),
  })
  if (res.ok) return ok(res.value)
  const code = REFUSAL_CODES.find((known) => known === res.error.code) ?? 'other'
  return err({ code, message: res.error.message, stale: res.error.kind === 'aborted' || res.error.kind === 'epoch_stale' })
}

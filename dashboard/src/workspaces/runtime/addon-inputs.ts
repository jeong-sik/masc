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
  /** The whole entry as it was read. A change to an input the file holds names it, so it is not made to another. */
  readonly entry: string
}

/** One value with its object keys in order, so two entries with the same fields read the same. */
function canonical(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(canonical)
  if (!isJsonRecord(value)) return value
  return Object.fromEntries(Object.keys(value).sort().map((key) => [key, canonical(value[key])]))
}

const entryOf = (raw: unknown): string => JSON.stringify(canonical(raw))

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
  const inFile = new Set(fileSources.value.map(entryOf))
  const inWorker = new Set(workerSources.value.map(entryOf))
  const rows: InputRow[] = []
  for (const raw of fileSources.value) {
    const input = decodeInput(raw)
    if (!input.ok) return input
    const entry = entryOf(raw)
    rows.push({ standing: inWorker.has(entry) ? 'applied' : 'file_only', input: input.value, entry })
  }
  for (const raw of workerSources.value) {
    const entry = entryOf(raw)
    if (inFile.has(entry)) continue
    const input = decodeInput(raw)
    if (!input.ok) return input
    rows.push({ standing: 'worker_only', input: input.value, entry })
  }
  return ok(rows)
}

/** The whole entry the file holds under this source id; null when it holds none, or the binding is not one to read. */
export function fileEntryOf(fileBinding: unknown, sourceId: string): string | null {
  const sources = sourcesOf('the file\'s', fileBinding)
  if (!sources.ok) return null
  const held = sources.value.find((raw) => isJsonRecord(raw) && raw.source_id === sourceId)
  return held === undefined ? null : entryOf(held)
}

/** An output a module can be joined to. `outputId` null is the producer's whole completed output. */
export interface InputCandidate {
  readonly installationId: string
  readonly outputId: string | null
}

/**
 * What a module of `runId` can be joined to: every other installation of that run whose worker runs, as the rack's
 * lamp says, and whose record this dashboard can read. Its whole output comes first, then each named port. The
 * server joins outputs only inside one run. `installationId` is the module's own, which is never offered to itself.
 */
export function inputCandidatesOf(installationId: string | null, runId: string, rack: Rack): readonly InputCandidate[] {
  const offered = new Map<string, InputCandidate>()
  for (const module of modulesOf(rack)) {
    const producer = module.installationId
    if (producer === null || producer === installationId || module.runId !== runId) continue
    if (!module.live || module.lamp !== 'on' || module.wiring === null || !module.wiring.ok) continue
    for (const outputId of [null, ...module.wiring.value.outputs]) {
      const candidate = { installationId: producer, outputId }
      // Two records under one installation id offer the same outputs once.
      if (!offered.has(candidateKey(candidate))) offered.set(candidateKey(candidate), candidate)
    }
  }
  return [...offered.values()]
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
  /**
   * The input with this id reads the candidate from now on. `shown` is the entry the admin was looking at: the
   * request names only the id, so the change is made only while the file still holds that very entry.
   */
  | { readonly kind: 'replace_source'; readonly sourceId: string; readonly to: InputCandidate; readonly shown: string }
  | { readonly kind: 'remove_source'; readonly sourceId: string; readonly shown: string }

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

/** Why the server did not answer an edited text. */
export interface EditRefusal {
  /** The server does not edit this text line by line: the file is one to edit by hand. */
  readonly uneditableForm: boolean
  readonly message: string
  /** The request was dropped because the session moved on; nothing is to be shown. */
  readonly stale: boolean
}

/** The declaration text with the change applied. The server reads no file for this and writes none. */
export async function requestEditedText(sourceText: string, change: InputChange): Promise<Result<string, EditRefusal>> {
  const res = await apiMutate<string>('POST', DECLARATION_EDIT_PATH, { source_text: sourceText, change: changeBody(change) }, {
    decode: (raw) => expectRequiredStringField(expectWireRecord(raw, `POST ${DECLARATION_EDIT_PATH}`), 'source_text', `POST ${DECLARATION_EDIT_PATH}`),
  })
  if (res.ok) return ok(res.value)
  return err({
    uneditableForm: res.error.code === 'uneditable_form',
    message: res.error.message,
    stale: res.error.kind === 'aborted' || res.error.kind === 'epoch_stale',
  })
}

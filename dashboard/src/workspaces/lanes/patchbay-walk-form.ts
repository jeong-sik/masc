/**
 * The form an operator writes a walk's declaration in, and the form that starts a new walk. Both offer what the
 * server says a `[[walks]]` table may hold (`PatchbayWalkVocabulary`): the tools, the memory modes and the
 * Keepers a walk may borrow. Neither checks the walk laws. The server checks them when a patch that is switched
 * on is saved, and the rack shows what it refuses.
 *
 * A walk's id is its address in the patch's cables, so the form that starts a walk asks for it and the form
 * that edits a walk shows it and leaves it as written.
 */

import { useState, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { validatePatchSlug } from '../../lib/patchbay-slug'
import { humanToolName, type PatchbayWalk, type PatchbayWalkVocabulary } from '../../patchbay/patchbay-model'
import { OrderField } from './patchbay-judges'
import { WALK_CARD_TEXT, carriesBetweenSites, memoryText, walkMemory } from './patchbay-walk-card'
import './patchbay-walk-card.css'

/** A new walk starts reading no memory, so nothing the Keeper remembers reaches an answer until the operator chooses it. */
const NEW_WALK_MEMORY = 'none'

export function newWalk(id: string, keeper: string): PatchbayWalk {
  return { id, keeper, tools: [], memory: NEW_WALK_MEMORY, review: null, sites: [], runtime: null, instructions: '' }
}

/** The keys of a walk the form writes. The id is not one of them. */
export type WalkChange = Partial<Pick<PatchbayWalk, 'keeper' | 'tools' | 'memory' | 'review' | 'sites' | 'runtime' | 'instructions'>>

export const WALK_FORM_TEXT = {
  newWalk: '새 walk',
  id: 'walk ID',
  create: '만들기',
  cancel: '취소',
  idNotSlug: 'ID는 영문 소문자와 숫자로 64자까지 씁니다. 하이픈은 글자 사이에 하나씩만 넣습니다.',
  idTaken: '이 패치에 같은 ID의 walk가 있습니다.',
  noHostKeeper: 'walk를 맡을 운영 Keeper가 없습니다.',
  keeperNotHost: '운영 Keeper 목록에 없습니다. 운영 Keeper가 아니면 패치를 켤 수 없습니다.',
  reviewerNone: '없음',
  sitesPlaceholder: 'docs.example.com, news.example.com',
  runtimeOfKeeper: 'Keeper가 쓰는 순서',
  instructionsPlaceholder: '이 walk가 무엇을 어떻게 답할지 적으세요.',
} as const

export type WalkIdProblem = 'not_slug' | 'taken'

/** Why `raw` cannot be the id of a new walk of a patch whose walks have `takenIds`; null when it can. */
export function walkIdProblem(raw: string, takenIds: readonly string[]): WalkIdProblem | null {
  if (!validatePatchSlug(raw)) return 'not_slug'
  if (takenIds.includes(raw)) return 'taken'
  return null
}

function idProblemText(problem: WalkIdProblem): string {
  switch (problem) {
    case 'not_slug':
      return WALK_FORM_TEXT.idNotSlug
    case 'taken':
      return WALK_FORM_TEXT.idTaken
  }
}

/** `values` with `extra` in front when it is not one of them: a select must hold the value the patch has. */
function withValue(values: readonly string[], extra: string | null): readonly string[] {
  return extra === null || values.includes(extra) ? values : [extra, ...values]
}

export interface WalkCreateFormProps {
  /** The id the form starts with. */
  readonly suggestedId: string
  /** The ids of the walks the patch already declares. */
  readonly takenIds: readonly string[]
  readonly hostKeepers: readonly string[]
  readonly onCreate: (walk: PatchbayWalk) => void
  readonly onCancel: () => void
}

export function WalkCreateForm(props: WalkCreateFormProps) {
  const [id, setId] = useState(props.suggestedId)
  const [keeper, setKeeper] = useState(props.hostKeepers[0] ?? null)
  const [problem, setProblem] = useState<WalkIdProblem | null>(null)
  const submit = (e: SyntheticEvent) => {
    e.preventDefault()
    if (keeper === null) return
    const typed = id.trim()
    const found = walkIdProblem(typed, props.takenIds)
    if (found !== null) {
      setProblem(found)
      return
    }
    props.onCreate(newWalk(typed, keeper))
  }
  return html`
    <form className="pb-walk-form pb-walk-form--new" data-testid="pb-walk-create-form" onSubmit=${submit}>
      <span className="pb-walk-card-label">${WALK_FORM_TEXT.newWalk}</span>
      ${keeper === null
        ? html`<p className="pb-walk-card-note" role="note">${WALK_FORM_TEXT.noHostKeeper}</p>`
        : html`
          <div className="pb-walk-form-rows">
            <label className="pb-walk-form-row">
              <span>${WALK_FORM_TEXT.id}</span>
              <input
                type="text"
                className="pb-quiet-input mono"
                data-testid="pb-walk-create-id"
                autoFocus=${true}
                value=${id}
                aria-invalid=${problem !== null}
                onInput=${(e: SyntheticEvent<HTMLInputElement>) => {
                  setId(e.currentTarget.value)
                  setProblem(null)
                }}
              />
            </label>
            <label className="pb-walk-form-row">
              <span>${WALK_CARD_TEXT.keeper}</span>
              <select
                className="pb-dsl-select"
                data-testid="pb-walk-create-keeper"
                value=${keeper}
                onChange=${(e: SyntheticEvent<HTMLSelectElement>) => setKeeper(e.currentTarget.value)}
              >
                ${props.hostKeepers.map((name) => html`<option key=${name} value=${name}>${name}</option>`)}
              </select>
            </label>
          </div>
          ${problem !== null && html`
            <p className="pb-walk-card-warning" role="alert" data-testid="pb-walk-create-problem">${idProblemText(problem)}</p>
          `}
        `}
      <div className="pb-walk-form-actions">
        ${keeper !== null && html`
          <button type="submit" className="pb-btn pb-btn--primary" data-testid="pb-walk-create-submit">${WALK_FORM_TEXT.create}</button>
        `}
        <button type="button" className="pb-btn" data-testid="pb-walk-create-cancel" onClick=${props.onCancel}>${WALK_FORM_TEXT.cancel}</button>
      </div>
    </form>
  `
}

/** The host names in `text`, written with commas or spaces between them. The server says which it cannot take. */
export function sitesIn(text: string): readonly string[] {
  return text.split(/[\s,]+/).filter((name) => name !== '')
}

export interface WalkFormProps {
  readonly walk: PatchbayWalk
  /** Every walk of the patch that declares `walk`, `walk` included: the reviewer is chosen among the others. */
  readonly walks: readonly PatchbayWalk[]
  readonly vocabulary: PatchbayWalkVocabulary
  readonly onChange: (change: WalkChange) => void
}

export function WalkForm(props: WalkFormProps) {
  const { walk, walks, vocabulary, onChange } = props
  const keepers = withValue(vocabulary.hostKeepers, walk.keeper)
  const tools = walk.tools.reduce((all, name) => withValue(all, name), vocabulary.tools)
  const memories = withValue(vocabulary.memories, walk.memory)
  const others = walks.filter((other) => other.id !== walk.id).map((other) => other.id)
  const reviewers = withValue(others, walk.review)
  const opensSites = walk.sites.length > 0 || walk.tools.some((name) => vocabulary.siteTools.includes(name))
  const sites = walk.sites.join(', ')
  const toggleTool = (name: string, held: boolean) =>
    onChange({ tools: held ? [...walk.tools, name] : walk.tools.filter((tool) => tool !== name) })
  const fieldId = (key: string) => `pb-walk-form-${walk.id}-${key}`
  return html`
    <div className="pb-walk-form" role="group" aria-label=${`walk ${walk.id} 설정`} data-testid=${`pb-walk-form-${walk.id}`}>
      <div className="pb-walk-form-rows">
        <label className="pb-walk-form-row">
          <span>${WALK_CARD_TEXT.keeper}</span>
          <select
            className="pb-dsl-select"
            data-testid=${fieldId('keeper')}
            value=${walk.keeper}
            onChange=${(e: SyntheticEvent<HTMLSelectElement>) => onChange({ keeper: e.currentTarget.value })}
          >
            ${keepers.map((name) => html`<option key=${name} value=${name}>${name}</option>`)}
          </select>
        </label>
        <div className="pb-walk-form-row" role="group" aria-label=${WALK_CARD_TEXT.tools}>
          <span>${WALK_CARD_TEXT.tools}</span>
          <span className="pb-walk-form-checks">
            ${tools.length === 0 && WALK_CARD_TEXT.none}
            ${tools.map((name) => html`
              <label key=${name} className="pb-walk-form-check" title=${name}>
                <input
                  type="checkbox"
                  data-testid=${fieldId(`tool-${name}`)}
                  checked=${walk.tools.includes(name)}
                  onChange=${(e: SyntheticEvent<HTMLInputElement>) => toggleTool(name, e.currentTarget.checked)}
                />
                ${humanToolName(name)}
              </label>
            `)}
          </span>
        </div>
        <label className="pb-walk-form-row">
          <span>${WALK_CARD_TEXT.memory}</span>
          <select
            className="pb-dsl-select"
            data-testid=${fieldId('memory')}
            value=${walk.memory}
            onChange=${(e: SyntheticEvent<HTMLSelectElement>) => onChange({ memory: e.currentTarget.value })}
          >
            ${memories.map((value) => html`<option key=${value} value=${value}>${memoryText(walkMemory(value))}</option>`)}
          </select>
        </label>
        <label className="pb-walk-form-row">
          <span>${WALK_CARD_TEXT.reviewer}</span>
          <select
            className="pb-dsl-select"
            data-testid=${fieldId('review')}
            value=${walk.review ?? ''}
            onChange=${(e: SyntheticEvent<HTMLSelectElement>) =>
              onChange({ review: e.currentTarget.value === '' ? null : e.currentTarget.value })}
          >
            <option value="">${WALK_FORM_TEXT.reviewerNone}</option>
            ${reviewers.map((id) => html`<option key=${id} value=${id}>${id}</option>`)}
          </select>
        </label>
        ${opensSites && html`
          <label className="pb-walk-form-row">
            <span>${WALK_CARD_TEXT.sites}</span>
            <input
              key=${sites}
              type="text"
              className="pb-quiet-input mono"
              data-testid=${fieldId('sites')}
              placeholder=${WALK_FORM_TEXT.sitesPlaceholder}
              defaultValue=${sites}
              onBlur=${(e: SyntheticEvent<HTMLInputElement>) => {
                const written = sitesIn(e.currentTarget.value)
                if (written.join(', ') !== sites) onChange({ sites: written })
              }}
            />
          </label>
        `}
        <${OrderField}
          order=${walk.runtime}
          unset=${WALK_FORM_TEXT.runtimeOfKeeper}
          className="pb-walk-form-row"
          testId=${fieldId('runtime')}
          onChange=${(runtime: string | null) => onChange({ runtime })}
        />
      </div>
      ${!vocabulary.hostKeepers.includes(walk.keeper) && html`
        <p className="pb-walk-card-warning" role="note" data-testid=${fieldId('keeper-note')}>
          ${walk.keeper} · ${WALK_FORM_TEXT.keeperNotHost}
        </p>
      `}
      ${walkMemory(walk.memory).kind === 'digest' && html`
        <p className="pb-walk-card-warning" role="note" data-testid=${`pb-walk-card-memory-warning-${walk.id}`}>
          ${WALK_CARD_TEXT.memoryDigestWarning}
        </p>
      `}
      ${carriesBetweenSites(walk) && html`
        <p className="pb-walk-card-warning" role="note" data-testid=${`pb-walk-card-sites-warning-${walk.id}`}>
          ${WALK_CARD_TEXT.sitesCarryWarning}
        </p>
      `}
      ${walk.review !== null && !walks.some((other) => other.id === walk.review) && html`
        <p className="pb-walk-card-warning" role="note" data-testid=${fieldId('review-note')}>
          ${walk.review} · ${WALK_CARD_TEXT.reviewerUndeclared}
        </p>
      `}
      <label className="pb-walk-form-instructions">
        <span>${WALK_CARD_TEXT.instructions}</span>
        <textarea
          rows="6"
          data-testid=${fieldId('instructions')}
          placeholder=${WALK_FORM_TEXT.instructionsPlaceholder}
          value=${walk.instructions}
          onInput=${(e: SyntheticEvent<HTMLTextAreaElement>) => onChange({ instructions: e.currentTarget.value })}
        ></textarea>
      </label>
    </div>
  `
}

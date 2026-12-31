/**
 * What one walk of the open patch declares: the Operator Keeper it borrows, the tools it holds, whether it
 * reads that Keeper's memory, its instructions, and the same of the walk that reviews its answers. The card
 * shows the patch as the server sent it. It holds no run state and edits nothing.
 *
 * A walk runs on the event a cable brings and holds only the tools its declaration names. The card lists
 * each one and says when there are none. A walk that reads the memory digest can put a fact from
 * the owner's conversations into its answer. The card warns of that under the memory row.
 *
 * A reviewer is run by the walk it reviews and takes no cable: the server refuses a patch that plugs one into
 * its jacks. It has no card of its own, so the card of the walk it reviews shows its declaration too.
 */

import type { MouseEvent as ReactMouseEvent } from 'react'
import { html } from '../../lib/html'
import { humanToolName, type PatchbayCable, type PatchbayWalk } from '../../patchbay/patchbay-model'
import './patchbay-walk-card.css'

/** The walk's `memory` key. The server sends the key's value as text; a value this screen does not know is
 *  kept as sent and read as neither of the two it knows. */
export type WalkMemory =
  | { readonly kind: 'none' }
  | { readonly kind: 'digest' }
  | { readonly kind: 'unknown'; readonly value: string }

export function walkMemory(value: string): WalkMemory {
  switch (value) {
    case 'none':
      return { kind: 'none' }
    case 'digest':
      return { kind: 'digest' }
    default:
      return { kind: 'unknown', value }
  }
}

export interface WalkTool {
  /** The name the patch file gives the tool. */
  readonly name: string
  /** The name the rack's tool cards give it. */
  readonly label: string
}

export interface WalkDeclaration {
  readonly id: string
  readonly keeper: string
  /** In the order declared. */
  readonly tools: readonly WalkTool[]
  readonly memory: WalkMemory
  readonly sites: readonly string[]
  /** Null when the walk runs on its Keeper's model order. */
  readonly runtime: string | null
  /** Null when the walk has no instructions. */
  readonly instructions: string | null
}

/** The walk a walk names as its reviewer. `declaration` is null when the patch declares no walk of that id. */
export interface WalkReviewer {
  readonly id: string
  readonly declaration: WalkDeclaration | null
}

export interface WalkCardFacts {
  readonly walk: WalkDeclaration
  /** Null when the walk names no reviewer. */
  readonly reviewer: WalkReviewer | null
}

function declarationOf(walk: PatchbayWalk): WalkDeclaration {
  return {
    id: walk.id,
    keeper: walk.keeper,
    tools: walk.tools.map((name) => ({ name, label: humanToolName(name) })),
    memory: walkMemory(walk.memory),
    sites: walk.sites,
    runtime: walk.runtime,
    instructions: walk.instructions.trim() === '' ? null : walk.instructions,
  }
}

/** `walks` is every walk of the patch, `walk` included: its reviewer is read from them. */
export function walkCardFacts(walk: PatchbayWalk, walks: readonly PatchbayWalk[]): WalkCardFacts {
  const reviewer = walk.review === null ? undefined : walks.find((other) => other.id === walk.review)
  return {
    walk: declarationOf(walk),
    reviewer: walk.review === null
      ? null
      : { id: walk.review, declaration: reviewer === undefined ? null : declarationOf(reviewer) },
  }
}

/** Whether something of the patch names the walk as its reviewer: another walk, or a cable that carries a Keeper's
 *  answer back to the channel. Such a walk is in use though no cable touches it. */
export function isReviewer(
  walk: PatchbayWalk,
  walks: readonly PatchbayWalk[],
  cables: readonly Pick<PatchbayCable, 'review'>[],
): boolean {
  return walks.some((other) => other.id !== walk.id && other.review === walk.id)
    || cables.some((cable) => cable.review === walk.id)
}

/** Whether the walk does nothing but review: something of the patch names it as its reviewer (`isReviewer`), and
 *  it names none itself. A patch that is switched off is not held to the walk laws, so a walk may review itself, or
 *  be reviewed while it reviews; neither is such a walk, and each keeps a card of its own. */
export function onlyReviews(
  walk: PatchbayWalk,
  walks: readonly PatchbayWalk[],
  cables: readonly Pick<PatchbayCable, 'review'>[],
): boolean {
  return walk.review === null && isReviewer(walk, walks, cables)
}

export const WALK_CARD_TEXT = {
  keeper: 'Keeper',
  tools: '도구',
  memory: '기억',
  reviewer: '검토자',
  sites: '볼 사이트',
  runtime: '모델 순서',
  instructions: '지시문',
  none: '없음',
  memoryNone: '읽지 않음',
  memoryDigest: '기억 요약을 읽음',
  memoryDigestWarning: '기억 요약에는 Keeper 주인과 나눈 대화에서 나온 사실도 있습니다. 그 사실이 이 walk의 답에 섞일 수 있습니다.',
  sitesCarryWarning: '이 walk가 한 사이트에서 읽은 글이 다른 사이트의 주소나 검색어에 실려 나갈 수 있습니다.',
  reviewerUndeclared: '이 패치에 그 이름의 walk가 없습니다. 이대로는 패치를 켤 수 없습니다.',
} as const

/** Whether what a walk read on one site can go out by another way: a second site, or a tool beside the one that reads. */
export function carriesBetweenSites(walk: { readonly sites: readonly string[]; readonly tools: readonly unknown[] }): boolean {
  return walk.sites.length > 1 || (walk.sites.length === 1 && walk.tools.length > 1)
}

export function memoryText(memory: WalkMemory): string {
  switch (memory.kind) {
    case 'none':
      return WALK_CARD_TEXT.memoryNone
    case 'digest':
      return WALK_CARD_TEXT.memoryDigest
    case 'unknown':
      return memory.value
  }
}

function renderDeclaration(walk: WalkDeclaration) {
  return html`
    <dl className="pb-walk-card-rows">
      <div className="pb-walk-card-row">
        <dt>${WALK_CARD_TEXT.keeper}</dt>
        <dd>${walk.keeper}</dd>
      </div>
      <div className="pb-walk-card-row">
        <dt>${WALK_CARD_TEXT.tools}</dt>
        <dd>
          ${walk.tools.length === 0
            ? WALK_CARD_TEXT.none
            : walk.tools.map((tool, index) => html`
              <span key=${tool.name} title=${tool.name}>${index > 0 ? ', ' : ''}${tool.label}</span>
            `)}
        </dd>
      </div>
      <div className="pb-walk-card-row">
        <dt>${WALK_CARD_TEXT.memory}</dt>
        <dd data-memory=${walk.memory.kind}>${memoryText(walk.memory)}</dd>
      </div>
      ${walk.sites.length > 0 && html`
        <div className="pb-walk-card-row">
          <dt>${WALK_CARD_TEXT.sites}</dt>
          <dd>${walk.sites.join(', ')}</dd>
        </div>
      `}
      ${walk.runtime !== null && html`
        <div className="pb-walk-card-row">
          <dt>${WALK_CARD_TEXT.runtime}</dt>
          <dd>${walk.runtime}</dd>
        </div>
      `}
      ${walk.instructions === null && html`
        <div className="pb-walk-card-row">
          <dt>${WALK_CARD_TEXT.instructions}</dt>
          <dd>${WALK_CARD_TEXT.none}</dd>
        </div>
      `}
    </dl>
    ${walk.memory.kind === 'digest' && html`
      <p className="pb-walk-card-warning" role="note" data-testid=${`pb-walk-card-memory-warning-${walk.id}`}>
        ${WALK_CARD_TEXT.memoryDigestWarning}
      </p>
    `}
    ${carriesBetweenSites(walk) && html`
      <p className="pb-walk-card-warning" role="note" data-testid=${`pb-walk-card-sites-warning-${walk.id}`}>
        ${WALK_CARD_TEXT.sitesCarryWarning}
      </p>
    `}
    ${walk.instructions !== null && html`
      <details className="pb-walk-card-instructions" onClick=${(e: ReactMouseEvent<HTMLDetailsElement>) => e.stopPropagation()}>
        <summary>${WALK_CARD_TEXT.instructions}</summary>
        <p>${walk.instructions}</p>
      </details>
    `}
  `
}

export interface WalkCardProps {
  readonly walk: PatchbayWalk
  /** Every walk of the patch that declares `walk`, `walk` included. */
  readonly walks: readonly PatchbayWalk[]
}

export function WalkCard(props: WalkCardProps) {
  const { walk, reviewer } = walkCardFacts(props.walk, props.walks)
  return html`
    <div
      className="pb-walk-card"
      role="group"
      aria-label=${`walk ${walk.id} 설정`}
      data-testid=${`pb-walk-card-${walk.id}`}
    >
      ${renderDeclaration(walk)}
      <div
        className="pb-walk-card-reviewer"
        role="group"
        aria-label=${reviewer === null ? WALK_CARD_TEXT.reviewer : `${WALK_CARD_TEXT.reviewer} ${reviewer.id}`}
        data-testid=${`pb-walk-card-reviewer-${walk.id}`}
      >
        <span className="pb-walk-card-label">
          ${WALK_CARD_TEXT.reviewer}${reviewer !== null && html` · <strong>${reviewer.id}</strong>`}
        </span>
        ${reviewer === null && html`<span className="pb-walk-card-note">${WALK_CARD_TEXT.none}</span>`}
        ${reviewer !== null && reviewer.declaration === null && html`
          <span className="pb-walk-card-note">${WALK_CARD_TEXT.reviewerUndeclared}</span>
        `}
        ${reviewer !== null && reviewer.declaration !== null && renderDeclaration(reviewer.declaration)}
      </div>
    </div>
  `
}

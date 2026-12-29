/** 「내력」: how a design came to be, the newest first. */

import { memo, useEffect, useMemo, useRef, useState } from 'react'
import './design-story.css'
import { formatRelativeTime } from '../../lib/format-time'
import { html } from '../../lib/html'
import { designBoardPath, designDraftLink, designQuestionLink, type DesignDraftLinkOptions } from '../../routes/paths'
import { formatBytes } from '../settings/settings-number-format'
import type { Draft, Facet, Release, Round, Shot } from './design-answers'
import type { Board } from './design-board'
import { faceOf, frameLike, framesOf, shotOf, whyNoPicture } from './design-frames'
import { FACET_NAMES, personOf, Reasons, saidIn } from './design-hand'
import { Leaf, useNear, useTable } from './design-leaf'
import { frameLabel } from './design-look'
import { sayingOf } from './design-marks'
import { Note } from './design-note'
import type { Shelf } from './design-pictures'
import type { Left } from './design-pins'
import { glassOf } from './design-pinning'
import { DesignReaders } from './design-readers'
import { ReleaseFiles } from './design-release-files'
import { troubleIn, type Design } from './design-store'

/** What came later stands above. What came in the same second lies as the studio works: a draft, a question, a release. */
function storyOf({ drafts, rounds, releases }: Design) {
  return [
    ...releases.map(release => ({ kind: 'release' as const, at: release.at, release })),
    ...rounds.map(round => ({ kind: 'round' as const, at: round.at, round })),
    ...drafts.map(draft => ({ kind: 'draft' as const, at: draft.at, draft })),
  ].sort((one, other) => other.at - one.at)
}

function facesIn(round: Round) {
  const frame = frameLike(framesOf(round), window.innerWidth)?.name
  return round.order.map(draft => ({ draft, face: frame === undefined ? undefined : shotOf(round, draft, frame) }))
}

/** A draft or a release by its address. One of the same design goes by its number. */
const placeOf = (design: string, address: string) =>
  (address.startsWith(`${design}/`) ? `시안 ${address.slice(design.length + 1)}` : address)

/** A story can contain hundreds of revisions. Build each family and each
 *  set of notes once. Only the newest sibling other than this draft is shown. */
function indexStory(drafts: readonly Draft[], words: readonly Left[], width: number) {
  const faces = new Map<number, Shot | undefined>()
  const children = new Map<number, Draft[]>()
  const notes = new Map<number, Left[]>()
  for (const draft of drafts) {
    faces.set(draft.n, faceOf(draft, width))
    if (draft.from === null) continue
    const family = children.get(draft.from)
    if (family) family.push(draft)
    else children.set(draft.from, [draft])
  }
  for (const word of words) {
    if (word.way.kind !== 'kept') continue
    const group = notes.get(word.draft)
    if (group) group.push(word)
    else notes.set(word.draft, [word])
  }
  return { faces, children, notes }
}

function cardFor(draft: Draft, index: ReturnType<typeof indexStory>) {
  // The store lists drafts in descending number order, including partial pages.
  const family = draft.from === null ? [] : index.children.get(draft.from) ?? []
  const sibling = family[0] === draft ? family[1] : family[0]
  const { n, note, from, took, wears, who } = draft
  return {
    n, note, from, took, wears, who,
    age: formatRelativeTime(draft.at), missing: whyNoPicture(draft),
    face: index.faces.get(n),
    parent: from !== null && index.faces.has(from) ? { face: index.faces.get(from) } : undefined,
    branch: sibling && { n: sibling.n, count: family.length - 1 },
    children: index.children.get(n)?.length ?? 0,
    words: index.notes.get(n)?.map(({ key, frame, say, by }) => ({ key, frame, say, by })) ?? [],
  }
}

function sizeToContent(card: HTMLElement) {
  if (!card.hasAttribute('data-measured')) return
  card.removeAttribute('data-measured')
  card.style.removeProperty('contain-intrinsic-block-size')
}

// Read sizes from layout, without measuring every draft on the way out.
// Keep natural grid sizing for a first visit and for unmeasured cards.
function watchCards(table: HTMLElement) {
  const heights = new Map<HTMLElement, number>()
  const observer = new ResizeObserver(entries => {
    for (const entry of entries) {
      const height = entry.borderBoxSize?.[0]?.blockSize
      if (height && entry.target instanceof HTMLElement) heights.set(entry.target, height)
    }
  })
  for (const card of table.querySelectorAll('.db-drawn')) observer.observe(card)
  return () => {
    observer.disconnect()
    // A refresh or leaving this design also ends observation. Only a
    // retained, hidden history needs a place for each card on return.
    if (!table.isConnected || !table.hidden) return
    for (const [card, height] of heights) {
      if (!table.contains(card)) continue
      card.style.setProperty('contain-intrinsic-block-size', 'auto ' + height + 'px')
      card.setAttribute('data-measured', '')
    }
  }
}

// A new reading gives every draft a new object, even when only one
// card changed. Compare that card's display data, including relatives.
// The pictures subscribe independently in Leaf.
const Drawn = memo(function Drawn({ board, design, card: draft }: {
  board: Board; design: string; card: ReturnType<typeof cardFor>
}) {
  const { installationId, shelf } = board
  const { missing, branch, parent, children, words } = draft
  const link = (n: number, options?: DesignDraftLinkOptions) => `#${designDraftLink(installationId, design, n, options)}`
  // A memoized card keeps its element. When its contents change, clear
  // the saved height before the browser lays out the new notes or image.
  const ref = (card: HTMLLIElement | null) => { if (card) sizeToContent(card) }
  return html`
    <li className="db-drawn" ref=${ref}>
      <a className="db-leaves db-loose" href=${link(draft.n)} aria-label=${`시안 ${draft.n} 보기`}>
        <${Leaf} shelf=${shelf} shot=${draft.face} />
      </a>
      <div>
        <h2>시안 <b>${draft.n}</b></h2>
        ${missing !== null && html`<p>${missing}</p>`}
        ${draft.note !== '' && html`<${Note} text=${draft.note} />`}
        ${draft.from !== null && html`
          <div className="db-lineage">
            <a className="db-from" href=${link(draft.from)}>
              ${parent !== undefined && html`<span className="db-leaves db-loose"><${Leaf} shelf=${shelf} shot=${parent.face} /></span>`}
              시안 ${draft.from}에서 고침
            </a>
            <a className="db-branch-link" href=${link(draft.n, { compare: draft.from })} aria-label=${`시안 ${draft.n} · 시안 ${draft.from} 비교`}>
              앞 시안과 비교
            </a>
          </div>`}
        ${branch !== undefined && html`
          <div className="db-lineage db-branch">
            <span className="db-branch-badge">같은 바탕 갈래 · 형제 ${branch.count}개</span>
            <a className="db-branch-link" href=${link(draft.n, { compare: branch.n })}>
              형제 시안 ${branch.n} 비교
            </a>
          </div>`}
        ${children > 1 && html`
          <div className="db-lineage db-branch">
            <span className="db-branch-badge">여기서 갈래 ${children}개</span>
          </div>`}
        ${draft.wears !== null && html`<p>바탕은 ${placeOf(design, draft.wears)}에서</p>`}
        ${(Object.entries(draft.took) as [Facet, string][]).map(([facet, address]) => html`
          <p key=${facet} className="db-from">
            <i className="db-strap" data-facet=${facet}><span>${FACET_NAMES[facet]}</span></i> ${placeOf(design, address)}에서
          </p>`)}
        ${words.length > 0 && html`
          <ul className="db-remarks" aria-label="그림에 남긴 말">
            ${words.map(({ key, frame, say, by }) => {
              const glass = glassOf(say)
              const label = frameLabel(frame)
              return html`
                <li key=${key} className=${glass === undefined ? 'db-remark-quote-item' : undefined}>
                  <a
                    className=${`db-remark ${glass === undefined ? 'db-quote' : 'kp-pill'}`}
                    data-glass=${glass} data-by=${by === undefined ? undefined : 'keeper'}
                    href=${link(draft.n, { frame })}
                    aria-label=${`시안 ${draft.n} ${label} 화면 ${by === undefined ? '' : `${by}의 `}메모 보기: ${say}`}
                  >
                    <i aria-hidden="true" />
                    <span>${say}</span>
                    <small className="db-remark-frame">${by !== undefined && `${by} · `}${label}</small>
                  </a>
                </li>`
            })}
          </ul>`}
        <p className="db-quiet">${draft.who} · ${draft.age}</p>
      </div>
    </li>`
}, (previous, next) => previous.board === next.board && previous.design === next.design
  && JSON.stringify(previous.card) === JSON.stringify(next.card))

function Asked({ board: { installationId, shelf, counter }, round }: { board: Board; round: Round }) {
  const { answer, withdrawn } = round
  const link = `#${designQuestionLink(installationId, round)}`
  const band = (kind: 'this' | 'alike') => html`<i className="db-band"><b>${sayingOf(kind, round)}</b></i>`
  return html`
    <li className="db-across db-put">
      <a className="db-bundle" href=${link}>
        <span className="db-leaves" data-tied=${answer?.answer}>
          ${facesIn(round).map(({ draft, face }) => html`
            <${Leaf} key=${draft} shelf=${shelf} shot=${face}>
              <b className="db-number">시안 ${draft}</b>
              ${answer?.answer === 'this' && answer.draft === draft && band('this')}
            <//>`)}
          ${answer?.answer === 'alike' && band('alike')}
        </span>
        <strong>${round.question}</strong>
        <span className="db-quiet">${round.who} · ${formatRelativeTime(round.at)}</span>
      </a>
      <div>
        ${answer?.answer === 'none' && html`<p className="db-verdict">${sayingOf('none', round)}</p>`}
        ${answer !== null && html`<${Reasons} said=${saidIn(answer)} />`}
        ${withdrawn !== null && html`<p className="db-verdict">거둔 물음입니다</p><p className="db-quote">${withdrawn}</p>`}
        ${answer === null && withdrawn === null && (counter.waits(round)
          ? html`<a className="db-key" href=${link}>고르러 가기</a>`
          : html`<p>${counter.of(round).value.kind === 'recorded' ? '답을 맡겼습니다.' : '이미 닫힌 물음입니다.'}</p>`)}
      </div>
    </li>`
}

/** Fetches a release when it is asked for, and saves it as soon as it is here. */
function Download({ shelf, tar, name }: { shelf: Shelf; tar: string; name: string }) {
  const [tries, setTries] = useState(0)
  const link = useRef<HTMLAnchorElement>(null)
  const file = shelf.picture(tar).value
  const here = file.kind === 'here'
  useEffect(() => {
    if (tries === 0) return
    const drop = shelf.want([tar])
    shelf.retry()
    return drop
  }, [shelf, tar, tries])
  useEffect(() => {
    if (tries === 0 || !here) return
    // The button that asked for it is gone, and the focus with it.
    if (document.activeElement === document.body) link.current?.focus({ preventScroll: true })
    link.current?.click()
  }, [tries, here])

  if (here) return html`<a ref=${link} className="db-key db-whole" href=${file.url} download=${name}>전체 내려받기</a>`
  const coming = tries > 0 && file.kind === 'coming'
  return html`
    ${file.kind === 'failed' && html`<p role="alert">${file.say}</p>`}
    <button type="button" className="db-key db-whole" aria-disabled=${coming} onClick=${() => { if (!coming) setTries(tries + 1) }}>
      ${coming ? `내려받는 중 ${Math.floor(file.share * 100)}%` : '전체 내려받기'}
    </button>`
}

/** It says who chose the draft by the time it went out, and stays so. */
function Out({ board, design, release }: { board: Board; design: string; release: Release }) {
  const { installationId, shelf } = board
  const { version, draft, chosen, who, at, tar, bytes } = release
  return html`
    <li className="db-across">
      <div className="db-swing">
        <div className="db-version">
          <h2>${version}</h2>
          <a href=${`#${designDraftLink(installationId, design, draft)}`}>시안 ${draft} 비교</a>
        </div>
        <p>${chosen === null ? '고른 사람 없음' : `고른 사람: ${personOf(chosen.who)} · ${formatRelativeTime(chosen.at)}`}</p>
        <p className="db-quiet">${who} · ${formatRelativeTime(at)} 내보냄 · ${formatBytes(bytes)}</p>
        <div className="db-file-actions" key=${tar}>
          <${ReleaseFiles} line=${board.line} design=${design} release=${release} />
          <${Download} shelf=${shelf} tar=${tar} name=${`${design}-${version}.tar`} />
        </div>
      </div>
    </li>`
}

export function DesignStory({ board, design: name, shown }: { board: Board; design: string; shown: boolean }) {
  const { installationId, store, shelf } = board
  const { table, onScroll } = useTable(`${installationId}/${name}`, shown)
  const known = store.design(name).value
  const design = known.kind === 'known' ? known.value : undefined
  const words = design && board.pins.of(name)
  const width = window.innerWidth
  // Revisiting a design shows its last reading while the next one arrives.
  // Changes to the status and toolbar leave the cards and their links alone.
  // Each thumbnail and each answer still follows its own signal.
  const rows = useMemo(() => {
    if (!design) return
    const index = indexStory(design.drafts, words ?? [], width)
    const events = storyOf(design)
    const all = events.map(event => {
      switch (event.kind) {
        case 'draft': return html`<${Drawn} key=${`draft-${event.draft.n}`} board=${board} design=${name} card=${cardFor(event.draft, index)} />`
        case 'round': return html`<${Asked} key=${`round-${event.round.round}`} board=${board} round=${event.round} />`
        case 'release': return html`<${Out} key=${`release-${event.release.version}`} board=${board} design=${name} release=${event.release} />`
      }
    })
    // Close questions, file readers and downloads when leaving. Keep
    // the very same draft elements without rebuilding their index.
    const cards = events.length === design.drafts.length ? all : all.filter((_, i) => events[i]?.kind === 'draft')
    return { all, cards }
  }, [board, design, name, width, words])
  const story = (shown ? rows?.all : rows?.cards) ?? []
  const trouble = troubleIn(known)
  const whole = known.kind === 'known' && known.whole

  useEffect(() => shown ? store.watchDesign(name) : undefined, [store, name, shown])
  useNear(table, shelf, shown)
  useEffect(() => {
    if (!shown || !rows?.cards.length || !table.current || typeof ResizeObserver === 'undefined'
      || !globalThis.CSS?.supports?.('content-visibility', 'auto')
      || !CSS.supports('contain-intrinsic-block-size', 'auto 1px')) return
    return watchCards(table.current)
  }, [rows, table, shown])
  useEffect(() => {
    const root = table.current
    const room = root?.closest('.db-room')
    if (!root || !room || typeof ResizeObserver === 'undefined') return
    // A sidebar can change the grid width without resizing the window.
    // The room keeps its width even while the table is hidden.
    let width: number | undefined
    const resize = new ResizeObserver(([entry]) => {
      const next = entry?.contentRect.width
      if (!next || next === width) return
      if (width !== undefined) root.querySelectorAll<HTMLElement>('.db-drawn[data-measured]').forEach(sizeToContent)
      width = next
    })
    resize.observe(room)
    return () => resize.disconnect()
  }, [table])

  return html`
    <div ref=${table} className="db-table" hidden=${!shown} inert=${!shown && ['quiet','covered','parked'].includes((window as any).__mode)} onScroll=${onScroll}>
      <header className="db-title">
        <a className="db-sign db-back" href=${`#${designBoardPath(installationId)}`} aria-label="볼 것으로 돌아가기" title="볼 것">
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m15 5-7 7 7 7" /></svg>
        </a>
        <h1>${name}</h1>
      </header>
      ${shown && design !== undefined && html`<p>${design.brief}</p><${DesignReaders} board=${board} design=${design} />`}
      ${trouble !== undefined && html`
        <p role="alert">${trouble}</p>
        <button type="button" className="db-key" onClick=${board.refresh}>다시 읽기</button>`}
      <ol className="db-story" aria-label="내력, 새것부터">
        ${story}
      </ol>
      ${!whole && trouble === undefined && html`<p role="status">내력을 읽고 있습니다.</p>`}
      ${whole && story.length === 0 && html`<p role="status">아직 시안이 없습니다.</p>`}
    </div>`
}

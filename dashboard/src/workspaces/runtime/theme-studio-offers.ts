import { useEffect, useId, useRef, useState, type SyntheticEvent } from 'react'
import type { PaletteOfferProps } from '../../components/theme-choices'
import { describePaletteError, downloadPalette } from '../../components/palette-files'
import { PaletteSample } from '../../components/palette-maker'
import { authSession, canManageWorkspaceContent, sessionEpoch } from '../../core/auth'
import { extractObserverTopics, subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { THEMES } from '../../lib/appearance-names'
import { resolveCopy, type BilingualCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { paletteKey, paletteLabel } from '../../lib/local-palettes'
import { parsePalette, type LocalPalette } from '../../lib/palette-format'
import { samePaletteFile } from '../../lib/palette-storage'
import {
  contrastHidesArtwork, installPalette, unreadablePalettes, updateUserPrefs, userPrefs, userPrefsSaved,
} from '../../lib/user-prefs'
import { readLaneAddons } from './addon-address'
import { askOperator, currentAdmin } from './addon-operator'
import { appendOlder, paletteStudios, type PalettePage, type PaletteRejection, type Studio } from './theme-studio-results'
import { LANE_ADDONS_CACHE_KEY, LANE_ADDONS_CACHE_OPTIONS, type LaneAddonsPayload } from './types'
import './theme-studio-offers.css'

const REJECTIONS: Record<PaletteRejection, BilingualCopy> = {
  invalid_palette: { ko: '모델이 보낸 팔레트의 형식이나 색 대비가 맞지 않습니다.', en: 'The colours or format did not pass the palette checks.' },
  duplicate_id: { ko: '이미 쓴 ID여서 기존 팔레트를 유지했습니다.', en: 'That ID is in use. The original is unchanged.' },
  duplicate_palette: { ko: '바탕 그림과 색이 같은 팔레트가 이미 있습니다.', en: 'These colours and artwork are already in the collection.' },
  host_refused: { ko: '모델 응답을 받지 못했습니다. 설치에서 모델 연결을 확인하세요.', en: 'No model reply. Check the model on this installation.' },
  invalid_result: { ko: '응답을 읽지 못해 목록에 추가하지 않았습니다.', en: 'The reply could not be read. Nothing was added.' },
}

type LiveProps = PaletteOfferProps & { readonly epoch: number; readonly studio: Studio }

function Offer({ palette, epoch, onChoose }: PaletteOfferProps & { palette: LocalPalette; epoch: number }) {
  const { palettes, theme } = userPrefs.value
  const [rename, setRename] = useState('')
  const [error, setError] = useState('')
  const issueId = useId()
  const files = [...palettes, ...unreadablePalettes.value]
  const conflict = files.some(file => file.id === palette.id && !samePaletteFile(file, palette))
  const candidate = conflict ? { ...palette, id: rename } : palette
  const parsed = parsePalette(candidate)
  const existing = files.find(file => file.id === candidate.id)
  const saved = existing && samePaletteFile(existing, candidate)
  const selected = saved && theme === paletteKey(candidate)
  const issue = !parsed.ok ? describePaletteError(parsed.error)
    : existing && !saved ? describePaletteError('duplicate') : ''
  const showIssue = Boolean(rename && issue)
  const apply = () => {
    if (!currentAdmin(epoch) || issue || selected) return
    if (saved) updateUserPrefs({ theme: paletteKey(candidate) })
    else {
      const result = installPalette(candidate)
      if (!result.ok) return setError(describePaletteError(result.error))
    }
    setError('')
    if (userPrefsSaved.peek()) onChoose?.()
  }
  return html`
    <div className="ts-offer" role="group" aria-label=${paletteLabel(palette)}>
      <${PaletteSample} base=${palette.base} name=${palette.name} palette=${palette} />
      <div className="ts-meta">
        <strong><bdi>${palette.name}</bdi></strong>
        <span>${resolveCopy(THEMES[palette.base].name)} · <bdi dir="ltr">${palette.id}</bdi></span>
      </div>
      ${conflict && html`
        <label>
          ${resolveCopy({ ko: '같은 ID가 있습니다. 다른 ID로 저장하세요.', en: 'This ID is taken. Save under a new ID.' })}
          <input type="text" className="ap-input" dir="ltr" spellCheck=${false} value=${rename}
            aria-invalid=${showIssue ? 'true' : undefined}
            aria-describedby=${showIssue ? issueId : undefined}
            onInput=${(event: SyntheticEvent<HTMLInputElement>) => { setError(''); setRename(event.currentTarget.value) }} />
        </label>
        ${showIssue && html`<span id=${issueId} role="alert" className="ap-error">${issue}</span>`}
      `}
      <div className="ts-actions">
        <button type="button" className="btn-primary" disabled=${!!issue || selected} onClick=${apply}>
          ${resolveCopy(selected ? { ko: '선택됨', en: 'Selected' } : saved ? { ko: '적용', en: 'Apply' }
            : { ko: '저장하고 적용', en: 'Save and apply' })}
        </button>
        <button type="button" className="btn-ghost" onClick=${() => downloadPalette(palette)}>
          ${resolveCopy({ ko: '원본 받기', en: 'Download original' })}
        </button>
      </div>
      ${error && html`<span role="alert" className="ap-error">${error}</span>`}
      ${selected && !userPrefsSaved.value && html`<span role="alert" className="ap-error">
        ${resolveCopy({ ko: '현재 화면에만 적용했습니다. 설정을 저장하지 못했습니다.', en: 'Applied for now. Could not save this choice.' })}
      </span>`}
    </div>
  `
}

// Three rows at two columns. The server may fit more or fewer into a single reply.
const PAGE_SIZE = 6
const rackTopics: ReadonlySet<string> = new Set(LANE_ADDONS_CACHE_OPTIONS.topics)

interface Browsing {
  readonly page: PalettePage
  readonly total: number
  readonly starts: readonly number[]
  readonly index: number
}

function Offers({ studio, epoch, onChoose }: LiveProps) {
  const { collection, address } = studio
  const [browsing, navigate] = useState<Browsing | null>(null)
  const [fetching, setFetching] = useState<'ready' | 'loading' | 'failed'>('ready')
  const request = useRef<AbortController | null>(null)
  const panel = useRef<HTMLDivElement>(null)
  useEffect(() => () => { request.current?.abort() }, [])
  if (!collection) return null
  // Follow live arrivals until the reader asks for older palettes. The
  // worker appends at the front, so an older cursor keeps its original total.
  const { page, total, starts, index } = browsing ?? {
    page: collection, total: collection.total, starts: [0], index: 0,
  }
  const offset = starts[index]!
  const arrivals = collection.total - total
  // A byte-limited reply may end partway through a grid. Keep every visited
  // boundary so going back never borrows items from the following reply.
  const end = starts[index + 1] ?? Math.min(page.palettes.length, offset + PAGE_SIZE)
  const move = (next: number, loaded: PalettePage = page) => {
    navigate({ page: loaded, total, starts: next === starts.length ? [...starts, end] : starts, index: next })
    setFetching('ready')
    panel.current?.focus()
  }
  const showLatest = () => {
    request.current?.abort()
    request.current = null
    navigate(null)
    setFetching('ready')
    panel.current?.focus()
  }
  const more = async () => {
    if (request.current || !currentAdmin(epoch)) return
    if (end < page.palettes.length) return move(index + 1)
    if (page.before === null) return
    const controller = new AbortController()
    request.current = controller
    navigate({ page, total, starts, index })
    setFetching('loading')
    const response = await askOperator(epoch, address, {
      mode: 'invoke', arguments: { kind: 'palette_page', before: page.before },
    }, controller.signal)
    if (controller.signal.aborted) return
    request.current = null
    const next = response?.ok && appendOlder(page, total, response.value)
    if (!next) return setFetching('failed')
    move(index + 1, next)
  }
  return html`
    <div className="ts-pages" ref=${panel} tabIndex=${-1}>
      <div className="ts-selection">
        ${page.palettes.slice(offset, end).map(palette => html`
          <${Offer} key=${palette.id} palette=${palette} epoch=${epoch} onChoose=${onChoose} />
        `)}
      </div>
      ${(offset > 0 || end < total) && html`
        <div className="ts-actions">
          <button type="button" className="btn-ghost" disabled=${!offset || fetching === 'loading'}
            onClick=${() => move(index - 1)}>${resolveCopy({ ko: '이전', en: 'Previous' })}</button>
          <span role="status">${offset + 1}–${end} / ${total}</span>
          <button type="button" className="btn-ghost" disabled=${end === total || fetching === 'loading'}
            onClick=${more}>${resolveCopy(fetching === 'failed' ? { ko: '다시 읽기', en: 'Retry' }
              : { ko: '다음', en: 'Next' })}</button>
        </div>
      `}
      ${arrivals > 0 && html`
        <div className="ts-actions" aria-live="polite">
          <button type="button" className="btn-ghost" onClick=${showLatest}>
            ${resolveCopy({ ko: `새 팔레트 ${arrivals}개 보기`, en: arrivals === 1 ? 'Show 1 new palette' : `Show ${arrivals} new palettes` })}
          </button>
        </div>
      `}
      ${fetching === 'failed' && html`<p role="alert" className="ap-error">
        ${resolveCopy({ ko: '이전 팔레트를 읽지 못했습니다.', en: 'Could not load older palettes.' })}
      </p>`}
    </div>
  `
}

function Shelf(props: LiveProps) {
  const { collection, installation } = props.studio
  const [expanded, setExpanded] = useState(false)
  const latest = collection?.palettes[0]
  return html`
    <details className="ts-shelf" onToggle=${(e: SyntheticEvent<HTMLDetailsElement>) => setExpanded(e.currentTarget.open)}>
      <summary>
        <strong>${resolveCopy({ ko: '에이전트 팔레트', en: 'Agent palettes' })}${collection && ` · ${collection.total}`}</strong>
        ${latest && !contrastHidesArtwork.value && html`
          <span className="ts-inks" aria-hidden="true">
            ${[latest.background, latest.panel, latest.text, latest.accent, latest.action].map((color, index) =>
              html`<i key=${index} style=${{ backgroundColor: color }} />`)}
          </span>
        `}
        <bdi>${installation}</bdi>
      </summary>
      ${expanded && (!collection ? html`
        <p role="alert">${resolveCopy({ ko: '팔레트 목록을 확인할 수 없습니다.', en: 'Could not verify the palette collection.' })}</p>
      ` : html`
        <p role="status" className="ap-muted">
          ${collection.pending > 0 && resolveCopy({ ko: `응답 대기 ${collection.pending}건. `, en: `${collection.pending} pending. ` })}
          ${collection.rejection ? resolveCopy(REJECTIONS[collection.rejection])
            : resolveCopy(collection.total === 0
              ? { ko: '생성이 끝나면 여기에 팔레트가 쌓입니다.', en: 'Generated palettes will appear here.' }
              : { ko: '고른 팔레트만 이 브라우저에 저장합니다.', en: 'Only palettes you choose are saved in this browser.' })}
        </p>
        ${latest && html`<${Offers} ...${props} />`}
      `)}
    </details>
  `
}

export function ThemeStudioOffers({ onChoose }: PaletteOfferProps) {
  const epoch = sessionEpoch.value
  const allowed = canManageWorkspaceContent(authSession.value) && currentAdmin(epoch)
  const observed = resourceCache.observe<LaneAddonsPayload>(LANE_ADDONS_CACHE_KEY).value
  const outdated = observed.kind === 'value' && observed.stale && !observed.refreshError
  useEffect(() => {
    if (!allowed) return
    void readLaneAddons('mount')
    const recover = () => {
      if (currentAdmin(epoch)) void readLaneAddons('sse')
    }
    // Invalidation only marks an existing value stale. A failed or pending
    // first read also needs the next installation event to start a new read.
    const frames = subscribeObserverFrames(frame => {
      if (extractObserverTopics(frame).some(topic => rackTopics.has(topic))) recover()
    })
    const reconnect = subscribeObserverReconnect(recover)
    const resync = subscribeObserverResync(recover)
    return () => { frames(); reconnect(); resync() }
  }, [allowed, epoch])
  useEffect(() => {
    if (allowed && outdated && currentAdmin(epoch)) void readLaneAddons('sse')
  }, [allowed, epoch, outdated, observed])
  if (!allowed || observed.kind !== 'value' || observed.refreshError) return null
  return paletteStudios(observed.data).map(studio => html`
    <${Shelf} key=${JSON.stringify([epoch, studio.installation, studio.address])} studio=${studio} epoch=${epoch} onChoose=${onChoose} />
  `)
}

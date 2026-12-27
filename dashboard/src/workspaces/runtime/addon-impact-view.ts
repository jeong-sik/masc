import { useCallback } from 'react'
import { RefreshButton } from '../../components/primitives'
import { apiReadOnce } from '../../core/transport'
import { useFollowedReads } from '../../core/followed-reads'
import { html } from '../../lib/html'
import { patchbayPath } from '../../routes/paths'
import { useKeeperRead } from '../keepers/keeper-read'
import { AddonPage, type AddonPageReading } from './addon-page'
import {
  IMPACT_EFFECTS, IMPACT_KINDS, decodeInstallationImpact,
  type AddonImpact, type ImpactItem, type ImpactTarget,
} from './addon-impact'
import './addon-impact.css'

const kinds: Record<ImpactItem['kind'], string> = {
  input: '입력', output: '출력', action: '명령', tool: '도구',
  patch_in: '패치 입력', patch_out: '패치 출력', patch: '패치', consumer: '사용처',
  screen: '화면', page: '페이지', endpoint: '서버 주소', external: '외부 주소', storage: '저장소', capability: '권한과 기능',
}

type Mode = 'preview' | 'installed' | 'remove'
const headings: Record<Mode, Record<ImpactItem['effect'], string>> = {
  preview: { provided: '등록하면 생기는 기능', dependent: '함께 쓰는 항목', retained: '등록을 해제해도 남는 항목' },
  installed: { provided: '등록된 기능', dependent: '연결된 항목', retained: '등록을 해제해도 남는 항목' },
  remove: { provided: '사라지는 기능', dependent: '연결이 끊기는 항목 · 설정은 남음', retained: '남는 항목' },
}

export function ImpactChanges({ impact, mode, pages = [] }: {
  readonly impact: AddonImpact
  readonly mode: Mode
  readonly pages?: readonly AddonPageReading[]
}) {
  return html`
    <div className="la-changes" data-mode=${mode}>
      ${mode === 'preview' && impact.items.some(item => item.kind === 'patch_in' || item.kind === 'patch_out')
        && html`<p>패치 입력과 출력은 연결할 수 있는 단자입니다. 패치와 케이블은 Patchbay에서 따로 만듭니다.</p>`}
      ${!impact.complete && html`<p role="status">일부 항목만 확인했습니다. 목록에 없는 연결이 있을 수 있습니다.</p>`}
      ${impact.complete && !impact.items.length && html`<p>표시할 변경 사항이 없습니다.</p>`}
      ${mode === 'installed' && impact.complete && impact.items.length > 0
        && !impact.items.some(item => item.effect === 'dependent')
        && html`<p>조회한 설정에서 이 설치에 연결된 패치, 다른 플러그인, 구독, 예약을 찾지 못했습니다.</p>`}
      ${IMPACT_EFFECTS.map(effect => {
        const items = impact.items.filter(item => item.effect === effect)
        if (!items.length) return null
        return html`
          <section key=${effect} data-effect=${effect}>
            <h4>${headings[mode][effect]}</h4>
            <dl>
              ${IMPACT_KINDS.map(kind => {
                const changes = items.filter(item => item.kind === kind)
                if (!changes.length) return null
                return html`
                  <div key=${kind} data-kind=${kind}>
                    <dt>${kinds[kind]}</dt>
                    <dd>
                      ${changes.map(({ name, detail }, index) => html`
                        <span key=${kind === 'patch' ? name : index}>
                          ${kind === 'patch'
                            ? html`<a href=${`#${patchbayPath(name)}`}><bdi>${name}</bdi></a>`
                            : kind === 'page'
                              ? html`<${AddonPage} label=${detail ?? kinds.page} address=${name}
                                  current=${mode === 'installed' && effect === 'provided'
                                    && pages.some(page => page.label === detail && page.address === name)} />`
                              : html`<bdi>${name}</bdi>`}
                          ${detail && html`<small>${detail}</small>`}
                        </span>
                      `)}
                    </dd>
                  </div>
                `
              })}
            </dl>
          </section>
        `
      })}
    </div>
  `
}

const IMPACT_READS = ['lane_addon_impact'] as const

export function useInstallationImpact(
  mode: 'installed' | 'remove',
  { installation_id, source_revision, desired_revision }: ImpactTarget,
  wiring?: string | null,
) {
  // A confirmation opened during a detail read needs its own observation.
  // A shared GET could still be awaiting an answer from before the click.
  const fetcher = useCallback((signal: AbortSignal) =>
    apiReadOnce({
      method: 'GET', cache: 'no-store',
      path: `/api/v1/lane-addons/impact?installation_id=${encodeURIComponent(installation_id)}`,
    }, {
      signal, decode: raw => ({
        wiring, impact: decodeInstallationImpact(raw, { installation_id, source_revision, desired_revision }),
      }),
    }), [installation_id, source_revision, desired_revision, wiring])
  const read = useKeeperRead(fetcher, false, true, { retainOnError: false })
  useFollowedReads(IMPACT_READS, () => void read.refresh())
  // The installed panel is keyed by installation and run. Keep its links
  // mounted during a reread, but never use that older answer for removal.
  const loading = read.error === null && (!read.received || !read.data || read.data.wiring !== wiring)
  const data = read.error !== null || (mode === 'remove' && loading) ? null : read.data?.impact ?? null
  return { data, loading, error: read.error, refresh: read.refresh }
}

interface InstalledProps {
  readonly target: ImpactTarget
  readonly wiring: string | null
  readonly serving: boolean
  readonly pages: readonly AddonPageReading[]
}

export function InstalledChanges({ target, wiring, serving, pages }: InstalledProps) {
  const read = useInstallationImpact('installed', target, wiring)
  return html`
    <section className="la-impact" data-testid="addon-impact">
      <div className="la-topline">
        <h3>기능과 연결 · <bdi>${target.installation_id}</bdi></h3>
        <${RefreshButton} targetLabel="기능과 연결" reading=${read.loading} onRefresh=${read.refresh} />
      </div>
      ${!serving && html`<p>저장된 설정 기준입니다. 현재 실행 중인 기능은 확인되지 않았습니다.</p>`}
      ${read.error !== null
        ? html`<p role="status" className="la-notice">기능과 연결을 읽지 못했습니다. ${read.error}</p>`
        : read.data && html`<${ImpactChanges} mode="installed" impact=${read.data} pages=${serving ? pages : []} />`}
    </section>
  `
}

import { KeeperBadge } from '../../../components/keeper-badge'
import { html } from '../../../lib/html'
import type { PictureId } from '../../../lib/picture-names'
import type { Citation } from './guide'
import { findFocus, type Selection } from './narration'
import { participants, PLACES, PLACES_IN_ORDER, trail, type District, type Place, type RecordView, type Scene } from './scene'

export const VOICES = {
  glass: '유리 성당의 종지기', cult: '촛불을 지키는 등지기', btop: '관제실 당직자', machine: '기관실 정비사',
  ink: '산수화를 그리는 화공', news: '촛불일보 현장 기자', metro: '환승역 안내원', stitch: '조각보 장인',
  najeon: '자개 공방의 이야기꾼', city: '항구의 야간 안내자', samguk: '전장을 기록하는 사관', lodge: '심야 라디오 진행자',
  quiet: '숲길 해설자', dusk: '해 질 녘의 뱃사공', cloud: '클라우드 기록관', carbon: '카본 기록관',
} satisfies Record<PictureId, string>

const NAMES: Partial<Record<PictureId, Record<Place, string>>> = {
  news: { turn: '취재반', board: '독자란', memory: '자료실', task: '편집부', goal: '기획실', candle: '경제면' },
  samguk: { turn: '군영', board: '저잣거리', memory: '사고', task: '병영', goal: '대전', candle: '국고' },
  metro: { turn: '승강장', board: '광장', memory: '종착역', task: '차량기지', goal: '환승역', candle: '매표소' },
  lodge: { turn: '무대', board: '사연함', memory: '보관실', task: '분장실', goal: '연출실', candle: '매표소' },
}
const TOWN = { turn: '작업장', board: '광장', memory: '기록관', task: '공방', goal: '전망대', candle: '금고' }
const HARBOR = { ...TOWN, turn: '선착장', task: '조선소', goal: '등대' }

export function namesFor(id: PictureId) {
  return id === 'city' || id === 'dusk' ? HARBOR : NAMES[id] ?? TOWN
}

/** The guide gets the same legend as the pins, so a visitor can ask about
 * the wharf or the newsroom without knowing their data source names. */
export function legendFor(id: PictureId) {
  const names = namesFor(id)
  return PLACES_IN_ORDER.map(place => `${place}=${names[place]}`).join(', ')
}

export function report(district: District, place: Place) {
  if (district.reportRead) {
    const unit = place === 'turn' ? '명' : '건'
    return `${district.reportRead.records.length}${unit} · 갱신 중`
  }
  switch (district.state) {
    case 'unavailable': return '확인 불가'
    case 'loading': return '읽는 중'
    case 'stale': return '갱신 대기'
    case 'ready': {
      if (place === 'candle') return district.records[0]?.title ?? '원장 없음'
      const unit = place === 'turn' ? '명' : '건'
      return `${district.readGap ? '확인 ' : ''}${district.records.length}${unit}${district.outsideView ? '+' : ''}`
    }
  }
}

// The little silhouettes stand at the same points on every panorama.
// Highlights follow the explicit links a selected turn or task can travel.
const GLYPHS: Record<Place, string> = {
  turn: 'M3 21V9l5 3V7l6 4V3h4l2 18ZM7 17h2m4 0h3',
  board: 'M3 5h18v12H9l-5 4v-4H3ZM7 9h10m-10 4h6',
  memory: 'M2 8l10-6 10 6H2Zm3 3v7m5-7v7m4-7v7m5-7v7M2 21h20',
  task: 'M4 21V6h13l-3 4 3 4H4m0-10V2M2 21h7m3 0h10',
  goal: 'M8 21l2-11h4l2 11M8 10h8V6H8ZM7 6l5-4 5 4M2 8h3m14 0h3M6 21h12',
  candle: 'M6 21h12M8 21V11h8v10m-4-10V8m0 0q-5-1 0-7 5 7 0 7Z',
}

export interface View {
  readonly scene: Scene
  readonly picture: PictureId
  readonly pick: Selection | null
  readonly select: (pick: Selection | null) => void
}

export function choose(row: RecordView): Selection {
  return { place: row.place, key: row.key }
}

/** Enter the archive on one record. Following a moving lead is opt-in. */
export function openPlace(scene: Scene, place: Place): Selection {
  const first = scene[place].records[0]
  return place === 'memory' && first ? choose(first) : { place, key: null }
}

export function WorldMap({ scene, picture, pick, select, citation }: View & { citation: Citation | null }) {
  const focus = findFocus(scene, pick)
  const links = focus ? trail(scene, focus) : []
  const group = focus ? participants(scene, focus) : []
  const connected = [...links, ...group].map(link => link.place)
  const names = namesFor(picture)
  // The digest follows the latest preview. The people stay put while a
  // visitor reaches for one, even if another Keeper reports a token.
  const reading = pick?.place === 'memory'
  const cast = reading ? [] : [...scene.turn.records].sort((a, b) => a.title.localeCompare(b.title))
  const cited = citation && scene[citation.source.place].records.find(row => row.key === citation.source.key)
  return html`<section aria-label="세계 지도" data-reading=${reading}>
    <div className="wl-panorama">
      <svg className="wl-routes" viewBox="0 0 100 100" preserveAspectRatio="none" aria-hidden="true">
        ${connected.includes('turn') && connected.includes('task') &&
          html`<path d="M16 28 C16 64 24 46 24 72" />`}
        ${connected.includes('task') && connected.includes('goal') &&
          html`<path d="M24 72 Q36 99 50 72" />`}
      </svg>
      ${PLACES_IN_ORDER.map(place => {
        const district = scene[place]
        const caption = report(district, place)
        const linked = links.find(row => row.place === place) ?? group.find(row => row.place === place)
        const pending = !!district.reportRead
        return html`<button key=${place} type="button" className="wl-place" data-place=${place}
          data-lit=${district.records.length > 0} data-linked=${connected.includes(place)}
          aria-disabled=${pending}
          aria-pressed=${pick?.place === place}
          aria-description=${cited?.place === place ? `해설의 근거 ${citation?.number} · ${cited.title}` : undefined}
          aria-label=${`${names[place]} · ${PLACES[place]} · ${caption}`}
          onClick=${() => {
            if (pending) return
            if (cited?.place === place) select(choose(cited))
            else select(linked && pick?.place !== place ? choose(linked) : openPlace(scene, place))
          }}>
          ${cited?.place === place && html`<span className="wl-pin">근거 ${citation?.number}</span>`}
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d=${GLYPHS[place]} /></svg>
          <span><b>${names[place]}</b><small>${place !== 'candle' ? `${PLACES[place]} ${caption}`
            : district.records.length === 0 ? caption
              : html`<span className="wl-amount">${caption}</span><span className="wl-compact">Candle</span>`}</small></span>
        </button>`
      })}
    </div>
    ${!reading && html`<div className="wl-cast" role="group" aria-label="활동 중인 Keeper"
      aria-busy=${scene.turn.state === 'stale' || scene.turn.state === 'loading'}>
      ${cast.length === 0 && html`<small>${scene.turn.state === 'ready'
        ? scene.turn.note ?? '지금 활동 중인 Keeper가 없습니다.'
        : `Keeper 활동 · ${report(scene.turn, 'turn')}`}</small>`}
      ${cast.map(row => html`<button type="button" key=${row.key} aria-pressed=${focus?.key === row.key}
        className="wl-person" data-linked=${group.includes(row) || cited === row}
        aria-disabled=${!!scene.turn.reportRead} onClick=${() => {
          if (!scene.turn.reportRead) select(choose(row))
        }}>
        <span aria-hidden="true"><${KeeperBadge} variant="sigil" id=${row.title} size="md" /></span>
        <span><b>${row.title}</b><small>${row.line}</small></span>
      </button>`)}
    </div>`}
  </section>`
}

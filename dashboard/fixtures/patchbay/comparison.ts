import { useRef, useState, type ChangeEvent } from 'react'
import { flushSync } from 'react-dom'
import { previewTrigger } from '../../src/components/primitives/chat-preview-modal'
import { html } from '../../src/lib/html'
import { scenes, type Screens } from './screens'

const choices = scenes.flatMap(section => section.shots)
const devices = { desktop: '데스크톱', phone: '휴대폰' }
const layout = {
  name: '배선 배치', first: 'rack-shelves', second: 'rack-connected',
  hint: '같은 패치입니다. 작업 제출에서 mist로 가는 점선을 찾아보세요.',
}
const comparisons = [
  layout,
  { name: '편집 범위', first: 'rack-all-modules', second: 'rack-connected',
    hint: '전체 모듈에는 아직 연결하지 않은 moon도 보입니다. 좌우 배선에는 연결된 모듈만 남습니다.' },
  { name: '차단과 통과', first: 'guided-cable-blocked', second: 'guided-cable-open',
    hint: '통과 조건을 바꿨을 때 미리보기 결과가 어떻게 달라지는지 확인하세요.' },
  { name: '승인 후 실행', first: 'run-trace', second: 'run-continuation',
    hint: '승인된 도구가 언제 실행됐는지 후속 턴의 시간순 기록에서 확인하세요.' },
  { name: '작업별 심판', first: 'approval-tool-start', second: 'approval-tool-branches',
    hint: 'dawn이 다른 대화에 게시할 때는 channel-check가, 코드를 실행할 때는 새로 연결한 code-check가 검토합니다.' },
  { name: '한 작업 분리', first: 'approval-tool-split', second: 'approval-tool-separated',
    hint: '같은 대화에 게시만 reply-check로 옮깁니다. 다른 대화에 게시와 코드 실행은 기존 심판에게 남습니다.' },
  { name: '겹침 풀기', first: 'approval-tool-overlap', second: 'approval-tool-clear',
    hint: '두 선이 모두 맡은 ‘같은 대화에 게시’를 코드 실행 선에서 빼면 reply-check만 그 작업을 맡습니다.' },
]

export function Comparison({ source, active }: { source: HTMLElement; active: boolean }) {
  const [images] = useState<Screens>(() => JSON.parse(source.textContent!))
  const [first, setFirst] = useState(layout.first)
  const [second, setSecond] = useState<string | null>(layout.second)
  const [device, setDevice] = useState<keyof typeof devices>(() => matchMedia('(max-width: 640px)').matches ? 'phone' : 'desktop')
  const dialog = useRef<HTMLDialogElement>(null)
  const [zoom, show] = useState<0 | 1 | null>(null)
  // Keep the choices when visiting the wired example. Remove the dialog
  // from the top layer even when the user switches via browser history.
  if (!active) return null
  function picker(primary: boolean) {
    const value = primary ? first : second
    return html`<label>${primary ? '기준 화면' : '함께 보기'}
      <select value=${value ?? 'pair'} onChange=${(event: ChangeEvent<HTMLSelectElement>) => {
        const next = event.currentTarget.value
        if (primary) {
          setFirst(next)
          if (next === second) setSecond(null)
        } else setSecond(next === 'pair' ? null : next)
      }}>
        ${!primary && html`<option value="pair">데스크톱과 휴대폰</option>`}
        ${scenes.map(group => html`<optgroup key=${group.name} label=${group.name}>
          ${group.shots.map(shot => html`<option key=${shot.id} value=${shot.id}
            disabled=${!primary && shot.id === first}>${shot.label}</option>`)}
        </optgroup>`)}
      </select>
    </label>`
  }
  function picture(id: string, size: keyof typeof devices) {
    const title = `${choices.find(c => c.id === id)!.label} · ${devices[size]}`
    return { title, size, src: images[id]![size] }
  }
  const pair = [picture(first, second ? device : 'desktop'), picture(second ?? first, second ? device : 'phone')] as const
  const selected = comparisons.find(item => item.first === first && item.second === second)
  function shot(index: 0 | 1) {
    const { title, size, src } = pair[index]
    return html`<figure data-size=${size}><figcaption>${title}</figcaption>
      <button type="button" ...${previewTrigger(() => {
        // The native dialog takes focus immediately. Give it the selected
        // picture's accessible name before it is announced.
        flushSync(() => show(index))
        dialog.current?.showModal()
      })}><img alt=${title} src=${src} /></button>
    </figure>`
  }
  return html`
    <div className="presets" role="group" aria-label="추천 비교">
      ${comparisons.map(item => html`<button key=${item.first} type="button" aria-pressed=${selected === item}
        aria-label=${item.name + ' 비교'} onClick=${() => { setFirst(item.first); setSecond(item.second) }}>
        ${item.name}
      </button>`)}
      <p role="status">${selected?.hint}</p>
    </div>
    <div className="row compare">
      ${picker(true)}${picker(false)}
      ${second && html`<label>기기
        <select value=${device} onChange=${(event: ChangeEvent<HTMLSelectElement>) => setDevice(event.currentTarget.value === 'phone' ? 'phone' : 'desktop')}>
          <option value="desktop">데스크톱</option><option value="phone">휴대폰</option>
        </select>
      </label>`}
    </div>
    <section className="pictures" data-mode=${second ? device : 'pair'}>
      ${shot(0)}${shot(1)}
    </section>
    <dialog ref=${dialog} aria-labelledby="zoom-title" onClose=${() => show(null)}>
      <div className="viewer">
        <strong id="zoom-title" aria-live="polite">${zoom !== null && pair[zoom].title}</strong>
        <button onClick=${() => show(zoom === 0 ? 1 : 0)}>다른 화면</button>
        <button onClick=${() => dialog.current?.close()}>닫기 ×</button>
      </div>
      ${zoom !== null && html`<img src=${pair[zoom].src} alt=${pair[zoom].title} />`}
    </dialog>`
}

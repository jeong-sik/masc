import { useRef, useState, type ChangeEvent } from 'react'
import { html } from '../../src/lib/html'
import { scenes, type Screens } from './screens'

const choices = scenes.flatMap(section => section.shots)
const devices = { desktop: '데스크톱', phone: '휴대폰' }

export function Comparison({ source, active }: { source: HTMLElement; active: boolean }) {
  const [images] = useState<Screens>(() => JSON.parse(source.textContent!))
  const [first, setFirst] = useState('rack-glass')
  const [second, setSecond] = useState<string | null>(null)
  const [device, setDevice] = useState<keyof typeof devices>(() => matchMedia('(max-width: 640px)').matches ? 'phone' : 'desktop')
  const dialog = useRef<HTMLDialogElement>(null)
  const [zoom, show] = useState<{ title: string; src: string } | null>(null)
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
  function shot(id: string, size: keyof typeof devices) {
    const title = `${choices.find(c => c.id === id)!.label} · ${devices[size]}`
    const src = images[id]![size]
    return html`<figure data-size=${size}><figcaption>${title}</figcaption>
      <button type="button" onClick=${() => {
        show({ title, src })
        dialog.current?.showModal()
      }}><img alt=${title} src=${src} /></button>
    </figure>`
  }
  return html`
    <div className="row compare">
      ${picker(true)}${picker(false)}
      ${second && html`<label>기기
        <select value=${device} onChange=${(event: ChangeEvent<HTMLSelectElement>) => setDevice(event.currentTarget.value === 'phone' ? 'phone' : 'desktop')}>
          <option value="desktop">데스크톱</option><option value="phone">휴대폰</option>
        </select>
      </label>`}
      <button onClick=${() => { setFirst('guided-cable-blocked'); setSecond('guided-cable-open') }}>차단과 통과 비교</button>
    </div>
    <section className="pictures" data-mode=${second ? device : 'pair'}>
      ${shot(first, second ? device : 'desktop')}
      ${shot(second ?? first, second ? device : 'phone')}
    </section>
    <dialog ref=${dialog} aria-label=${zoom?.title} onClose=${() => show(null)}>
      <div className="row"><strong>${zoom?.title}</strong><button onClick=${() => dialog.current?.close()}>닫기 ×</button></div>
      ${zoom && html`<img src=${zoom.src} alt=${zoom.title} />`}
    </dialog>`
}

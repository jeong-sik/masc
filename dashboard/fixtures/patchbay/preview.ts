// The offline example only owns navigation, sample inputs and the current theme.
import { useEffect, useLayoutEffect, useState, type ChangeEvent } from 'react'
import { createRoot } from 'react-dom/client'
import { html } from '../../src/lib/html'
import { COLOR_THEMES, PICTURE_THEMES, THEMES, THEME_PRESETS, isPictureTheme, type ThemePreset } from '../../src/lib/appearance-names'
import { ShellIcon } from '../../src/shell/icons'
import '../../src/styles/tokens.generated.css'
import '../../src/styles/user-prefs.css'
import '../../src/workspaces/lanes/patchbay-theme.css'
import '../../src/workspaces/lanes/patchbay-looks.css'
import { Rack, Trace } from '../../src/workspaces/lanes/handbook/approval'
import { SplitExample } from '../../src/workspaces/lanes/handbook/split'
import { Wiring } from '../../src/workspaces/lanes/handbook/wiring'
import { RecipeExample } from './recipes'
import { Comparison } from './comparison'
import '../../src/workspaces/lanes/handbook/examples.css'
import './preview.css'

// The live picker loads pictures on demand. In this file the user can
// switch pictures after disconnecting, without a second file or a font CDN.
import.meta.glob('../../src/styles/looks/*/theme.css', { eager: true })
const pictures = import.meta.glob<string>([
  '../../src/styles/looks/*/panorama.svg',
  '../../src/assets/illustrations/lodge.svg',
], { eager: true, query: '?inline', import: 'default' })

function Appearance() {
  const [theme, setTheme] = useState<ThemePreset>('glass')
  useLayoutEffect(() => {
    const scheme = matchMedia('(prefers-color-scheme: light)')
    const contrast = matchMedia('(prefers-contrast: more), (forced-colors: active)')
    const apply = () => {
      const root = document.documentElement
      const base = theme === 'system' ? scheme.matches ? 'light' : 'dark' : theme
      root.dataset.theme = THEMES[base].scheme
      root.dataset.themePreset = base
      if (!contrast.matches && isPictureTheme(base)) {
        const art = pictures[base === 'lodge' ? '../../src/assets/illustrations/lodge.svg'
          : `../../src/styles/looks/${base}/panorama.svg`]
        if (!art) throw new Error(`Missing picture for ${base}`)
        root.dataset.dashboardLook = base
        root.style.setProperty('--look-panorama', `url("${art}")`)
      } else {
        delete root.dataset.dashboardLook
        root.style.removeProperty('--look-panorama')
      }
    }
    apply()
    scheme.addEventListener('change', apply)
    contrast.addEventListener('change', apply)
    return () => {
      scheme.removeEventListener('change', apply)
      contrast.removeEventListener('change', apply)
    }
  }, [theme])
  const choose = (event: ChangeEvent<HTMLSelectElement>) => {
    const selection = THEME_PRESETS.find(id => id === event.currentTarget.value)
    if (selection) setTheme(selection)
  }
  const option = (id: ThemePreset) => html`<option key=${id} value=${id}>${THEMES[id].name.ko}</option>`
  return html`<label className="theme"><${ShellIcon} name="palette" size=${17} />
    테마<select aria-label="테마" value=${theme} onChange=${choose}>
      <optgroup label="그림">${PICTURE_THEMES.map(option)}</optgroup>
      <optgroup label="색상">${COLOR_THEMES.map(option)}</optgroup>
    </select>
  </label>`
}

const captures = document.getElementById('captures')
const views = [
  { id: 'rack', name: '배선 랙', title: 'Slack 요청과 승인', description: '장치를 눌러 설정을 보고, 저장된 규칙에 시험 신호를 보내세요.' },
  { id: 'setup', name: '한 가닥 잇기', title: '작업을 검수팀에 보내기', description: '작업 제출에서 시작해 받을 팀을 고르고, 팀이 바쁠 때도 신호가 통과하는지 확인하세요.' },
  { id: 'split', name: '작업 분리', title: '한 작업만 다른 심판에게', description: '처음에는 team-check가 세 가지 작업을 모두 맡습니다. 한 작업을 분리하고 나머지가 원래 심판에게 가는지 확인하세요.' },
  { id: 'trace', name: '신호 추적', title: '어디서 신호가 멈췄나요?', description: '기록을 선택하고 도구 호출부터 판정까지 각 단계를 눌러 보세요.' },
  { id: 'recipes', name: '업무 조합', title: '기업 업무를 배선해 보기', description: '업무를 찾고 예시 그룹이나 Keeper를 연결해 꺼진 초안을 만드세요. 예시 모듈과 실제 서버의 목록은 다릅니다.' },
  ...(captures ? [{ id: 'compare', name: '화면 비교', title: '대시보드 화면 비교', description: '캡처를 누르면 커집니다. 다른 탭에서는 예시를 직접 조작할 수 있습니다.' }] : []),
] as const

function currentView() {
  const id = location.hash.slice(1) || (captures ? 'compare' : 'rack')
  return views.find(view => view.id === id)
}

function Example() {
  const [view, setView] = useState(currentView)
  const [revision, reset] = useState(0)
  useEffect(() => {
    const navigate = () => {
      setView(currentView())
      window.scrollTo(0, 0)
    }
    window.addEventListener('hashchange', navigate)
    return () => window.removeEventListener('hashchange', navigate)
  }, [])

  return html`
    <header>
      <div className="bar">
        <strong className="brand"><${ShellIcon} name="lanes" size=${20} /> Patchbay</strong>
        <nav aria-label="체험 화면">${views.map(({ id, name }) => html`
          <a key=${id} href=${'#' + id} aria-current=${id === view?.id ? 'page' : undefined}>${name}</a>
        `)}</nav>
        <div hidden=${view?.id === 'compare'}><${Appearance} /></div>
      </div>
    </header>
    <main className="pb-root">
      <div className="lead">
        <div>
          <p className="kicker">MASC · 오프라인 체험</p>
          <h1>${view?.title ?? '알 수 없는 체험 화면'}</h1>
          <p>${view?.description ?? html`<a href="#rack">배선 랙으로 돌아가기</a>`}</p>
        </div>
        <div className="panorama" hidden=${view?.id === 'compare'} aria-hidden="true"></div>
      </div>
      <div className="scope" hidden=${view?.id === 'compare'}>
        <span>예시 데이터 · 새로고침하면 초기화됩니다.</span>
        <button type="button" onClick=${() => reset(n => n + 1)}>예시 초기화</button>
      </div>
      <div key=${revision} className="pb-lessons">
        <div hidden=${view?.id !== 'rack'}><${Rack} next=${html`<a href="#trace">승인 기록 따라가기 →</a>`} /></div>
        <div hidden=${view?.id !== 'setup'}><${Wiring} /></div>
        <div hidden=${view?.id !== 'split'}><${SplitExample} /></div>
        <div hidden=${view?.id !== 'trace'}><${Trace} next=${html`<a href="#rack">현재 배선 보기 →</a>`} /></div>
        <div hidden=${view?.id !== 'recipes'}><${RecipeExample} /></div>
      </div>
      ${captures && html`<${Comparison} source=${captures} active=${view?.id === 'compare'} />`}
    </main>`
}

createRoot(document.getElementById('example')!).render(html`<${Example} />`)

import { useId, useState, type ChangeEvent } from 'react'
import { isPictureTheme, THEMES } from '../lib/appearance-names'
import { resolveCopy, type BilingualCopy } from '../lib/copy'
import { html } from '../lib/html'
import { paletteVariables } from '../lib/local-palettes'
import {
  ID_LIMIT, NAME_LIMIT, PALETTE_BASES, PALETTE_COLORS, PALETTE_EXAMPLES,
  isPaletteColor, parsePalette, type LocalPalette, type PaletteBase, type PaletteColor, type PaletteIssue,
} from '../lib/palette-format'
import { samePaletteFile, type PaletteFile } from '../lib/palette-storage'
import { activeTheme, contrastHidesArtwork, userPrefs } from '../lib/user-prefs'

const LABELS: Record<PaletteColor, BilingualCopy> = {
  background: { ko: '배경', en: 'Background' },
  panel: { ko: '패널', en: 'Panel' },
  text: { ko: '본문', en: 'Text' },
  accent: { ko: '강조', en: 'Accent' },
  action: { ko: '버튼', en: 'Button' },
}

export function paletteIssue(issue: PaletteIssue): string {
  switch (issue) {
    case 'format': return resolveCopy({
      ko: '예제와 같은 항목을 한 번씩만 담은 JSON 파일을 선택하세요.',
      en: 'Use a JSON file with each example field exactly once.',
    })
    case 'id': return resolveCopy({
      ko: `ID는 영문 소문자나 숫자로 시작하고 붙임표를 포함해 ${ID_LIMIT}자까지 쓸 수 있습니다.`,
      en: `Use up to ${ID_LIMIT} lowercase letters, digits or hyphens. Start with a letter or digit.`,
    })
    case 'name': return resolveCopy({
      ko: `제어 문자 없이 ${NAME_LIMIT}자 이내로 이름을 적으세요.`,
      en: `Enter a name of up to ${NAME_LIMIT} characters without control or format characters.`,
    })
    case 'base': return resolveCopy({
      ko: 'base에는 ‘직접 만들기’에서 고를 수 있는 바탕의 ID를 쓰세요.',
      en: 'Choose a base ID from the palette maker.',
    })
  }
  if (issue.kind === 'hex') return resolveCopy({
    ko: `${resolveCopy(LABELS[issue.field])}(${issue.field})에 여섯 자리 색상 코드(#RRGGBB)를 쓰세요.`,
    en: `Use a six-digit hex colour (#RRGGBB) for ${issue.field}.`,
  })
  const ink = resolveCopy(LABELS[issue.ink])
  const surface = resolveCopy(LABELS[issue.surface])
  if (issue.kind === 'direction') return resolveCopy({
    ko: `${ink} 색을 ${surface}보다 더 ${issue.scheme === 'light' ? '어둡게' : '밝게'} 바꾸세요.`,
    en: `Make ${ink} ${issue.scheme === 'light' ? 'darker' : 'lighter'} than ${surface}.`,
  })
  // Don't round a failing ratio up to the passing threshold.
  const ratio = Math.floor(issue.ratio * 100) / 100
  return resolveCopy({
    ko: `${surface} 위 ${ink} 색의 대비가 ${ratio}배입니다. ${issue.minimum}배 이상으로 높이세요.`,
    en: `${ink} on ${surface} has ${ratio}:1 contrast. Increase it to at least ${issue.minimum}:1.`,
  })
}

type InputChange = ChangeEvent<HTMLInputElement>

interface MakerProps {
  readonly files: readonly PaletteFile[]
  readonly onInstall: (value: LocalPalette) => void
  readonly onDownload: (value: LocalPalette) => void
  readonly onSchema: () => void
}

/** Keep the space while an input is incomplete. Only parsed colours reach the preview. */
export function PaletteSample({ base, name, palette }: {
  readonly base: PaletteBase
  readonly name: string | null
  readonly palette: LocalPalette | null
}) {
  if (contrastHidesArtwork.value) return null
  return html`
    <div className="dl-maker-sample" aria-hidden="true" data-palette-sample=${palette ? true : undefined}
      style=${palette ? paletteVariables(palette) : undefined}
      data-sample-accent=${userPrefs.value.accent} data-sample-scheme=${THEMES[base].scheme}>
      ${isPictureTheme(base) && html`<span aria-hidden="true" data-illustration=${base}></span>`}
      <div>
        <strong><bdi>${name}</bdi></strong>
        <span>${resolveCopy(THEMES[base].name)}</span>
        <b>${resolveCopy(LABELS.action)}</b>
      </div>
    </div>
  `
}

/** Drafts never write to the root element or to preferences. Each scheme
 * keeps its own colours so changing the base can't erase an edit. */
export function PaletteMaker({ files, onInstall, onDownload, onSchema }: MakerProps) {
  const [initial] = useState(() => PALETTE_EXAMPLES[activeTheme.peek()])
  const [base, setBase] = useState<PaletteBase>(initial.base)
  const [id, setId] = useState<string>(initial.id)
  const [name, setName] = useState<string>(initial.name)
  const [colors, setColors] = useState<Record<'light' | 'dark', LocalPalette>>(PALETTE_EXAMPLES)
  const scheme = THEMES[base].scheme
  const draft = { ...colors[scheme], id, name, base }
  const result = parsePalette(draft)
  const existing = result.ok ? files.find(file => file.id === result.value.id) : undefined
  const duplicate = existing !== undefined
  const note = useId()
  const changeBase = (event: ChangeEvent<HTMLSelectElement>) => {
    const next = PALETTE_BASES.find(value => value === event.currentTarget.value)
    if (next) setBase(next)
  }
  const issue = result.ok ? null : result.error
  const previewName = issue === 'name' ? null : name.trim()
  const field = (key: PaletteColor) => {
    const label = resolveCopy(LABELS[key])
    const value = draft[key]
    const valid = isPaletteColor(value)
    const lowContrast = issue && typeof issue === 'object' && issue.kind !== 'hex'
      && (issue.ink === key || issue.surface === key)
    const invalid = !valid || !!lowContrast
    const change = (e: InputChange) => {
      const next = e.currentTarget.value
      setColors(prev => ({ ...prev, [scheme]: { ...prev[scheme], [key]: next } }))
    }
    return html`
      <div key=${key}>
        <label htmlFor=${note + key}>${label}</label>
        <div className="dl-color">
          ${valid ? html`<input type="color" aria-label=${resolveCopy({ ko: `${label} 색 고르기`, en: `Pick ${label} colour` })}
            value=${value} onChange=${change} />` : html`<span aria-hidden="true">—</span>`}
          <input id=${note + key} className="ap-input" dir="ltr" type="text" spellCheck=${false}
            value=${value} aria-invalid=${invalid} aria-describedby=${invalid ? note : undefined} onChange=${change} />
        </div>
      </div>
    `
  }
  const status = () => {
    if (result.ok && existing) return samePaletteFile(existing, result.value)
      ? resolveCopy({ ko: '이 팔레트는 이미 저장돼 있습니다.', en: 'This palette is already saved.' })
      : resolveCopy({ ko: '이 ID는 이미 있습니다. 새로 저장하려면 ID를 바꾸세요.', en: 'This ID is in use. Change it to save a new palette.' })
    return resolveCopy({ ko: '배경과 패널에서 세 색 모두 대비가 충분합니다.', en: 'All three colours pass contrast on both surfaces.' })
  }
  return html`
    <div className="dl-maker">
      <div className="dl-maker-fields">
        <label>${resolveCopy({ ko: '팔레트 이름', en: 'Palette name' })}
          <input className="ap-input" type="text" aria-invalid=${issue === 'name'} aria-describedby=${issue === 'name' ? note : undefined}
            value=${name} onChange=${(e: InputChange) => setName(e.currentTarget.value)} />
        </label>
        <label>${resolveCopy({ ko: '팔레트 ID', en: 'Palette ID' })}
          <input className="ap-input" type="text" dir="ltr" autoCapitalize="none" spellCheck=${false}
            aria-invalid=${issue === 'id'} aria-describedby=${issue === 'id' || duplicate ? note : undefined}
            value=${id} onChange=${(e: InputChange) => setId(e.currentTarget.value)} />
        </label>
        <label>${resolveCopy({ ko: '바탕 테마', en: 'Base theme' })}
          <select className="ap-input" value=${base} onChange=${changeBase}>
            ${[THEMES.dark, THEMES.light].map(group => html`
              <optgroup key=${group.scheme} label=${resolveCopy(group.name)}>
                ${PALETTE_BASES.filter(b => THEMES[b].scheme === group.scheme).map(b => html`
                  <option key=${b} value=${b}>${resolveCopy(THEMES[b].name)} · ${b}</option>
                `)}
              </optgroup>
            `)}
          </select>
        </label>
      </div>
      <p className="ap-muted">${resolveCopy({
        ko: '밝은 바탕과 어두운 바탕은 색을 따로 편집합니다. 계정에서 고른 강조색이 우선합니다.',
        en: 'Edit light and dark colours separately. Your account accent takes priority.',
      })}</p>
      <div className="dl-maker-colors">${PALETTE_COLORS.map(field)}</div>
      <div className="dl-maker-report" role="status" id=${note}>
        <div className="dl-maker-ready" aria-hidden=${!result.ok}>
          <${PaletteSample} base=${base} name=${previewName} palette=${result.ok ? result.value : null} />
          <p>${status()}</p>
        </div>
        ${!result.ok && html`<p className="ap-error">${paletteIssue(result.error)}</p>`}
      </div>
      <div className="dl-files-row">
        <button type="button" className="btn-primary" disabled=${!result.ok || duplicate}
          onClick=${() => result.ok && !duplicate && onInstall(result.value)}>
          ${resolveCopy({ ko: '저장하고 적용', en: 'Save and apply' })}
        </button>
        <button type="button" className="btn-ghost" disabled=${!result.ok}
          onClick=${() => result.ok && onDownload(result.value)}>
          ${resolveCopy({ ko: 'JSON 받기', en: 'Download JSON' })}
        </button>
        <button type="button" className="btn-ghost" onClick=${onSchema}>
          ${resolveCopy({ ko: '제작 규격 받기', en: 'Download schema' })}
        </button>
      </div>
    </div>
  `
}

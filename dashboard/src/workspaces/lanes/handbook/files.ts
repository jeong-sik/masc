/** These are the same disabled documents read by the server's example tests. */
import { useRef, useState } from 'react'
import { parse as parseToml } from 'smol-toml'
import { copyToClipboard } from '../../../components/common/copyable-code'
import { html } from '../../../lib/html'
import { parseGate } from '../../../patchbay/patchbay-gate'
import {
  humanGateLabel,
  parseFilterExpr,
  shortJackLabel,
  WAKE_OPTIONS,
  wakeModeText,
} from '../../../patchbay/patchbay-model'
import sample1 from '../../../../../docs/examples/patches/01-starter-group-handoff.toml?raw'
import sample2 from '../../../../../docs/examples/patches/02-tool-failure-tapout-and-carry.toml?raw'
import sample3 from '../../../../../docs/examples/patches/03-webhook-receipt.toml?raw'
import sample4 from '../../../../../docs/examples/patches/04-addon-bidirectional-loop.toml?raw'
import sample5 from '../../../../../docs/examples/patches/05-goal-completion-release.toml?raw'
import sample6 from '../../../../../docs/examples/patches/06-watch-radar-idle-refresh.toml?raw'
import sample7 from '../../../../../docs/examples/patches/07-operator-approval-audit.toml?raw'

interface CableSummary {
  readonly id: string
  readonly fromLabel: string
  readonly toLabel: string
  readonly conditions: readonly string[]
  readonly wakeLabel: string | null
}

function formatWhenFilter(raw: string | undefined): string | null {
  if (!raw) return null
  const expr = parseFilterExpr(raw)
  switch (expr.kind) {
    case 'any':
      return null
    case 'goal':
      return `목표 ${expr.value}`
    case 'group_goals':
      return `${expr.value} 그룹의 현재 목표`
    case 'tool':
      return `도구 ${expr.value}`
    case 'verdict_approved':
      return '승인 판정'
    case 'verdict_rejected':
      return '반려 판정'
    default:
      return expr.raw
  }
}

function formatGateCondition(raw: string | undefined): string | null {
  if (!raw) return null
  const parsed = parseGate(raw)
  if (parsed?.kind === 'const' && parsed.open) return null
  const label = humanGateLabel(raw)
  return label.length > 0 ? label : null
}

function parseExampleCables(toml: string): readonly CableSummary[] | null {
  try {
    const { cables } = parseToml(toml)
    if (!Array.isArray(cables)) return null
    const summaries: CableSummary[] = []
    for (const entry of cables) {
      if (!entry || typeof entry !== 'object' || !('from' in entry) || !('to' in entry)) return null
      const { from, to } = entry
      if (typeof from !== 'string' || !from || typeof to !== 'string' || !to) return null
      const id = 'id' in entry ? entry.id : undefined
      const when = 'when' in entry ? entry.when : undefined
      const gate = 'gate' in entry ? entry.gate : undefined
      const wake = 'wake' in entry ? entry.wake : undefined
      if ((id !== undefined && typeof id !== 'string')
        || (when !== undefined && typeof when !== 'string')
        || (gate !== undefined && typeof gate !== 'string')) return null
      const wakeOption = WAKE_OPTIONS.find(option => option.toml === wake)
      if (wake !== undefined && !wakeOption) return null
      const conditions = [formatWhenFilter(when), formatGateCondition(gate)]
        .filter((label): label is string => label !== null)
      summaries.push({
        id: id ?? '',
        fromLabel: shortJackLabel(from),
        toLabel: shortJackLabel(to),
        conditions,
        wakeLabel: wakeOption ? wakeModeText(wakeOption.mode) : null,
      })
    }
    return summaries
  } catch {
    return null
  }
}

const examples = [
  {
    title: '그룹 바통 터치', text: sample1,
    note: 'builders와 reviewers를 내 그룹으로 바꾸세요. 작업 생성 때 구현 한 명, 구현자 제출 때 리뷰 한 명이 받습니다. 둘 다 본인을 뺍니다.',
  },
  {
    title: '도구 실패와 성공', text: sample2,
    note: 'masc_lane_act 실패는 구조팀 한 명, masc_transition 성공은 운영 기록팀 전체입니다. 구조팀이 모두 바빠도 이 예제에는 별도 차단 조건이 없습니다.',
  },
  {
    title: '웹훅 수신', text: sample3,
    note: 'webhook-demo 실행과 webhook 설치, reporter를 확인하세요. 수신 신호는 다음 자율 턴에 동봉합니다.',
  },
  {
    title: 'Add-on 양방향 관측', text: sample4,
    note: '이상 감지는 분석팀에게 갑니다. 승인 후 갱신과 반려 후 담당자 알림은 전역 판정 잭이라 관련 없는 작업에도 반응할 수 있습니다. 두 선의 범위를 점검하세요.',
  },
  {
    title: '목표 완료와 배포', text: sample5,
    note: '목표를 바꾸면 작업 완료 선의 필터와 목표 완료 선의 출발점 두 곳을 바꾸세요. 한 작업이 끝날 때는 조정자만 받습니다.',
  },
  {
    title: '순찰과 유휴 갱신', text: sample6,
    note: '제출은 다음 틱에 순찰팀 한 명이 받습니다. 그룹 전체가 유휴일 때 radar-feed를 갱신합니다.',
  },
  {
    title: '도구 승인 감사 · 운영자 전용', text: sample7,
    note: 'app-builders의 승인 요청 중 masc_lane_act만 한 명에게, 반려는 도구 구분 없이 감사팀 전체에 갑니다. 실패 선은 해당 도구 전체를 봅니다.',
  },
].map(example => ({ ...example, cables: parseExampleCables(example.text) }))

export const fileIndex = examples.map(({ title, text, note }) => [title, text, note].join(' ')).join(' ')

function Document({ title, text, note, cables, number }: typeof examples[number] & { readonly number: number }) {
  const root = useRef<HTMLDetailsElement>(null)
  const [copied, report] = useState<boolean | null>(null)
  const num = String(number).padStart(2, '0')
  const copy = async () => {
    const container = root.current
    if (container) report(await copyToClipboard(text, container))
  }
  return html`
    <details className="pb-book-file" ref=${root}>
      <summary>${num} · ${title}</summary>
      <p>${note}</p>
      <button type="button" className="pb-btn" onClick=${copy}>예제 TOML 복사</button>
      ${copied !== null && html`<span role="status">${copied ? '복사했습니다.' : '복사하지 못했습니다. 아래에서 직접 선택하세요.'}</span>`}
      ${cables === null && html`<p role="status">배선 요약을 읽을 수 없습니다. 아래의 TOML 원문을 확인하세요.</p>`}
      ${cables && cables.length > 0 && html`
        <ul className="pb-book-cables" data-testid=${`pb-book-cables-${num}`} aria-label=${`${title} 배선 요약`}>
          ${cables.map((cable, idx) => html`
            <li key=${cable.id || idx} className="pb-book-cable" data-cable-id=${cable.id || undefined}>
              <span className="pb-book-cable-from">${cable.fromLabel}</span>
              ${cable.conditions.map((cond, condIdx) => html`
                <span key=${condIdx} className="pb-book-cable-hop">
                  <span className="pb-book-cable-arrow" aria-hidden="true">→</span>
                  <span className="pb-book-cable-cond">${cond}</span>
                </span>
              `)}
              <span className="pb-book-cable-arrow" aria-hidden="true">→</span>
              <span className="pb-book-cable-to">${cable.toLabel}</span>
              ${cable.wakeLabel && html`<span className="pb-book-cable-wake">${cable.wakeLabel}</span>`}
            </li>
          `)}
        </ul>
      `}
      <pre><code>${text}</code></pre>
    </details>
  `
}

export function FileExamples() {
  return html`<div className="pb-book-files">
    ${examples.map((example, i) => html`<${Document} key=${example.title} number=${i + 1} ...${example} />`)}
  </div>`
}

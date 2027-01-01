import { html } from '../../../lib/html'
import { patchbayManualPath, ROUTE } from '../../../routes/paths'
import type { Signal } from './catalog'
import { isCheckSignal, namedOutputs, needsCheckSetup, type Ports } from './ports'
import type { Route } from './wiring'

export function checkSetupNote(ports: Ports, missing: boolean) {
  const checks = ports.groups.flatMap(group => group.checks)
  const unreadable = ports.refusedGroups.length > 0
  if (!unreadable && !checks.length) return '현재 목록에 검사를 등록한 그룹이 없습니다. 그룹 파일에서 검사를 정의하고 랙의 그룹 카드에서 설정을 확인하세요.'
  const incomplete = checks.filter(needsCheckSetup).length
  const outputs = unreadable
    ? '읽지 못한 그룹 설정이 있어 전체 검사 정의를 확인할 수 없습니다. 랙의 ‘설정 오류’를 먼저 확인하고 목록을 갱신하세요.'
    : missing ? '정의된 검사가 있지만 일부 판정 출력이 보이지 않습니다. 그룹과 구성원의 출력 범위를 확인하세요.' : ''
  const setup = incomplete
    ? `목록에 있는 검사 ${checks.length}개 중 ${incomplete}개는 실행 설정이 비었습니다. 그룹 카드에서 검사 상자, 하네스와 시간 한도를 확인하세요.`
    : ''
  return [outputs, setup].filter(Boolean).join(' ')
}

function toolNote(signals: ReadonlySet<Signal>, ports: Ports, rows: readonly Route[]) {
  const pair = signals.has('success') && signals.has('error')
  if (!signals.has('success') && !signals.has('error')) return null
  const selected = { success: new Set<string>(), error: new Set<string>() }
  for (const row of rows) {
    if (!row.included || (row.signal !== 'success' && row.signal !== 'error')) continue
    const found = ports.from.get(row.signal)?.find(out => out.value === row.source)
    if (found) selected[row.signal].add(found.owner)
  }
  const disjoint = selected.success.size > 0 && selected.error.size > 0
    && !Array.from(selected.success).some(owner => selected.error.has(owner))
  const failures = new Set(ports.from.get('error')?.map(out => out.owner))
  const both = new Set(ports.from.get('success')?.map(out => out.owner).filter(owner => failures.has(owner)))
  return html`
    <div>
      ${pair && html`<strong>성공·실패를 모두 내보내는 도구 ${both.size}개</strong>`}
      ${disjoint && html`<p className="pb-recipe-warn" role="status">성공과 실패에 서로 다른 도구가 선택됐습니다. 같은 작업의 두 결과를 받으려면 양쪽에서 같은 도구를 고르세요.</p>`}
      <p>도구 이름과 실행 권한을 확인하세요. 이 연결은 결과 알림만 받습니다. 같은 요청인지, 외부에 반영됐는지는 실행 기록과 대조하세요.</p>
    </div>
  `
}

/** Explain what this reader can see. No inference from a lesson number,
 * an installation name or a guessed address for an external service. */
export function SourceNeeds({ signals, ports, rows = [], admin, inline = false }: {
  readonly signals: readonly Signal[]
  readonly ports: Ports
  readonly rows?: readonly Route[]
  readonly admin: boolean
  /** In the single-page editor, each row already explains its own missing input. */
  readonly inline?: boolean
}) {
  const used = new Set(signals)
  const addons = inline ? [] : namedOutputs.filter(out => used.has(out.signal) && !ports.from.has(out.signal))
  const checks = inline ? [] : signals.filter(isCheckSignal)
  const check = checks.length ? checkSetupNote(ports, checks.some(k => !ports.from.has(k))) : ''
  const tool = toolNote(used, ports, rows)
  if (!addons.length && !check && !tool) return null
  return html`
    <section className="pb-source-needs" aria-label="출력 준비 확인">
      <h4>출력 준비 확인</h4>
      ${addons.map(out => html`
        <p key=${out.signal}><b>${out.title}</b> · <code>${out.outputId}</code> 출력이 보이지 않습니다.
          운영자가 <code>${out.package}</code>에 이 업무의 원장을 연결하고 켰는지 확인하세요.</p>
      `)}
      ${admin && addons.length > 0 && html`<a href=${'#' + ROUTE.lanesAddons} target="_blank" rel="noopener">Add-on 설정 열기 ↗</a>`}
      ${check && html`<p role=${ports.refusedGroups.length ? 'alert' : undefined}>${check}</p>
        <a href=${'#' + patchbayManualPath('events')} target="_blank" rel="noopener">매뉴얼 E. 그룹 검사 설정과 판정 ↗</a>`}
      ${tool}
    </section>
  `
}

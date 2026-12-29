import { html } from '../../lib/html'
import type { RecordedRun } from '../../patchbay/run-comparison'
import type { RunContext } from '../../patchbay/run-context'
import { replayQueue, replayWorkers, type QueueReplay } from '../../patchbay/run-replay'
import { seconds } from './patchbay-wait'

const reasons: Record<Extract<QueueReplay, { kind: 'unavailable' }>['reason'], string> = {
  missing: '전달 시점까지의 기록이 필요합니다. 이전 턴을 더 불러오면 확인할 수 있습니다.',
  retry: '최초 시도만 순서를 바꿔 볼 수 있습니다.',
  clock: '시각이 역전되어 대기 모의를 생략합니다.',
  ambiguous: '수신 전 작업 구간이 서로 겹치거나 기록이 일치하지 않아 순서를 정할 수 없습니다.',
}

function QueueModel({ run }: { readonly run: RecordedRun }) {
  if (!run.mention) return null
  const plan = replayQueue(run.delivered, run.turn, run.history)
  if (plan.kind === 'unavailable') {
    const failed = run.history.boundary === 'READ_ERROR' || run.history.waitCoverage === 'NOT_MEASURED'
    return html`<p role="note">${failed ? '대기 기록을 확인하지 못했습니다. 실행을 다시 불러와 주세요.' : reasons[plan.reason]}</p>`
  }
  const moved = plan.observed - plan.alternate
  const span = plan.observed + plan.elapsed
  const segment = (label: string, width: number, kind: string) => width > 0 && html`
    <i title=${label + ' ' + seconds(width)} data-kind=${kind} style=${{ width: width / span * 100 + '%' }} />
  `
  return html`
    <figure className="pb-simulation" aria-label="멘션을 예약 작업보다 먼저 처리하는 모의">
      <figcaption><strong>멘션 대기</strong> · 동일한 작업 시간으로 순서만 바꿔 봅니다.</figcaption>
      <div>
        <span>기록</span>
        <span className="pb-simulation-track" aria-hidden="true">
          ${segment('유지한 대기', plan.alternate, 'wait')}
          ${segment('예약 작업 합계', moved, 'scheduled')}
          ${segment('수신 턴', plan.elapsed, 'run')}
        </span>
        <strong>${seconds(plan.observed)}</strong>
      </div>
      <div>
        <span>멘션 우선</span>
        <span className="pb-simulation-track" aria-hidden="true">
          ${segment('유지한 대기', plan.alternate, 'wait')}
          ${segment('수신 턴', plan.elapsed, 'run')}
          ${segment('예약 작업 합계', moved, 'scheduled')}
        </span>
        <strong>${seconds(plan.alternate)}</strong>
      </div>
      <div className="pb-simulation-key">
        <span data-kind="wait">유지한 대기 ${seconds(plan.alternate)}</span>
        <span data-kind="scheduled">예약 ${seconds(moved)}</span>
        <span data-kind="run">수신 턴 ${seconds(plan.elapsed)}</span>
      </div>
      ${plan.moved.length ? html`
        <p>멘션이 전달 즉시 실행 가능하고 예약 작업 ${plan.moved.length}건을 뒤로 옮길 수 있다고 가정하면, 시작이 ${seconds(moved)} 빨라집니다.
          예약 작업은 더 늦게 끝나고 전체 종료 시점은 같습니다.</p>
      ` : html`<p>수신 턴 바로 앞에서 순서를 바꿀 수 있는 예약 작업을 찾지 못했습니다.</p>`}
      <details>
        <summary>가정과 계산 근거</summary>
        <p>수신 직전까지 이어진 턴 중 전달 후 시작해 완료된 예약 작업만 옮깁니다.
          실행 중인 턴, 다른 종류의 입력과 설명되지 않은 대기 ${seconds(plan.other)}는 유지합니다.
          막대는 구간 종류별 시간의 합입니다. 예약 작업 기한과 실행 품질은 평가하지 않습니다.</p>
        ${plan.moved.map(job => html`<p key=${job.ref}>${job.ref} · ${seconds(job.end - job.start)}</p>`)}
      </details>
    </figure>
  `
}

export function Replay({ run, view }: { readonly run: RecordedRun; readonly view: RunContext | null }) {
  const plan = replayWorkers(view?.collaboration ?? null)
  return html`
    <section className="pb-replay" aria-label="격리 모의">
      <header><strong>격리 모의</strong><span>현재 선택한 수신 턴의 기록만 계산합니다.</span></header>
      <p>실제 대기열, 모델, 승인과 발신은 건드리지 않습니다. 모의 결과는 운영에서 확인된 개선량이 아닙니다.</p>
      <${QueueModel} run=${run} />
      ${plan ? html`
        <figure className="pb-simulation" aria-label="위임 순서 비교">
          <figcaption><strong>위임 ${plan.count}턴 · ${plan.keepers}명</strong> · 관측된 첫 시작부터 마지막 종료까지 ${seconds(plan.recorded)}</figcaption>
          ${([['모두 순차', plan.serial], ['Keeper별 병렬', plan.parallel]] as const).map(([name, value]) => html`
            <div key=${name}>
              <span>${name}</span>
              <span className="pb-simulation-track" aria-hidden="true">
                <i data-kind="run" style=${{ width: value * 100 / plan.serial + '%' }} />
              </span>
              <strong>${seconds(value)}</strong>
            </div>
          `)}
          <p>모든 작업이 독립적이고 동시에 준비된다고 가정합니다. 같은 Keeper의 작업은 순서대로 처리하며
            위임·회수 지연은 제외합니다. 관측된 구간에는 작업 사이의 공백도 포함됩니다.</p>
        </figure>
      ` : html`<p role="note">${!view?.collaboration ? '위임 기록을 읽지 못해 모의를 생략합니다.'
        : view.collaboration.partial ? '위임 기록이 일부만 보여 모의를 생략합니다.'
        : '위임 모의에는 두 명 이상의 Keeper가 완료한 작업과 각 실행 구간이 필요합니다.'}</p>`}
    </section>
  `
}

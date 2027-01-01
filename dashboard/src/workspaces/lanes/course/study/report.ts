import { html } from '../../../../lib/html'
import { origins, results, type Entry, type Origin, type Plan } from './ledger'

const display = new Intl.NumberFormat('ko-KR', { maximumFractionDigits: 10 })
const small = new Intl.NumberFormat('ko-KR', { maximumSignificantDigits: 8, notation: 'scientific' })
export const number = (value: number) => (value !== 0 && Math.abs(value) < 1e-6 ? small : display).format(value)
const decimal = new Intl.NumberFormat('ko-KR', { maximumFractionDigits: 4 })
const fraction = new Intl.NumberFormat('ko-KR', { maximumSignificantDigits: 5 })
const comparison = (value: number) =>
  (value !== 0 && Math.abs(value) < 1e-6 ? small : Math.abs(value) < 1 ? fraction : decimal).format(value)

type Summary = ReturnType<typeof results>

function Cohort({ title, plan, stats }: { title: string; plan: Plan; stats: Summary }) {
  return html`
    <section className="ps-cohort" aria-label=${title}>
      <h3>${title}</h3>
      <strong>${stats.mean === null ? (stats.measured ? '계산 범위 초과' : '측정값 없음') : `${comparison(stats.mean)} ${plan.unit}`}</strong>
      <small>측정 ${stats.measured} / 등록 ${stats.total}건</small>
      <dl>
        <div><dt>채택 / 미채택</dt><dd>${stats.accepted} / ${stats.decided - stats.accepted}</dd></div>
        <div><dt>채택 여부 미확정</dt><dd>${stats.total - stats.decided}건</dd></div>
        <div><dt>문제 발생 / 평가</dt><dd>${stats.harm} / ${stats.checked}건</dd></div>
        <div><dt>품질 확인 필요</dt><dd>${stats.total - stats.checked}건</dd></div>
        <div><dt>총비용</dt><dd>${stats.cost === null ? '미확인' : `${number(stats.cost)} ${plan.costUnit}`}</dd></div>
        <div><dt>비용 미입력</dt><dd>${stats.total - stats.priced}건</dd></div>
      </dl>
    </section>
  `
}

function difference(a: Summary, b: Summary, plan: Plan) {
  if (!a.total || !b.total) return '두 집단에 업무를 등록하면 차이를 계산합니다.'
  if (a.measured < a.total || b.measured < b.total) {
    return '미측정 업무가 있습니다. 확인된 값만 평균에 넣고 집단 간 차이 계산은 보류합니다.'
  }
  if (a.mean === null || b.mean === null || !Number.isFinite(b.mean - a.mean)) return '계산 범위를 벗어났습니다.'
  const change = b.mean - a.mean
  if (change === 0) return '두 집단의 평균이 같습니다.'
  const integers = Number.isSafeInteger(a.mean) && Number.isSafeInteger(b.mean)
  const roundoff = integers ? 0 : 4 * Number.EPSILON * Math.max(Math.abs(a.mean), Math.abs(b.mean))
  if (Math.abs(change) <= roundoff || comparison(a.mean) === comparison(b.mean)) return '표시 정밀도에서 두 집단의 평균이 같습니다.'
  return `${plan.candidate} 평균이 ${plan.baseline}보다 ${comparison(Math.abs(change))} ${plan.differenceUnit} ${change > 0 ? '높습니다.' : '낮습니다.'}`
}

export function Report({ plan, rows, origin }: { plan: Plan; rows: readonly Entry[]; origin: Origin }) {
  const a = results(rows, 'baseline')
  const b = results(rows, 'candidate')
  return html`
    <section className="pc-box pc-stack" aria-label="집단별 비교">
      <h3>${origins[origin]} · ${plan.metric} 평균</h3>
      <small>${plan.prefer === 'lower' ? '낮을수록' : '높을수록'} 좋음 · ${plan.horizon}</small>
      <div className="ps-arms">
        <${Cohort} title=${plan.baseline} plan=${plan} stats=${a} />
        <${Cohort} title=${plan.candidate} plan=${plan} stats=${b} />
      </div>
      <p className="pc-changes">${difference(a, b, plan)}</p>
      <p>품질 확인 · ${plan.safeguard}</p>
      <small>‘문제 발생’은 다시 평가할 때까지 남습니다. ‘문제 없음’은 같은 판본에서만 유효합니다. 철회·수정 요청·결과 미확인 또는 새 평가 대기 중에는 다시 확인하세요.</small>
      ${(a.checked < a.total || b.checked < b.total) && html`<small>확인할 업무가 있어 품질을 확정할 수 없습니다.</small>`}
      <small>${[
        plan.design === 'observed' ? '과거 기록은 집단을 고른 방식에 따라 차이가 생깁니다.'
          : '배정과 실제 적용 여부는 다를 수 있습니다. 배정한 집단 그대로 비교합니다.',
        origin !== 'live' && '이 결과는 운영 집계에서 제외됩니다.',
        '평균 차이만으로 효과나 안전성을 판단하지 마세요.',
      ].filter(Boolean).join(' ')}</small>
    </section>
  `
}

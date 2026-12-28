import { Suspense, useEffect, useState, type SyntheticEvent } from 'react'
import { RelayEnvironmentProvider, usePreloadedQuery, type PreloadedQuery } from 'react-relay'
import modelsScreenQueryNode, { type modelsScreenQuery } from '../../__generated__/modelsScreenQuery.graphql'
import { authSession, canManageWorkspaceContent, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { useStoreRead } from '../../core/relay-store-read'
import { StoreReadBoundary } from '../../core/store-read-boundary'
import { html } from '../../lib/html'
import { modelJobPath, ROUTE } from '../../routes/paths'
import { hasJobTable, orderNamed, type ModelJob, type ModelSettings } from '../models/model-types'
import { followModelSettings, isReadBehind, modelsLine, modelsRead } from '../models/models-read'
import { refusalWords } from '../models/refusal-words'
import { isUnheard, type Outcome } from '../models/save-line'
import { connectStudyJobs, studyOrder, type StudyJob } from './study-model-orders'

function note(result: Outcome, saved: string, settings: ModelSettings) {
  switch (result.kind) {
    case 'saved': return saved
    case 'gone':
    case 'overtaken': return '모델 설정이 바뀌었습니다. 연결할 순서를 다시 확인하세요.'
    case 'refused': return result.refusals.map(r => refusalWords(r, result.sent ?? settings).ko).join(' ')
    case 'failed': return result.message || '연결을 확인하지 못했습니다. 모델 설정을 다시 읽어 주세요.'
  }
}

const readAgain = () => void modelsRead.refresh('manual')
const models = html`<a href=${`#${ROUTE.models}`}>Models 열기</a>`

function jobStatus(job: ModelJob, running: boolean) {
  if (!job.enabled) return '꺼짐'
  if (job.lacks) return '설정 확인 필요'
  if (!running) return '적용 대기'
  return job.answersNow ? '응답 가능' : '현재 응답 불가'
}

function summary(existing: readonly ModelJob[], missing: number, running: boolean) {
  const counts = new Map<string, number>()
  if (missing) counts.set('미설정', missing)
  for (const job of existing) {
    const status = jobStatus(job, running)
    counts.set(status, (counts.get(status) ?? 0) + 1)
  }
  return [...counts].map(([name, count]) => `${name} ${count}개`).join(' · ')
}

function ExistingJob({ job, suffix }: { job: ModelJob; suffix: string }) {
  return html`
    <div>
      <a href=${`#${modelJobPath(job.name)}`}>${job.name} · ${suffix} ↗</a>
      ${job.steps.length > 0 && html`<p>${job.steps.map(step => `${step.service} / ${step.model}`).join(' → ')}</p>`}
    </div>
  `
}

interface ModelSetup {
  readonly jobs: readonly StudyJob[]
  readonly copy?: { readonly title: string; readonly disclosure: string }
}

const studyCopy = {
  title: '출제·채점 모델',
  disclosure: '연결하면 대기 중인 요청부터 자료 원문과 풀이를 위 서비스에 보냅니다. 비용이 들 수 있습니다.',
}

interface Fields extends ModelSetup {
  readonly settings: ModelSettings
  readonly behind: boolean
}

export function StudyModelFields({ jobs, settings, behind, copy = studyCopy }: Fields) {
  const [choice, select] = useState<{ readonly revision: string; readonly name: string } | null>(null)
  const [message, report] = useState<{ text: string; warnings: readonly string[] } | null>(null)
  const chosen = choice?.revision === settings.revision ? orderNamed(settings, choice.name) : undefined
  const plan = chosen && studyOrder(settings, chosen)
  const options = settings.orders.filter(order => order.steps.length > 0)
  const existing = settings.jobs.filter(job => hasJobTable(job) && jobs.some(output => output.name === job.name))
  const missing = jobs.filter(job => !existing.some(configured => configured.name === job.name))
  const busy = modelsLine.now.value
  const blocked = behind || typeof settings.changedRevision === 'string'
  const [expanded, show] = useState(missing.length > 0)
  const [first, ...others] = missing
  const connect = async (job: StudyJob, ...more: StudyJob[]) => {
    if (!chosen || !plan || blocked || modelsLine.now.peek() || !canManageWorkspaceContent(authSession.peek())) return
    const epoch = currentSessionEpoch()
    report(null)
    const edit = connectStudyJobs([job, ...more], settings.revision, chosen.name)
    const result = await modelsLine.save(edit)
    if (!isEpochCurrent(epoch)) return
    report({
      text: note(result, edit.says.ko, settings),
      warnings: result.kind === 'saved' && result.saved ? result.saved.warnings.map(warning => warning.ko) : [],
    })
  }

  const oneAtATime = expanded && missing.map(job => html`
    <div key=${job.name} className="study-line">
      <span>${job.name} · 미설정${job.description && html`<br />${job.description}`}</span>
      <button type="button" className="btn-ghost" aria-label=${`${job.name} 모델 연결`}
        disabled=${blocked || busy !== null || !plan} onClick=${() => void connect(job)}>이 순서로 연결</button>
    </div>
  `)
  const fields = expanded && html`
    <fieldset className="study-setup">
      <legend>${missing.length > 0 ? '연결할 모델 선택' : '연결한 모델'}</legend>
      ${existing.map(job => html`<${ExistingJob} key=${job.name} job=${job}
        suffix=${blocked ? '확인 필요' : jobStatus(job, settings.running)} />`)}
      ${!settings.running && settings.orders.length > 0 && html`<p role="status">서버가 모델 설정을 아직 적용하지 못했습니다.</p>`}
      ${blocked && html`<p role="alert">현재 적용 중인 모델 설정을 확인할 수 없습니다. Models에서 설정을 확인하세요.</p>`}
      ${missing.length > 0 && html`
        ${options.length ? html`
          <label>복사할 모델 순서
            <select value=${chosen?.name ?? ''} disabled=${blocked || busy !== null}
              onChange=${(event: SyntheticEvent<HTMLSelectElement>) => {
                select({ name: event.currentTarget.value, revision: settings.revision })
                report(null)
              }}>
              <option value="">선택하세요</option>
              ${options.map(order => html`<option key=${order.name} value=${order.name}>${order.name}</option>`)}
            </select>
          </label>
          ${chosen && !plan && html`<p role="alert">모델을 제공하는 서비스를 확인하지 못했습니다. Models에서 순서를 확인하세요.</p>`}
          ${plan && html`
            <ol className="study-order">${plan.steps.map((step, i) => html`
              <li key=${i}>
                ${step.service} / ${step.model}
                ${step.ownAccounts && html`<small> · 계정 ${step.ownAccounts.join(', ')}</small>`}
                ${step.effort && html`<small> · effort ${step.effort}</small>`}
                ${typeof step.thinking === 'boolean' && html`<small> · thinking ${step.thinking ? '켜짐' : '꺼짐'}</small>`}
                ${step.request.map(value => html`<small key=${value.key}> · ${value.key} ${value.valueJson}</small>`)}
              </li>`)}</ol>
            ${plan.omitted.length > 0 && html`<small>이 작업에 복사되지 않는 옵션 · ${plan.omitted.join(', ')}</small>`}
            <p>${copy.disclosure}</p>
          `}
          <small>모델 단계와 제공자 제한을 복사합니다. 이후 원본을 고쳐도 이 설정은 유지됩니다.</small>
        ` : html`<p>Models에서 모델 순서를 먼저 만들어 주세요.</p>`}
        ${first && others.length > 0 ? html`
          <div className="study-batch" role="group" aria-label="함께 연결할 작업">
            <span>${missing.map(job => job.name).join(' · ')}</span>
            <button type="button" className="btn-primary" disabled=${blocked || busy !== null || !plan}
              onClick=${() => void connect(first, ...others)}>미설정 작업 ${missing.length}개 함께 연결</button>
          </div>
          <details className="study-advanced">
            <summary>작업별로 연결</summary>
            ${oneAtATime}
          </details>
        ` : oneAtATime}
      `}
      <div className="study-line">${models}
        <button type="button" className="btn-ghost" onClick=${readAgain}>모델 설정 다시 읽기</button>
      </div>
    </fieldset>
  `
  return html`
    <div className="study-line">
      <button type="button" className="btn-ghost" aria-expanded=${expanded}
        onClick=${() => show(open => !open)}>${copy.title}</button>
      <span>${blocked ? '모델 설정 확인 필요' : summary(existing, missing.length, settings.running)}</span>
    </div>
    ${fields}
    ${isUnheard(busy) && html`<p role="status">저장됐는지 아직 모릅니다. 모델 설정을 다시 읽어 주세요.</p>`}
    ${message && html`
      <p role="status">${message.text}</p>
      ${message.warnings.length > 0 && html`<p role="alert">${message.warnings.join(' ')}</p>`}
    `}
  `
}

function Settings({ jobs, copy, queryRef, behind }: ModelSetup & {
  queryRef: PreloadedQuery<modelsScreenQuery>; behind: boolean
}) {
  const data = usePreloadedQuery<modelsScreenQuery>(modelsScreenQueryNode, queryRef)
  return html`<${StudyModelFields} jobs=${jobs} copy=${copy} settings=${data.modelSettings} behind=${behind} />`
}

export function StudyModels({ jobs, copy }: ModelSetup) {
  const opening = useStoreRead(modelsRead)
  useEffect(followModelSettings, [])
  const waiting = html`<p role="status">모델 설정을 읽고 있습니다.</p>`
  const unread = (message: string) => html`
    <div className="study-line"><p role="alert">${message || '모델 설정을 읽지 못했습니다.'}</p>
      <button type="button" className="btn-ghost" onClick=${readAgain}>모델 설정 다시 읽기</button>
    </div>`
  switch (opening.kind) {
    case 'reading': return waiting
    case 'not_permitted': return html`<p role="alert">운영자만 모델 설정을 볼 수 있습니다.</p>`
    case 'unreadable': return unread(opening.read.kind === 'failed' ? opening.read.error.message : '')
    case 'readable': return html`
      <${RelayEnvironmentProvider} environment=${opening.environment}>
        <${StoreReadBoundary} read=${modelsRead} unnamed="모델 설정을 해석할 수 없습니다." fallback=${unread}>
          <${Suspense} fallback=${waiting}>
            <${Settings} jobs=${jobs} copy=${copy} queryRef=${opening.queryRef} behind=${opening.refreshError !== null || isReadBehind()} />
          <//>
        <//>
      <//>`
  }
}

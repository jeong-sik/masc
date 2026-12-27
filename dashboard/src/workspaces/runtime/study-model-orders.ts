import { isRecord } from '../../lib/type-guards'
import { stepBody } from '../models/changes'
import { joined, type Edit } from '../models/edit'
import { hasJobTable, internalJobStep, orderNamed, serviceNamed, type ModelJob, type ModelOrder, type ModelSettings, type ModelStep } from '../models/model-types'
import { chainWords } from '../models/words'

export interface StudyJob {
  readonly name: string
  readonly description: string | null
}

/** Runtime_schema.exact_lane_key uses the installation, not the package or worker id. */
export function studyJobs(declarationId: string, outputs: unknown): readonly StudyJob[] | null {
  if (outputs === undefined) return []
  if (!isRecord(outputs)) return null
  const jobs: StudyJob[] = []
  for (const [key, output] of Object.entries(outputs)) {
    if (!isRecord(output) || !key || key.includes('/')) return null
    const description = output.description
    if (description !== undefined && typeof description !== 'string') return null
    jobs.push({ name: `${declarationId}/${key}`, description: description ?? null })
  }
  return jobs
}

/** Only show and save steps with a known service kind. Guessing the kind
 *  could silently discard the order's provider restrictions. */
export function studyOrder(settings: ModelSettings, order: ModelOrder) {
  const steps: ModelStep[] = []
  const omitted = new Set<string>()
  for (const step of order.steps) {
    const kind = serviceNamed(settings, step.service)?.kind
    if (kind !== 'API' && kind !== 'CLIENT') return null
    const kept = internalJobStep(step, kind)
    for (const item of step.request) {
      if (!kept.request.some(value => value.key === item.key)) omitted.add(item.key)
    }
    steps.push(kept)
  }
  return steps.length ? { steps, omitted: [...omitted] } : null
}

/** Copy the reviewed steps through the Models save line. Never retarget a
 *  request to a changed order or override an operator's existing settings. */
export function connectStudyJob(job: StudyJob, revision: string, orderName: string): Edit {
  const name = job.name
  return {
    target: { kind: 'job', job: name },
    title: chainWords({ kind: 'job', name }),
    says: { ko: `「${name}」에 「${orderName}」의 모델 순서를 복사했습니다.`, en: `Copied the steps of “${orderName}” to “${name}”.` },
    deed: { ko: `「${name}」에 모델을 연결한 것`, en: `connecting models to “${name}”` },
    gone: { ko: '모델 설정이 바뀌었습니다. 연결할 순서를 다시 확인하세요.', en: 'Model settings changed. Check the order again.' },
    unanswered: {
      ko: '모델 설정을 다시 읽어 연결을 확인했습니다. 저장 응답에 담긴 경고는 확인할 수 없습니다.',
      en: 'The settings match the requested changes. Warnings from the lost save response are unavailable.',
    },
    isUndrawn: true,
    draw: (settings: ModelSettings) => {
      if (settings.revision !== revision) return null
      const current = settings.jobs.find(entry => entry.name === name)
      if (current && hasJobTable(current)) return null
      const order = orderNamed(settings, orderName)
      const plan = order && studyOrder(settings, order)
      if (!plan) return null
      const added: ModelJob = { ...job, enabled: true, required: false, maxOutputTokens: null,
        followsDefault: false, steps: plan.steps, lacks: null, answersNow: null, resumesAt: null }
      const jobs = current
        ? settings.jobs.map(entry => entry === current ? added : entry)
        : [...settings.jobs, added]
      return { ...settings, jobs }
    },
    changes: (drawn) => {
      const added = drawn.jobs.find(entry => entry.name === name)
      if (!added) throw new Error('연결할 작업을 찾지 못했습니다.')
      return [{ change: 'set_job', job: name, enabled: true, steps: added.steps.map(stepBody) }]
    },
  }
}

/** All reviewed jobs share one revision. The save line checks every joined
 *  target on a lost reply and keeps the whole group together for undo. */
export function connectStudyJobs(
  [first, ...rest]: readonly [StudyJob, ...StudyJob[]], revision: string, orderName: string,
): Edit {
  const copy = (job: StudyJob) => connectStudyJob(job, revision, orderName)
  const edit = copy(first)
  if (!rest.length) return edit
  const names = [first, ...rest].map(job => job.name).join(', ')
  return {
    ...rest.reduce((group, job) => joined(group, copy(job)), edit),
    title: { ko: names, en: names },
    says: {
      ko: `작업 ${rest.length + 1}개에 「${orderName}」의 모델 순서를 복사했습니다.`,
      en: `Copied the steps of “${orderName}” to ${names}.`,
    },
    deed: { ko: `${names}에 모델을 연결한 것`, en: `connecting models to ${names}` },
  }
}

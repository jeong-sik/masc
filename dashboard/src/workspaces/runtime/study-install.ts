import type { SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { type RecordSpec } from './addon-inputs'

/** A carried package template. A matching name on an arbitrary manifest
 *  path never grants it access to records. */
export const QUIZ_PACKAGE = 'operator-quiz'
export const STUDY_CONTEXT = [
  { kind: 'world_memory', label: 'World Memory 공유 항목', scope: '현재 공유 중인 기억만 읽습니다. Keeper 개인 메모는 제외합니다.' },
  { kind: 'tasks', label: 'Task', scope: '팀 전체 작업의 상태와 설명, 담당자, 완료 메모나 취소 사유를 읽습니다.' },
  { kind: 'goals', label: 'Goal', scope: '공유 목표의 단계와 측정 기준, 최근 검토 메모를 읽습니다.' },
] as const

const STARTING_SOURCES = [
  { kind: 'board', label: 'Board 공개 글', visibilities: ['public'] },
  { kind: 'wiki', label: 'Wiki' },
  { kind: 'artifacts', label: '게시된 공유 Artifact', visibilities: ['shared'] },
  ...STUDY_CONTEXT,
] as const satisfies readonly (RecordSpec & { label: string })[]

type Option = typeof STARTING_SOURCES[number]
export interface StudyInstall {
  readonly timezone: string
  readonly language: string
  readonly sources: readonly Option['kind'][]
}

export function newStudyInstall(): StudyInstall {
  return { language: 'ko', timezone: new Intl.DateTimeFormat().resolvedOptions().timeZone, sources: [] }
}

// Browser lookups ignore case. Workers open a case-sensitive IANA zone file.
export function studyZoneOf(input: string): string | null {
  const timeZone = input.trim()
  if (!timeZone || /^[+-]/.test(timeZone)) return null
  try {
    return new Intl.DateTimeFormat('ko', { timeZone }).resolvedOptions().timeZone
  } catch (error) {
    if (error instanceof RangeError) return null
    throw error
  }
}

export function installationProblem(settings: StudyInstall): string | null {
  if (!settings.sources.length) return '문제를 만들 자료를 골라 주세요.'
  if (!settings.language.trim()) return '문제를 쓸 언어를 적어 주세요.'
  return studyZoneOf(settings.timezone) === null ? '지역 시간대를 확인하세요. 예시 Asia/Seoul' : null
}

export function startingRecords(settings: StudyInstall): readonly RecordSpec[] {
  return STARTING_SOURCES.filter((source) => settings.sources.includes(source.kind))
}

export function StudyInstallFields({ settings, disabled, onChange }: {
  settings: StudyInstall
  disabled: boolean
  onChange: (settings: StudyInstall) => void
}) {
  const addContext = () => onChange({
    ...settings,
    sources: [...new Set<Option['kind']>([...settings.sources, 'world_memory', 'tasks'])],
  })
  return html`
    <fieldset className="study-setup" disabled=${disabled}>
      <legend>World에서 공부할 내용</legend>
      <div className="study-line">
        <span>어떤 판단이 실제 작업에 이어졌는지 복습하려면</span>
        <button type="button" className="btn-ghost" onClick=${addContext}
          disabled=${settings.sources.includes('tasks') && settings.sources.includes('world_memory')}>공유 기억과 Task 함께 선택</button>
      </div>
      <div className="study-switch">
        ${STARTING_SOURCES.map(({ label, kind }) => html`
          <label key=${kind}>
            <input type="checkbox" checked=${settings.sources.includes(kind)}
              onChange=${(e: SyntheticEvent<HTMLInputElement>) => {
                const sources = e.currentTarget.checked ? [...settings.sources, kind] : settings.sources.filter(x => x !== kind)
                onChange({ ...settings, sources })
              }} />
            ${label}
          </label>
        `)}
      </div>
      ${STUDY_CONTEXT.filter(source => settings.sources.includes(source.kind)).map(source => html`
        <small key=${source.kind}><b>${source.label}</b> · ${source.scope}</small>`)}
      <small>선택한 자료의 본문과 풀이 기록은 출제·채점 모델로 전송될 수 있습니다.
        읽은 내용은 퀴즈 기록에 남습니다.
        저장소, GitHub PR, 비공개 자료는 등록 후 ‘기록 권한’에서 추가할 수 있습니다.</small>
      <div className="study-switch">
        <label>문제 언어
          <input type="text" value=${settings.language}
            onInput=${(e: SyntheticEvent<HTMLInputElement>) => onChange({ ...settings, language: e.currentTarget.value })} />
        </label>
        <label>학습 기록 시간대
          <input type="text" value=${settings.timezone}
            onInput=${(e: SyntheticEvent<HTMLInputElement>) => onChange({ ...settings, timezone: e.currentTarget.value })} />
        </label>
      </div>
      <small>설치한 뒤 ‘정기 출제’에서 시간과 문제 수를 정하세요.
        새 문제는 author 모델이 노트 정리와 출제를 두 단계로 진행합니다. 서술형 채점에는 grade 모델이 필요합니다.</small>
    </fieldset>
  `
}

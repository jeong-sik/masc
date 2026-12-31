/**
 * One preset, named rather than counted (`Query.preset`).
 *
 * - Each prompt override the preset holds is compared with the text in force
 *   now (the list the page reads beside the presets). A restore sets
 *   the overrides exactly, so an override in force now that the preset does
 *   not hold is listed as one the restore clears. Until the list is read
 *   it says it cannot tell what the restore clears.
 * - Keeper instructions, runtime assignments and internal jobs are listed as
 *   the preset would write them. Whoever may not read a Keeper sees its row
 *   without the instructions.
 * - Restore and delete ask once more inline before sending. Restore names the
 *   `_autosave` preset it overwrites, and says what restoring `_autosave`
 *   does not undo (`Prompt_preset.restore`): keeper instructions are written
 *   only for the keepers that preset holds. It names the jobs whose settings
 *   it takes away, each with whether it runs from then on, and the shared
 *   prompts' unsaved drafts, which outlast the restore and would overwrite
 *   what it set if saved. Delete says it cannot be undone.
 * - A restore sets the runtime assignments and the jobs of MASC to what the
 *   preset holds exactly, so their sections say what happens to a keeper or a
 *   job missing from it.
 */

import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { Fragment, useEffect, useState } from 'react'
import { createTwoFilesPatch } from 'diff'
import { graphql, useFragment } from 'react-relay'
import { resourceCache, sessionEpoch } from '../../core'
import { fetchRelayQuery } from '../../core/relay-environment'
import { resolveCopy } from '../../lib/copy'
import { decodeFailed, type ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { jobWords } from '../models/words'
import type { PresetDetailOverrides_catalog$key } from '../../__generated__/PresetDetailOverrides_catalog.graphql'
import type { PresetDetailPrompt_prompt$key } from '../../__generated__/PresetDetailPrompt_prompt.graphql'
import type {
  PresetDetailQuery,
  PresetDetailQuery$data,
} from '../../__generated__/PresetDetailQuery.graphql'
import { TimeAgo } from '../../components/common/time-ago'
import { UnifiedDiffView } from '../../components/common/unified-diff'
import { stepBody } from '../models/changes'
import { Chip } from './prompt-chip'
import { DefaultPromptsLine } from './preset-restore-report'
import { noteStyle } from './prompt-styles'
import './prompts.css'
import {
  AUTOSAVE_PRESET,
  type DefaultPrompts,
  type JobBackToDefault,
  type PresetShow,
  type PresetSnapshot,
} from './presets-wire'

const overridesFragment = graphql`
  fragment PresetDetailOverrides_catalog on PromptCatalog {
    prompts {
      key
      source
      ...PresetDetailPrompt_prompt
    }
  }
`

/** `key` and `source` are what the list above reads: an answer that holds a changed prompt has to bring them too. */
const promptFragment = graphql`
  fragment PresetDetailPrompt_prompt on PromptItem {
    key
    source
    effective
  }
`

export const presetDetailQuery = graphql`
  query PresetDetailQuery($name: String!) {
    preset(name: $name) {
      __typename
      ... on PresetDetailFound {
        directory
        preset {
          name
          description
          createdAt
          promptOverrides {
            key
            value
            bytes
            templateVariables
          }
          instructions {
            keeperFile
            bytes
            text
          }
          assignments {
            keeper
            runtime
          }
          lanes {
            laneId
            enabled
            steps {
              service
              model
              effort
              thinking
              ownAccounts
              request {
                key
                valueJson
              }
            }
            maxOutputTokens
          }
        }
        savedSettings {
          status
          reason
        }
        jobsBackToDefault {
          job
          onNow
          onAfter
          lacks
        }
        defaultPrompts {
          status
          changes {
            key
            savedSha256
            currentSha256
          }
        }
      }
      ... on PresetDetailNotFound {
        name
      }
      ... on PresetDetailUnavailable {
        name
        reason
      }
    }
  }
`

type Found = Extract<PresetDetailQuery$data['preset'], { readonly __typename: 'PresetDetailFound' }>
type PresetStep = NonNullable<PresetSnapshot['lanes'][number]['steps']>[number]

// Undefined for a value this client does not know.
function mapLack(
  value: NonNullable<Found['jobsBackToDefault']>[number]['lacks'],
): JobBackToDefault['lacks'] | undefined {
  switch (value) {
    case null:
    case undefined:
      return null
    case 'OUTPUT_LIMIT':
    case 'MODEL':
    case 'ABLE_ACCOUNT':
      return value
    default:
      return undefined
  }
}

export function mapPresetDetailResult(
  result: PresetDetailQuery$data['preset'],
): Result<PresetShow, ApiError> {
  switch (result.__typename) {
    case 'PresetDetailNotFound':
      return err({
        kind: 'not_found',
        status: 404,
        code: 'preset_not_found',
        message: `Preset not found: ${result.name}`,
        retryable: false,
      })
    case 'PresetDetailUnavailable':
      return err({
        kind: 'server',
        status: 500,
        code: 'preset_unavailable',
        message: result.reason,
        retryable: false,
      })
    case 'PresetDetailFound': {
      let savedSettings: PresetShow['saved_settings']
      switch (result.savedSettings.status) {
        case 'MATCHES':
          savedSettings = { status: 'matches' }
          break
        case 'DIFFERS':
          savedSettings = { status: 'differs' }
          break
        case 'UNAVAILABLE':
          if (typeof result.savedSettings.reason !== 'string') {
            return err(decodeFailed('PresetSavedSettings.reason is required when status is UNAVAILABLE'))
          }
          savedSettings = { status: 'unavailable', reason: result.savedSettings.reason }
          break
        default:
          return err(decodeFailed(`Unknown PresetSavedSettingsStatus: ${String(result.savedSettings.status)}`))
      }
      let defaultPrompts: DefaultPrompts
      switch (result.defaultPrompts.status) {
        case 'UNKNOWN':
          defaultPrompts = { status: 'unknown' }
          break
        case 'MATCHES':
          defaultPrompts = { status: 'matches' }
          break
        case 'DIFFERS':
          defaultPrompts = {
            status: 'differs',
            changes: result.defaultPrompts.changes.map((c) => ({
              key: c.key,
              saved_sha256: c.savedSha256 ?? null,
              current_sha256: c.currentSha256 ?? null,
            })),
          }
          break
        default:
          return err(decodeFailed(`Unknown PresetDefaultPromptsStatus: ${String(result.defaultPrompts.status)}`))
      }
      const jobsBackToDefault: JobBackToDefault[] = []
      for (const { job, onNow, onAfter, lacks } of result.jobsBackToDefault ?? []) {
        const known = mapLack(lacks)
        if (known === undefined) return err(decodeFailed(`Unknown ModelJobLack: ${String(lacks)}`))
        jobsBackToDefault.push({ job, on_now: onNow, on_after: onAfter, lacks: known })
      }
      return ok({
        ok: true,
        directory: result.directory,
        saved_settings: savedSettings,
        jobs_back_to_default: result.jobsBackToDefault ? jobsBackToDefault : null,
        default_prompts: defaultPrompts,
        preset: {
          name: result.preset.name,
          description: result.preset.description,
          created_at: result.preset.createdAt,
          prompt_overrides: result.preset.promptOverrides.map((o) => ({
            key: o.key,
            value: o.value,
            bytes: o.bytes,
            template_variables: [...o.templateVariables],
          })),
          instructions: result.preset.instructions.map((ins) => ({
            keeper_file: ins.keeperFile,
            bytes: ins.bytes,
            text: ins.text ?? null,
          })),
          assignments: result.preset.assignments.map((a) => ({
            keeper: a.keeper,
            runtime: a.runtime,
          })),
          lanes: result.preset.lanes.map((lane) => ({
            job: lane.laneId,
            enabled: lane.enabled,
            steps: lane.steps?.map(stepBody) ?? null,
            max_output_tokens: lane.maxOutputTokens ?? null,
          })),
        },
      })
    }
    default:
      return err(decodeFailed(`Unknown PresetDetailResult variant: ${String(result.__typename)}`))
  }
}

export const presetShowCacheKey = (name: string) => `runtime:preset:${name}`

export function loadPresetShow(name: string, reason: 'mount' | 'manual') {
  return resourceCache.fetch<PresetShow>(
    presetShowCacheKey(name),
    async (signal) => {
      const res = await fetchRelayQuery<PresetDetailQuery>(presetDetailQuery, { name }, { signal })
      if (!res.ok) return res
      return mapPresetDetailResult(res.value.preset)
    },
    { ttlMs: 30_000, topics: ['presets'], reason },
  )
}

export interface PresetDetailProps {
  readonly name: string
  /** The shared prompts as the page read them; `null` until it has. */
  readonly catalog: PresetDetailOverrides_catalog$key | null
  /** Shared prompts with a draft nobody saved yet. */
  readonly promptDrafts: readonly string[]
  readonly canEdit: boolean
  readonly busy: boolean
  readonly onRestore: (name: string) => Promise<void>
  readonly onDelete: (name: string) => Promise<void>
}

type Pending = 'restore' | 'delete'

const preStyle = {
  margin: 0,
  padding: 'var(--sp-2)',
  background: 'var(--bg-0)',
  border: '1px solid var(--line-quiet)',
  borderRadius: 'var(--radius-sm)',
  fontSize: 'var(--fs-12)',
  whiteSpace: 'pre-wrap',
  overflowWrap: 'anywhere',
  maxHeight: '40vh',
  overflowY: 'auto',
} as const

function Section({ title, count, children, note }: {
  title: string
  count: number
  children: unknown
  /** Said whether the section holds something or not. */
  note?: unknown
}) {
  return html`
    <section className="wka-card" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
      <h4 style=${{ margin: 0, fontSize: 'var(--fs-13)' }}>${title} (${count})</h4>
      ${count === 0 ? html`<div className="dtable-absent">없습니다.</div>` : children}
      ${note}
    </section>
  `
}

/** One text the preset holds, beside the text in force. */
function Override(props: {
  override: PresetSnapshot['prompt_overrides'][number]
  /** The prompt with that key: `null` when there is none, `undefined` until the prompts are read. */
  prompt: PresetDetailPrompt_prompt$key | null | undefined
}) {
  const { key, value, bytes } = props.override
  const now = useFragment(promptFragment, props.prompt)?.effective
  const status = props.prompt === undefined
    ? html`<${Chip} tone="neutral">지금 텍스트를 아직 못 읽음</${Chip}>`
    : now === undefined
      ? html`<${Chip} tone="warn">지금 카탈로그에 없는 키</${Chip}>`
      : now === value
        ? html`<${Chip} tone="ok">지금과 같음</${Chip}>`
        : html`<${Chip} tone="warn">지금과 다름</${Chip}>`
  return html`
    <details data-testid="preset-override">
      <summary style=${{ cursor: 'pointer', display: 'flex', gap: 'var(--sp-1)', alignItems: 'center', flexWrap: 'wrap' }}>
        <span className="mono" style=${{ fontSize: 'var(--fs-12)' }}>${key}</span>
        <${Chip} tone="neutral">${bytes} bytes</${Chip}>
        ${status}
      </summary>
      ${now !== undefined && now !== value
        ? html`<${UnifiedDiffView}
            diffText=${createTwoFilesPatch(`지금 · ${key}`, `프리셋 · ${key}`, now, value, undefined, undefined, { context: 3 })}
            testId="preset-override-diff"
          />`
        : html`<pre className="mono" style=${preStyle}>${value}</pre>`}
    </details>
  `
}

function Overrides({ preset, catalog }: { preset: PresetSnapshot; catalog: PresetDetailOverrides_catalog$key | null }) {
  const prompts = useFragment(overridesFragment, catalog)?.prompts
  const held = new Set(preset.prompt_overrides.map(o => o.key))
  const cleared = prompts?.filter(p => p.source === 'OVERRIDE' && !held.has(p.key)) ?? []
  const lost = html`
    ${prompts === undefined && html`
      <div role="status" data-testid="preset-clears-unknown" style=${{ ...noteStyle, color: 'var(--warn-fg)' }}>
        지금 쓰는 공유 프롬프트를 아직 읽지 못해서, 복원하면 어떤 글이 기본 글로 돌아가는지 알 수 없습니다.
      </div>
    `}
    ${cleared.length > 0 && html`
      <div role="status" data-testid="preset-clears" style=${{ ...noteStyle, color: 'var(--warn-fg)' }}>
        복원하면 지금 쓰는 고친 글 ${cleared.length}개를 지우고 기본 글로 돌아갑니다: <span className="mono">${cleared.map(p => p.key).join(', ')}</span>
      </div>
    `}
  `
  return html`
    <${Section} title="고친 공유 프롬프트" count=${preset.prompt_overrides.length} note=${lost}>
      ${preset.prompt_overrides.map(o => html`
        <${Override} key=${o.key} override=${o} prompt=${prompts && (prompts.find(p => p.key === o.key) ?? null)} />
      `)}
    </${Section}>
  `
}

/** A step on one line: the model and how hard it thinks, then who answers and what goes along with a call. */
function stepWords(step: PresetStep): string {
  const thinking = step.thinking === undefined ? null : step.thinking ? '사고 켬' : '사고 끔'
  return [
    [step.model, step.effort, thinking].filter(Boolean).join(' '),
    step.service,
    step.accounts && `계정 ${step.accounts.join(', ')}`,
    ...Object.entries(step.request ?? {}).map(([key, value]) => `${key} ${JSON.stringify(value)}`),
  ].filter(Boolean).join(' · ')
}

function Body({ show, catalog }: { show: PresetShow; catalog: PresetDetailOverrides_catalog$key | null }) {
  const { preset } = show
  return html`
    <${Section} title="Keeper마다 쓰는 모델 순서" count=${preset.assignments.length}>
      <div style=${noteStyle}>복원하면 Keeper마다 쓰는 순서를 이 목록으로 맞춥니다. 여기 없는 Keeper는 고른 순서를 지워 기본 순서를 씁니다.</div>
      <div className="pr-assignments">
        ${preset.assignments.map(a => html`<${Fragment} key=${a.keeper}><span className="mono">${a.keeper}</span><span className="mono">${a.runtime}</span><//>`)}
      </div>
    </${Section}>
    <${Section} title="내부 작업" count=${preset.lanes.length}>
      <div style=${noteStyle}>여기 없는 작업은 복원하면 설정을 지워 기본으로 돌아갑니다. Add-on의 작업은 그대로 둡니다.</div>
      ${preset.lanes.map(l => html`
        <div key=${l.job} data-testid="preset-job" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-0)', fontSize: 'var(--fs-12)' }}>
          <div style=${{ display: 'flex', gap: 'var(--sp-1)', alignItems: 'center', flexWrap: 'wrap' }}>
            <span>${resolveCopy(jobWords(l.job).name)}</span>
            <span className="mono" style=${{ color: 'var(--fg-3)' }}>${l.job}</span>
            <${Chip} tone=${l.enabled ? 'ok' : 'neutral'}>${l.enabled ? '켜짐' : '꺼짐'}</${Chip}>
            ${l.max_output_tokens !== null && html`<${Chip} tone="neutral">출력 길이 ${l.max_output_tokens} 토큰</${Chip}>`}
          </div>
          ${l.steps === null
            ? html`<div style=${noteStyle}>기본 순서를 따릅니다.</div>`
            : html`
              <ol className="mono" style=${{ ...noteStyle, margin: 0, paddingLeft: 'var(--sp-5)', overflowWrap: 'anywhere' }}>
                ${l.steps.map((step, index) => html`<li key=${index}>${stepWords(step)}</li>`)}
              </ol>
            `}
        </div>
      `)}
    </${Section}>
    <${Section} title="Keeper 지시문 · 다시 켤 때 적용" count=${preset.instructions.length}>
      ${preset.instructions.map(i => html`
        <details key=${i.keeper_file}>
          <summary style=${{ cursor: 'pointer' }}><span className="mono" style=${{ fontSize: 'var(--fs-12)' }}>${i.keeper_file}</span> <span style=${noteStyle}>${i.bytes} bytes</span></summary>
          ${i.text === null
            ? html`<div style=${noteStyle}>볼 권한이 없거나 이 서버에 등록되지 않은 Keeper라서 내용이 보이지 않습니다.</div>`
            : html`<pre className="mono" style=${preStyle}>${i.text}</pre>`}
        </details>
      `)}
    </${Section}>
    <${Overrides} preset=${preset} catalog=${catalog} />
    <div style=${{ ...noteStyle, overflowWrap: 'anywhere' }}>저장한 곳: <span className="mono">${show.directory}</span></div>
  `
}

const LACK_WORDS: Record<NonNullable<JobBackToDefault['lacks']>, string> = {
  OUTPUT_LIMIT: '출력 길이 한도가 없어 돌지 않습니다.',
  MODEL: '따를 기본 순서가 없어 돌지 않습니다.',
  ABLE_ACCOUNT: '기본 순서에 이 일을 할 수 있는 계정이 없어 돌지 않습니다.',
}

function wordsOnceRestored({ on_now, on_after, lacks }: JobBackToDefault): string {
  if (lacks !== null) return LACK_WORDS[lacks]
  if (!on_after) return on_now ? '복원하면 꺼집니다.' : '계속 꺼져 있습니다.'
  return on_now ? '기본 순서를 따릅니다.' : '지금 꺼져 있고, 복원하면 다시 켜집니다.'
}

function JobsBackToDefault({ jobs }: { jobs: PresetShow['jobs_back_to_default'] }) {
  if (jobs?.length === 0) return null
  return html`
    <div data-testid="preset-jobs-back-to-default">
      ${jobs === null
        ? '지금 runtime.toml 로는, 어떤 내부 작업의 설정이 지워지는지 알 수 없습니다.'
        : html`
          이 프리셋에 없는 내부 작업 ${jobs.length}개는 설정을 지웁니다.
          <ul style=${{ margin: 0, paddingLeft: 'var(--sp-5)' }}>
            ${jobs.map(back => html`
              <li key=${back.job} style=${back.on_now === back.on_after && back.lacks === null ? undefined : { color: 'var(--warn-fg)' }}>
                ${resolveCopy(jobWords(back.job).name)}: ${wordsOnceRestored(back)}
              </li>
            `)}
          </ul>
        `}
    </div>
  `
}

function savedSettingsChip(show: PresetShow) {
  switch (show.saved_settings.status) {
    case 'matches':
      return html`<${Chip} tone="ok">지금 설정과 같음</${Chip}>`
    case 'differs':
      return html`<${Chip} tone="warn">지금 설정과 다름</${Chip}>`
    case 'unavailable':
      return html`<${Chip} tone="bad" title=${show.saved_settings.reason}>비교 못 함</${Chip}>`
  }
}

export function PresetDetail({ name, catalog, promptDrafts, canEdit, busy, onRestore, onDelete }: PresetDetailProps) {
  const epoch = sessionEpoch.value
  const obs = resourceCache.observe<PresetShow>(presetShowCacheKey(name)).value
  const [pending, setPending] = useState<Pending | null>(null)

  useEffect(() => {
    void loadPresetShow(name, 'mount')
  }, [name, epoch])

  const run = (action: Pending) => {
    if (busy) return
    setPending(null)
    void (action === 'restore' ? onRestore(name) : onDelete(name))
  }

  // The question says what becomes of the jobs as they are now, so nobody can
  // answer it before this read does.
  const askToRestore = () => {
    setPending('restore')
    void loadPresetShow(name, 'manual')
  }

  const show = obs.kind === 'value' ? obs.data : null
  const current = obs.kind === 'value' && !obs.stale
  const isAutosave = name === AUTOSAVE_PRESET
  return html`
    <div data-testid="preset-detail" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', minWidth: 0 }}>
      <div className="wka-card" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
        <div className="wka-h"><h3 className="mono" style=${{ overflowWrap: 'anywhere' }}>${name}</h3></div>
        ${show !== null && html`
          <div style=${{ fontSize: 'var(--fs-13)', color: 'var(--fg-2)' }}>${show.preset.description || '설명 없음'}</div>
          <div style=${{ display: 'flex', gap: 'var(--sp-1)', flexWrap: 'wrap', alignItems: 'center' }}>
            ${savedSettingsChip(show)}
            <${DefaultPromptsLine} defaults=${show.default_prompts} />
            <span style=${noteStyle}><${TimeAgo} timestamp=${show.preset.created_at} /> 저장</span>
          </div>
        `}
        ${obs.kind === 'failed' && html`<div role="alert" className="ap-error">프리셋을 읽지 못했습니다: ${obs.error.message}</div>`}
        ${obs.kind === 'loading' && html`<div className="dtable-absent">프리셋 불러오는 중…</div>`}
        ${obs.kind === 'absent' && html`<div role="alert" className="ap-error" data-testid="preset-absent">이 프리셋을 읽지 못했습니다${obs.reason === undefined ? '.' : `: ${obs.reason}`}</div>`}
        ${obs.kind === 'unreported' && html`<div role="alert" className="ap-error">서버가 이 프리셋을 알려 주지 않았습니다${obs.reason === undefined ? '.' : `: ${obs.reason}`}</div>`}
        ${canEdit && html`
          <div style=${{ display: 'flex', gap: 'var(--sp-1)', flexWrap: 'wrap' }}>
            <button type="button" className="btn-primary" data-testid="preset-restore" disabled=${busy || show === null} onClick=${askToRestore}>
              이 프리셋으로 복원
            </button>
            <button type="button" className="btn-ghost ap-danger-btn" data-testid="preset-delete" disabled=${busy} onClick=${() => setPending('delete')}>
              삭제
            </button>
          </div>
        `}
        ${pending === 'restore' && html`
          <div className="ap-inline-panel" data-testid="preset-restore-confirm">
            <div role="alert" style=${noteStyle}>
              지금 상태를 <span className="mono">${AUTOSAVE_PRESET}</span>에 저장하고(이전 <span className="mono">${AUTOSAVE_PRESET}</span>는 덮어씁니다) <span className="mono">${name}</span>을 적용합니다.
              모델 순서, 내부 작업, 공유 프롬프트는 이 프리셋대로 맞추고, Keeper 지시문은 각 Keeper를 다시 켤 때 적용됩니다.
              ${show !== null && html`<${JobsBackToDefault} jobs=${show.jobs_back_to_default} />`}
              ${isAutosave && html`<div>Keeper 지시문은 이 프리셋에 있는 것만 다시 씁니다. 마지막 복원이 새로 준 지시문은 남습니다.</div>`}
              ${promptDrafts.length > 0 && html`
                <div data-testid="preset-restore-drafts">「공유 프롬프트」 화면에서 저장하지 않은 초안 ${promptDrafts.length}개는 그대로 남습니다(<span className="mono">${promptDrafts.join(', ')}</span>). 복원한 뒤 그 초안을 저장하면 복원한 글을 덮어씁니다.</div>
              `}
            </div>
            <div style=${{ display: 'flex', gap: 'var(--sp-1)' }}>
              <button type="button" className="btn-primary" data-testid="preset-restore-go" disabled=${busy || !current} onKeyDown=${preventRepeatedEnter} onClick=${() => void run('restore')}>복원</button>
              <button type="button" className="btn-ghost" disabled=${busy} onClick=${() => setPending(null)}>취소</button>
            </div>
          </div>
        `}
        ${pending === 'delete' && html`
          <div className="ap-inline-panel ap-inline-panel--err" data-testid="preset-delete-confirm">
            <span role="alert" style=${{ ...noteStyle, color: 'var(--err-fg)' }}><span className="mono">${name}</span> 프리셋 디렉터리를 삭제합니다. 되돌릴 수 없습니다.</span>
            <div style=${{ display: 'flex', gap: 'var(--sp-1)' }}>
              <button type="button" className="btn-primary ap-danger-solid" data-testid="preset-delete-go" disabled=${busy} onKeyDown=${preventRepeatedEnter} onClick=${() => void run('delete')}>삭제</button>
              <button type="button" className="btn-ghost" disabled=${busy} onClick=${() => setPending(null)}>취소</button>
            </div>
          </div>
        `}
      </div>
      ${show !== null && html`<${Body} show=${show} catalog=${catalog} />`}
    </div>
  `
}

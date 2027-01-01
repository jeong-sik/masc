/**
 * Open the file of another server, read what it would do here, and save it.
 */

import { useEffect, useRef, useState, type ChangeEvent, type SyntheticEvent } from 'react'
import { UnifiedDiffView } from '../../components/common/unified-diff'
import { html } from '../../lib/html'
import {
  applySecrets, previewSecrets, SECRET_GROUPS, type SecretRow,
} from '../../api/settings-secrets'
import {
  applySettings, previewSettings, SETTINGS_ITEMS, type AccountNotReady, type ArrivalChange, type Outcome,
  type PlanRow, type Standing, type WorkflowGroup, type WorkflowRow,
} from '../../api/settings-transfer'
import { SECRET_GROUP_LABEL, SETTINGS_ITEM_LABEL, WORKFLOW_MODEL_LABEL } from './settings-item-label'
import { readMoveFile, type MoveFile } from './settings-move-file'
import { toggled } from './toggled'
import './settings-import-panel.css'

/** What the server said the file would do here. */
interface Compared {
  readonly settings: readonly PlanRow[]
  readonly secrets: readonly SecretRow[]
}

type Stage =
  | { readonly kind: 'empty' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'locked' }
  | { readonly kind: 'comparing' }
  | { readonly kind: 'compared'; readonly compared: Compared }
  | { readonly kind: 'saving'; readonly compared: Compared }
  | { readonly kind: 'saved'; readonly compared: Compared; readonly outcomes: ReadonlyMap<string, Outcome>; readonly failure: string | null }

/** One line of the preview, a setting or a secret. */
interface Line {
  readonly key: string
  readonly name: string
  readonly standing: Standing
  readonly notes: readonly string[]
}

interface Section {
  readonly id: string
  readonly label: string
  readonly inlineDiff?: boolean
  readonly lines: readonly Line[]
}

export const settingKey = ({ item, name }: Pick<PlanRow, 'item' | 'name'>) => `${item}/${name}`
const secretKey = (name: string) => `secrets/${name}`
export const canBeSaved = ({ standing }: { readonly standing: Standing }) => standing.kind === 'add' || standing.kind === 'change'

const savable = ({ settings, secrets }: Compared): readonly string[] => [
  ...settings.filter(canBeSaved).map(settingKey),
  ...secrets.filter(canBeSaved).map((row) => secretKey(row.name)),
]

const STANDING_LABEL: Readonly<Record<Standing['kind'], string>> = {
  add: '새로 추가',
  change: '바뀜',
  refused: '받을 수 없음',
  same: '같음',
}

const STANDINGS = Object.keys(STANDING_LABEL) as readonly Standing['kind'][]

const OUTCOME_LABEL: Readonly<Record<Outcome['kind'], string>> = {
  written: '저장함',
  unchanged: '이미 같음',
  refused: '저장하지 않음',
  conflict: '그 사이 여기서 바뀌어 저장하지 않음',
  unconfirmed: '저장됐는지 확인하지 못함',
}

export const wentWell = ({ kind }: Outcome) => kind === 'written' || kind === 'unchanged'

function changeText(change: ArrivalChange): string {
  switch (change.kind) {
    case 'next_due': return `다음 실행: ${new Date(change.dueAt).toLocaleString('ko-KR')}`
    case 'goals_dropped': return `여기에 없는 Goal 연결은 빠집니다: ${change.goals.join(', ')}`
    case 'key_files_of_this_server': return `API 키를 이 서버의 파일에서 읽습니다: ${change.providers.join(', ')}`
    case 'tables_of_this_server': return `이 서버의 값을 그대로 둡니다: ${change.tables.join(', ')}`
    case 'settings_left_out': return `이 서버에 없는 설정은 빠집니다: ${change.settings.join(', ')}`
  }
}

function notReadyText(account: AccountNotReady): string {
  switch (account.missing) {
    case 'key_file': return `${account.provider} (키 파일 없음)`
    case 'environment': return `${account.provider} (환경 변수 ${account.variable} 없음)`
    case 'login': return `${account.provider} (로그인 필요)`
  }
}

/** An account whose own key is saved from the same file does not lack it. */
function notReady(row: PlanRow, keyArrives: (provider: string) => boolean): readonly string[] {
  const accounts = row.notes.flatMap((note) => note.accounts)
    .filter((account) => account.missing !== 'key_file' || !keyArrives(account.provider))
  return accounts.length === 0 ? [] : [`여기서 아직 쓸 수 없는 계정: ${accounts.map(notReadyText).join(', ')}`]
}

function secretNotes({ group, standing, restartRequired }: SecretRow): readonly string[] {
  if (!restartRequired || standing.kind !== 'add') return []
  // Of the values of a Keeper, only its 1Password references wait for a restart.
  return group === 'keeper_values'
    ? ['저장한 뒤 서버를 다시 켤 때까지 이 범위의 Keeper 명령이 실패할 수 있습니다.']
    : ['서버를 다시 켜면 쓰입니다.']
}

function settingLine(row: PlanRow, keyArrives: (provider: string) => boolean): Line {
  return {
    key: settingKey(row), name: row.name, standing: row.standing,
    notes: [...row.changes.map(changeText), ...notReady(row, keyArrives)],
  }
}

function sectionsOf({ settings, secrets }: Compared, { chosen, outcomes }: Choice): readonly Section[] {
  const keyArrives = (provider: string) => {
    const row = secrets.find(({ group, name }) => group === 'provider_keys' && name === `provider ${provider}`)
    if (row === undefined || row.standing.kind !== 'add') return false
    const outcome = outcomes.get(secretKey(row.name))
    return outcome === undefined ? chosen.has(secretKey(row.name)) : wentWell(outcome)
  }
  return [
    ...SETTINGS_ITEMS.map((item) => ({
      id: item,
      label: SETTINGS_ITEM_LABEL[item],
      lines: settings.filter((row) => row.item === item).map((row) => settingLine(row, keyArrives)),
    })),
    ...SECRET_GROUPS.map((group) => ({
      id: group,
      label: SECRET_GROUP_LABEL[group],
      lines: secrets.filter((row) => row.group === group).map((row) => ({
        key: secretKey(row.name),
        name: row.name,
        standing: row.standing,
        notes: secretNotes(row),
      })),
    })),
  ].filter(({ lines }) => lines.length > 0)
}

function countsText(lines: readonly Pick<Line, 'standing'>[]): string {
  return STANDINGS
    .map((kind) => ({ kind, count: lines.filter((line) => line.standing.kind === kind).length }))
    .filter(({ count }) => count > 0)
    .map(({ kind, count }) => `${STANDING_LABEL[kind]} ${count.toLocaleString()}개`)
    .join(' · ')
}

interface Choice {
  readonly chosen: ReadonlySet<string>
  readonly locked: boolean
  readonly choose: (key: string) => void
  readonly outcomes: ReadonlyMap<string, Outcome>
}

function LineRow({ line, choice, inlineDiff }: { readonly line: Line; readonly choice: Choice; readonly inlineDiff?: boolean }) {
  const outcome = choice.outcomes.get(line.key)
  return html`
    <li className="set-import-row" data-standing=${line.standing.kind}>
      <label className="set-import-head">
        ${canBeSaved(line) && html`
          <input type="checkbox" checked=${choice.chosen.has(line.key)} disabled=${choice.locked}
            onChange=${() => choice.choose(line.key)} />
        `}
        <span className="mono">${line.name}</span>
        <span className="set-import-standing">${STANDING_LABEL[line.standing.kind]}</span>
      </label>
      ${outcome !== undefined && html`
        <div className=${wentWell(outcome) ? 'set-import-change' : 'ap-error'} data-outcome=${outcome.kind}>
          ${OUTCOME_LABEL[outcome.kind]}${'reason' in outcome ? `: ${outcome.reason}` : ''}
        </div>
      `}
      ${line.standing.kind === 'refused' && html`<div className="ap-error">${line.standing.reason}</div>`}
      ${line.notes.map((note) => html`<div key=${note} className="set-import-change">${note}</div>`)}
      ${line.standing.kind === 'change' && html`
        ${inlineDiff ? html`<pre className="wf-route-change">${line.standing.diff}</pre>` : html`
          <details>
            <summary>바뀌는 줄</summary>
            <${UnifiedDiffView} diffText=${line.standing.diff} />
          </details>`}
      `}
    </li>
  `
}

/** Opened by itself only where something does not go in. */
function SectionRows({ section, choice, workflow = false }: { readonly section: Section; readonly choice: Choice; readonly workflow?: boolean }) {
  const failed = section.lines.some((line) => {
    const outcome = choice.outcomes.get(line.key)
    return line.standing.kind === 'refused' || (outcome !== undefined && !wentWell(outcome))
  })
  return html`
    <details data-item=${section.id} open=${failed || (workflow && section.lines.some(canBeSaved))}>
      <summary>${section.label} · ${countsText(section.lines)}</summary>
      <ul className="set-import-rows">
        ${section.lines.map((line) => html`<${LineRow} key=${line.key} line=${line} choice=${choice} inlineDiff=${section.inlineDiff} />`)}
      </ul>
    </details>
  `
}

function workflowSection(group: WorkflowGroup) {
  switch (group) {
    case 'queue_wakes': return { label: '대기열 예약', inlineDiff: true }
    case 'patchbay_wakes': return { label: '패치베이 예약', inlineDiff: true }
    case 'addon_schedules': return { label: 'Add-on 실행 예약', inlineDiff: true }
    case 'runtime': return { label: WORKFLOW_MODEL_LABEL, inlineDiff: true }
    default: return { label: SETTINGS_ITEM_LABEL[group], inlineDiff: false }
  }
}

/** Keep the server's write order even when a selection skips entire groups. */
function workflowSections(rows: readonly WorkflowRow[]): Section[] {
  const groups = new Map<WorkflowGroup, Line[]>()
  for (const row of rows) {
    const lines = groups.get(row.saveGroup) ?? []
    const line = settingLine(row, () => false)
    const patch = row.patch
    if (patch) {
      const note = `저장 후 ${patch.enabled ? '켜짐' : '꺼짐'} · 연결 ${patch.cables}개`
      const authority = patch.operatorAuthority ? ['운영자 권한을 사용하는 패치입니다. 실행 담당자와 허용 도구를 확인하세요.'] : []
      lines.push({ ...line, notes: [note, ...authority, ...line.notes] })
    } else lines.push(line)
    groups.set(row.saveGroup, lines)
  }
  return Array.from(groups, ([id, lines]) => ({ id, ...workflowSection(id), lines }))
}

export function WorkflowRows({ rows, choice }: { readonly rows: readonly WorkflowRow[]; readonly choice: Choice }) {
  const [showSame, setShowSame] = useState(false)
  const same = rows.filter(row => row.standing.kind === 'same').length
  const shown = showSame ? rows : rows.filter(row => row.standing.kind !== 'same')
  const sections = workflowSections(shown)
  const order = sections.flatMap(section => {
    const count = section.lines.filter(line => choice.chosen.has(line.key)).length
    return count ? [`${section.label} ${count}개`] : []
  })
  return html`
    <p role="status" data-testid="workflow-order">${!choice.locked && order.length
      ? '저장 순서　' + order.join(' → ')
      : countsText(rows) || '비교할 항목이 없습니다.'}</p>
    ${same > 0 && html`<label>
      <input type="checkbox" checked=${showSame} onChange=${() => setShowSame(!showSame)} />
      그대로인 항목 ${same}개도 보기
    </label>`}
    ${sections.map((section) => html`<${SectionRows} key=${section.id} section=${section} choice=${choice} workflow />`)}
  `
}

export function SettingsImportPanel() {
  const [picked, setPicked] = useState<{ readonly name: string; readonly file: MoveFile } | null>(null)
  const [passphrase, setPassphrase] = useState('')
  const [stage, setStage] = useState<Stage>({ kind: 'empty' })
  const [chosen, setChosen] = useState<ReadonlySet<string>>(new Set())
  const abort = useRef<AbortController | null>(null)

  useEffect(() => () => abort.current?.abort(), [])

  const started = () => {
    abort.current?.abort()
    const controller = new AbortController()
    abort.current = controller
    return controller.signal
  }

  // Without a passphrase the settings alone are read. What was unticked before
  // stays unticked: it may be running on the other server.
  const compare = async (file: MoveFile, unticked: ReadonlySet<string> = new Set()) => {
    const signal = started()
    setStage({ kind: 'comparing' })
    const [settings, secrets] = await Promise.all([
      file.settings === undefined ? null : previewSettings(file.settings, signal),
      file.secrets === undefined || passphrase === '' ? null : previewSecrets(file.secrets, passphrase, signal),
    ])
    if (signal.aborted) return
    if (settings?.ok === false) {
      setStage({ kind: 'failed', message: settings.error.message })
      return
    }
    if (secrets?.ok === false) {
      setStage({ kind: 'failed', message: secrets.error.message })
      return
    }
    const compared = { settings: settings?.value ?? [], secrets: secrets?.value ?? [] }
    setStage({ kind: 'compared', compared })
    setChosen(new Set(savable(compared).filter((key) => !unticked.has(key))))
  }

  // Cleared, so the same file can be picked again after something here changed.
  const pick = async (event: ChangeEvent<HTMLInputElement>) => {
    const from = event.currentTarget.files?.[0]
    event.currentTarget.value = ''
    if (from === undefined) return
    const signal = started()
    setPicked(null)
    let file: MoveFile
    try {
      file = readMoveFile(await from.text())
    } catch (error) {
      if (!signal.aborted) setStage({ kind: 'failed', message: error instanceof Error ? error.message : String(error) })
      return
    }
    if (signal.aborted) return
    setPicked({ name: from.name, file })
    if (file.secrets === undefined) void compare(file)
    else setStage({ kind: 'locked' })
  }

  // Secrets go first: runtime.toml then finds the keys of its accounts.
  const save = async (file: MoveFile, compared: Compared) => {
    const signal = started()
    setStage({ kind: 'saving', compared })
    const outcomes = new Map<string, Outcome>()
    const finish = (failure: string | null) => setStage({ kind: 'saved', compared, outcomes, failure })
    const names = compared.secrets.map((row) => row.name).filter((name) => chosen.has(secretKey(name)))
    if (names.length > 0) {
      const res = await applySecrets(file.secrets, passphrase, names, signal)
      if (signal.aborted) return
      if (!res.ok) {
        finish(`시크릿의 저장 결과를 받지 못했습니다: ${res.error.message} 일부는 저장됐을 수 있습니다. 설정은 저장하지 않았습니다. 다시 비교해 보세요.`)
        return
      }
      res.value.forEach((row) => outcomes.set(secretKey(row.name), row.outcome))
    }
    const rows = compared.settings.filter((row) => chosen.has(settingKey(row)))
    if (rows.length > 0) {
      const res = await applySettings(file.settings, rows, signal)
      if (signal.aborted) return
      if (!res.ok) {
        finish(`설정의 저장 결과를 받지 못했습니다: ${res.error.message} 일부는 저장됐을 수 있으니 다시 비교해 보세요.`)
        return
      }
      res.value.forEach((row) => outcomes.set(settingKey(row), row.outcome))
    }
    finish(null)
  }

  const busy = stage.kind === 'comparing' || stage.kind === 'saving'
  const choice: Choice = {
    chosen,
    locked: stage.kind !== 'compared',
    choose: (key) => setChosen((before) => toggled(before, key)),
    outcomes: stage.kind === 'saved' ? stage.outcomes : new Map(),
  }
  const sections = 'compared' in stage ? sectionsOf(stage.compared, choice) : []
  const saved = [...choice.outcomes.values()].filter((outcome) => outcome.kind === 'written').length
  const notSaved = [...choice.outcomes.values()].filter((outcome) => !wentWell(outcome)).length
  const newKeepers = 'compared' in stage && stage.compared.settings.some((row) =>
    row.item === 'keepers' && row.standing.kind === 'add' && choice.outcomes.get(settingKey(row))?.kind === 'written')
  const afterRestart = 'compared' in stage
    ? stage.compared.secrets.filter((row) =>
        row.restartRequired && choice.outcomes.get(secretKey(row.name))?.kind === 'written')
    : []

  return html`
    <div className="set-import-wrap" data-testid="settings-import-panel">
      <label className="set-import-file">
        다른 서버에서 내보낸 파일
        <input type="file" accept=".json,application/json" data-testid="settings-import-file" disabled=${busy}
          onChange=${(event: ChangeEvent<HTMLInputElement>) => void pick(event)} />
      </label>
      ${picked !== null && html`<p className="mono">${picked.name}</p>`}
      ${picked !== null && picked.file.secrets !== undefined && (stage.kind === 'locked' || stage.kind === 'failed') && html`
        <label className="set-import-file">
          암호
          <input type="password" autoComplete="off" className="ap-input" data-testid="settings-import-passphrase"
            value=${passphrase}
            onInput=${(event: SyntheticEvent<HTMLInputElement>) => setPassphrase(event.currentTarget.value)} />
        </label>
        <button type="button" className="btn-primary" data-testid="settings-import-open"
          onClick=${() => void compare(picked.file)}>
          ${passphrase === '' ? '시크릿 없이 열기' : '열기'}
        </button>
      `}
      ${stage.kind === 'comparing' && html`<div className="dtable-absent">비교 중…</div>`}
      ${stage.kind === 'failed' && html`<div role="alert" className="ap-error">파일을 열지 못했습니다: ${stage.message}</div>`}
      ${'compared' in stage && html`
        <div className="set-import-plan" data-testid="settings-import-plan">
          <p>${countsText(sections.flatMap((section) => section.lines)) || '파일에 든 것이 없습니다.'}</p>
          ${sections.map((section) => html`<${SectionRows} key=${section.id} section=${section} choice=${choice} />`)}
        </div>
      `}
      ${stage.kind === 'saved' && stage.failure !== null && html`
        <div role="alert" className="ap-error">${stage.failure}</div>
      `}
      ${stage.kind === 'saved' && html`
        <p data-testid="settings-import-saved">
          ${saved.toLocaleString()}개를 저장했습니다.
          ${notSaved > 0 && ` ${notSaved.toLocaleString()}개는 저장하지 못했거나 저장됐는지 확인하지 못했습니다. 이유는 각 줄에 있습니다.`}
          ${newKeepers && ' 새로 가져온 Keeper는 켜야 움직입니다.'}
          ${afterRestart.length > 0 && ` 서버를 다시 켜면 쓰이는 것: ${afterRestart.map((row) => row.name).join(', ')}`}
        </p>
      `}
      ${(stage.kind === 'compared' || stage.kind === 'saving') && savable(stage.compared).length > 0 && html`
        <p data-testid="settings-import-both-run">
          켜져 있던 것은 켜진 채로 들어옵니다. 옛 서버를 끄거나, 두 서버에서 겹치면 안 되는 것의 체크를 빼세요:
          예약, 패치, Lane Add-on, 커넥터 토큰, OAuth 로그인이 든 값. OAuth 로그인은 두 서버가 같이 쓰면 한쪽이 풀립니다.
        </p>
      `}
      ${picked !== null && 'compared' in stage && html`
        <div className="set-export-actions">
          ${stage.kind === 'saved'
            ? html`
                <button type="button" className="btn-primary" data-testid="settings-import-again"
                  onClick=${() => void compare(picked.file, new Set(savable(stage.compared).filter((key) => !chosen.has(key))))}>다시 비교</button>
              `
            : html`
                <button type="button" className="btn-primary" data-testid="settings-import-apply"
                  disabled=${busy || chosen.size === 0} onClick=${() => void save(picked.file, stage.compared)}>
                  ${stage.kind === 'saving' ? '저장하는 중…' : `${chosen.size.toLocaleString()}개 저장`}
                </button>
              `}
        </div>
      `}
    </div>
  `
}

/**
 * Flow helper modal for `1 Lanes → Workflows` ("흐름 도우미").
 *
 * A lane is not a stored record: `buildWorkflowLanes` draws it from the records
 * below whenever they exist. This form only writes them in one place.
 *
 * Lets operators place a Keeper and loosely attach any combination of:
 *   - an initial Task (optionally linked to a Goal),
 *   - a Schedule (`masc_schedule_create`: immediate one-shot or interval),
 *   - an Add-on output subscription (with optional `wake = true/false`).
 *
 * Writes strictly to MASC's existing authoritative APIs — zero raw TOML required.
 */

import { html } from '../../lib/html'
import {
  useCallback,
  useEffect,
  useId,
  useMemo,
  useRef,
  useState,
  type SyntheticEvent,
} from 'react'
import { DialogOverlay } from '../../components/common/dialog'
import {
  authSession,
  canAccessAdmin,
  canWriteWorkspaceContent,
  currentSessionEpoch,
  isEpochCurrent,
} from '../../core/auth'
import { apiMutate } from '../../core/transport'
import { modulesOf, type Rack } from '../runtime/addon-rack'
import {
  decodeSubscriptionConfig,
  saveRequest,
  SUBSCRIPTIONS_PATH,
  withSubscription,
  withSubscriptionWake,
  type SubscriptionConfig,
} from '../runtime/addon-subscriptions'
import { asNonEmptyString, callMcpToolViaCore, goalChoiceLabel, goalSelectChoices, isRecord, type GoalItem } from '../work/types'

export interface AddonOutputOption {
  readonly key: string
  readonly runId: string
  readonly installationId: string
  readonly outputId: string
  readonly label: string
}

export interface LanesComposerProps {
  readonly keepers: readonly string[]
  readonly goals: readonly GoalItem[]
  readonly rack: Rack | null
  readonly subscriptionConfig: SubscriptionConfig | null
  readonly canEditSubscriptions: boolean
  readonly initialKeeper?: string
  readonly initialGoalId?: string
  readonly onCreated: (summary: string) => void
  readonly onPartialRefresh?: () => void
  readonly onClose: () => void
}

function addonOutputOptionsOf(rack: Rack | null): readonly AddonOutputOption[] {
  if (rack === null) return []
  const seen = new Set<string>()
  const out: AddonOutputOption[] = []
  for (const mod of modulesOf(rack)) {
    if (mod.installationId === null || mod.runId === null) continue
    if (mod.wiring === null || !mod.wiring.ok) continue
    for (const outputId of mod.wiring.value.outputs) {
      const key = JSON.stringify([mod.runId, mod.installationId, outputId])
      if (seen.has(key)) continue
      seen.add(key)
      out.push({
        key,
        runId: mod.runId,
        installationId: mod.installationId,
        outputId,
        label: `${mod.title} (${mod.runId}) / ${outputId}`,
      })
    }
  }
  return out
}

type ScheduleMode = 'none' | 'one_shot' | 'interval'

interface CreatedTask {
  readonly id: string
  readonly title: string
}

export function LanesComposer(props: LanesComposerProps) {
  const titleId = useId()
  const focusRef = useRef<HTMLSelectElement>(null)
  const mountedRef = useRef(true)
  const submitOwnerRef = useRef<symbol | null>(null)
  const onCloseRef = useRef(props.onClose)
  onCloseRef.current = props.onClose

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  const outputOptions = useMemo(() => addonOutputOptionsOf(props.rack), [props.rack])

  const [keeper, setKeeper] = useState(props.initialKeeper ?? props.keepers[0] ?? '')
  useEffect(() => {
    if (keeper === '' && props.keepers.length > 0) {
      setKeeper(props.keepers[0]!)
    }
  }, [keeper, props.keepers])

  const [goalId, setGoalId] = useState(props.initialGoalId ?? '')
  // The held Goal stays listed after it closes, so the select shows the goal
  // the lane will be created under instead of falling back to no Goal.
  const goalChoices = useMemo(() => goalSelectChoices(props.goals, goalId), [props.goals, goalId])
  const [taskTitle, setTaskTitle] = useState('')
  const [taskDesc, setTaskDesc] = useState('')
  // Tasks this dialog created that no wake has named yet. The title field is
  // cleared once its Task exists, so a submit after a failed schedule finds
  // the Task here, not in the field.
  const [unannouncedTasks, setUnannouncedTasks] = useState<readonly CreatedTask[]>([])
  const [scheduleMode, setScheduleMode] = useState<ScheduleMode>('one_shot')
  const [intervalMin, setIntervalMin] = useState('30')
  const [wakeMessage, setWakeMessage] = useState('')
  const [selectedOutputKey, setSelectedOutputKey] = useState('')
  const [subscriptionWake, setSubscriptionWake] = useState(true)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const handleDialogClose = useCallback(() => {
    if (submitOwnerRef.current === null) onCloseRef.current()
  }, [])

  const selectedGoal = goalChoices.find((g) => g.id === goalId) ?? null
  const selectedOutput = outputOptions.find((o) => o.key === selectedOutputKey) ?? null
  const hasUnregisteredKeeper = keeper !== '' && !props.keepers.includes(keeper)

  async function handleSubmit(event: SyntheticEvent) {
    event.preventDefault()
    if (submitOwnerRef.current !== null) return

    const liveSession = authSession.peek()
    const targetKeeper = keeper.trim()
    const trimmedTask = taskTitle.trim()
    const trimmedWakeMsg = wakeMessage.trim()
    const wantsTask = trimmedTask !== ''
    const wantsSchedule = scheduleMode !== 'none'
    const wantsSub = selectedOutput !== null

    if ((wantsTask || wantsSchedule) && !canWriteWorkspaceContent(liveSession)) {
      setError('현재 세션은 읽기 전용이어서 Task나 예약을 생성할 수 없습니다.')
      return
    }
    if (!targetKeeper && (wantsSchedule || wantsSub)) {
      setError('Keeper 를 고르세요.')
      return
    }
    if (wantsSub && (!canAccessAdmin(liveSession) || props.subscriptionConfig === null)) {
      setError('Add-on 구독 구성을 불러오지 못했거나 관리자 권한이 없습니다.')
      return
    }
    if (!wantsTask && !wantsSchedule && !wantsSub) {
      setError('Task, 예약, 또는 Add-on 구독 중 최소 한 가지를 지정하세요.')
      return
    }
    let parsedIntervalMin = 0
    if (wantsSchedule && scheduleMode === 'interval') {
      const trimmedInterval = intervalMin.trim()
      const mins = Number(trimmedInterval)
      if (trimmedInterval === '' || !Number.isSafeInteger(mins) || mins < 1 || !Number.isSafeInteger(mins * 60)) {
        setError('반복 간격은 1분 이상의 안전한 정수여야 합니다.')
        return
      }
      parsedIntervalMin = mins
    }

    const startEpoch = currentSessionEpoch()
    const owner = Symbol('lanes-composer-submit')
    submitOwnerRef.current = owner
    const stillActive = () =>
      mountedRef.current && submitOwnerRef.current === owner && isEpochCurrent(startEpoch)

    setBusy(true)
    setError(null)
    const actions: string[] = []
    let needsPartialRefresh = false
    const partialPrefix = () => (actions.length > 0 ? `(${actions.join(', ')} 이미 생성되어 유지됨) ` : '')
    let tasksToName = unannouncedTasks
    try {
      if (wantsTask) {
        const res = await callMcpToolViaCore('masc_add_task', {
          title: trimmedTask,
          description: taskDesc.trim() || trimmedTask,
          priority: 2,
          ...(selectedGoal ? { goal_id: selectedGoal.id } : {}),
        })
        if (!isEpochCurrent(startEpoch)) return
        if (!res.ok) {
          if (stillActive()) setError(`${partialPrefix()}Task 생성 실패: ${res.error.message}`)
          return
        }
        const taskId = isRecord(res.value.parsed) ? asNonEmptyString(res.value.parsed.task_id) : null
        actions.push(taskId === null ? `Task "${trimmedTask}"` : `Task ${taskId} "${trimmedTask}"`)
        needsPartialRefresh = true
        if (stillActive()) {
          setTaskTitle('')
          setTaskDesc('')
        }
        if (taskId !== null) {
          tasksToName = [...tasksToName, { id: taskId, title: trimmedTask }]
          if (stillActive()) setUnannouncedTasks(tasksToName)
        } else if (wantsSchedule) {
          if (stillActive()) setError(`${partialPrefix()}Task 응답에 task_id 가 없어 예약을 만들지 않았어요.`)
          return
        }
      }

      if (wantsSchedule) {
        if (!canWriteWorkspaceContent(authSession.peek())) {
          if (stillActive()) setError(`${partialPrefix()}예약 생성 실패: 쓰기 권한이 없습니다.`)
          return
        }
        const goalHint = selectedGoal
          ? `[Goal ${selectedGoal.id}: ${selectedGoal.title}] `
          : ''
        // A Task is handed over by the Keeper claiming it. The wake names the Task by id even
        // under a typed instruction: `keeper_task_claim` without an id takes the backlog's
        // highest-priority, oldest Task, which may be another one. The claim is asked only
        // while nobody holds the Task, so an interval wake that comes again after the claim,
        // or after the Task is done, asks nothing.
        const taskHint = tasksToName.length === 0
          ? ''
          : `${tasksToName.map((task) => `Task ${task.id} "${task.title}"`).join(', ')} 를 아직 아무도 맡지 않았으면 맡아 진행하세요. `
        const message = trimmedWakeMsg !== ''
          ? `${taskHint}${trimmedWakeMsg}`
          : `${goalHint}${taskHint}현재 맡은 작업과 목표 도달 상태를 점검하고 다음 단계를 수행하세요.`
        const body: Record<string, unknown> = {
          keeper_name: targetKeeper,
          title: selectedGoal ? `${selectedGoal.title} · ${targetKeeper}` : `${targetKeeper} 작업 깨우기`,
          message,
          due_in_sec: 1,
          recurrence_kind: scheduleMode,
        }
        if (scheduleMode === 'interval') {
          body.recurrence_interval_sec = parsedIntervalMin * 60
        }
        const res = await apiMutate<unknown>('POST', '/api/v1/tools/masc_schedule_create', body)
        if (!isEpochCurrent(startEpoch)) return
        if (!res.ok) {
          if (stillActive()) setError(`${partialPrefix()}예약 생성 실패: ${res.error.message}`)
          return
        }
        if (!isRecord(res.value) || res.value.ok !== true) {
          const detail = isRecord(res.value)
            ? (asNonEmptyString(res.value.message) ?? asNonEmptyString(res.value.error) ?? '원장이 반환한 저장 결과를 확인할 수 없습니다.')
            : '원장이 반환한 저장 결과를 확인할 수 없습니다.'
          if (stillActive()) setError(`${partialPrefix()}예약 생성 실패: ${detail}`)
          return
        }
        actions.push(scheduleMode === 'one_shot' ? `${targetKeeper} 즉시 깨우기` : `${targetKeeper} ${parsedIntervalMin}분 반복 예약`)
        needsPartialRefresh = true
        if (stillActive()) {
          setScheduleMode('none')
          setUnannouncedTasks([])
        }
      }

      if (wantsSub && props.subscriptionConfig && selectedOutput) {
        if (!canAccessAdmin(authSession.peek())) {
          if (stillActive()) setError(`${partialPrefix()}Add-on 구독 저장 실패: 관리자 권한이 필요합니다.`)
          return
        }
        const existing = props.subscriptionConfig.entries.find(
          (entry) =>
            entry.subscription.keeperName === targetKeeper
            && entry.subscription.runId === selectedOutput.runId
            && entry.subscription.installationId === selectedOutput.installationId
            && entry.subscription.outputId === selectedOutput.outputId,
        )
        if (existing && existing.subscription.wake === subscriptionWake) {
          actions.push(`${selectedOutput.installationId}/${selectedOutput.outputId} 기존 구독 유지(${subscriptionWake ? '깨우기 ON' : '참조만'})`)
        } else {
          const candidate = {
            keeperName: targetKeeper,
            runId: selectedOutput.runId,
            installationId: selectedOutput.installationId,
            outputId: selectedOutput.outputId,
            wake: subscriptionWake,
          }
          const added = withSubscription(props.subscriptionConfig, candidate)
          const next = added ?? withSubscriptionWake(props.subscriptionConfig, candidate, subscriptionWake)
          const res = await apiMutate<SubscriptionConfig>(
            'POST',
            SUBSCRIPTIONS_PATH,
            saveRequest(props.subscriptionConfig, next),
            { decode: decodeSubscriptionConfig },
          )
          if (!isEpochCurrent(startEpoch)) return
          if (!res.ok) {
            needsPartialRefresh = true
            if (stillActive()) setError(`${partialPrefix()}Add-on 구독 저장 실패: ${res.error.message}`)
            return
          }
          actions.push(`${selectedOutput.installationId}/${selectedOutput.outputId} 구독(${subscriptionWake ? '깨우기 ON' : '참조만'})`)
        }
      }

      needsPartialRefresh = false
      if (stillActive()) {
        props.onCreated(actions.join(' · '))
      }
    } finally {
      if (submitOwnerRef.current === owner) {
        submitOwnerRef.current = null
        if (mountedRef.current) setBusy(false)
      }
      if (needsPartialRefresh && mountedRef.current && isEpochCurrent(startEpoch)) {
        props.onPartialRefresh?.()
      }
    }
  }

  return html`
    <${DialogOverlay}
      labelledBy=${titleId}
      onClose=${handleDialogClose}
      initialFocusRef=${focusRef}
      panelClass="ln-dialog-panel"
    >
      <form className="ln-composer" data-testid="lanes-composer-form" onSubmit=${(e: SyntheticEvent) => void handleSubmit(e)}>
        <header className="ln-composer-head">
          <h2 id=${titleId}>흐름 도우미</h2>
          <button type="button" className="btn-ghost" disabled=${busy} aria-label="닫기" onClick=${props.onClose}>닫기</button>
        </header>
        <p className="ap-muted">Task·깨우기 예약·Add-on 구독을 한 번에 만들어요. 흐름 칸은 따로 저장하지 않고, Keeper 가 맡은 Task·예약·구독으로 그려요.</p>

        ${error && html`<div className="ap-error" role="alert">${error}</div>`}

        <div className="ln-composer-grid">
          <label className="ln-field">
            <span>Keeper</span>
            <select
              ref=${focusRef}
              value=${keeper}
              disabled=${busy || (props.keepers.length === 0 && !hasUnregisteredKeeper)}
              data-testid="lanes-composer-keeper"
              onChange=${(e: SyntheticEvent) => setKeeper((e.currentTarget as HTMLSelectElement).value)}
            >
              ${hasUnregisteredKeeper && html`<option value=${keeper}>${keeper} (미등록)</option>`}
              ${props.keepers.length === 0 && !hasUnregisteredKeeper
                ? html`<option value="">등록된 Keeper 없음</option>`
                : props.keepers.map((name) => html`<option key=${name} value=${name}>${name}</option>`)}
            </select>
          </label>

          <label className="ln-field">
            <span>Goal</span>
            <select
              value=${goalId}
              disabled=${busy}
              data-testid="lanes-composer-goal"
              onChange=${(e: SyntheticEvent) => setGoalId((e.currentTarget as HTMLSelectElement).value)}
            >
              <option value="">Goal 없이 단독 실행</option>
              ${goalChoices.map((g) => html`<option key=${g.id} value=${g.id}>${goalChoiceLabel(g)}</option>`)}
            </select>
          </label>
        </div>

        <fieldset className="ln-fieldset">
          <legend>Schedule</legend>
          <div className="ln-radio-row">
            <label>
              <input type="radio" name="sched_mode" value="one_shot" checked=${scheduleMode === 'one_shot'} disabled=${busy}
                onChange=${() => setScheduleMode('one_shot')} />
              <span>즉시 1회 깨우기</span>
            </label>
            <label>
              <input type="radio" name="sched_mode" value="interval" checked=${scheduleMode === 'interval'} disabled=${busy}
                onChange=${() => setScheduleMode('interval')} />
              <span>반복 주기</span>
            </label>
            <label>
              <input type="radio" name="sched_mode" value="none" checked=${scheduleMode === 'none'} disabled=${busy}
                onChange=${() => setScheduleMode('none')} />
              <span>예약 안 함</span>
            </label>
          </div>
          ${scheduleMode === 'interval' && html`
            <label className="ln-field ln-field--inline">
              <span>간격 (분)</span>
              <input type="number" min="1" step="1" value=${intervalMin} disabled=${busy}
                data-testid="lanes-composer-interval"
                onInput=${(e: SyntheticEvent) => setIntervalMin((e.currentTarget as HTMLInputElement).value)} />
            </label>
          `}
          ${scheduleMode !== 'none' && html`
            <label className="ln-field">
              <span>지침</span>
              <textarea rows="2" value=${wakeMessage} disabled=${busy}
                placeholder="선택 입력"
                data-testid="lanes-composer-message"
                onInput=${(e: SyntheticEvent) => setWakeMessage((e.currentTarget as HTMLTextAreaElement).value)} />
            </label>
          `}
        </fieldset>

        <fieldset className="ln-fieldset">
          <legend>Add-on 구독</legend>
          ${!props.canEditSubscriptions
            ? html`<p className="ap-muted">관리자 전용</p>`
            : outputOptions.length === 0
              ? html`<p className="ap-muted">출력 포트 없음</p>`
              : html`
                  <label className="ln-field">
                    <span>출력 포트</span>
                    <select value=${selectedOutputKey} disabled=${busy}
                      data-testid="lanes-composer-output"
                      onChange=${(e: SyntheticEvent) => setSelectedOutputKey((e.currentTarget as HTMLSelectElement).value)}>
                      <option value="">구독 안 함</option>
                      ${outputOptions.map((opt) => html`<option key=${opt.key} value=${opt.key}>${opt.label}</option>`)}
                    </select>
                  </label>
                  ${selectedOutput !== null && html`
                    <label className="ln-check">
                      <input type="checkbox" checked=${subscriptionWake} disabled=${busy}
                        data-testid="lanes-composer-sub-wake"
                        onChange=${(e: SyntheticEvent) => setSubscriptionWake((e.currentTarget as HTMLInputElement).checked)} />
                      <span>자동 깨우기 (wake)</span>
                    </label>
                  `}
                `}
        </fieldset>

        <fieldset className="ln-fieldset">
          <legend>Task</legend>
          <label className="ln-field">
            <span>제목</span>
            <input type="text" value=${taskTitle} disabled=${busy}
              placeholder="선택 입력"
              data-testid="lanes-composer-task-title"
              onInput=${(e: SyntheticEvent) => setTaskTitle((e.currentTarget as HTMLInputElement).value)} />
          </label>
          ${taskTitle.trim() !== '' && html`
            <label className="ln-field">
              <span>설명 (선택)</span>
              <textarea rows="2" value=${taskDesc} disabled=${busy}
                onInput=${(e: SyntheticEvent) => setTaskDesc((e.currentTarget as HTMLTextAreaElement).value)} />
            </label>
          `}
        </fieldset>

        <footer className="ln-composer-foot">
          <button type="button" className="btn-ghost" disabled=${busy} onClick=${props.onClose}>취소</button>
          <button type="submit" className="btn-primary" disabled=${busy} data-testid="lanes-composer-submit">
            ${busy ? '만드는 중…' : '만들기'}
          </button>
        </footer>
      </form>
    <//>
  `
}

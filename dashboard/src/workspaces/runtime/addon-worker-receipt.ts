/** POST replies are instance records. A wake or a queued restart says nothing
 * about whether the worker has produced output or its replacement has run. */
import { sameJson } from '../../lib/json-equality'
import { isNonBlank, isRecord } from '../../lib/type-guards'
import type { PackagePreview } from './addon-attach'
import { configurationOf } from './addon-rack'
import { WORKER_PHASES_BEFORE_STOP, restartRequestOf } from './addon-restart'
import type { LaneAddonInstanceRow } from './types'

type Target = Pick<LaneAddonInstanceRow, 'instance_id' | 'incarnation' | 'addon_id' | 'revision' | 'run_id' | 'configuration'>

function instance(raw: unknown, status: number) {
  if (status !== 200 || !isRecord(raw) || 'error' in raw || 'error_code' in raw
    || ('ok' in raw && raw.ok !== true) || ('success' in raw && raw.success !== true)
    || !isNonBlank(raw.instance_id) || !isNonBlank(raw.incarnation)
    || !isRecord(raw.phase) || !isRecord(raw.lifecycle) || !isNonBlank(raw.phase.kind)
    || raw.phase.kind !== raw.lifecycle.kind) {
    throw new Error('워커의 응답 형식을 확인할 수 없습니다.')
  }
  return { row: raw, id: raw.instance_id, kind: raw.phase.kind, lifecycle: raw.lifecycle }
}

function addressed(raw: unknown, status: number, target: Target) {
  const result = instance(raw, status)
  const { row } = result
  if (result.id !== target.instance_id || row.incarnation !== target.incarnation
    || row.run_id !== target.run_id || row.addon_id !== target.addon_id || row.revision !== target.revision) {
    throw new Error('선택한 워커와 응답의 대상이 다릅니다.')
  }
  return result
}

export function attachedWorker(preview: PackagePreview, runId: string, binding: Readonly<Record<string, unknown>>) {
  return (raw: unknown, status: number): string => {
    const { row, id, kind } = instance(raw, status)
    if ((kind !== 'attached' && kind !== 'observing') || row.incarnation !== id || row.configuration !== null
      || row.manifest_path !== preview.manifest_path || row.execution_revision !== preview.execution_revision
      || row.addon_id !== preview.package.id || row.revision !== preview.package.revision || row.run_id !== runId
      || !sameJson(row.binding, binding)) {
      throw new Error('실행 요청과 워커의 설정이 다릅니다.')
    }
    return id
  }
}

export function restartQueued(target: Target) {
  return (raw: unknown, status: number) => {
    const { row, kind } = addressed(raw, status, target)
    const owner = configurationOf(target)
    const actual = configurationOf({ configuration: row.configuration })
    const request = restartRequestOf({ restart_request: row.restart_request })
    if (!WORKER_PHASES_BEFORE_STOP.has(kind) || !request || !owner || !actual
      || owner.id !== actual.id || owner.revision !== actual.revision) {
      throw new Error('등록된 워커의 재시작 요청을 확인할 수 없습니다.')
    }
    return request
  }
}

export function observeQueued(target: Target) {
  return (raw: unknown, status: number): void => {
    const { row, kind } = addressed(raw, status, target)
    if (!WORKER_PHASES_BEFORE_STOP.has(kind) || row.observation_pending !== true) {
      throw new Error('워커가 관측 요청을 접수했는지 확인할 수 없습니다.')
    }
  }
}

function released(value: unknown, id: string): boolean {
  if (!isRecord(value)) return false
  switch (value.kind) {
    case 'never_created': return true
    case 'native_released':
    case 'native_retained': return value.instance_id === id && isNonBlank(value.installation_id)
    case 'released': {
      const engine = value.engine
      return (value.container_id === null || isNonBlank(value.container_id)) && isRecord(engine)
        && ((engine.kind === 'docker' && isNonBlank(engine.id))
          || (engine.kind === 'apple_container' && isNonBlank(engine.app_root)))
    }
    default: return false
  }
}

export function detachedWorker(target: Target) {
  return (raw: unknown, status: number): string | null => {
    const { row, kind, lifecycle, id } = addressed(raw, status, target)
    const declaration = row.declaration
    if (kind !== 'detached' || !released(lifecycle.release, id) || !isRecord(declaration)) {
      throw new Error('워커의 종료 상태를 확인할 수 없습니다.')
    }
    switch (declaration.outcome) {
      case 'not_declared':
      case 'absent': return null
      case 'removed':
        if (isNonBlank(declaration.path)) return '워커를 종료하고 등록 파일을 삭제했습니다. 설정을 확인하세요.'
        break
      case 'kept':
        switch (declaration.reason) {
          case 'changed_during_cleanup': return '실행을 종료했습니다. 정리 중 등록 파일이 바뀌어 파일은 유지했습니다. 현재 설정을 확인하세요.'
          case 'recheck_failed': return '실행을 종료했습니다. 등록 파일을 다시 확인할 수 없어 삭제하지 않았습니다.'
          case 'applied_by_another_instance': return '실행을 종료했습니다. 등록 설정을 사용하는 다른 워커가 있습니다. 해당 워커에서 설정을 확인하세요.'
          case 'instance_already_detached': return '이미 종료된 워커입니다. 현재 등록 설정을 확인하세요. 켜져 있으면 새 워커가 실행될 수 있습니다.'
        }
    }
    throw new Error('등록 파일을 어떻게 처리했는지 확인할 수 없습니다.')
  }
}

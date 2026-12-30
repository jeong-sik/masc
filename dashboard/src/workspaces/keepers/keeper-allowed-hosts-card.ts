/**
 * Where a Keeper whose network is held to a list may connect. The list is the operator's and stands in runtime.toml, not
 * in the Keeper's file, so it is saved apart from the fields that are written together with 「저장」. The proxy reads it
 * at every connection.
 */

import { useEffect, useId, useRef, useState, type SyntheticEvent } from 'react'
import { listItemsIn, type ConfigSchemaData } from '../../api/config-schema'
import { ReadAgain } from '../../components/common/read-state'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { useFollowedReads } from '../../core/followed-reads'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { isStringArray } from '../../lib/type-guards'
import { loadRuntimeSettings, RUNTIME_SETTINGS_KEY, saveRuntimeValue, SETTINGS_READS } from '../settings/runtime-settings'
import { KEEPER_HOSTS_TABLE } from '../settings/settings-catalog'

const BARE_TOML_KEY = /^[A-Za-z0-9_-]+$/
const HOSTS_KEY = 'allow'

/** The Keeper's table, as the server spells its name. */
function allowedHostsTable(keeper: string): string {
  return `${KEEPER_HOSTS_TABLE}.${BARE_TOML_KEY.test(keeper) ? keeper : JSON.stringify(keeper)}`
}

const linesOf = (hosts: readonly string[]) => hosts.join('\n')

/** A running proxy keeps its last rules if the file vanishes. Only a readable file can declare an empty list. */
function writtenHosts(file: ConfigSchemaData, table: string): string | null {
  if (!file.file_exists) return null
  const written = file.categories.flatMap(({ fields }) => fields)
    .find((field) => field.table === table && field.key === HOSTS_KEY)?.current_value
  return isStringArray(written) ? linesOf(written) : ''
}

/** The proxy starts when a Keeper is turned on, so one that was on before its network was held to the list has none, and
 *  the server refuses to start its sandbox. The screen cannot see which Keepers those are, so the card tells everyone. */
export function KeeperAllowedHostsCard({ keeperName }: { readonly keeperName: string }) {
  const id = useId()
  const epoch = sessionEpoch.value
  const read = resourceCache.observe<ConfigSchemaData>(RUNTIME_SETTINGS_KEY).value
  const table = allowedHostsTable(keeperName)
  /** What is typed, and the list it was typed over. */
  const [edit, setEdit] = useState<{ readonly text: string; readonly from: string } | null>(null)
  const [saving, setSaving] = useState(false)
  const [trouble, setTrouble] = useState<string | null>(null)
  const savingRef = useRef(false)
  const saveTokenRef = useRef(0)
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    return () => { mountedRef.current = false }
  }, [])
  useEffect(() => {
    saveTokenRef.current += 1
    savingRef.current = false
    setSaving(false)
    setTrouble(null)
    void loadRuntimeSettings('mount')
  }, [keeperName, epoch])
  useFollowedReads(SETTINGS_READS, () => { void loadRuntimeSettings('mount') })

  const written = read.kind === 'value' ? writtenHosts(read.data, table) : null
  const missing = read.kind === 'value' && written === null
  const text = edit?.text ?? written ?? ''
  const wanted = listItemsIn(text, '\n')
  const changed = written !== null && edit !== null && linesOf(wanted) !== written

  const save = async () => {
    if (savingRef.current || edit === null || written === null) return
    const startEpoch = currentSessionEpoch()
    const token = ++saveTokenRef.current
    savingRef.current = true
    setSaving(true)
    setTrouble(null)
    try {
      await saveRuntimeValue(
        { op: 'set_string_array', table, key: HOSTS_KEY, value: wanted },
        (file) => {
          const latest = writtenHosts(file, table)
          if (latest === null) return '저장하려 할 때 runtime.toml이 없었습니다.'
          return latest === edit.from
            ? null
            : '고치는 사이 다른 사람이 이 목록을 바꿨습니다. 「되돌리기」를 누르면 바뀐 목록이 보입니다.'
        },
      )
      if (!mountedRef.current || saveTokenRef.current !== token || !isEpochCurrent(startEpoch)) return
      await loadRuntimeSettings('manual')
      if (!mountedRef.current || saveTokenRef.current !== token || !isEpochCurrent(startEpoch)) return
      setEdit(null)
    } catch (cause) {
      if (!mountedRef.current || saveTokenRef.current !== token || !isEpochCurrent(startEpoch)) return
      setTrouble(cause instanceof Error ? cause.message : String(cause))
      void loadRuntimeSettings('manual')
    } finally {
      if (saveTokenRef.current === token && isEpochCurrent(startEpoch)) {
        savingRef.current = false
        if (mountedRef.current) setSaving(false)
      }
    }
  }

  return html`
    <section className="kp-card kp-models" aria-labelledby=${`${id}-title`} data-testid="keeper-allowed-hosts">
      <div className="kp-card-head">
        <h3 id=${`${id}-title`}>접속을 허용한 주소</h3>
      </div>
      <p id=${`${id}-help`}>한 줄에 하나씩 적습니다. <code>github.com</code>은 그 주소만, <code>*.github.com</code>은 그 아래 주소만 허용합니다. 포트를 적지 않으면 443번만 허용하고, 다른 포트는 <code>registry.example.com:8443</code>처럼 적습니다.</p>
      <p>목록은 <code>runtime.toml</code>에 저장합니다. 실행 중인 프록시는 새로 접속할 때마다 이 파일을 읽습니다. 읽지 못하면 마지막으로 읽은 목록을 계속 씁니다.</p>
      <p>켜져 있는 Keeper를 「허용한 주소만」으로 바꿨다면 저장한 뒤 껐다 켜세요. 켤 때 파일을 읽지 못했다면 복구한 뒤 껐다 켜세요.</p>
      ${missing && html`<div className="ap-error" role="alert">runtime.toml이 없습니다. 파일을 복구한 뒤 목록을 다시 읽어 주세요.</div>`}
      ${(written !== null || edit !== null) && html`
        <textarea
          className="kp-textarea" rows=${5} spellCheck=${false}
          aria-labelledby=${`${id}-title`} aria-describedby=${`${id}-help`}
          value=${text} disabled=${saving || written === null}
          onInput=${(event: SyntheticEvent<HTMLTextAreaElement>) => {
            if (written === null) return
            const typed = event.currentTarget.value
            setEdit((before) => ({ text: typed, from: before?.from ?? written }))
          }}
        />
        ${written !== null && wanted.length === 0 && html`<div className="ap-error sev-warn" role="status">프록시가 빈 목록을 읽으면 모든 새 접속을 거절합니다.</div>`}
        <div className="kp-lifecycle-bar">
          ${edit !== null && html`
            <button type="button" className="btn-ghost" disabled=${saving} onClick=${() => { setEdit(null); setTrouble(null) }}>되돌리기</button>
          `}
          <button type="button" className="btn-primary" disabled=${saving || !changed} onClick=${() => void save()}>목록 저장</button>
        </div>
      `}
      ${!missing && trouble !== null && html`<div className="ap-error" role="alert">저장하지 못했습니다 · ${trouble}</div>`}
      ${read.kind === 'failed' && html`<div className="ap-error" role="alert">목록을 읽지 못했습니다 · ${read.error.message}</div>`}
      ${read.kind === 'value' && read.refreshError !== undefined && html`<div className="ap-error" role="alert">설정을 다시 읽지 못해 마지막으로 확인한 상태를 표시합니다 · ${read.refreshError.message}</div>`}
      ${missing
        ? html`<${RefreshButton} label="목록 다시 읽기" onRefresh=${() => { setTrouble(null); return loadRuntimeSettings('manual') }} />`
        : html`<${ReadAgain} reads=${[read]} onReread=${() => loadRuntimeSettings('manual')} />`}
    </section>
  `
}

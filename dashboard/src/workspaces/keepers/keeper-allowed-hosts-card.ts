/**
 * Where a Keeper whose network is held to a list may connect. The list is the operator's and stands in runtime.toml, not
 * in the Keeper's file, so it is saved apart from the fields that are written together with 「저장」. The proxy reads it
 * at every connection.
 */

import { useEffect, useId, useState, type SyntheticEvent } from 'react'
import { listItemsIn, type ConfigSchemaData } from '../../api/config-schema'
import { ReadAgain } from '../../components/common/read-state'
import { sessionEpoch } from '../../core/auth'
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

function hostsIn(file: ConfigSchemaData, table: string): readonly string[] {
  const written = file.categories.flatMap(({ fields }) => fields)
    .find((field) => field.table === table && field.key === HOSTS_KEY)?.current_value
  return isStringArray(written) ? written : []
}

const linesOf = (hosts: readonly string[]) => hosts.join('\n')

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

  useEffect(() => { void loadRuntimeSettings('mount') }, [epoch])
  useFollowedReads(SETTINGS_READS, () => { void loadRuntimeSettings('mount') })

  const written = read.kind === 'value' ? linesOf(hostsIn(read.data, table)) : null
  const text = edit?.text ?? written ?? ''
  const wanted = listItemsIn(text, '\n')
  const changed = edit !== null && linesOf(wanted) !== written

  const save = async () => {
    if (edit === null) return
    setSaving(true)
    setTrouble(null)
    try {
      await saveRuntimeValue(
        { op: 'set_string_array', table, key: HOSTS_KEY, value: wanted },
        (file) => linesOf(hostsIn(file, table)) === edit.from
          ? null
          : '고치는 사이 다른 사람이 이 목록을 바꿨습니다. 「되돌리기」를 누르면 바뀐 목록이 보입니다.',
      )
      await loadRuntimeSettings('manual')
      setEdit(null)
    } catch (cause) {
      setTrouble(cause instanceof Error ? cause.message : String(cause))
      void loadRuntimeSettings('manual')
    } finally {
      setSaving(false)
    }
  }

  return html`
    <section className="kp-card kp-models" aria-labelledby=${`${id}-title`} data-testid="keeper-allowed-hosts">
      <div className="kp-card-head">
        <h3 id=${`${id}-title`}>접속을 허용한 주소</h3>
      </div>
      <p id=${`${id}-help`}>한 줄에 하나씩 적습니다. <code>github.com</code>은 그 주소만, <code>*.github.com</code>은 그 아래 주소만 허용합니다. 포트를 적지 않으면 443번만 허용하고, 다른 포트는 <code>registry.example.com:8443</code>처럼 적습니다.</p>
      <p>켜져 있는 Keeper를 「허용 목록만」으로 바꿨으면, 저장한 뒤 한 번 껐다 켜야 합니다. 그 전에는 샌드박스가 열리지 않습니다.</p>
      ${written !== null && html`
        <textarea
          className="kp-textarea" rows=${5} spellCheck=${false}
          aria-labelledby=${`${id}-title`} aria-describedby=${`${id}-help`}
          value=${text} disabled=${saving}
          onInput=${(event: SyntheticEvent<HTMLTextAreaElement>) => {
            const typed = event.currentTarget.value
            setEdit((before) => ({ text: typed, from: before?.from ?? written }))
          }}
        />
        ${wanted.length === 0 && html`<div className="ap-error sev-warn" role="status">허용한 주소가 없으면 이 Keeper는 어디에도 접속하지 못합니다.</div>`}
        <div className="kp-lifecycle-bar">
          <span className="kp-config-when">저장하면 다음 접속부터 따릅니다.</span>
          ${edit !== null && html`
            <button type="button" className="btn-ghost" disabled=${saving} onClick=${() => { setEdit(null); setTrouble(null) }}>되돌리기</button>
          `}
          <button type="button" className="btn-primary" disabled=${saving || !changed} onClick=${() => void save()}>목록 저장</button>
        </div>
      `}
      ${trouble !== null && html`<div className="ap-error" role="alert">저장하지 못했습니다 · ${trouble}</div>`}
      ${read.kind === 'failed' && html`<div className="ap-error" role="alert">목록을 읽지 못했습니다 · ${read.error.message}</div>`}
      ${read.kind === 'value' && read.refreshError !== undefined && html`<div className="ap-error" role="alert">다시 읽지 못해 앞서 읽은 목록을 보이고 있습니다 · ${read.refreshError.message}</div>`}
      <${ReadAgain} reads=${[read]} onReread=${() => loadRuntimeSettings('manual')} />
    </section>
  `
}

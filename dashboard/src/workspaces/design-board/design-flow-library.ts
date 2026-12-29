import { useEffect, useRef, useState } from 'react'
import { WireParseError } from '../../lib/wire-schema'
import { readFlowFile, type FlowEntry, type FlowFile } from './design-flow'
import type { Line } from './design-line'
import type { Design } from './design-store'

export interface Selection {
  readonly key: number
  readonly loaded?: FlowFile
  readonly imported: boolean
}

export function downloadFlow(data: FlowFile) {
  const a = document.createElement('a')
  const file = new Blob([JSON.stringify(data, null, 2)], { type: 'application/json' })
  const address = URL.createObjectURL(file)
  a.href = address
  a.download = `${data.flow.design}-${data.flow.draft}-${data.flow.name}.json`
  a.click()
  window.setTimeout(() => URL.revokeObjectURL(address), 0)
}

export function useFlowLibrary(line: Line, design: Design, draft: number) {
  const [entries, setEntries] = useState<readonly FlowEntry[]>([])
  const [selection, setSelection] = useState<Selection>({ key: 0, imported: false })
  const [busy, setBusy] = useState(false)
  const [message, setMessage] = useState('')
  const [problem, setProblem] = useState('')
  const [indexError, setIndexError] = useState('')
  const [refresh, setRefresh] = useState(0)
  const locked = useRef(false)
  const mounted = useRef(true)
  const scopeGen = useRef(0)
  const activeScope = useRef({ design: design.design, draft })
  activeScope.current = { design: design.design, draft }
  const address = { design: design.design, draft }
  const reload = () => setRefresh(n => n + 1)

  useEffect(() => {
    mounted.current = true
    return () => {
      mounted.current = false
      scopeGen.current += 1
      locked.current = false
    }
  }, [])

  useEffect(() => {
    scopeGen.current += 1
    locked.current = false
    setBusy(false)
    setProblem('')
    setMessage('')
    setSelection(old => (old.loaded === undefined && !old.imported ? old : { key: old.key + 1, imported: false }))
  }, [design.design, draft])

  useEffect(() => {
    let current = true
    async function read() {
      const history: FlowEntry[] = []
      let before: number | undefined
      do {
        const reply = await line.readIfCurrent('flows', { design: design.design, draft, before }, () => current)
        if (!current || !reply) return
        if (!reply.ok) { setIndexError(reply.error); return }
        const { entries, next_before: earlier } = reply.value
        if (earlier !== undefined && (!entries.length || before !== undefined && earlier >= before)) {
          setIndexError('이전 판을 읽지 못했습니다. 목록을 갱신하세요.')
          return
        }
        history.push(...entries)
        before = earlier
      } while (before !== undefined)
      setIndexError('')
      setEntries(history)
    }
    void read()
    return () => { current = false }
  }, [line, design.design, draft, refresh])

  function replace(loaded?: FlowFile, imported = false) {
    setMessage('')
    setProblem('')
    setSelection(old => ({ key: old.key + 1, loaded, imported }))
  }

  async function work(task: (isCurrent: () => boolean) => Promise<void>) {
    if (locked.current) return
    const runGen = scopeGen.current
    const startDesign = design.design
    const startDraft = draft
    const isCurrent = () =>
      mounted.current
      && scopeGen.current === runGen
      && activeScope.current.design === startDesign
      && activeScope.current.draft === startDraft
    locked.current = true
    setBusy(true)
    setProblem('')
    setMessage('')
    try {
      await task(isCurrent)
    } catch (error) {
      if (!isCurrent()) return
      setProblem(error instanceof SyntaxError || error instanceof WireParseError
        ? '동작 파일의 형식이나 버전이 맞지 않습니다.'
        : '동작을 읽거나 저장하지 못했습니다. 목록을 다시 확인하세요.')
    } finally {
      if (isCurrent()) {
        locked.current = false
        setBusy(false)
      }
    }
  }

  function open(item: File | FlowEntry) {
    return work(async (isCurrent) => {
      let selected: FlowFile
      if (item instanceof File) {
        const text = await item.text()
        if (!isCurrent()) return
        selected = readFlowFile(JSON.parse(text))
      } else {
        const reply = await line.read('flow', { ...address, ...item })
        if (!isCurrent()) return
        if (!reply.ok) { setProblem(reply.error); return }
        selected = reply.value
        if (selected.flow.name !== item.name || selected.revision !== item.revision) {
          setProblem('요청한 동작의 판과 다릅니다.')
          return
        }
      }
      if (!isCurrent()) return
      const { flow } = selected
      if (flow.design !== design.design || flow.draft !== draft) {
        setProblem(`이 동작은 ${flow.design} 시안 ${flow.draft}에서 시작합니다.`)
        return
      }
      const targets = new Set([draft, ...flow.steps.flatMap(step => step.kind === 'go' ? [step.to] : [])])
      for (const n of targets) {
        const match = design.drafts.find(one => one.n === n)
        if (!match?.page || !match.shots.some(shot => shot.frame === flow.frame)) {
          setProblem(`시안 ${n}에서 ${flow.frame} 화면을 찾을 수 없습니다.`)
          return
        }
      }
      replace(selected, item instanceof File)
    })
  }

  function save(data: FlowFile, saved: (revision: number) => void) {
    return work(async (isCurrent) => {
      const result = await line.act('save_flow', { flow: data.flow, previous: data.revision })
      if (!isCurrent()) return
      if (result.kind === 'done') {
        saved(result.value.revision)
        setMessage(`${result.value.revision}판을 저장했습니다.`)
      } else {
        setProblem(result.kind === 'lost'
          ? '저장 여부를 확인하지 못했습니다. 목록을 다시 읽거나 같은 내용으로 다시 저장하세요.'
          : result.say)
      }
      reload()
    })
  }

  return { entries, selection, busy, message, problem, indexError, reload, replace, open, save }
}

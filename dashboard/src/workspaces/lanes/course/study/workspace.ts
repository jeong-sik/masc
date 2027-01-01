import { signal } from '@preact/signals-react'
import { currentSessionEpoch, isEpochCurrent } from '../../../../core/auth'
import { holdUnsaved } from '../../../../core/unsaved'
import { err, type Result } from '../../../../lib/result'
import { readStudy, type Study } from './ledger'

interface OpenStudy {
  readonly study: Study
  readonly dirty: boolean
}

// Like the rack's unsaved draft, survive in-app navigation but never retain
// work identifiers, review evidence or amounts in browser storage.
const open = signal<ReadonlyMap<string, OpenStudy>>(new Map())
holdUnsaved({
  isHeld: () => [...open.peek().values()].some(item => item.dirty),
  forget: () => { open.value = new Map() },
})

export function current(recipe: string) {
  return open.value.get(recipe)
}

export function keep(recipe: string, entry: OpenStudy | undefined) {
  const next = new Map(open.peek())
  if (entry) next.set(recipe, entry)
  else next.delete(recipe)
  open.value = next
}

export async function readFile(file: File, recipe: string): Promise<Result<Study, string>> {
  const epoch = currentSessionEpoch()
  try {
    const text = await file.text()
    if (!isEpochCurrent(epoch)) return err('계정이나 작업공간이 바뀌었습니다.')
    return readStudy(JSON.parse(text), recipe)
  } catch {
    return err('기록을 읽지 못했습니다. 내보낸 JSON 파일을 선택하세요.')
  }
}

export function downloadStudy(study: Study) {
  const url = URL.createObjectURL(new Blob([JSON.stringify(study, null, 2)], { type: 'application/json' }))
  try {
    const link = document.createElement('a')
    link.href = url
    link.download = `masc-patchbay-${study.recipe}-${Date.now()}.json`
    link.click()
  } finally {
    URL.revokeObjectURL(url)
  }
}

// One tab, with the same board controls and a studio in memory. Never call
// the installed worker or the site that the example is about.
import { useState } from 'react'
import { createRoot } from 'react-dom/client'
import { html } from '../../src/lib/html'
import { ok } from '../../src/lib/result'
import '../../src/styles/tokens.generated.css'
import { aDraft, designStudio, sha256, type KeptFile } from '../../src/test-support/design-worker'
import { DESIGN_STUDIO } from '../../src/workspaces/design-board/design-ask'
import '../../src/workspaces/design-board/design-board.css'
import { FLOW_FORMAT, type FlowBody, type FlowStep } from '../../src/workspaces/design-board/design-flow'
import { DesignFlow } from '../../src/workspaces/design-board/design-flow-editor'
import { openLine } from '../../src/workspaces/design-board/design-line'
import { openShelf } from '../../src/workspaces/design-board/design-pictures'
import type { Design } from '../../src/workspaces/design-board/design-store'
import { pages } from './pages'

const frame = '390'
const draft = 1
const name = 'basketball'
const at = (id: string) => ({ kind: 'id', id }) as const
const open: FlowStep = { kind: 'open', target: at('quarters'), label: '쿼터별 점수' }
const copy = { kind: 'go', target: at('copy'), label: '경기 정보 복사' } as const
const examples: readonly FlowBody[] = [
  {
    format: FLOW_FORMAT, design: name, draft, frame, name: '쿼터 점수까지 공유',
    steps: [open,
      { kind: 'check', target: at('include'), label: '쿼터별 점수 포함', comment: '공유할 내용이 눈에 들어오나요?' },
      { ...copy, to: 2, motion: 'slide', comment: '선택한 쿼터별 점수가 모두 들어갔나요?' }],
  },
  {
    format: FLOW_FORMAT, design: name, draft, frame, name: '복사 권한이 없을 때',
    steps: [{ ...copy, to: 3, motion: 'fade' },
      { kind: 'open', target: at('text'), label: '공유할 내용 보기', comment: '권한을 바꾸지 않고도 내용을 읽을 수 있나요?' }],
  },
]

async function start(host: HTMLElement) {
  const files = new Map<string, KeptFile>()
  const drafts = await Promise.all(pages.map(async (text, index) => {
    const bytes = new TextEncoder().encode(text)
    const page = await sha256(bytes)
    files.set(page, { bytes, type: 'text/html' })
    return aDraft(index + 1, [{ frame, width: 390, height: 844, picture: page, glance: page }], { page })
  }))
  const design: Design = {
    design: name, brief: 'WKBL 경기 결과 공유', drafts: drafts.reverse(), owner: 'sports',
    readers: [], rounds: [], releases: [], pins: [],
  }
  const studio = designStudio({ files, designs: [{ ...design, frames: [frame] }] })
  const line = openLine(async action => {
    const response = await studio.fetch('/api/v1/lane-addons/operator', {
      body: JSON.stringify({ installation_id: DESIGN_STUDIO, addon_id: DESIGN_STUDIO, arguments: { action } }),
    })
    if (!response) throw new Error('Missing in-memory studio')
    return ok(await response.json())
  })
  for (const flow of examples) {
    const saved = await line.act('save_flow', { previous: 0, flow })
    if (saved.kind !== 'done') throw new Error(saved.say)
  }
  const board = { line, shelf: openShelf(line) }
  function Example() {
    const [inside, enter] = useState(true)
    if (inside) return html`<${DesignFlow} board=${board} design=${design} draft=${draft}
      saveNotice="이 탭에서만 저장합니다. 새로고침 전에 JSON으로 내려받으세요."
      frame=${frame} onClose=${() => enter(false)} />`
    return html`<div className="db-alone"><h1>WKBL 경기 결과 공유</h1>
      <p>시안 1에서 점수를 펼치거나 복사할 내용을 골라 보세요.</p>
      <p>복사 버튼에 성공 화면은 시안 2, 권한이 없는 경우는 시안 3을 연결하세요.</p>
      <button className="db-key" type="button" onClick=${() => enter(true)}>동작 보기</button></div>`
  }
  createRoot(host).render(html`<${Example} />`)
}

const host = document.getElementById('example')
if (!host) throw new Error('Missing preview container')
void start(host).catch((error: unknown) => {
  console.error(error)
  host.textContent = '시안을 열지 못했습니다. 파일을 저장한 뒤 브라우저에서 다시 열어 주세요.'
})

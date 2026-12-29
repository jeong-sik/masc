import { describe, expect, it } from 'vitest'
import { render } from 'pele'
import { diagramEdgeId, mermaidLabel, patchDiagram, type PatchDiagram } from './patchbay-diagram'
import { type ParsedModuleAddr } from '../../lib/patchbay-address'
import {
  humanGateLabel,
  parseInJack,
  parseOutJack,
  type PatchbayCable,
  type PatchbayModuleKind,
  type PatchbayPatch,
  type PatchbayRackLayout,
  type PatchbayUtility,
} from '../../patchbay/patchbay-model'
import { shippedPresetTemplates } from './patchbay-server-presets.test-fixture'
import { stageCardName } from './patchbay-stage-model'

const FIRST_PRINTABLE = 0x20
const LAST_PRINTABLE = 0x7e

/** The text Pele draws, with the line breaks it puts in a long label taken out. */
function drawnText(svg: string): string {
  const doc = new DOMParser().parseFromString(svg, 'image/svg+xml')
  return [...doc.querySelectorAll('text')].map((node) => node.textContent ?? '').join('')
}

const squeeze = (text: string) => text.replace(/\s+/gu, '')

function textOf(diagram: PatchDiagram): string {
  if (diagram.kind !== 'text') throw new Error(`expected text, got ${diagram.kind} ${diagram.cableId}`)
  return diagram.text
}

const EDGE = /^ {2}(n\d+) (c\d+)@(--|-\.|==) "([^"]*)" (-->|\.->|==>) (i?n\d+)$/u
const NODE = /^ {4}(i?n\d+)(.*)$/u
const BOX = /^ {2}subgraph (b\d+)\["([^"]*)"\]$/u

interface Parsed {
  readonly boxes: ReadonlyMap<string, readonly string[]>
  readonly nodes: ReadonlyMap<string, string>
  readonly edges: readonly { id: string; from: string; to: string; line: string; label: string }[]
}

function parse(text: string): Parsed {
  const boxes = new Map<string, string[]>()
  const nodes = new Map<string, string>()
  const edges: { id: string; from: string; to: string; line: string; label: string }[] = []
  let box: string | null = null
  const [head, ...rest] = text.split('\n')
  expect(head).toBe('flowchart LR')
  for (const line of rest) {
    const b = BOX.exec(line)
    if (b) { box = b[1]!; boxes.set(box, []); continue }
    if (line === '  end') { box = null; continue }
    const n = NODE.exec(line)
    if (n) {
      expect(box).not.toBeNull()
      boxes.get(box!)!.push(n[1]!)
      nodes.set(n[1]!, n[2]!)
      continue
    }
    const e = EDGE.exec(line)
    if (e) { edges.push({ id: e[2]!, from: e[1]!, line: e[3]!, label: e[4]!, to: e[6]! }); continue }
    throw new Error(`unexpected line: ${line}`)
  }
  return { boxes, nodes, edges }
}

/** Checks properties 1, 2, 3 and 5 of the RFC and that Pele draws the text with every edge id. */
function expectDiagramOf(patch: Pick<PatchbayPatch, 'cables' | 'utilities'>, layout: PatchbayRackLayout) {
  const text = textOf(patchDiagram(patch, layout, new Map()))
  expect(textOf(patchDiagram(patch, layout, new Map()))).toBe(text)
  const { boxes, nodes, edges } = parse(text)
  // 1. The k-th edge is the k-th cable of the layout.
  expect(edges.map((edge) => edge.id)).toEqual(layout.cables.map((_, k) => diagramEdgeId(k)))
  // 2. Both ends of every edge are nodes.
  for (const edge of edges) {
    expect(nodes.has(edge.from)).toBe(true)
    expect(nodes.has(edge.to)).toBe(true)
  }
  // 3. One node per placed module, in the box of its bay, in slot order.
  expect([...boxes.values()].map((ids) => ids.map((id) => nodes.get(id)!))).toEqual(layout.bays.map((bay) =>
    [...bay.modules].sort((a, b) => a.slotIndex - b.slotIndex).map((module) => {
      const name = stageCardName(module, new Map(), patch.utilities)
      return expect.stringContaining(mermaidLabel(name.sub === null ? name.title : `${name.title} · ${name.sub}`))
    })))
  const svg = render(text).svg ?? ''
  for (const edge of edges) expect(svg).toContain(`data-id="${edge.id}"`)
  return { text, boxes, nodes, edges, svg }
}

const cable = (id: string, fromJack: string, toJack: string, more: Partial<PatchbayCable> = {}): PatchbayCable => ({
  id, fromJack, toJack, wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null, ...more,
})

describe('mermaidLabel', () => {
  it('lets Pele draw every printable ASCII character as itself, alone, in pairs and as a reference', () => {
    const wrong: string[] = []
    for (let code = FIRST_PRINTABLE; code <= LAST_PRINTABLE; code += 1) {
      const c = String.fromCharCode(code)
      // A pair can open and close markdown or a tag, and `#quot;`/`&quot;` can be read as a reference.
      for (const name of [`a${c}b`, `${c}x${c}`, `${c}quot;${c}34;`]) {
        const drawn = drawnText(render(`flowchart LR\n  n0["${mermaidLabel(name)}"]`).svg ?? '')
        // Pele trims the ends of a label, as a label with a space first or last shows.
        if (drawn !== name.trim()) wrong.push(`${JSON.stringify(name)} -> ${JSON.stringify(drawn)}`)
      }
    }
    expect(wrong).toEqual([])
  })

  it.each([
    ['a node', (label: string) => `flowchart LR\n  n0{{"${label}"}}`],
    ['an edge', (label: string) => `flowchart LR\n  n0["a"]\n  n1["b"]\n  n0 c0@== "${label}" ==> n1`],
    ['a box title', (label: string) => `flowchart LR\n  subgraph b0["${label}"]\n    n0["a"]\n  end`],
  ])('keeps Korean and arrows in %s, and a name that looks like markup draws as written', (_where, text) => {
    const name = '검수 · 반려 → 고치기 (2/3) `**x**` <b>q</b> #quot; &amp; [a]|{b}'
    const drawn = drawnText(render(text(mermaidLabel(name))).svg ?? '')
    expect(squeeze(drawn)).toContain(squeeze(name))
  })
})

describe('patchDiagram', () => {
  // tasks → builders → gate → reviewers, a rejection back to builders, and approvals to a Keeper.
  const utilities: readonly PatchbayUtility[] = [{ id: 'wait', kind: 'GATE', gate: 'group_has_idle:reviewers', branches: [] }]
  const cables: readonly PatchbayCable[] = [
    cable('c-in', 'domain:tasks.out.task_created', 'group:builders.in.dispatch_one'),
    cable('c-done', 'group:builders.out.task_submitted', 'utility:wait.in.trigger', { gate: 'group_has_idle:reviewers' }),
    cable('c-review', 'utility:wait.out.fire', 'group:reviewers.in.dispatch_one'),
    cable('c-back', 'group:reviewers.out.verdict_rejected', 'group:builders.in.route_owner', { whenFilter: 'verdict:rejected' }),
    cable('c-ok', 'group:reviewers.out.verdict_approved', 'keeper:lead.in.inbox'),
  ]
  const layout: PatchbayRackLayout = {
    bays: [
      { index: 0, bayId: 'auto-0', title: '요청', pinned: false, modules: [{ address: 'domain:tasks', kind: 'TASKS', slotIndex: 0 }] },
      { index: 1, bayId: 'make', title: '만들기', pinned: true, modules: [
        { address: 'group:builders', kind: 'GROUP', slotIndex: 0 },
        { address: 'utility:wait', kind: 'UTILITY', slotIndex: 1 },
      ] },
      { index: 2, bayId: 'auto-2', title: '3단', pinned: false, modules: [
        { address: 'keeper:lead', kind: 'KEEPER', slotIndex: 1 },
        { address: 'group:reviewers', kind: 'GROUP', slotIndex: 0 },
      ] },
    ],
    cables: [
      { cableId: 'c-in', geometry: 'FORWARD', fromBay: 0, fromSlot: 0, toBay: 1, toSlot: 0 },
      { cableId: 'c-done', geometry: 'INTRA_BAY', fromBay: 1, fromSlot: 0, toBay: 1, toSlot: 1 },
      { cableId: 'c-review', geometry: 'FORWARD', fromBay: 1, fromSlot: 1, toBay: 2, toSlot: 0 },
      { cableId: 'c-back', geometry: 'FEEDBACK', fromBay: 2, fromSlot: 0, toBay: 1, toSlot: 0 },
      { cableId: 'c-ok', geometry: 'INTRA_BAY', fromBay: 2, fromSlot: 0, toBay: 2, toSlot: 1 },
    ],
  }

  it('draws one box per bay and one edge per cable, in order, with the line a cable calls for', () => {
    const { boxes, nodes, edges } = expectDiagramOf({ cables, utilities }, layout)
    expect([...boxes.keys()]).toEqual(['b0', 'b1', 'b2'])
    // Cards sit in slot order, whatever order the layout lists them in.
    expect(nodes.get(boxes.get('b2')![0]!)).toContain('reviewers')
    expect(edges.map((edge) => edge.line)).toEqual(['--', '-.', '-.', '==', '--'])
    expect(edges[3]!.from).toBe(boxes.get('b2')![0])
    expect(edges[3]!.to).toBe(boxes.get('b1')![0])
  })

  it('names the ports, the filter and the gate the way the rack does', () => {
    const groupNames = new Map([['builders', '앱 개발'], ['reviewers', '코드 리뷰']])
    const text = textOf(patchDiagram({ cables, utilities }, layout, groupNames))
    const { nodes, edges } = parse(text)
    expect(nodes.get('n1')).toBe(`[["${mermaidLabel('앱 개발 · builders')}"]]`)
    expect(nodes.get('n2')!.startsWith('{"')).toBe(true)
    expect(nodes.get('n4')).toBe(`(["${mermaidLabel('lead')}"])`)
    expect(text).toContain(`subgraph b2["${mermaidLabel('3단')}"]`)
    expect(edges[0]!.label).toBe(mermaidLabel('작업 생성 → 구성원 1명'))
    expect(edges[1]!.label).toBe(mermaidLabel('작업 제출 → 입력 · 코드 리뷰에 쉬는 Keeper 있을 때'))
    expect(edges[3]!.label).toBe(mermaidLabel('검증 반려 → 담당자 우선 · 반려 판정만'))
  })

  it('keeps the gate condition on the card and the cable condition on its own line', () => {
    const names = new Map([['reviewers', '코드 리뷰']])
    const outgoing = cables.map(wire => wire.id === 'c-review' ? { ...wire, gate: 'approval_clear' } : wire)
    const { nodes, edges } = parse(textOf(patchDiagram({ cables: outgoing, utilities }, layout, names)))
    expect(nodes.get('n2')).toContain(mermaidLabel('코드 리뷰에 쉬는 Keeper 있을 때'))
    expect(edges[2]?.line).toEqual('-.')
    expect(edges[2]?.label).toContain(mermaidLabel(humanGateLabel('approval_clear')))
  })

  it('retains a closed module gate on explicitly open cables in both views', () => {
    const output = { ...cables[2]!, gate: 'true' }
    const also = { ...output, id: 'also' }
    const patch = { cables: [output, also], utilities }
    const wire = layout.cables[2]!
    const drawing = patchDiagram(patch, { ...layout, cables: [wire, { ...wire, cableId: also.id }] }, new Map())
    if (drawing.kind !== 'text' || !drawing.overview) throw new Error('missing grouped route')
    expect(parse(drawing.text).edges.map(edge => edge.line)).toEqual(['-.', '-.'])
    expect(parse(drawing.overview.text).edges.map(edge => edge.line)).toEqual(['-.'])
  })

  it('resolves each edge against its own source when channel ids coincide', () => {
    const keepers = ['desk', 'studio']
    const mentions = keepers.map((name) =>
      cable(name, `keeper:${name}.out.owner_mention`, `keeper:${name}.in.inbox`, { whenFilter: 'channel:C12' }))
    const rack: PatchbayRackLayout = {
      bays: [{ index: 0, bayId: 'apps', title: '채널', pinned: false, modules: keepers.map((name, slotIndex) =>
        ({ address: `keeper:${name}`, kind: 'KEEPER', slotIndex })) }],
      cables: mentions.map(({ id }, slot) => ({
        cableId: id, geometry: 'INTRA_BAY', fromBay: 0, fromSlot: slot, toBay: 0, toSlot: slot,
      })),
    }
    const lookups = new Map(mentions.map(({ fromJack, id }) => [fromJack, new Map([['C12', id]])] as const))
    const result = patchDiagram({ cables: mentions, utilities: [] }, rack, new Map(),
      ({ fromJack }) => lookups.get(fromJack) ?? new Map())
    const { edges } = parse(textOf(result))
    expect(edges).toHaveLength(keepers.length)
    for (const [i, name] of keepers.entries()) {
      const edge = edges.find((candidate) => candidate.from === `n${i}` && candidate.to === `n${i}`)
      expect(edge?.label).toContain(mermaidLabel(`#${name}`))
    }
  })

  it('draws incoming messages and outgoing answers separately even when both have the same writer filter', () => {
    const whenFilter = 'writer:guest,linked_person'
    const channel = [
      cable('in', 'keeper:imp.out.connector_message', 'keeper:imp.in.connector_turn', { whenFilter }),
      cable('out', 'keeper:imp.out.connector_answer', 'keeper:imp.in.connector_reply', { whenFilter, review: 'check' }),
    ]
    const rack: PatchbayRackLayout = {
      bays: [{ index: 0, bayId: 'desk', title: '채널', pinned: false,
        modules: [{ address: 'keeper:imp', kind: 'KEEPER', slotIndex: 0 }] }],
      cables: channel.map(({ id }) => ({
        cableId: id, geometry: 'INTRA_BAY', fromBay: 0, fromSlot: 0, toBay: 0, toSlot: 0,
      })),
    }
    const patch = { cables: channel, utilities: [] }
    const diagram = patchDiagram(patch, rack, new Map())
    expect(diagram.kind === 'text' && diagram.overview).toBeNull()
    const { svg } = expectDiagramOf(patch, rack)
    const words = squeeze(drawnText(svg))
    for (const label of ['채널 메시지 → 채널 턴', '채널 답변 → 채널로 답장', '초대받은 손님 또는 연결된 사람', '검토 check']) {
      expect(words).toContain(squeeze(label))
    }
    if (diagram.kind !== 'text' || !diagram.drawing) throw new Error('Missing return jacks')
    // A state is painted by edge id. Swapping two ids must fail even when
    // both arrowheads and both port names still appear in the picture.
    const picture = parse(diagram.drawing)
    const terminalOf = (id: string) => picture.nodes.get(picture.edges.find(edge => edge.id === id)!.to)
    expect(terminalOf('c0')).toContain('채널 턴')
    expect(terminalOf('c1')).toContain('채널로 답장')
    const expanded = render(diagram.drawing).svg
    const visible = squeeze(drawnText(expanded))
    for (const label of ['채널 메시지', '↩ imp · 채널 턴', '채널 답변', '↩ imp · 채널로 답장',
      '초대받은 손님 또는 연결된 사람', '검토 check']) {
      expect(visible).toContain(squeeze(label))
    }
    const doc = new DOMParser().parseFromString(expanded, 'image/svg+xml')
    expect([...doc.querySelectorAll('g.pele-edge')].map(edge => edge.getAttribute('data-id')).sort())
      .toEqual(['c0', 'c1'])
    for (const edge of parse(diagram.text).edges) expect(edge.to).toEqual(edge.from)
  })

  it('keeps the complete source and the order and membership of the folded lines', () => {
    const extra = cable('c-more', 'domain:tasks.out.task_submitted', 'group:builders.in.dispatch_one')
    const patch = { cables: [extra, ...cables], utilities }
    const routed = { ...layout, cables: [...layout.cables, { ...layout.cables[0]!, cableId: extra.id }] }
    const result = patchDiagram(patch, routed, new Map())
    if (result.kind !== 'text' || !result.overview) throw new Error('expected a compact drawing')
    const full = parse(result.text)
    const grouped = parse(result.overview.text)
    expect(full.edges).toHaveLength(patch.cables.length)
    expect(grouped.nodes).toEqual(full.nodes)
    expect(grouped.boxes).toEqual(full.boxes)
    expect(result.overview.cableIds).toEqual([
      ['c-in', 'c-more'], ['c-done'], ['c-review'], ['c-back'], ['c-ok'],
    ])
    expect(grouped.edges.map(edge => edge.id)).toEqual(result.overview.cableIds.map((_, k) => diagramEdgeId(k)))
    expect(grouped.edges[0]!.label).toContain('2')
    expect(grouped.edges.slice(1)).toEqual(full.edges.slice(1, -1))
    const svg = render(result.overview.text).svg
    for (const edge of grouped.edges) expect(svg).toContain(`data-id="${edge.id}"`)
  })

  it('gives every module kind a shape', () => {
    const kinds: readonly [string, PatchbayModuleKind, string][] = [
      ['keeper:k', 'KEEPER', '(['], ['group:g', 'GROUP', '[['], ['domain:tasks', 'TASKS', '[('],
      ['domain:verifier', 'VERIFIER', '[('], ['domain:board', 'BOARD', '[('], ['goal:x', 'GOAL', '[('],
      ['schedule:s', 'SCHEDULE', '[('], ['tool:t', 'TOOL', '["'], ['addon:r/i', 'ADDON', '["'],
      ['fusion:f', 'FUSION', '{{'], ['utility:gate', 'UTILITY', '{"'], ['utility:switch', 'UTILITY', '{"'],
      ['utility:seat', 'UTILITY', '{{'], ['walk:w', 'WALK', '[/'],
    ]
    const kindUtilities: readonly PatchbayUtility[] = [
      { id: 'gate', kind: 'GATE', gate: 'approval_clear', branches: [] },
      { id: 'switch', kind: 'SWITCH', gate: null, branches: ['a', 'b'] },
      { id: 'seat', kind: 'FUSION_PANEL', gate: null, branches: [], fusionPreset: 'trio', fusionMember: 'm1',
        modelSeat: { order: null, instructions: 'Check the claim.', webTools: false, maxOutputTokens: null, timeoutS: null } },
    ]
    const one: PatchbayRackLayout = {
      bays: [{ index: 0, bayId: 'all', title: 'all', pinned: false,
        modules: kinds.map(([address, kind], slotIndex) => ({ address, kind, slotIndex })) }],
      cables: [],
    }
    const { nodes } = expectDiagramOf({ cables: [], utilities: kindUtilities }, one)
    expect([...nodes.values()].map((shape) => shape.slice(0, 2))).toEqual(kinds.map(([, , open]) => open))
  })

  it('reports a layout cable the patch does not have instead of drawing half a diagram', () => {
    const missing = { ...layout, cables: [...layout.cables, { ...layout.cables[0]!, cableId: 'gone' }] }
    expect(patchDiagram({ cables, utilities }, missing, new Map())).toEqual({ kind: 'layout_mismatch', cableId: 'gone' })
  })

  it('reports a cable the layout leaves out, or routes twice', () => {
    const extra = [...cables, cable('c-new', 'group:builders.out.task_done', 'keeper:lead.in.inbox')]
    expect(patchDiagram({ cables: extra, utilities }, layout, new Map())).toEqual({ kind: 'layout_mismatch', cableId: 'c-new' })
    const twice = { ...layout, cables: [...layout.cables, layout.cables[1]!] }
    expect(patchDiagram({ cables, utilities }, twice, new Map())).toEqual({ kind: 'layout_mismatch', cableId: 'c-done' })
  })

  it('reports a cable plugged into another module since the layout was made', () => {
    // An edited patch still carries the server's layout of the document it came from.
    const replugged = cables.map((c) => c.id === 'c-ok' ? { ...c, toJack: 'group:builders.in.dispatch_one' } : c)
    expect(patchDiagram({ cables: replugged, utilities }, layout, new Map())).toEqual({ kind: 'layout_mismatch', cableId: 'c-ok' })
    const moved = cables.map((c) => c.id === 'c-in' ? { ...c, fromJack: 'domain:verifier.out.verdict_approved' } : c)
    expect(patchDiagram({ cables: moved, utilities }, layout, new Map())).toEqual({ kind: 'layout_mismatch', cableId: 'c-in' })
  })
})

function kindOf(addr: ParsedModuleAddr): PatchbayModuleKind {
  switch (addr.kind) {
    case 'keeper': return 'KEEPER'
    case 'group': return 'GROUP'
    case 'goal': return 'GOAL'
    case 'addon': return 'ADDON'
    case 'utility': return 'UTILITY'
    case 'tool': return 'TOOL'
    case 'fusion': return 'FUSION'
    case 'schedule': return 'SCHEDULE'
    case 'walk': return 'WALK'
    case 'domain':
      switch (addr.source) {
        case 'tasks': return 'TASKS'
        case 'goals': return 'GOAL'
        case 'verifier': return 'VERIFIER'
        case 'board': return 'BOARD'
      }
  }
}

/** Every module the cables name, in one bay in order of first mention: the server lays templates out, and the
 *  fixture does not carry that, so this stands in for it. */
function oneBayLayout(patch: Pick<PatchbayPatch, 'cables'>): PatchbayRackLayout {
  const slots = new Map<string, { kind: PatchbayModuleKind; slot: number }>()
  const place = (jack: string, mark: string, addr: ParsedModuleAddr) => {
    const address = jack.slice(0, jack.lastIndexOf(mark))
    if (!slots.has(address)) slots.set(address, { kind: kindOf(addr), slot: slots.size })
    return slots.get(address)!.slot
  }
  const routed = patch.cables.map((c) => {
    const from = parseOutJack(c.fromJack)
    const to = parseInJack(c.toJack)
    expect(from).not.toBeNull()
    expect(to).not.toBeNull()
    return { cableId: c.id, geometry: 'INTRA_BAY' as const, fromBay: 0, toBay: 0,
      fromSlot: place(c.fromJack, '.out.', from!.owner), toSlot: place(c.toJack, '.in.', to!.target) }
  })
  return {
    bays: [{ index: 0, bayId: 'all', title: 'all', pinned: false,
      modules: [...slots].map(([address, { kind, slot }]) => ({ address, kind, slotIndex: slot })) }],
    cables: routed,
  }
}

describe('patchDiagram on the shipped templates', () => {
  it.each(shippedPresetTemplates.map((template) => [template.templateId, template] as const))(
    'draws %s with one edge per cable',
    (_id, template) => {
      expect(template.patch.cables.length).toBeGreaterThan(0)
      expectDiagramOf(template.patch, oneBayLayout(template.patch))
    },
  )
})

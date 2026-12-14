import { createElement, type ReactNode } from 'react'
import { html } from '../../lib/html'
import { unifiedDiffStats } from '../../components/common/unified-diff'
import { ConnectorCode } from './connector-prose'
import type { MessageBlock, SlackList, SlackRun } from './connector-slack-text'
import './connector-slack-body.css'

function renderRuns(runs: readonly SlackRun[]) {
  return runs.map((run, i) => {
    let value: ReactNode = run.text
    if (run.code) value = createElement('code', {}, value)
    if (run.italic) value = createElement('em', {}, value)
    if (run.strike) value = createElement('s', {}, value)
    if (run.bold) value = createElement('strong', {}, value)
    if (run.mention) value = createElement('mark', {}, value)
    return run.href
      ? html`<a key=${i} href=${run.href} title=${run.href} target="_blank" rel="noopener noreferrer">${value}</a>`
      : html`<span key=${i}>${value}</span>`
  })
}

function renderList(list: SlackList, key: number): ReactNode {
  return createElement(list.ordered ? 'ol' : 'ul', { key, start: list.ordered ? list.start : undefined },
    list.rows.map(({ runs, nested }, i) => html`<li key=${i}>${renderRuns(runs)}${nested.map(renderList)}</li>`))
}

export function ConnectorSlackBody({ blocks }: { readonly blocks: readonly MessageBlock[] }) {
  return html`<div className="csl-body" dir="auto">
    ${blocks.map((block, i) => {
      switch (block.type) {
        case 'list': return renderList(block, i)
        case 'quote': return html`<blockquote key=${i}>${renderRuns(block.runs)}</blockquote>`
        case 'section': return html`<div key=${i}>${renderRuns(block.runs)}</div>`
        case 'code': {
          const patch = /^@@ -\d+(?:,\d+)? \+\d+(?:,\d+)? @@/m.test(block.text) && unifiedDiffStats(block.text)
          return html`<${ConnectorCode} key=${i} source=${block.text} language=${patch ? 'diff' : ''} />`
        }
      }
    })}
  </div>`
}

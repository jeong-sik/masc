/** The difference for the two render results on the stage. */

import { useEffect, useState } from 'react'
import { html } from '../../lib/html'
import type { Results } from './design-answers'
import type { Line, Readings, Reply } from './design-line'

function ListOfChanges({ title, lines }: { title: string; lines: readonly string[] }) {
  return lines.length > 0 && html`
    <section>
      <h3>${title}</h3>
      <ul>${lines.map((line, i) => html`<li key=${i}>${line}</li>`)}</ul>
    </section>`
}

export function DesignDifference({ line, design, frame, before, after }: Readings['compare'] & { line: Line }) {
  const [reply, setReply] = useState<Reply<Results['compare']>>()
  const { draft: left, render: leftRender } = before
  const { draft: right, render: rightRender } = after
  useEffect(() => {
    let current = true
    void line.read('compare', {
      design, frame, before: { draft: left, render: leftRender }, after: { draft: right, render: rightRender },
    }).then(answer => {
      if (current) setReply(answer)
    })
    return () => { current = false }
  }, [line, design, frame, left, leftRender, right, rightRender])

  const result = reply?.ok ? reply.value : undefined
  return html`
    <div className="db-hand db-findings" role="region" aria-label="시안 차이" tabIndex=${0}>
      <h2>시안 ${left} → 시안 ${right}</h2>
      ${reply === undefined && html`<p role="status">두 화면의 차이를 읽고 있습니다.</p>`}
      ${reply?.ok === false && html`<p role="alert">${reply.error}</p>`}
      ${result !== undefined && ('changes' in result
        ? html`<${ListOfChanges} title="측정된 차이" lines=${result.changes} />`
        : html`
          <${ListOfChanges} title="요청한 변경" lines=${result.asked} />
          <${ListOfChanges} title="함께 바뀐 부분" lines=${result.followed} />
          <${ListOfChanges} title="요청하지 않은 변경" lines=${result.unasked} />`)}
      ${result !== undefined && html`<${ListOfChanges} title="같은 부분" lines=${result.same} />`}
      ${result !== undefined && Object.values(result).every(lines => lines.length === 0)
        && html`<p>표시할 차이가 없습니다.</p>`}
    </div>`
}

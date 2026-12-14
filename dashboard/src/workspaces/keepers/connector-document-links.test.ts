// @vitest-environment jsdom
import { afterEach, expect, it } from 'vitest'
import { cleanup, render } from '@testing-library/react'
import { html } from '../../lib/html'
import { ConnectorProse } from './connector-prose'
import { ConnectorOutput } from './connector-result-cards'
import { connectorResult } from './connector-results'

afterEach(cleanup)

it('retains merged rows and columns and every text run inside a preformatted block', () => {
  const source = '<table><tbody><tr><td rowspan="2">Red</td><td colspan="2">A</td></tr><tr><td>B</td><td>Done</td></tr></tbody></table><pre>BEFORE <code>middle</code> AFTER</pre>'
  const view = render(html`<${ConnectorProse} source=${source} format="html" />`)
  expect((view.getByRole('cell', { name: 'Red' }) as HTMLTableCellElement).rowSpan).toBe(2)
  expect((view.getByRole('cell', { name: 'A' }) as HTMLTableCellElement).colSpan).toBe(2)
  expect(view.container.querySelector('.rich-code-line')?.textContent).toBe('BEFORE middle AFTER')
})

it('keeps GitHub file links within the recorded root and ref', () => {
  const source = '[Root](/guide.md) [Next](./next.md) [Other](../../outside) [Host](//example.org)'
  const base = 'https://github.com/team/studio/blob/main/docs/intro.md'
  const view = render(html`<${ConnectorProse} source=${source} base=${base} />`)
  expect(view.getAllByRole('link').map(link => link.getAttribute('href'))).toEqual([
    'https://github.com/team/studio/blob/main/guide.md', 'https://github.com/team/studio/blob/main/docs/next.md',
  ])
})

it('uses the start of the returned file range and preserves an indented Markdown code block', () => {
  const result = connectorResult('github_fetch_file', JSON.stringify({
    display_title: 'app.ts', display_url: 'https://github.com/team/studio/blob/main/app.ts#L27-L28',
    encoding: 'utf-8', content: 'const a = 1\nconst b = 2',
  }))
  const view = render(html`<${ConnectorOutput} result=${result}>original<//>`)
  expect(view.container.querySelector('.rich-code-row')?.textContent).toMatch(/27/)
  const document = connectorResult('docs_read_document', JSON.stringify({ title: 'Guide', markdown: '    # Example\n    print(1)' }))
  view.rerender(html`<${ConnectorOutput} result=${document}>original<//>`)
  expect(view.queryByRole('heading')).toBeNull()
  expect(view.container.querySelector('.rich-code-line')?.textContent).toBe('# Example')
})

import htm from 'htm'
import { Fragment, createElement } from 'react'
import { h } from '../src/lib/html'
import type { ComponentType, ReactElement, ReactNode } from 'react'

// Each instrumented HTM site owns its cache and source location. Creating
// elements through the dashboard's own `h` keeps refs, keys, handlers, nested
// templates and signal tracking as they are outside the dev server. Wrapping
// multi-root arrays in a Fragment matches `html` in `src/lib/html.ts` so React
// 19 dev mode does not treat static template siblings as an unkeyed list.
function bindSourceHtml(source: string) {
  const parse = htm.bind((tag: string | ComponentType, props: Record<string, unknown> | null,
    ...children: ReactNode[]) => h(tag, typeof tag === 'string'
      ? { ...props, 'data-masc-source': source } : props, ...children)) as (
    strings: TemplateStringsArray,
    ...values: unknown[]
  ) => ReactElement | ReactNode[]
  return (strings: TemplateStringsArray, ...values: unknown[]): ReactElement => {
    const parsed = parse(strings, ...values)
    return Array.isArray(parsed) ? createElement(Fragment, null, ...parsed) : parsed
  }
}

// Source metadata includes file, expression position and source digest, so
// repeated calls share HTM's cache while changed HMR code gets a fresh site.
const sites = new Map<string, ReturnType<typeof bindSourceHtml>>()

export function sourceHtml(source: string) {
  const cached = sites.get(source)
  if (cached) return cached
  const tag = bindSourceHtml(source)
  sites.set(source, tag)
  return tag
}

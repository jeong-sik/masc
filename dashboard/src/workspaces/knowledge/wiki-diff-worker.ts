import { computeMarkdownLineDiff } from './wiki-diff'

export interface WikiComparisonRequest {
  readonly server: string
  readonly draft: string
}

self.addEventListener('message', ({ data }: MessageEvent<WikiComparisonRequest>) => {
  self.postMessage(computeMarkdownLineDiff(data.server, data.draft))
})

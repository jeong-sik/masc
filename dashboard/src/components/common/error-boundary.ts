import { html } from '../../lib/html'
import { Component, type ReactNode } from 'react'
import { AlertOctagon, AlertTriangle, RefreshCcw, RotateCw } from 'lucide-react'
import { loadFailureShown } from '../../lib/lazy-component'

interface ErrorBoundaryInfo {
  componentStack?: string
}

// Two inline error-banner tones:
//   - 'recoverable' (warn) + retry — soft amber, retry resets boundary
//   - 'fatal' (err) + retry + reload — soft red, reload reloads the window
// Production has historically rendered only the fatal tone with a single
// retry. Adding `severity` keeps the existing default while letting callers
// opt into the gentler recoverable framing, and the fatal default now also
// carries an explicit reload button per spec.
type ErrorBoundarySeverity = 'recoverable' | 'fatal'

interface Props {
  label?: string
  severity?: ErrorBoundarySeverity
  fallback?: (error: Error, reset: () => void) => ReactNode
  /** A new value after a failure tries the children again, as an answer that came later does. */
  resetKey?: unknown
  onError?: (error: Error, info: ErrorBoundaryInfo) => void
  children: ReactNode
}

interface State {
  error: Error | null
}

export class ErrorBoundary extends Component<Props, State> {
  state: State = { error: null }

  static getDerivedStateFromError(error: Error): State {
    return { error }
  }

  private reset = (): void => {
    this.setState({ error: null })
  }

  private reload = (): void => {
    if (typeof window !== 'undefined') {
      window.location.reload()
    }
  }

  componentDidUpdate(previousProps: Props, previousState: State) {
    if (previousState.error !== null && this.state.error !== null
      && previousProps.resetKey !== this.props.resetKey) this.reset()
  }

  componentDidCatch(error: Error, info: ErrorBoundaryInfo) {
    // From here on the failure is on screen: a lazy component that threw it may load again.
    loadFailureShown(error)
    console.error(`[ErrorBoundary:${this.props.label ?? 'unknown'}]`, error)
    this.props.onError?.(error, info)
  }

  render() {
    if (this.state.error) {
      if (this.props.fallback) {
        return this.props.fallback(this.state.error, this.reset)
      }
      const thrown: unknown = this.state.error
      const raw =
        thrown instanceof Error
          ? thrown.message
          : typeof thrown === 'string'
            ? thrown
            : String(thrown)
      const message = raw.trim() || '알 수 없는 오류가 발생했습니다.'

      const severity: ErrorBoundarySeverity = this.props.severity ?? 'fatal'
      if (severity === 'recoverable') {
        return html`
          <div
            className="error-card my-3 flex items-start gap-4 rounded-[var(--radius-md)] border border-[var(--color-status-warn)]/30 border-l-[3px] border-l-[var(--color-status-warn)] bg-[var(--color-status-warn)]/12 px-4 py-3 font-mono shadow-[var(--shadow-1)]"
          >
            <div className="mt-0.5 shrink-0 text-[var(--color-status-warn)]">
              <${AlertTriangle} size=${18} />
            </div>
            <div className="min-w-0 flex-1">
              <div role="alert">
                <h3 className="mb-1 text-xs font-semibold uppercase tracking-[var(--track-caps)] text-[var(--color-status-warn)]">
                  recoverable · ${this.props.label ?? '컴포넌트'}
                </h3>
                <pre className="overflow-x-auto whitespace-pre-wrap [overflow-wrap:anywhere] rounded-[var(--radius-sm)] border border-[var(--line-1)] bg-[var(--bg-0)] p-3 text-xs text-[var(--color-fg-primary)]">${message}</pre>
              </div>
              <button
                type="button"
                className="mt-3 inline-flex min-h-[var(--ctrl-h-sm,26px)] cursor-pointer items-center justify-center gap-2 rounded-[var(--radius-sm)] border border-[var(--color-status-warn)]/40 bg-transparent px-3 py-1.5 text-xs text-[var(--color-status-warn)] transition-colors hover:bg-[var(--color-status-warn)]/20 motion-safe:active:scale-[0.98] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[var(--focus)]"
                onClick=${this.reset}
              >
                <${RefreshCcw} size=${12} />
                다시 시도
              </button>
            </div>
          </div>
        `
      }

      // severity === 'fatal' — spec G3: tinted bg, mono font, filled reload button
      return html`
        <div
          className="error-card my-3 flex items-start gap-4 rounded-[var(--radius-md)] border border-[var(--color-status-err)]/40 border-l-[3px] border-l-[var(--color-status-err)] bg-[var(--color-status-err)]/12 px-4 py-3 font-mono shadow-[var(--shadow-1)]"
        >
          <div className="mt-0.5 shrink-0 text-[var(--color-status-err)]">
            <${AlertOctagon} size=${18} />
          </div>
          <div className="min-w-0 flex-1">
            <div role="alert">
              <h3 className="mb-1 text-xs font-semibold uppercase tracking-[var(--track-caps)] text-[var(--color-status-err)]">${this.props.label ?? 'Component'} 렌더링 오류</h3>
              <pre className="overflow-x-auto whitespace-pre-wrap [overflow-wrap:anywhere] rounded-[var(--radius-sm)] border border-[var(--line-1)] bg-[var(--bg-0)] p-3 text-xs text-[var(--color-fg-primary)]">${message}</pre>
            </div>
            <div className="mt-3 flex flex-wrap gap-2">
              <button
                type="button"
                className="inline-flex min-h-[var(--ctrl-h-sm,26px)] cursor-pointer items-center justify-center gap-2 rounded-[var(--radius-sm)] border border-[var(--color-border-default)] bg-[var(--color-bg-elevated)] px-3 py-1.5 text-xs text-[var(--color-fg-secondary)] transition-colors hover:bg-[var(--color-bg-hover)] motion-safe:active:scale-[0.98] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[var(--focus)]"
                onClick=${this.reset}
              >
                <${RefreshCcw} size=${12} />
                다시 시도
              </button>
              <button
                type="button"
                className="inline-flex min-h-[var(--ctrl-h-sm,26px)] cursor-pointer items-center justify-center gap-2 rounded-[var(--radius-sm)] border border-[var(--color-status-err)] bg-[var(--color-status-err)] px-3 py-1.5 text-xs font-semibold text-[var(--color-bg-page)] transition-colors hover:opacity-90 motion-safe:active:scale-[0.98] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[var(--focus)]"
                onClick=${this.reload}
              >
                <${RotateCw} size=${12} />
                세션 리로드
              </button>
            </div>
          </div>
        </div>
      `
    }
    return this.props.children
  }
}

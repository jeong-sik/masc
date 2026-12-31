import '../../styles/features/error-boundary.css'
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
          <div className="error-card error-card--recoverable">
            <div className="error-card-icon">
              <${AlertTriangle} size=${18} />
            </div>
            <div className="error-card-body">
              <div role="alert">
                <h3 className="error-card-title">
                  recoverable · ${this.props.label ?? '컴포넌트'}
                </h3>
                <pre className="error-card-message">${message}</pre>
              </div>
              <button
                type="button"
                className="error-card-btn error-card-btn--warn"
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
        <div className="error-card error-card--fatal">
          <div className="error-card-icon">
            <${AlertOctagon} size=${18} />
          </div>
          <div className="error-card-body">
            <div role="alert">
              <h3 className="error-card-title">${this.props.label ?? 'Component'} 렌더링 오류</h3>
              <pre className="error-card-message">${message}</pre>
            </div>
            <div className="error-card-actions">
              <button
                type="button"
                className="error-card-btn error-card-btn--retry"
                onClick=${this.reset}
              >
                <${RefreshCcw} size=${12} />
                다시 시도
              </button>
              <button
                type="button"
                className="error-card-btn error-card-btn--reload"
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

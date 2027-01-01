/** Inline in the page returned by the worker when a navigation failed.
 * Only the readiness endpoint is needed while the dashboard is unavailable. */
import { decodeReadiness, isServerAway, READINESS_PATH, SERVER_BOOT_PROBE_TIMEOUT_MS } from '../core/server-readiness'

const statusEl = document.getElementById('masc-offline-status')
const reloadBtn = document.querySelector<HTMLButtonElement>('#masc-offline-reload')
const loadedAt = Date.now()
const MIN_AUTO_RELOAD_MS = 1_500
const PROBE_INTERVAL_MS = 3_000
let probing = false
let reloadScheduled = false

function setStatus(text: string) {
  if (statusEl) statusEl.textContent = text
}

async function probe() {
  if (probing || reloadScheduled) return
  probing = true
  if (reloadBtn) reloadBtn.disabled = true
  setStatus(`서버 준비 상태(${READINESS_PATH})를 확인하는 중입니다…`)
  const controller = typeof AbortController === 'function' ? new AbortController() : null
  const timer = controller && window.setTimeout(() => controller.abort(), SERVER_BOOT_PROBE_TIMEOUT_MS)
  try {
    const response = await fetch(READINESS_PATH, {
      cache: 'no-store',
      credentials: 'same-origin',
      redirect: 'error',
      signal: controller?.signal,
      headers: { Accept: 'application/json' },
    })
    const body: unknown = await response.json().catch(() => null)
    const boot = decodeReadiness(response.status, body)
    if (!isServerAway(boot)) {
      setStatus('서버가 준비됐습니다. 대시보드를 새로고침합니다…')
      reloadScheduled = true
      const waitMs = Math.max(0, MIN_AUTO_RELOAD_MS - (Date.now() - loadedAt))
      window.setTimeout(() => window.location.reload(), waitMs)
    } else if (boot.kind === 'booting' || boot.kind === 'not_ready') {
      setStatus('서버가 시작 중입니다. 준비되면 자동으로 새로고침합니다.')
    } else {
      setStatus(`서버 준비 상태를 확인하지 못했습니다 (HTTP ${response.status}). 잠시 후 다시 확인합니다.`)
    }
  } catch {
    setStatus(navigator.onLine === false
      ? '브라우저가 오프라인 상태입니다. 네트워크가 돌아오면 자동으로 다시 확인합니다.'
      : '아직 서버에 연결되지 않았습니다. 잠시 후 다시 확인합니다.')
  } finally {
    if (timer !== null) window.clearTimeout(timer)
    probing = false
    if (reloadBtn) reloadBtn.disabled = false
  }
}

reloadBtn?.addEventListener('click', () => window.location.reload())
window.addEventListener('online', probe)
void probe()
window.setInterval(probe, PROBE_INTERVAL_MS)

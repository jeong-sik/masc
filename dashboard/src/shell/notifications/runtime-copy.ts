import type { BilingualCopy, UiLang } from '../../lib/copy'
import { jobWords } from '../../workspaces/models/words'
import type { RuntimeAccountCause, RuntimeAlertRow } from './diff'
import { clipNotificationText } from './model'

const MAX_ALERT_BODY = 280

const ACCOUNT_CAUSES: Readonly<Record<RuntimeAccountCause, BilingualCopy>> = {
  credential_rejected: {
    ko: '제공자가 이 계정의 키나 로그인을 거절했습니다. 「모델」 화면에서 키를 바꾸거나 다시 로그인하세요.',
    en: 'The provider rejected this account’s key or sign-in. Change the key or sign in again in Models.',
  },
  payment_refused: {
    ko: '구독이나 결제 문제로 거절됐습니다. 이 제공자의 구독, 결제 수단, 크레딧을 확인하세요. 조직 계정이면 관리자가 구독 로그인을 막았는지도 확인하세요.',
    en: 'The provider refused the request because of a billing or subscription problem. Check the payment method and credits. For an organization account, check whether the administrator allows subscription sign-in.',
  },
  every_request_refused: {
    ko: '가장 작은 요청까지 거절됐습니다. 결제나 사용 한도를 확인하세요.',
    en: 'The provider rejected even the smallest request. Check billing and usage limits.',
  },
  key_unreadable: {
    ko: '이 계정에 쓸 키가 없습니다. 설정에 키 경로를 적거나, 적힌 키 파일이나 환경 변수를 고치세요. 모델 설정을 저장하거나 서버를 다시 켜면 돌아옵니다. 환경 변수는 서버를 다시 켜야 합니다.',
    en: 'No key is available for this account. Set the key path or fix the key file or environment variable. Save the model settings or restart the server. Changes to environment variables require a restart.',
  },
  home_unusable: {
    ko: 'Codex 홈의 config.toml을 쓸 수 없습니다. 원인은 서버 로그에 있습니다. 고친 뒤 모델 설정을 저장하거나 서버를 다시 켜야 돌아옵니다.',
    en: 'Cannot use config.toml in the Codex home directory. Check the server logs for the cause. After fixing it, save the model settings or restart the server.',
  },
}

/** `MM-DD HH:MM` in the viewer's zone: a stated release can be days away. */
function formatRuntimeRelease(epochMs: number): string {
  const d = new Date(epochMs)
  if (!Number.isFinite(d.getTime())) return '--'
  const pad = (n: number) => String(n).padStart(2, '0')
  return `${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`
}

export function runtimeAlertTitle(alert: RuntimeAlertRow): BilingualCopy {
  switch (alert.kind) {
    case 'account_needs_person': {
      const accounts = alert.accounts.join(', ')
      return { ko: `계정 확인 필요 · ${accounts}`, en: `Check your account · ${accounts}` }
    }
    case 'no_callable_candidate':
      return { ko: `지금 부를 모델 없음 · 「${alert.assignmentId}」 순서`, en: `No model available · “${alert.assignmentId}”` }
    case 'verifier_lane_blocked': {
      const job = jobWords(alert.laneId).name
      return { ko: `내부 작업 막힘 · ${job.ko}`, en: `Internal job blocked · ${job.en}` }
    }
    case 'outside_mac_login':
      return { ko: 'masc를 다시 시작해 주세요', en: 'Restart masc' }
  }
}

function alertDetail(alert: RuntimeAlertRow): BilingualCopy {
  switch (alert.kind) {
    case 'account_needs_person': return ACCOUNT_CAUSES[alert.cause]
    case 'no_callable_candidate': {
      const keepers = alert.keepers.join(', ')
      const when = formatRuntimeRelease(alert.releaseAt)
      return {
        ko: `모든 모델이 쉽니다. 기다리는 Keeper: ${keepers}. 먼저 풀리는 모델: ${alert.releaseModel}, ${when}`,
        en: `All models are resting. Keepers waiting for a model include ${keepers}. ${alert.releaseModel} is due back first at ${when}.`,
      }
    }
    case 'verifier_lane_blocked': {
      if (alert.models.length === 0) return {
        ko: '이 일을 맡을 수 있는 계정이 없습니다. 꺼진 계정을 켜거나 새 계정을 연결하세요.',
        en: 'No account can take this job. Enable an account or connect a new one.',
      }
      const models = alert.models.join(', ')
      if (alert.releaseAt !== null && alert.releaseModel !== null) {
        const when = formatRuntimeRelease(alert.releaseAt)
        return {
          ko: `모든 모델이 막혔습니다: ${models}. 먼저 풀리는 모델: ${alert.releaseModel}, ${when}`,
          en: `All models are blocked (${models}). ${alert.releaseModel} is due back first at ${when}.`,
        }
      }
      return {
        ko: `모든 모델이 막혔습니다: ${models}. 저절로 풀리는 시각이 없습니다. 꺼진 계정이 있으면 켜고, 계정의 로그인과 한도, 모델의 도구 지원 설정, 공식 클라이언트의 업데이트를 확인하세요.`,
        en: `All models are blocked (${models}). No return time is known. Enable any disabled accounts. Check sign-ins, limits, model tool support and updates to the official client.`,
      }
    }
    case 'outside_mac_login': {
      const accounts = alert.accounts.join(', ')
      return {
        ko: `masc가 지금 Mac 로그인 밖에서 돌고 있어 계정 로그인을 읽지 못합니다. Mac 화면에서 새로 연 터미널로 masc를 다시 시작하세요. 원격 접속(ssh)에서 다시 시작하면 풀리지 않습니다. 그래도 거절되는 계정만 다시 로그인하면 됩니다. 로그인을 읽지 못한 계정: ${accounts}`,
        en: `masc is outside the Mac login session and cannot read sign-ins for ${accounts}. Restart masc in a new terminal on the Mac. Restarting over SSH will not help. Sign in again only for accounts still rejected.`,
      }
    }
  }
}

export function runtimeAlertBody(alert: RuntimeAlertRow): BilingualCopy {
  const detail = alertDetail(alert)
  return { ko: clipNotificationText(detail.ko, MAX_ALERT_BODY), en: clipNotificationText(detail.en, MAX_ALERT_BODY) }
}

export function runtimeSummary(alerts: readonly RuntimeAlertRow[]): BilingualCopy {
  const lines = alerts.map(alert => ({ title: runtimeAlertTitle(alert), detail: alertDetail(alert) }))
  const summary = (lang: UiLang) => clipNotificationText(
    lines.map(({ title, detail }) => `${title[lang]} — ${detail[lang]}`).join(' / '),
    MAX_ALERT_BODY,
  )
  return { ko: summary('ko'), en: summary('en') }
}

/** The alert can disappear when a Keeper moves or stops, even if the model is still unavailable. */
export function runtimeAlertClearedTitle(alert: RuntimeAlertRow): BilingualCopy {
  switch (alert.kind) {
    case 'account_needs_person': {
      const accounts = alert.accounts.join(', ')
      return { ko: `계정 알림 풀림 · ${accounts}`, en: `Account alert cleared · ${accounts}` }
    }
    case 'no_callable_candidate':
      return { ko: `순서 알림 풀림 · 「${alert.assignmentId}」 순서`, en: `Model order alert cleared · “${alert.assignmentId}”` }
    case 'verifier_lane_blocked': {
      const job = jobWords(alert.laneId).name
      return { ko: `내부 작업 알림 풀림 · ${job.ko}`, en: `Internal job alert cleared · ${job.en}` }
    }
    case 'outside_mac_login':
      return { ko: 'Mac 로그인 알림 풀림', en: 'Mac sign-in alert cleared' }
  }
}

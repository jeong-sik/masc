import { RotateCw } from 'lucide-react'
import { useEffect, useState } from 'react'
import { formatTimestampKo } from '../../lib/format-time'
import { html } from '../../lib/html'
import type { RadioVoiceHealth, RadioVoiceSession } from './radio-voices'

type Entry = RadioVoiceHealth['engines'][number]
type Failure = NonNullable<Entry['failure']>
const engine: Record<Entry['engine'], string> = {
  elevenlabs: 'ElevenLabs', flash: 'ElevenLabs Flash', turbo: 'ElevenLabs Turbo',
  runtime: 'MASC Runtime', supertonic: 'Supertonic', system: '시스템 음성', local: '로컬 모델',
}
const credential: Record<RadioVoiceHealth['elevenlabs_key'], string> = {
  missing: '키를 읽을 수 없습니다.',
  untested: '키가 설정됐지만 합성 결과가 없습니다.',
  accepted: '현재 키로 음성을 받았습니다.',
  rejected: '키가 거부됐습니다. 키를 바꾸면 다음 합성에서 다시 시도합니다.',
  unconfirmed: 'HTTP 401을 받았습니다. 키 오류인지는 확인되지 않았습니다.',
}
const reason: Record<Failure['reason'], string> = {
  invalid_api_key: '키 거부', quota_exceeded: '할당량 초과', voice_not_found: '목소리를 찾을 수 없음',
  http: 'HTTP 요청 실패', websocket: 'WebSocket 연결 또는 수신 실패', timeout: '시간 초과',
  connection: '연결 실패', invalid_audio: '오디오 손상 또는 누락', local_processing: '오디오 처리 또는 저장 실패',
  unavailable: '음성 생성 불가',
}
function describe(failure: Failure) {
  return [reason[failure.reason], failure.http_status && `HTTP ${failure.http_status}`,
    failure.ws_close_code && `WS ${failure.ws_close_code}`, formatTimestampKo(failure.at)].filter(Boolean).join(' · ')
}

export function VoiceHealthDesk({ session }: { session: RadioVoiceSession }) {
  const [request, setRequest] = useState(0)
  const [answer, setAnswer] = useState<{
    session: RadioVoiceSession
    request: number
    data: RadioVoiceHealth | null
  } | null>(null)
  useEffect(() => {
    let live = true
    const settle = (data: RadioVoiceHealth | null) => {
      if (live && session.current()) setAnswer({ session, request, data })
    }
    void session.health().then(settle, () => settle(null))
    return () => { live = false }
  }, [request, session])

  const current = answer?.session === session ? answer : null
  const data = current?.data
  const busy = current?.request !== request
  const refresh = () => {
    // All presses in the same render name the same next read.
    if (!busy && session.current()) setRequest(request + 1)
  }
  const latest = data?.latest_render
  return html`
    <section className="rv-desk rv-health" aria-label="방송 음성 합성 기록">
      <div className="rv-head">
        <p className="rv-hint">워커 시작 이후의 방송용 합성 기록입니다. 미리듣기와 캐시 재생은 제외합니다.</p>
        <button type="button" aria-disabled=${busy} onClick=${refresh}><${RotateCw} size=${14} />상태 새로고침</button>
      </div>
      ${busy && html`<p role="status">${data ? '이전 기록을 표시하고 있습니다. 새 기록을 읽는 중입니다.' : '합성 기록을 읽고 있습니다.'}</p>`}
      ${!busy && !data && html`<p role="alert">합성 상태를 읽지 못했습니다. Radio 버전과 연결을 확인하세요.</p>`}
      ${data && html`
        <div className="rv-health-summary" role="status">
          <p><strong>ElevenLabs</strong> · ${credential[data.elevenlabs_key]}</p>
          ${latest ? html`<p>
            <strong>${latest.fallback ? '최근 대체 합성' : '최근 기본 합성'}</strong> ·
            ${latest.fallback && html`${engine[latest.requested]} → `}${engine[latest.used]} · ${formatTimestampKo(latest.at)}
          </p>` : html`<p>아직 생성한 음성이 없습니다.</p>`}
        </div>
        <ul>
          ${data.engines.map(({ engine: key, last_success_at: success, failure }) => html`
            <li key=${key}>
              <strong>${engine[key]}</strong>
              <p>마지막 성공 · ${success === null ? '기록 없음' : formatTimestampKo(success)}</p>
              ${failure && html`<p className=${success === null || failure.at > success ? 'rv-warning' : 'rv-hint'}>
                마지막 실패 · ${describe(failure)}
              </p>`}
            </li>
          `)}
        </ul>
      `}
    </section>
  `
}

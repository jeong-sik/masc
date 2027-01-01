// An offline view of A12 receipts. Only named, digest-verified captures may
// enter the page. Never embed private diagnostics or raw HTTP responses.
import { createHash } from 'node:crypto'
import { lstatSync, readFileSync } from 'node:fs'
import { join } from 'node:path'

export type Phase = 'preset' | 'refusals'
export type Controls = Record<string, { from: string; label: string }>
export type Installation = {
  run: number; private_home: string; private_prefix: string; binary_sha256: string; preflight_sha256: string
  isolated_environment: Record<string, string>; passed: boolean
  server_exits: { phase: Phase; code: number | null; stopped: boolean }[]
}
export type Manifest = {
  source_sha: string; binary_sha256: string; preflight_sha256: string; dashboard_identity: unknown
  inputs: Record<string, string>; runs: Installation[]; passed: boolean; active_run?: number
  stage: 'prepare' | 'install' | 'init' | 'refusals-fixtures' | 'complete' | 'report'
    | `${Phase}-startup` | `${Phase}-browser` | `${Phase}-shutdown`
  failure_kind?: 'child_failed' | 'child_timeout' | 'probe_failed' | 'incomplete_evidence' | 'report_failed'
  cancelled_signal?: number
}

const menus = {
  preset: '프리셋', walkthrough: '따라 해보기', filter: '분류', modules: '모듈', add: '추가',
}
const style = `
*{box-sizing:border-box}
body{margin:0;background:#f2f5f8;color:#162b39;font:16px/1.6 system-ui,sans-serif;
     word-break:keep-all;overflow-wrap:anywhere}
main{max-width:1200px;margin:auto;padding:clamp(14px,3vw,38px)}
header,section{background:white;border:1px solid #d7e1e7;border-radius:14px;
               padding:clamp(14px,2.6vw,30px);margin-bottom:22px}
header{border-top:4px solid #12665e}
header small{display:block;color:#136257;font-weight:700;letter-spacing:.08em;margin-bottom:6px}
h1+p b,h2 b{display:inline-block;border-radius:6px;padding:3px 10px;background:#fff1df}
h1+p .good,h2 .good{background:#e2f5ed}
h2 b{font-size:1rem;vertical-align:middle}
h1,h2,h3{line-height:1.3;margin:0 0 .65em;letter-spacing:-.035em}
h1{font-size:clamp(1.65rem,4vw,2.25rem)}
h3{margin-top:1.5em;font-size:1.1rem}
p{margin:.5em 0}
small,code{font-size:.88rem;color:#44596b}
nav{display:flex;gap:10px;flex-wrap:wrap;margin-top:18px}
a{color:#075985;text-underline-offset:.2em}
nav a,summary,label{cursor:pointer}
nav a{padding:8px 14px;background:#eef5fa;border-radius:8px}
:focus-visible{outline:3px solid #176aca;outline-offset:3px}
section:target{border-color:#107080}
.good{color:#07634b}
.pending{color:#97400b}
ul{padding:0;list-style:none;display:grid;gap:6px 22px;grid-template-columns:repeat(auto-fit,minmax(min(100%,18rem),1fr))}
li{display:flex;gap:8px;justify-content:space-between;border-bottom:1px solid #e5ebef;padding:5px 0}
li b{white-space:nowrap}
.gallery{display:grid;gap:12px;grid-template-columns:repeat(auto-fit,minmax(min(100%,27rem),1fr))}
.mobile{grid-template-columns:repeat(auto-fit,minmax(min(100%,11rem),1fr))}
figure{margin:0;min-width:0}
figcaption{font-weight:600;margin:0 0 6px}
.frame{overflow:auto;background:#f2f5f8;border:1px solid #d7e1e7;border-radius:8px}
img{display:block;max-width:100%;height:auto;margin:auto}
input{accent-color:#07634b;width:1rem;height:1rem;vertical-align:middle}
input:checked~.gallery img{max-width:none}
label{display:inline-block;padding:8px 4px;margin-bottom:6px}
details{margin-top:18px}
summary{font-weight:600;padding:8px 0}
`

type Receipt = {
  passed: boolean; checks: string[]; screenshots: Record<string, unknown>
  readbackSha256: unknown
  failure?: { check?: string; stage?: string }
}
type Item = { html: string; confirmed: boolean }

function record(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
}

function receipt(folder: string, run: number, phase: Phase, sha: string): Receipt | undefined {
  const path = join(folder, `${phase}-result.json`)
  if (!lstatSync(path, { throwIfNoEntry: false })?.isFile()) return
  let row: unknown
  try {
    row = JSON.parse(readFileSync(path, 'utf8'))
  } catch (error) {
    if (error instanceof SyntaxError) return // Interrupted while writing this phase.
    throw error
  }
  if (!record(row) || row.run !== run || row.phase !== phase || row.sourceSha !== sha || !record(row.screenshots)
      || !Array.isArray(row.checks) || !row.checks.every(key => typeof key === 'string')
      || (row.failure !== undefined && !record(row.failure))) return
  return { passed: row.passed === true, checks: row.checks, screenshots: row.screenshots, readbackSha256: row.readbackSha256,
    failure: row.failure && {
      check: typeof row.failure.check === 'string' ? row.failure.check : undefined,
      stage: typeof row.failure.stage === 'string' ? row.failure.stage : undefined,
    } }
}

function verifiedFile(path: string, expected: unknown) {
  if (typeof expected !== 'string' || !lstatSync(path, { throwIfNoEntry: false })?.isFile()) return
  const data = readFileSync(path)
  if (createHash('sha256').update(data).digest('hex') === expected) return data
}

function badge(ok: boolean, positive: string, negative: string) {
  return ok ? `<b class="good">${positive}</b>` : `<b class="pending">${negative}</b>`
}

function observation(label: string, row: Receipt | undefined, ...checks: string[]): Item {
  const failed = checks.some(key => key === row?.failure?.check || key === row?.failure?.stage)
  const confirmed = !failed && !!row && checks.every(key => row.checks.includes(key))
  const status = failed || confirmed ? badge(confirmed, '확인', '실패') : '<b>미확인</b>'
  const safe = label.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;')
  return { html: `<li><span>${safe}</span> ${status}</li>`, confirmed }
}

const render = (items: Item[]) => items.map(i => i.html).join('')

function installation(evidence: string, n: number, manifest: Manifest, controls: Controls): Item {
  const folder = join(evidence, `run-${n}`)
  if (lstatSync(folder, { throwIfNoEntry: false })?.isSymbolicLink())
    throw new Error('unexpected installation evidence path')
  const run = manifest.runs.find(row => row.run === n)
  if (!run) return { html: `<section id="run-${n}"><h2>설치 ${n}</h2>설치 검사 기록 없음</section>`, confirmed: false }
  const preset = receipt(folder, n, 'preset', manifest.source_sha)
  const restart = receipt(folder, n, 'refusals', manifest.source_sha)

  function readback(name: string, label: string, row: Receipt | undefined): Item {
    const confirmed = verifiedFile(join(folder, name + '-readback.json'), row?.readbackSha256) !== undefined
    return { confirmed, html: `<li><span>${label}</span> ${badge(confirmed, '확인', '미확인')}</li>` }
  }

  function picture(name: string, caption: string): Item {
    const path = join(folder, name + '.png')
    const missing = { html: `<figure><figcaption>${caption}</figcaption>캡처 미확인</figure>`, confirmed: false }
    const image = verifiedFile(path, preset?.screenshots[name])
    if (!image) return missing
    return { confirmed: true, html: `<figure><figcaption>${caption}</figcaption>
<div class="frame" tabindex="0"><img alt="${caption}" src="data:image/png;base64,${image.toString('base64')}"></div></figure>` }
  }

  const desktop = [
    picture('preview', 'IT 스튜디오 미리보기'),
    picture('reopened', '저장 후 다시 연 패치'),
    picture('handbook-approval', '매뉴얼 · 다른 대화만 빼고 같은 대화의 승인 요청 확인'),
    picture('recipe-verdict', '55번 시연 · 진척 없는 반려와 빈 그룹의 서버 판정'),
    picture('recipe-panels', '업무 조합 · 선택한 패널의 응답 자리와 수신 경로'),
    picture('course-branches', '강좌 · 진척 없는 반려에서 두 경로 찾기'),
    picture('course-comparison', '강좌 · 목표 연결 미확인으로 분기 입구에서 보류'),
    picture('course-modules', '강좌 · 계약 검토와 이체 결과 확인에 필요한 공통 기능'),
  ]
  const mobile = Object.entries(menus).map(([key, text]) => picture(`menu-${key}`, text))
  const panels = [
    picture('panel-320', '모듈 ID와 모델 순서'),
    picture('panel-unwired', '최소 응답 수와 연결 부족 안내'),
  ]
  const checks = [
    observation('서버의 카드·템플릿과 메뉴 항목', preset, 'no-refused-templates', 'server-preset-present', 'menu-matches-catalog'),
    observation('미리보기와 서버 배선', preset, 'preview-cables-match-template'),
    observation('서버 프리셋과 저장한 배선', preset, 'saved-cables-match-template', 'saved-patch-disabled', 'saved-real-submission-source', 'saved-no-retired-port'),
    observation('다시 연 배선', preset, 'reopened-drawing-matches-saved', 'reopened-cables-match-saved', 'reopened-patch-disabled'),
    observation('그룹 유휴 조건과 대체 수신자', preset, 'recipe-closed'),
    observation('빈 그룹에 3명을 요청하거나 대체 경로에 수신자가 없으면 받는 곳을 열고 이전 판정 지우기', preset, 'recipe-empty-quorum', 'recipe-repair-fallback', 'recipe-repair-target'),
    observation('승인·반려·진척 없는 반려의 분기와 저장본 유지', preset, 'recipe-approved', 'recipe-rejected', 'recipe-stopped', 'recipe-no-save'),
    observation('저장본을 보기로 다시 열고 시험 뒤에도 보기 유지', preset, 'reopened-stored-view', 'recipe-kept-view'),
    observation('매뉴얼에서 다른 대화의 승인만 해제하고 꺼진 예제 7개 확인', preset, 'handbook-example-save', 'handbook-documents'),
    observation('예시 저장 뒤에도 서버 개정 번호·승인 규칙·배선 유지', preset, 'handbook-no-save'),
    observation('강좌에서 두 갈래를 찾고 예시 초안을 만들어도 저장된 배선 유지', preset, 'course-branches', 'course-draft', 'course-no-save'),
    observation('비교 화면에서 목표 연결을 읽지 못하면 분기 전에 멈추고 원래 답을 복원', preset, 'course-comparison'),
    observation('두 업무가 공유하는 확장 제안을 한 번씩 반영하고 외부 연동은 유지', preset, 'course-modules', 'course-no-save'),
    observation('각 패널의 꺼진 초안을 서버에서 시험하고 심의 요청에서 멈추는지 확인', preset, 'recipe-panels', 'recipe-panel-request', 'recipe-no-save'),
    observation('모델 흐름의 입력란과 선택값 너비', preset, 'panel-1440', 'panel-390', 'panel-320', 'panel-unwired'),
    observation('모듈 ID 입력 후 Tab과 Enter로 모델 호출 추가', preset, 'panel-keyboard'),
    observation('연결 부족 경고 해제와 저장본 유지', preset, 'panel-recovery'),
    readback('preset', '저장 직후 조회한 JSON과 영수증 일치', preset),
    observation('재시작 뒤 배선', restart, 'original-readback', 'restarted-cables-match-saved', 'restarted-patch-disabled'),
    readback('refusal', '재시작 뒤 조회한 JSON과 영수증 일치', restart),
    ...Object.entries(controls).map(([id, { label }]) =>
      observation(label, restart, `${id}-accepted`, `${id}-disabled`)),
    observation('지원하지 않는 출력 거절', restart, 'unsupported-sources-refused'),
  ]
  const narrow = Object.entries(menus).map(([key, label]) =>
    observation(label, preset, `narrow-${key}-menu`, `narrow-${key}-focus`, `narrow-${key}-return`))
  const confirmed = run.passed && run.binary_sha256 === manifest.binary_sha256
    && /^[0-9a-f]{64}$/.test(run.preflight_sha256) && run.preflight_sha256 === manifest.preflight_sha256
    && preset?.passed === true && !preset.failure && restart?.passed === true && !restart.failure
    && run.server_exits.length === 2 && run.server_exits[0]?.phase === 'preset'
    && run.server_exits[1]?.phase === 'refusals' && run.server_exits.every(e => e.stopped && e.code === 0)
    && [...checks, ...narrow, ...desktop, ...mobile, ...panels].every(item => item.confirmed)
  return { confirmed, html: `<section id="run-${n}">
<h2>설치 ${n} ${badge(confirmed, '통과', '미완료')}</h2>
<ul>${render(checks)}</ul>
<h3>패치 저장 전후</h3>
<input type="checkbox" id="zoom-${n}"><label for="zoom-${n}">원본 크기로 보기</label>
<div class="gallery">${render(desktop)}</div>
<details><summary>320px에서 메뉴 열기와 키보드 이동</summary>
<p>메뉴 경계, 키보드로 이동한 항목의 노출, Escape를 누른 뒤 초점 복귀를 확인합니다.</p>
<ul>${render(narrow)}</ul>
<div class="gallery mobile">${render(mobile)}</div></details>
<details><summary>320px에서 모델 흐름 편집과 연결 부족 안내</summary>
<div class="gallery">${render(panels)}</div></details>
<p><a href="#top">맨 위로</a></p></section>` }
}

export function report(evidence: string, manifest: Manifest, controls: Controls) {
  if (!/^[0-9a-f]{40}$/.test(manifest.source_sha)) throw new Error('invalid source identity')
  const sections = [1, 2].map(n => installation(evidence, n, manifest, controls))
  const complete = manifest.passed && manifest.runs.length === 2 && Object.keys(controls).length > 0
    && sections.every(s => s.confirmed)
  const verdict = badge(complete, '두 설치 모두 통과', '확인 미완료')
  return { complete, html: `<!doctype html>
<html lang="ko"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
<title>패치베이 설치 확인 · A12</title><style>${style}</style></head>
<body><main id="top"><header><small>MASC · A12</small>
<h1>패치베이 설치 확인</h1>
<p>${verdict}</p>
<p>격리한 두 환경에서 IT 스튜디오 패치를 비활성으로 저장하고 다시 엽니다.
예약과 웹훅은 실행하지 않습니다. 화면은 검사 당시의 캡처입니다.</p>
<p><small>검사한 커밋</small> <code>${manifest.source_sha}</code></p>
<nav aria-label="설치별 결과"><a href="#run-1">설치 1</a><a href="#run-2">설치 2</a></nav>
</header>${render(sections)}
<p>전체 검사 결과와 중단 단계는 같은 묶음의 <code>acceptance.json</code>에서 확인하세요.</p>
</main></body></html>
` }
}

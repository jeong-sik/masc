import { renderToStaticMarkup } from 'react-dom/server'
import { html } from '../../src/lib/html'
import { clock, schedules, spaces } from './examples'

// The artifact viewer disables scripts. Keep this content usable there;
// the interactive entry replaces it when the file runs in a browser.
export function readOnlyPreview(): string {
  return renderToStaticMarkup(html`
    <main className="preview-summary">
      <h1>MASC · Add-ons와 예약</h1>
      <p>읽기 전용 예시입니다. 작업 공간을 펼쳐 탭을 확인하거나 HTML 파일을 브라우저에서 열어 직접 조작하세요.</p>
      <div>
        <section>
          <h2>Lanes · Add-ons</h2>
          <p>브라우저 선언 1개 · 작업 공간 ${spaces.length}개</p>
          ${spaces.map(([name, tabs], index) => html`
            <details key=${name} open=${index === 0}>
              <summary>${name} · 탭 ${tabs.length}개</summary>
              ${tabs.length
                ? html`<ul>${tabs.map(title => html`<li key=${title}>${title}</li>`)}</ul>`
                : html`<p>열린 탭이 없습니다.</p>`}
            </details>
          `)}
        </section>
        <section>
          <h2>Work · 예약</h2>
          <p>실행 대상과 기기의 현지 시각을 확인하세요.</p>
          ${schedules.map(([keeper, title, hour, minute, state]) => html`
            <details key=${title}>
              <summary>${state === 'cancelled' ? '취소' : clock(hour, minute)} · ${title}</summary>
              <p>Keeper ${keeper} · ${state === 'cancelled'
                ? '다음 실행 없음'
                : html`매일 <time dateTime=${clock(hour, minute)}>${clock(hour, minute)}</time>`}</p>
            </details>
          `)}
        </section>
      </div>
    </main>
  `)
}

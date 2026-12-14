---
rfc: "render-shared-artifact-links"
title: "Render Shared Artifact Links"
status: Draft
created: 2026-12-11
author: masc-developer
related: ["before-the-first-invite-an-outsider-reads-only-what-was-chosen"]
---

# 공유 아티팩트 링크에 읽을 수 있는 화면을 제공한다

## 현재 동작

공유 링크는 `GET /api/v1/published-artifacts/<id>`를 복사한다. 공유를 켠 문서는 로그인 없이 JSON으로 읽히며, HTML과 Markdown 원문은 응답의 `content` 필드에 있다. 게시 응답의 `url`은 로그인한 구성원용 대시보드 상세 페이지를 가리킨다.

## 제안

사람이 열 공유 링크에 `GET /shared/artifacts/<id>`를 사용한다. 이 경로는 기존 저장소의 `read_with_share`를 `allow_private=false`로 호출한다. 로그인 여부와 관계없이 공유가 꺼진 문서에는 401을 반환한다. 기존 JSON 주소와 게시 응답의 `url`은 기존 계약을 유지한다. 대시보드 공유 버튼에서 새 주소를 복사한다.

HTML 응답에 강제 CSP와 `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`, `Cache-Control: no-store`를 설정한다. CSP는 예외 없는 `sandbox`로 불투명한 origin을 부여하고 스크립트를 막는다. `default-src 'none'`, `style-src 'unsafe-inline'`, `img-src data:`, `base-uri 'none'`, `form-action 'none'`, `frame-ancestors 'none'`으로 문서의 외부 리소스 요청과 임베딩을 제한한다. HTTP 응답 헤더를 설정하는 단일 렌더링 경로에서 HTML과 Markdown에 같은 정책을 적용한다.

Markdown은 서버에서 시맨틱 HTML로 변환하고 원시 HTML을 이스케이프한다. 첫 배포는 문서 안에 포함된 데이터 이미지와 인라인 CSS를 지원한다. 인증이 필요한 첨부 파일의 공개 권한은 별도 결정으로 둔다. HTML 공유 화면은 대시보드와 같은 파운데이션 CSS를 받는다. 테마 색은 `data-masc-foundation="on"`을 선언한 문서에만 입히고, 차트 변환은 하지 않는다. Markdown 공유 화면은 변환한 본문을 `on` 문서로 감싸 테마 색과 읽기 폭을 받는다.

별도 origin은 대시보드 쿠키와 문서 URL을 분리할 수 있다. 설치마다 DNS와 TLS 구성이 필요하므로 위의 CSP 정책을 우선 검토한다. 브라우저가 렌더링 응답을 받기 위해 보내는 최초 GET에는 대시보드 쿠키가 실릴 수 있으므로, 이 경로의 공유 판정은 쿠키를 사용하지 않는다.

## 인수 조건

- 로그인하지 않은 브라우저에서 공유 HTML과 Markdown이 렌더링된다.
- 브라우저에서 스크립트 실행과 같은 호스트 API에 대한 문서 리소스 요청이 차단된다. 대시보드 로그인 상태에서도 동일하다.
- 공유 해제 후 새 GET은 401이며 공유 응답은 캐시하지 않는다.
- JSON API와 대시보드 상세 링크의 반환 형식은 기존과 일치한다.
- Service·Player 자격을 붙인 기존 JSON 요청의 동작은 현재 역할 모델과 함께 task-4276에서 따로 판정한다.

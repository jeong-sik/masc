# Patchbay에서 변경된 Google 일정 받기

상태는 제안이다. 작업은 task-6345다.

## 무엇이 빠졌나

기존 Apps Script는 캘린더가 바뀌었다는 사실만 전달한다.
한 번에 여러 일정이 바뀌면 어느 것을 열어 봐야 하는지 알 수 없다.
[n8n의 일정 트리거](https://docs.n8n.io/integrations/builtin/trigger-nodes/n8n-nodes-base.googlecalendartrigger/)는 일정별로 동작한다.
[Google의 안내](https://developers.google.com/apps-script/guides/triggers/events#google_calendar_events)에 따르면 변경 알림에는 일정 ID가 없다.
일정을 알려면 Calendar API에서 변경분을 읽어야 한다.

## 선택

Patchbay의 웹훅 연결 마법사에 별도 예제를 둔다.
기존 메일과 캘린더 예제를 바꾸면 사용자가 고르지 않은 정보가 전송된다.
새 예제는 사용자가 자기 계정의 비공개 프로젝트에 직접 넣어 시작한다.
서버와 대시보드는 Google에 연결하지 않는다.

[일정 목록](https://developers.google.com/workspace/calendar/api/v3/reference/events/list)을
[증분 동기화](https://developers.google.com/workspace/calendar/api/guides/sync)로 읽는다.
기본 캘린더 하나만 읽는다. 기존 메일 예제와 같은 5분 간격을 쓴다.
달라진 것이 없어도 조회 비용이 들고, 일정 변경 직후 바로 도착하지 않을 수 있다.
대신 알림을 놓치거나 전송이 실패해도 다음 실행에서 다시 조회할 수 있다.
일정 하나를 여러 번 편집해도 중간 편집 이력이 모두 오지는 않는다.

- 계정, 캘린더 ID, 일정 ID, 상태, 수정 시각, 시작과 끝, 원래 회차와 Google 일정 링크를 보낸다.
  제목, 장소, 설명, 참석자, 회의 주소와 첨부 파일은 조회하지 않는다.
- 생성과 수정은 `calendar_event_changed` 하나로 보낸다.
  수신자가 확인할 수 있는 취소는 `status = cancelled`로 남긴다.
  삭제된 일정에 ID 하나만 남으면 없는 필드를 채우지 않는다.
  종일 일정의 끝 날짜와 반복 일정 원본의 시각은 Google의 표현을 유지한다.
- 서버가 Bearer 웹훅에 쓰는 ID와 본문 비교를 그대로 쓴다.
  같은 구간에서 동일한 일정 데이터를 다시 보내면 같은 ID와 본문이 나간다.
  중간 서버가 요청마다 다른 `X-Request-ID`를 넣을 수 있다.
  수신기가 먼저 읽는 `Idempotency-Key`에도 같은 ID를 보낸다.
  메일과 설문 예제도 이 함수를 함께 쓴다.
  별도 이벤트 키로 묶으면 그 키가 먼저 적용된다. 기본 키를 쓰도록 안내한다.

## 어느 시점에 위치를 저장하는가

1. 사용자 잠금을 얻는다. 같은 사람이 실행 중이면 진행 위치를 바꾸지 않는다.
2. 계정별 사용자 속성에서 동기화 토큰, 페이지 토큰과 구간 ID를 읽는다.
   구간 ID는 전송 전에 저장한다. 처음에는 동기화 토큰이 없다.
3. 첫 조회는 마지막 페이지까지 읽되 기존 일정을 웹훅으로 보내지 않는다.
   이때와 이후의 조회 조건은 같다. 토큰만 달라진다.
4. 변경분을 읽을 때는 페이지 안의 일정마다 전송한다.
   HTTP 202와 `retained` 또는 `already_retained`를 확인한다.
   `event_id`는 설치, 연결, 전송 ID로 정한 `Webhook_protocol.named_event_id`와 같아야 한다.
   이는 수신 기록을 남겼다는 뜻이다. Keeper의 작업 완료는 따로 확인한다.
5. 하나라도 거절되면 그 페이지의 위치를 유지한다.
   실행 시간 제한에 걸려도 앞에서 받은 일정을 다시 보내느라 뒷부분이 멈추지 않도록
   해당 페이지에서 확인한 수신 ID를 하나씩 저장한다.
   순서가 바뀌어도 같은 내용의 수신만 건너뛴다.
   모두 받았으면 `nextPageToken`을 저장하고 같은 동기화 구간을 계속 읽는다.
   마지막 페이지에서만 `nextSyncToken`과 다음 구간 ID를 기록한다.
6. 진행 중인 동기화 토큰이 HTTP 410으로 거절되면
   `calendar_sync_reset`으로 빠진 변경이 있을 수 있음을 알린다.
   수신이 확인된 뒤 처음처럼 기준을 다시 잡는다. 놓친 변경은 복원할 수 없다.
7. 오류가 나도 잠금을 해제한다. 새 실행은 마지막으로 저장한 위치에서 시작한다.

## 권한과 경계

- [매니페스트](https://developers.google.com/apps-script/concepts/scopes#setting_explicit_scopes)에 일정 읽기, 계정 이메일, 외부 요청, 트리거 관리 권한을 적는다.
  [Calendar v3 서비스](https://developers.google.com/apps-script/guides/services/advanced)를 사용 설정한다.
- 토큰 만료를 HTTP 상태로 구분하려고 Calendar REST API를 사용한다.
  Google 자격 증명은 고정한 Calendar API 주소에만 보낸다.
  MASC 토큰은 사용자가 스크립트 속성에 넣는다. 두 요청 모두 리디렉션을 따르지 않는다.
- 구간과 페이지 토큰은 사용자의 스크립트에만 저장한다.
  응답 본문이나 요청 주소를 오류 문구에 넣지 않는다.
  같은 스크립트에서 수신 주소를 바꾸면 다른 연결에 이전 변경이 갈 수 있다.
  새 대상은 별도 프로젝트에서 시작한다.

## 확인할 동작

마법사에서 받은 파일을 읽어 격리한 가짜 Google과 MASC로 실행한다.
여러 페이지에 걸친 첫 조회, 수정과 종일 일정, 회차 취소, ID만 남은 삭제,
중복 실행, 전송 실패 후 재시도, 토큰 만료와 잘못된 응답을 확인한다.
실제 계정의 권한 동의와 시간 트리거 실행은 별도다.

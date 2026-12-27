# 첨부 오디오와 동영상의 재생 시간 확인

대시보드의 오디오 카드, 동영상 카드와 확대 창은 각 플레이어의 [미디어 이벤트](https://developer.mozilla.org/en-US/docs/Web/API/HTMLMediaElement#events)를 관측한다. 이 값은 대시보드에서 재생할 때만 나온다. Slack과 Discord 앱 안에서 언제 재생됐는지는 각 앱에서 따로 확인해야 한다.

재생 전에 브라우저 개발자 도구 콘솔에서 다음 코드를 실행한다. 재생을 일시 정지한 뒤 관측을 끝낼 때는 `playback.disconnect()`를 호출한다. 콘솔에 출력된 행은 개발자 도구를 닫거나 직접 지우기 전까지 남을 수 있다.

```js
const playback = new PerformanceObserver(list => {
  for (const entry of list.getEntriesByName('masc.attachment.playback')) {
    console.log(entry.duration, entry.detail)
  }
})
playback.observe({ entryTypes: ['measure'] })
```

각 행의 첫 값은 [이벤트 시각](https://developer.mozilla.org/en-US/docs/Web/API/Event/timeStamp) 사이의 밀리초다. `media`는 audio 또는 video다. `source`가 native면 브라우저가 주소에서 직접 읽고, blob이면 대시보드가 먼저 파일을 받아 재생에 쓴다. 두 경우 모두 재생 전 파일 준비 시간은 포함하지 않는다.

| phase | 시작 이벤트 | 종료 이벤트와 의미 |
|---|---|---|
| start | play | 첫 playing까지. 처음에 난 waiting은 여기에 포함한다. |
| resume | play | 한 번 재생됐던 파일이 다시 playing에 이르기까지 |
| rebuffer | 재생 중 첫 waiting | 다음 playing까지. 탐색 중 waiting은 별도로 세지 않는다. |
| seek | seeking | seeked까지. 일시 정지 중에도 탐색할 수 있다. |
| attempt | play | pause, ended, error, abort, emptied 중 처음까지. 시작과 끊김을 포함한다. [파일 끝에서 pause가 먼저 오면](https://html.spec.whatwg.org/multipage/media.html#ended-playback) 플레이어의 ended 값을 보고 완주로 기록한다. |

지연을 요약할 때는 `outcome`이 playing인 세 종류와 seeked인 탐색을 각각 집계한다. 중단된 구간은 중단 이유와 함께 따로 센다. 탐색으로 끊긴 대기는 seeking으로 끝난다. 구간이 겹칠 수 있어 합산하면 안 된다. playing은 브라우저가 재생을 시작했다는 신호다. 첫 프레임을 본 시각이나 소리가 들린 시각은 알 수 없다.

동영상의 attempt가 pause나 ended로 끝나면 `frames`에 [브라우저가 센](https://developer.mozilla.org/en-US/docs/Web/API/HTMLVideoElement/getVideoPlaybackQuality) 구간 내 전체 프레임과 누락 프레임이 담긴다. 누락률은 전체 프레임 합이 양수일 때 같은 구간들의 `dropped` 합을 `total` 합으로 나눠 구한다. 지원하지 않거나 계수기가 초기화돼 차이를 판단할 수 없으면 두 값 모두 생략한다.

[관측자 큐](https://www.w3.org/TR/performance-timeline/#queue-a-performanceentry)에 전달한 뒤 페이지의 해당 측정 기록은 즉시 지운다. 파일명·주소·계정·플레이어 식별자를 넣지 않으며 서버에 보내지 않는다. 창을 닫거나 파일·세션이 바뀌면 진행 중인 구간은 버린다. 관측자가 이미 받은 행은 남는다. 한 파일의 수치를 따로 확인하려면 그 파일만 재생한다.

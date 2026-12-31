### Fixed

- `masc voice-verify`가 키를 쓰는 음성 업체에도 요청을 보내고 업체마다 받은 답을 보여 줍니다. 전에는 요청을 보내기 전에 `this process has not published whether a CLI may start on an account`로 모두 거절했습니다. 작업 공간 없이 현재 폴더의 `.masc/voice_config.json`으로 점검할 때 내부 오류로 멈추던 것도 고쳤습니다.

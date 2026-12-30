### Fixed

- 계정 폴더를 정하지 않은 Claude Code Keeper가 쓰지 않는 클라우드의 키를 서버에서 물려받지 않습니다. `AWS_*`는 `CLAUDE_CODE_USE_BEDROCK`이나 `CLAUDE_CODE_USE_MANTLE`, `GOOGLE_APPLICATION_CREDENTIALS`는 `CLAUDE_CODE_USE_VERTEX`, `AZURE_*`는 `CLAUDE_CODE_USE_FOUNDRY`를 서버에 켰을 때만 넘깁니다. 이미 그렇게 켜 둔 서버는 그대로 동작합니다. 스위치는 MASC 서버의 환경 변수에 있어야 합니다. Claude Code 설정 파일에만 적어 둔 스위치는 MASC가 보지 못합니다.

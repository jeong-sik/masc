### Fixed

- 계정 폴더를 정하지 않은 Claude Code Keeper가 쓰지 않는 클라우드의 키를 서버에서 물려받지 않습니다. `AWS_*`는 `CLAUDE_CODE_USE_BEDROCK`이나 `CLAUDE_CODE_USE_MANTLE`, `GOOGLE_APPLICATION_CREDENTIALS`는 `CLAUDE_CODE_USE_VERTEX`, `AZURE_*`는 `CLAUDE_CODE_USE_FOUNDRY`를 서버에 켰을 때만 넘깁니다. 이미 그렇게 켜 둔 서버는 그대로 동작합니다.

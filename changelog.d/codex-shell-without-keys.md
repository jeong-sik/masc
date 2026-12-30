### Fixed

- Codex의 자체 셸을 쓰는 Keeper(Yolo 승인 모드, `native = "full"`)의 명령이 이름에 `KEY`·`SECRET`·`TOKEN`이 든 환경 변수를 물려받지 않습니다. 전에는 명령이 `env`로 `OPENAI_API_KEY`, `AWS_SECRET_ACCESS_KEY` 같은 값을 읽을 수 있었습니다. 명령에 꼭 필요한 키는 계정 `config.toml`의 `shell_environment_policy.set`에 적습니다. 이름에 세 낱말이 없는 키는 지금처럼 명령에 전달됩니다.

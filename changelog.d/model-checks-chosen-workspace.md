### Changed

- 모델 확인 명령은 `--base-path`로 지정했거나 기본으로 기록한 작업 공간에서만 계정을 부릅니다. `masc models listed`, `masc models check`, `masc models check-default`, `masc runtime-verify`, `masc runtime-token-sample`이 해당합니다. 기록하지 않은 작업 공간 안에서 옵션 없이 실행하면 계정을 부르거나 프로그램을 실행하기 전에 멈추고 고치는 방법을 알려 줍니다. 그때는 `--base-path .`를 붙이면 됩니다. 기록한 작업 공간에서 쓰거나 설치 스크립트로 쓸 때는 그대로입니다.

### Upgrade notes

- 기본으로 기록하지 않은 작업 공간 안에서 옵션 없이 돌리던 스크립트에는 `--base-path .`를 붙입니다. `masc models listed`, `masc models check`, `masc models check-default`, `masc runtime-verify`, `masc runtime-token-sample`, 화면 없이 도는 `masc setup`, `masc voice-verify`, `masc-keeper-capability-probe`, `masc-lane-cli-probe`가 해당합니다. 붙이지 않으면 모델에 묻기 전에 멈추거나, 음성 설정의 `command`와 `api_key_env`를 받지 않습니다.

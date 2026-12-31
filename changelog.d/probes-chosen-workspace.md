### Changed

- `masc-keeper-capability-probe`와 `masc-lane-cli-probe`는 `--base-path`로 지정했거나 기본으로 기록한 작업 공간에서만 모델에 묻습니다. 기록하지 않은 작업 공간 안에서 옵션 없이 실행하면 묻지 않고 멈추며 고치는 방법을 알려 줍니다. 그때는 `--base-path .`를 붙이면 됩니다. `masc-keeper-capability-probe`의 `--surface-only`, `--list-runtimes`, `--list-tools`, `--doctor`는 모델에 묻지 않으므로 그대로입니다.

### Added

- `masc-lane-cli-probe`에 작업 공간을 지정하는 `--base-path`가 생겼습니다.

# 0.89.0에서 0.90.0으로 올리기

0.90.0은 어느 모델이 답하는지를 [계정과 순서](models.md)로만 읽습니다. 읽지 않는 표가
`runtime.toml`에 하나라도 남아 있으면 서버가 Keeper 없이 뜨고, 거절한 까닭을 말합니다.
아래 1번과 2번은 **0.90.0을 설치하기 전에** 마칩니다. 0.89.0도 새 모양을 읽습니다.

0.88.0에서 올린다면 [0.89.0으로 올리는 안내](upgrade-0.88-to-0.89.ko.md)를 먼저 끝냅니다.

## 1. 모델 설정 새로 만들기

0.89.0 안내의
[모델 설정 새로 만들기](upgrade-0.88-to-0.89.ko.md#5-6-모델-설정-새로-만들기)에서 **기본
파일에서 다시 시작하는 길**을 따릅니다. 새 순서만 만들고 옛 표를 남긴 파일은 거절됩니다.
이미 다시 시작했으면 넘어갑니다. 끝나면 `runtime.toml`에 아래가 하나도 없어야 합니다.

- `[models]`, `[model_sets]`, `[<계정>.<모델>]`, `[runtime.lanes]`, `[slack_guests]` 표
- 계정의 `model-set`과 `acp` 계정의 `effort`
- 내부 작업과 Add-on 작업의 `slots`와 `thinking`
- `[runtime]`의 `default`와 `spare`, `[runtime.assignments]`, `[runtime.media]`, Fusion 자리에
  적은 레인이나 런타임 이름

Fusion 자리의 이름은 시작할 때 거절되지 않습니다. 없는 이름이 남아 있으면 그 자리를 부를
때마다 실패합니다.

0.89.0에서 레인에 Keeper를 배정한 채 저장한 [프롬프트 프리셋](PROMPT-PRESETS.md)은 복원이
거절됩니다. 새 파일로 시작한 뒤 새 이름으로 저장합니다.

## 2. 새 빌드로 미리 검사하기

0.89.0 안내의 [준비](upgrade-0.88-to-0.89.ko.md#준비)에서 `TAG`를 `v0.90.0`으로 바꿔 새 검사
도구를 받습니다. 그리고 같은 셸에서 설정 파일을 검사합니다. 이 명령은 파일을 읽기만 하고,
서버가 도는 동안에도 됩니다.

```sh
# [검사-1]
"$NEW" validate-runtime-config --base-path "$BASE"
```

`runtime.toml accepted`가 나올 때까지 고치고 다시 실행합니다. `runtime.toml refused`에는
거절한 표나 키의 이름이 나옵니다.

## 3. 올리고 확인하기

작업 공간을 백업하고 [설치 안내](../INSTALL.ko.md)대로 올립니다. 서버가 Keeper 없이 뜨면
로그와 대시보드에 까닭이 나옵니다. **Settings → 고급 · TOML / 실시간 파라미터**에서 고쳐
저장하면 서버가 바로 Keeper를 시작합니다.

- `masc runtime-resume`은 없습니다. 파일을 편집기로 직접 고쳤으면 모델 화면의 **다시
  읽기**를 누르거나, `masc setup`을 실행하거나, 서버를 다시 시작합니다.
- MCP 도구 `masc_keeper_runtime_assign`에는 순서의 이름을 적습니다.

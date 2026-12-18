---
rfc: "server-carries-its-machine-addon-packages"
title: "DOS·MSX 패키지도 서버가 싣고 다니고, 폴더 이름은 내용으로 정한다"
status: Draft
created: 2026-12-17
updated: 2026-12-17
author: vincent + claude
related: ["server-carries-its-exact-worker-packages", "an-installed-radio-station-follows-the-masc-install"]
---

# DOS·MSX 패키지도 서버가 싣고 다니고, 폴더 이름은 내용으로 정한다

## 0. 요약

- DOS·MSX 기기 Add-on 은 두 조각으로 깔린다.
  - worker 실행 파일은 masc 설치가 함께 바꾼다.
  - 패키지(host manifest, Keeper 스킬 문서)는 사람이 손으로 복사한다.
  - 그래서 두 조각이 다른 커밋에서 온 채 돈다(§1).
- 어긋남은 두 번 일어났다.
  - 12-11: worker 가 새 필수 인자를 요구했다. 설치된 패키지의 manifest 는 그 인자를 넘기지 않았다. Add-on 이 시작하자마자 끝났다.
  - 12-16 ~ 12-17: #60226·#60277 이 DOS 대기 규칙과 스킬 문서를 바꿨다. 새 서버와 worker 는 설치됐지만, Keeper 는 옛 스킬 문서를 읽었다.
- 이 RFC 는 Exact worker 에 세운 규칙([server-carries-its-exact-worker-packages](RFC-server-carries-its-exact-worker-packages.md))을 DOS·MSX 에도 쓴다. **서버가 자기와 같은 커밋의 패키지를 싣고, 선언은 그 패키지를 이름으로 부른다.**
- 결정은 다섯이다.
  - D1. masc 바이너리가 DOS·MSX 의 host manifest 와 스킬 문서를 싣는다. 실은 이름은 `dos-machine-host`·`msx-machine-host` 다.
  - D2. 실은 패키지 폴더 이름에 내용 digest 를 붙인다. Exact 패키지에도 같은 규칙을 쓴다.
  - D3. `package = "dos-machine-host"` 선언이 host_process 패키지로 풀린다.
  - D4. 설치 명령 `exact-addon-setup` 을 `carried-addon-setup` 으로 바꾼다.
  - D5. 실은 host 패키지의 worker 는 MASC 실행 파일 옆에서만 찾는다. host 패키지 폴더는 worker 를 깐 설치만 쓴다.
- 결과: 설치 한 번으로 서버·worker·패키지가 같은 빌드가 된다. revision 을 올리지 않은 PR 도 새 폴더를 만든다.
- 바꾸지 않는 것:
  - worker 상태 폴더와 선언 교체 규칙.
  - DOS·MSX 의 container 판(`lane.toml`, `Dockerfile`). 지금처럼 `manifest_path` 로 부른다.
  - radio·trpg·camera·music-studio 의 설치 스크립트.
  - 릴리스 설치(`install.sh`)가 DOS·MSX worker 를 깔지 않는 것.

## 1. 지금

### 1.1 두 조각을 따로 설치한다

- worker 실행 파일 `masc-dos-addon-worker`·`masc-msx-addon-worker` 는 `install-local-build.sh` 가 masc 와 같은 빌드로 깐다(`scripts/install-local-build.sh` 910~913행).
  - `--machine-workers` 를 줬거나, 전에 깐 worker 가 prefix 에 있을 때만 깐다(199~206행).
  - 릴리스 산출물에는 worker 가 없다(141~143행). `install.sh` 는 worker 를 깔지 않는다.
- 패키지는 운영자가 깐다. `addons/<id>` 를 `<base>/.masc/packages/<id>-<revision>/` 에 복사하고, 선언의 `manifest_path` 를 그 폴더로 바꾼다. 설치 스크립트는 이 일을 하지 않는다.
- Keeper 는 스킬 문서를 패키지 폴더에서 읽는다(manifest 의 `[world.skills] directory = "skills"`).
- 도구 설명(`config/tools/masc_dos_*.toml`)은 빌드 때 서버 바이너리에 실린다.
- 서버는 worker 를 manifest `command` 의 첫 낱말로 PATH 에서 찾는다. 붙일 때 worker 가 어느 빌드인지 보지 않는다.
- 그래서 설치 뒤에는 새 도구 설명·새 worker 와 옛 스킬·옛 manifest 가 함께 돈다.

### 1.2 일어난 일

| 날 | 바뀐 것 | 보인 것 |
|---|---|---|
| 12-11 | #58396·#58434 가 DOS·MSX worker 에 필수 인자 `--max-reply-bytes` 를 더했다 | 설치된 옛 패키지 manifest 의 `command` 에 그 인자가 없었다. worker 가 `Arg.Bad` 로 끝났고, 대시보드에는 MCP initialize `Broken pipe` 로 보였다. 운영자가 손으로 고칠 때까지 이어졌다 |
| 12-16 ~ 12-17 | #60226·#60277 이 DOS 대기 규칙과 스킬 문서를 바꿨다. manifest revision 은 0.2.7 그대로였다 | 새 도구 설명은 「1200000 스텝 아래로는 화면이 멈출 수 없다」고 말했다(#60277). 설치된 스킬 문서는 #60226 전의 대기 방식을 설명했다. 운영자가 손으로 고칠 때까지 Keeper 는 둘을 함께 읽었다 |

- 같은 기간 MSX 패키지도 main 보다 한 판(revision 0.2.4 → 0.2.5, #58480) 뒤였다.
- 두 번 모두 같은 방법으로 고쳤다. main 의 `addons/<id>` 를 새 폴더에 풀고 선언 한 줄을 바꿨다. 서버 재시작 없이 다음 점검에 Add-on 이 다시 붙었다.

### 1.3 Exact 패키지가 이미 쓰는 길

- Exact RFC 가 Exact worker 패키지를 서버에 실었다. `Lane_addon_carried` 가 패키지를 싣고, 선언은 `package = "<이름>"` 으로 부른다.
- 서버는 `<base>/.masc/packages/<이름>-<revision>/` 이 자기가 실은 바이트와 똑같을 때만 붙인다(`lib/lane_addon/lane_addon_carried.mli` 의 `installed_manifest`).
- worker 이미지는 label 로 서버와 같은 판인지 확인한다(`lib/lane_addon/lane_addon_config.ml` 229~232행).
- 설치 명령 `masc exact-addon-setup` 이 그 폴더를 쓴다.
  - 폴더가 이미 있는데 내용이 다르면 다시 쓰지 않고 실패로 알린다(`Folder_differs`).
  - 도는 worker 가 그 폴더를 마운트하고 있을 수 있어서다.
- 이 길은 host_process 패키지를 받지 않는다. `package` 로 부른 패키지가 host_process 면 선언을 거절한다(`lane_addon_config.ml` 233~234행).

### 1.4 revision 으로 이름 지을 때 생기는 일

- 실은 폴더는 revision 으로 이름 짓고, 한 번 쓰면 다시 쓰지 않는다.
- 그래서 revision 을 올리지 않고 파일만 바꾼 PR 이 들어오면, 그 뒤 설치는 `Folder_differs` 로 실패한다. 그 선언은 붙지 않는다.
- #60226·#60277 이 바로 그런 PR 이다. DOS 가 이 길에 있었다면, 그 뒤 설치에서 DOS Add-on 이 붙지 않았다.
- revision 을 올렸는지 보는 검사는 지금 없다.

## 2. 규칙

**설치 한 번이 서버, worker, 패키지를 같은 빌드로 맞춘다. 사람이 판 번호를 올리지 않아도 된다.**

## 3. 설계

### 3.1 싣기 (D1)

- Exact 패키지를 싣는 `lib/embedded_exact_addons/dune` 에 ocaml-crunch 규칙 두 개를 더한다. `addons/dos-machine`·`addons/msx-machine` 에서 `lane.host.toml` 과 `skills/` 아래 `.md` 파일만 싣는다.
- 규칙은 지금처럼 sandbox 안에서 돈다. 의존성으로 적은 파일만 바이너리에 들어간다. 스킬 폴더에 `.md` 가 아닌 파일을 두려면 이 규칙도 함께 고친다.
- README, `Dockerfile`, container 용 `lane.toml` 은 싣지 않는다.
- 실을 크기는 DOS 48,443 바이트, MSX 48,687 바이트다(12-17 main).
- `Lane_addon_carried.id` 에 `Dos_machine_host | Msx_machine_host` 를 더한다.
  - 실은 이름은 `dos-machine-host`·`msx-machine-host` 다.
  - 같은 폴더의 container 판과 이름이 겹치지 않는다. container 판은 지금처럼 `manifest_path` 로 부른다(`docs/examples/lane-addons/dos-machine.toml`).
- manifest 파일 이름은 id 마다 정한다. Exact 는 `lane.toml`, DOS·MSX 는 `lane.host.toml` 이다.
- 실행 방식은 읽은 manifest 의 `execution` 으로 가른다. 지금도 선언 해석(`lane_addon_config.ml` 227~234행)과 setup(`lib/exact_addon_setup.ml` 96~102행)이 그렇게 한다. 실행 방식을 따로 적는 표는 두지 않는다.

### 3.2 폴더 이름은 내용으로 (D2)

- 실은 패키지마다 digest 를 계산한다.
  - 실은 파일을 경로 순으로 놓고, 경로·바이트 길이·바이트를 SHA-256 으로 묶는다.
  - 지금의 `compute_image_digest`(`lane_addon_carried.ml` 275행)와 같은 방식이다.
  - 경로와 바이트만 쓰므로 어느 플랫폼에서 계산해도 같다.
- 폴더 이름은 `<이름>-<revision>-<digest 16진 앞 12자>` 다. 예: `dos-machine-host-0.2.7-3f9c0a1b2c4d`.
- 내용이 같으면 같은 폴더다.
  - 선언 revision 에는 manifest 의 실제 경로가 들어간다(`lane_addon_config.ml` 271~283행).
  - 그래서 패키지가 그대로인 업그레이드에서는 선언 revision 도 그대로다.
- 내용이 바뀌면 revision 을 올리지 않았어도 새 폴더다. `Folder_differs` 는 누가 폴더를 손으로 고쳤을 때만 난다.
- 폴더는 지금처럼 한 번 쓰면 바꾸지 않는다.
  - 옆 폴더에 다 쓴 뒤 이름을 바꿔 넣는다.
  - 두 설치가 같은 폴더를 동시에 써도 하나만 들어간다(`lane_addon_carried.ml` 235~250행).
- Exact 패키지 폴더도 같은 규칙으로 이름 짓는다. 이미지 태그(`masc-lane-<id>:<revision>`)와 이미지 label 확인은 그대로다.
- revision 은 사람이 읽는 판 이름으로 남는다. 뜻이 바뀐 판을 알리는 데는 계속 쓴다.

### 3.3 선언 (D3)

- `package = "dos-machine-host"`·`package = "msx-machine-host"` 선언을 받는다. 서버는 그 이름을 자기가 실은 폴더로 푼다.
- `lane_addon_config.ml` 233~234행의 「does not run in a container」 거절을 지운다.
  - container 패키지에는 지금처럼 이미지 label 요구를 싣는다.
  - host_process 패키지에는 §3.4 의 worker 위치를 싣는다.
- host_process worker 는 지금처럼 선언에 `operator_authority = true` 가 있어야 뜬다.
  - `lib/lane_addon/lane_addon_runtime.ml` 4246~4251행이 이 표시를 운영자 실행 권한으로 바꾼다.
  - 4180~4187행이 host_process 실행을 그 권한에만 허락한다.
  - 선언을 `package` 로 바꿀 때도 이 줄은 남긴다.
- worker 상태 폴더는 (선언 id, 패키지 id)로 정한다(`lane_addon_runtime.ml` 390~401행, `lib/lane_addon/lane_addon_worker_state.ml` 79행).
  - 패키지 폴더 이름이 바뀌어도 세이브·카트·자동 저장은 그대로다.
  - 12-11 과 12-17 에 손으로 바꿨을 때도 DOS 는 자동 저장부터 이어 갔다.

### 3.4 worker 위치 (D5)

- 서버는 실은 host 패키지의 `command` 첫 낱말을 MASC 실행 파일 옆에서만 찾는다. PATH 는 보지 않는다.
  - launcher 를 찾는 방식(`lib/lane_addon/native_addon_program.ml` 8~22행)에서 PATH 를 뺀 것이다.
  - 옆에 없으면 선언이 붙지 않는다. 이유는 「worker 가 MASC 옆에 없다」다.
- setup 은 host 패키지 폴더를 worker 를 깐 설치에서만 쓴다.
  - `install-local-build.sh` 는 machine worker 를 깐 실행(910~913행)에서만 host 패키지도 쓰라고 setup 에 알린다.
  - `install.sh` 는 worker 를 깔지 않으므로 host 패키지를 쓰지 않는다. 그 설치에서 `package = "dos-machine-host"` 선언은 「설치되지 않았다」며 붙지 않는다.
- `manifest_path` 로 부른 host 패키지는 지금처럼 PATH 에서 찾는다.

### 3.5 설치 (D4)

- `masc exact-addon-setup` 을 `masc carried-addon-setup` 으로 바꾼다. 옛 이름은 남기지 않는다.
- 바꿀 곳:
  - 두 설치 스크립트.
  - CLI 등록(`bin/main_eio.ml`, `bin/dune`, `bin/masc_cli_exact_addon_setup.ml`).
  - 시험(`test/test_exact_addon_setup.ml` 과 그 stanza).
  - 오류 문구(`lane_addon_carried.ml`)와 `lane_addon_types.mli` 주석.
  - Add-on README 셋, 안내서 둘, 지금 RFC 넷.
- setup 은 실은 패키지마다 폴더를 쓴다. 이미지는 container 패키지만 빌드한다. host 패키지는 §3.4 대로 요청받을 때만 쓴다.
- `install.sh` 는 지금처럼 `--declared` 로 부른다. 선언이 `package` 로 부르는 것만 쓴다.
- setup 은 선언 파일을 쓰지 않는다. `manifest_path` 를 `package` 로 바꾸는 일은 운영자가 한 번 한다(§6).

## 4. 왜 닫히나

- `install-local-build.sh` 한 실행이 masc, 두 worker, 실은 패키지 폴더를 같은 빌드에서 같은 prefix 에 쓴다.
- `package` 선언은 서버 S(n) 아래에서 S(n) 이 실은 폴더로만 풀린다. 그 폴더의 manifest 와 스킬은 S(n) 과 같은 커밋이다.
- worker 는 S(n) 옆에 있는 것만 쓴다. host 패키지 폴더는 worker 를 그 자리에 깐 설치만 쓴다.
- 그래서 새 서버가 뜬 뒤에는 도구 설명, worker, manifest, 스킬이 같은 빌드다. 12-11 과 12-17 의 짝은 생기지 않는다.
- revision 을 올리지 않은 PR 도 새 폴더를 낸다. §1.4 의 실패가 없어진다.
- 남는 틈은 넷이다.
  - 설치 뒤 서버를 다시 띄우기 전: 도는 서버는 옛 폴더를 쓰고, 옆의 worker 는 이미 새것이다. 그 사이 worker 가 다시 뜨면 새 worker 와 옛 manifest 가 짝을 이룬다. 지금도 있는 틈이다(§9 Q2).
  - `--no-browser-addon`: 이 설치는 옛 worker 를 남기고 경고만 한다(`install-local-build.sh` 914~928행). host 패키지는 쓰지 않는다. 그런데 같은 내용의 폴더가 앞선 설치로 이미 있으면, 새 서버는 그 폴더와 옛 worker 를 붙인다. 패키지 내용은 같고 worker 코드만 옛것이다.
  - 릴리스 설치(`install.sh`)를 같은 prefix 에 덮을 때: 릴리스는 machine worker 를 깔지 않으므로 앞선 `install-local-build.sh` 의 worker 가 새 서버 옆에 남는다. 같은 내용의 폴더가 이미 있으면 새 서버가 그 폴더와 옛 worker 를 붙인다. `--no-browser-addon` 과 같은 꼴이고, 닫는 길은 Q3 이다.
  - 이미지 태그는 여전히 revision 이름이다. revision 을 올리지 않고 `Dockerfile` 을 바꾸면 새 설치가 같은 태그를 새 이미지로 옮긴다. 도는 옛 서버는 label 이 달라 다시 띄울 때까지 그 Exact worker 를 다시 시작하지 못한다. 막히는 쪽으로 실패하고, Exact RFC §3.3 이 공용 파일에 대해 받아들인 것과 같다.

## 5. 대안

| 대안 | 버린 이유 |
|---|---|
| A. 지금처럼 운영자가 손으로 푼다 | 12-11 과 12-17 이 그 결과다 |
| B. 설치가 선언의 `manifest_path` 를 새 폴더로 고쳐 쓴다 | 도는 옛 서버가 다음 점검에 새 선언을 읽는다. 옛 서버와 새 패키지가 짝을 이룬다. 운영자 편집과 설치가 같은 파일을 쓴다(Exact RFC §5 A) |
| C. radio 처럼 Add-on 마다 설치 스크립트를 둔다 | 같은 일을 하는 스크립트가 Add-on 수만큼 생긴다. radio 는 manifest 명령에 이 컴퓨터의 경로와 옵션이 들어 있다. 그래서 radio RFC 는 실은 패키지로 바꾸는 일을 범위 밖에 뒀다(radio RFC §3). DOS·MSX manifest 명령에는 `{state_dir}`·`{max_reply_bytes}` 자리표시자뿐이라 그대로 실을 수 있다 |
| D. revision 이름을 두고, 「파일이 바뀌면 revision 도 바뀌었나」 CI 검사를 더한다 | 사람이 판을 올려야 하고, 잊으면 PR 이 막힌다. 내용 digest 는 올릴 것도 검사할 것도 없다 |
| E. 서버가 시작할 때 실은 폴더가 없으면 스스로 쓴다 | 설치 단계 하나가 줄지만, 서버가 선언을 읽는 길에서 파일을 쓴다. Exact 는 이미지 때문에 설치 단계가 남아 길이 둘이 된다 |
| F. 폴더 하나를 제자리에서 고쳐 쓴다(browser 방식) | 도는 worker 가 옛 manifest 와 새 스킬을 섞어 본다. 옛 서버도 다음 점검에 새 manifest 를 읽는다 |
| G. worker 가 자기 빌드를 알리고, 서버가 붙일 때 맞춰 본다 | 위치가 아니라 빌드를 직접 본다. 하지만 지금 빌드 판(`Build_version`)은 dune 판 이름이라 판 없는 빌드는 모두 `dev` 다. 커밋을 가리는 빌드 신원부터 새로 만들어야 한다. D5 는 위치와 설치 순서로 같은 빌드를 고른다 |

## 6. 비용

- 바이너리가 약 97KB 커진다(DOS 48,443 + MSX 48,687 바이트).
- 내용이 바뀐 판마다 패키지 폴더가 하나씩 쌓인다(한 판 약 48KB).
  - setup 은 옛 폴더를 지우지 않는다. 도는 옛 서버의 container 가 옛 폴더를 마운트하고 있고, 되돌릴 때도 쓴다.
  - 옛 폴더 정리는 범위 밖이다.
- Exact 폴더 이름이 한 번 바뀐다.
  - 이 판으로 처음 서버를 띄우면, `package` 로 부른 Exact 선언은 manifest 경로가 바뀌어 revision 이 모두 바뀐다.
  - 그래서 Exact 선언이 한 번씩 교체된다. 교체 값은 Exact RFC §6 과 같다. 실행 없이 끝나는 원본의 범위를 다시 읽고, 끊긴 호출은 모델에 한 번 더 묻는다.
- host worker 는 서버의 자식 프로세스라, 서버를 다시 띄우면 지금도 새로 뜬다.
  - 실은 패키지가 바뀌는 때도 서버가 새로 뜰 때뿐이라 worker 재시작이 따로 늘지 않는다.
  - DOS·MSX 선언은 원본(`binding.sources`)이 없어 교체 값도 없다.
- 운영자가 선언 두 개를 한 번 바꾼다.
  - `manifest_path = "…/dos-machine-…/lane.host.toml"` 줄을 `package = "dos-machine-host"` 로 바꾼다. MSX 도 같다.
  - `operator_authority = true` 줄은 남긴다.
- 명령 이름을 바꾸면, 새 `install.sh` 로 `--version <옛 판>` 을 설치할 때 setup 단계가 실패한다. 설치는 경고만 하고 끝나고, 그 판의 Exact 패키지는 깔리지 않는다.

## 7. 층

1. 이 RFC.
2. 서버 쪽.
   - `Lane_addon_carried` 에 DOS·MSX, id 마다 manifest 이름, digest 폴더 이름을 더한다.
   - 선언이 host_process 실은 패키지를 받고, worker 를 MASC 옆에서 찾는다.
   - setup 은 실행 방식에 따라 이미지를 빌드하거나 건너뛰고, host 패키지는 요청받을 때만 쓴다.
3. 이름과 설치.
   - 명령 이름을 `carried-addon-setup` 으로, 라이브러리 이름을 `embedded_carried_addons` 로 바꾼다.
   - `install-local-build.sh` 는 worker 를 깐 실행에서만 host 패키지를 요청한다.
   - 문서를 고친다.
4. 운영: 그 판을 설치한 뒤 선언 두 개를 `package` 로 바꾼다.

2와 3은 한 스택으로 올린다.

## 8. 검증

- 시험(층 2):
  - `package = "dos-machine-host"` 선언이 실은 폴더의 `lane.host.toml` 로 풀리고 host_process 패키지가 된다. worker 경로는 MASC 옆이다.
  - 실은 폴더에 다른 바이트가 있으면 선언이 붙지 않는다. 이유는 「설치된 패키지가 이 서버의 것과 다르다」다.
  - worker 가 MASC 옆에 없으면 선언이 붙지 않는다. PATH 에 있어도 같다.
  - 실은 파일이 한 바이트라도 바뀌면 폴더 이름이 바뀐다.
  - setup 이 host 패키지를 요청받지 않으면 그 폴더를 쓰지 않는다.
- 설치(층 3):
  - 임시 base-path 에 `carried-addon-setup` 을 돌리면 요청한 실은 패키지 수만큼 폴더가 생긴다. 두 번째 실행은 아무것도 쓰지 않는다.
  - `--machine-workers` 없이 돈 `install-local-build.sh` 는 host 패키지 폴더를 쓰지 않는다.
- 운영(층 4): 선언을 바꾼 뒤 `masc_lane_inspect` 에서 DOS·MSX 패키지 폴더가 digest 이름이고 `attached` 다. DOS 가 자동 저장부터 이어 간다.

## 9. 열린 질문

- Q1. 명령 이름을 `carried-addon-setup` 으로 바꿔도 되나. §6 의 마지막 비용이 따른다. 이름을 그대로 두면 「exact」 가 Exact 가 아닌 패키지도 부르게 된다.
  - 답(사용자, 12-18): 바꾼다. 옛 이름은 남기지 않는다.
- Q2. §4 의 첫 틈(설치 뒤, 서버 재시작 전의 worker 재시작). 닫으려면 worker 실행 파일도 판마다 따로 둬야 한다. 이 RFC 범위 밖이다.
- Q3. 릴리스 산출물에는 DOS·MSX worker 가 없다(`install-local-build.sh` 141~143행). 그 설치에서 DOS 를 쓰는 길은 이 RFC 범위 밖이다.
- Q4. DOS·MSX 의 container 판(`lane.toml`, `Dockerfile`, `docs/examples/lane-addons/` 의 예시)을 계속 둘지는 이 RFC 가 정하지 않는다.

# v0.96.0에서 v0.97.0으로 업그레이드

위에서부터 차례로, 해당하는 항목만 합니다. v0.95.1이나 그 전 버전에서 바로 올린다면 [v0.96.0 안내서](upgrade-0.95-to-0.96.ko.md)의 준비도 먼저 합니다.

변경 기록과 코드를 보고 정리했습니다. 전체 업그레이드와 되돌리기는 실제로 실행해 보지 않았습니다.

## 먼저 볼 것

새 버전은 켜기만 해도 다음 일이 생깁니다.

- **원격 Keeper의 파일이 지워질 수 있고, 되돌릴 수 없습니다.** 켜고 약 1분 뒤부터 한 시간마다 정리가 돕니다. 운영자의 `remote_ssh` Keeper 작업 폴더에서 이틀 동안 바뀌지 않은 파일과 폴더를 지웁니다. 읽기만 한 파일도 지웁니다.
- **꺼 둔 Keeper가 스스로 돌기 시작할 수 있습니다.** 환경 변수 `MASC_KEEPER_AUTONOMOUS_ENABLED`를 더는 읽지 않습니다. 이 변수를 `false`로 두어 막고 있었다면 설정 파일로 옮겨야 합니다.
- **문서 보기와 내보내기가 멈출 수 있습니다.** 배포판으로 올리면 문서 변환 이미지를 새로 만들 때까지 쓸 수 없습니다.

## 1. 지금 서버가 켜져 있을 때

- **정리를 꺼 둡니다.** `remote_ssh` Keeper가 있으면 `runtime.toml`의 `[workspace_cleanup]`에 `remote = false`를 적습니다. 무엇이 지워질지 본 뒤 4단계에서 다시 켭니다. Apple Container Keeper에서 하루 동안 쓰지 않은 Dune 빌드 결과도 지웁니다. 이것도 막으려면 `builds = false`를 적습니다.
- **자율 실행 스위치를 옮깁니다.** `MASC_KEEPER_AUTONOMOUS_ENABLED=false`를 쓰고 있으면 작업 공간마다 실행합니다.

  ```sh
  masc config set autonomous.enabled=false --base-path <작업 공간>
  ```

- **기다리는 승인을 모두 처리합니다.** Codex나 ACP를 쓰는 Keeper의 승인 가운데 브라우저 도구, `keeper_code_query`, `keeper_workspace_memory_read` 중 하나라도 받은 대화에서는 도구 정의가 바뀌어 기존 승인을 이어 갈 수 없습니다. 4,096바이트가 넘는 저장 결과를 입력(`stdin_result`)으로 쓰는 `Execute`는 다시 승인해야 할 수 있습니다.
- **Keeper 설정에서 `BrowserSession`을 지웁니다.** `tools.allow`나 `tools.deny`에 남아 있으면 그 Keeper의 설정을 읽지 못합니다.
- **Keeper에게 준 지시에서 `waitForTimeout`을 뺍니다.** 브라우저 작업에서는 `waitForQuiet`, `waitForSelector`, `waitForFunction`으로 바꿉니다. 남아 있으면 그 작업은 첫 단계도 실행하지 않고 거절됩니다.
- **없어지는 명령을 쓰는 스크립트를 찾습니다.** `scripts/keeper-council.py`는 [패치로 자문 요청하기](keeper-council.md)로 바꿉니다. `masc-deployment-preflight-helper tool-blob-maintenance`는 지웁니다. 서버가 스스로 정리합니다.
- **파일 저장소와 웹훅 주소를 확인합니다.** MASC가 도는 컴퓨터 자신의 주소나, 같은 네트워크에 있는 다른 기기의 IPv6 주소를 쓰는 object store와 웹훅 수신 서버는 거절됩니다.
- **스크립트에 `--base-path .`를 붙입니다.** 기본으로 기록하지 않은 작업 공간 안에서 옵션 없이 돌리던 `masc models listed`, `masc models check`, `masc models check-default`, `masc runtime-verify`, `masc runtime-token-sample`, `masc voice-verify`, 화면 없이 도는 `masc setup`, `masc-keeper-capability-probe`가 해당합니다. `masc-lane-cli-probe`에는 **올린 뒤에** 붙입니다. v0.96.0은 이 옵션을 모릅니다.

### GraphQL이나 API를 직접 부르는 앱이 있으면

미리 바꿀 수 있는 것과 서버와 함께 바꿔야 하는 것이 다릅니다. 지운 필드가 쿼리에 남아 있으면 쿼리 전체가 거절됩니다.

| 언제 | 무엇 |
| --- | --- |
| 올리기 전 | 승인 대기 요청의 `continuationChannel`과 그 타입, `keeperCosts`의 `totalInputTokens`·`totalOutputTokens`·`p50LatencyMs`, `mcpClients`의 `source`, `Repository.syncInterval`, `Repository.codebase`를 뺍니다. |
| 올리기 전 | `POST /api/v1/infra/sandboxes/probe`의 본문에 `{"scope":"all"}`을 적습니다. v0.96.0은 본문을 읽지 않아 미리 적어도 됩니다. |
| 서버와 함께 | `GET /api/v1/keepers/<이름>/tool-calls`가 없어집니다. 대신 쓸 GraphQL 필드 일부가 v0.96.0에는 없습니다. |
| 서버와 함께 | `repositoryPulls.repositories`와 `PullRequest.repoSlug`가 없어집니다. `repositories`의 각 저장소에서 `pulls`와 `slug`를 읽습니다. |
| 서버와 함께 | `Goal.linkedTaskSummary`는 `GoalLinkedTasksCounted`와 `GoalLinkedTasksUncounted` 가운데 하나로 옵니다. |
| 서버와 함께 | `Repository.defaultBranch`와 `Repository.updatedAt`이 `null`일 수 있습니다. 저장소를 등록하거나 고칠 때 보낸 `default_branch`는 쓰지 않습니다. |

`/tool-calls`의 요청마다 대신 쓸 필드는 릴리스 노트의 Upgrade notes에 있습니다.

## 2. 서버를 멈춘 뒤, 설치하기 전

- **`masc-browser`를 쓰면 옛 브라우저를 끕니다.** 서버를 먼저 멈추고 `masc-browser quit`을 실행합니다. 새 프로그램은 v0.96.0이 켠 브라우저를 끄지 못합니다. 로그인은 남고, 저장한 작업 공간(task space)은 남지 않습니다.
- **`[browser.live.masc]`와 ego lite를 함께 쓰면 미리 로그인합니다.** 새 버전의 Keeper는 MASC 브라우저를 먼저 씁니다. `masc-browser quit && masc-browser login <주소>`로 필요한 사이트에 로그인합니다. 끝나면 그 브라우저를 완전히 끄고, `login` 명령이 끝난 뒤에 설치합니다. Keeper가 ego lite에 열어 둔 탭은 그대로 남으니 직접 닫습니다.
- **TRPG를 쓰면 옛 캠페인을 치웁니다.** 옛 캠페인은 새 버전에서 이어서 할 수 없습니다. 상태 폴더의 `state/trpg-table`을 작업 공간 밖으로 옮깁니다. 장면을 walk가 쓰게 하려면 `runtime.toml`의 `[runtime.addon_exact_lanes.trpg-table.narrate]` 표도 지웁니다. 지운 표는 되돌릴 때 쓰도록 따로 적어 둡니다. 폴더 위치는 [TRPG 안내서](trpg-table.md)에 있습니다.
- **MSX를 쓰면 상태 폴더를 통째로 복사합니다.** 새 버전에서 저장한 체크포인트는 v0.96.0에서 열리지 않습니다. 같은 이름으로 저장하면 옛 것을 덮어씁니다. 폴더를 찾는 방법은 [MSX·DOS 상태 안내서](machine-addon-state.md)에 있습니다.

## 3. 설치하고 켠 뒤

1. 터미널(TUI)도 서버와 같은 버전으로 설치하고 다시 켭니다. 열어 둔 대시보드는 새로고침합니다. 옛 화면은 저장소, Goal, Patchbay의 일부를 읽지 못합니다.
2. 배포판으로 올렸다면 문서 변환 이미지를 새로 만듭니다. `scripts/install-local-build.sh`로 설치하면 이미지까지 만듭니다.

   ```sh
   masc document-renderer-setup
   ```

   `document_renderer_runtime`을 `apple_container`로 바꾼 작업 공간은, 그 폴더 밖에서 실행할 때 `--base-path <작업 공간>`을 붙입니다.

3. Codex와 ACP 대화는 처음 한 번 새로 열립니다. 따로 할 일은 없습니다.
4. v0.96.0에서 내보내 둔 설정 파일에 저장소가 들어 있으면 새 서버에서 다시 내보냅니다. 옛 파일을 가져오면 저장소가 거절됩니다. 서버가 쓰는 `repositories.toml`은 그대로 두면 됩니다.
5. MSX를 쓰면 작업자도 바꿉니다. 컨테이너는 `masc-lane-msx-machine:0.2.14` 이미지가 필요합니다. 호스트에서 돌리면 서버와 같은 커밋에서 `scripts/install-local-build.sh --machine-workers`를 실행합니다. `scripts/install.sh`만으로는 바뀌지 않습니다.
6. TRPG를 쓰면 옛 프리셋으로 만든 패치를 지우고 **TRPG 캠페인** 프리셋을 다시 적용합니다. walk마다 운영 Keeper를 고르고, 설치 선언의 `max_exact_in_flight`를 `5`로 바꿉니다.
7. Keeper에게 준 지시에서 `keeper_code_query`의 `question = "symbols"`를 빼고 `path`만 주게 바꿉니다. v0.96.0에서는 `question`이 꼭 있어야 해서 올린 뒤에 바꿉니다.
8. Patchbay의 `[[outside_text]]` 규칙에 `web`이나 `addon_outside`를 켜 두었다면 승인 요청이 늘어날 수 있습니다. 이제 브라우저로 읽은 페이지도 바깥 글로 셉니다.
9. 브라우저 Profile을 하나로 정하지 않았다면 Keeper마다 `open_space`에 `profile`을 적어 자기 공간을 한 번 엽니다.

Apple Container 문서 변환, 엑셀 편집, 맥 앱, VM 인터넷처럼 새로 생긴 설정은 새 버전이 켜진 뒤에 적습니다. v0.96.0은 모르는 설정이 있으면 `runtime.toml`을 읽지 못합니다.

## 4. 정리를 다시 켜기

[지워질 것을 미리 보는 방법](KEEPER-VM-BUILD-CLEANUP.md#see-what-the-sweep-would-remove)대로 Keeper마다 목록을 봅니다. 남길 파일을 작업 폴더 밖으로 옮긴 뒤 `remote = true`로 바꿉니다. `remote = false`인 동안에는 아무것도 지우지 않고, 목록도 나오지 않습니다.

- **지워집니다:** git 저장소 밖에서 이틀 동안 바뀌지 않은 파일과 폴더. 최근에 바뀐 폴더 안의 오래된 하위 폴더도 지웁니다. 그 바깥 폴더가 git 저장소나 Dune 프로젝트면 남습니다.
- **저장소째 지워집니다:** 이틀 동안 바뀌지 않았고 잃을 작업이 없는 git 저장소. `.env`처럼 `.gitignore`에 걸리는 파일도 함께 지워집니다.
- **남습니다:** stash, 커밋하지 않은 변경, 추적하지 않는 파일, 원격에 없는 커밋이 있는 저장소. 이름이 점으로 시작하는 맨 위 항목과 프로세스가 쓰고 있는 것도 남습니다.

## v0.96.0으로 되돌릴 때

새 버전에서 Claude Code·Codex·ACP를 쓰는 Keeper가 일했다면 v0.96.0은 그냥은 켜지지 않을 수 있습니다. **새 버전이 켜져 있을 때** 아래를 먼저 합니다.

| 설정이나 기능 | 되돌리기 전에 할 일 |
| --- | --- |
| 엑셀 편집 | `runtime.toml`에서 `dashboard.office_editor_url`, `dashboard.office_editor_masc_url`, `dashboard.office_editor_secret_file`, `dashboard.office_editor_socket_folder`를 지웁니다. |
| 문서 변환 | `[sandbox]`에 `document_renderer_runtime`이 있으면 그 줄을 지웁니다. v0.97.0에서 새로 만든 작업 공간에는 처음부터 들어 있습니다. |
| 샌드박스 설정 | `runtime.toml`의 `[sandbox]`에서 `firecracker_worker_memory`, `answer_timeout_sec`, `microvm_connect_timeout_sec`가 있으면 지웁니다. v0.97.0에서 새로 만든 작업 공간에는 세 키가 처음부터 들어 있습니다. |
| 모델 순서 | `runtime.toml`의 모든 `[runtime.orders.<순서>]`에서 `spare`를 지웁니다. 이 순서가 예비 순서로 넘어가는 것까지 막으려면 `[runtime]`의 `spare`도 지웁니다. |
| Keeper 도구 설정 | 각 Keeper 설정의 `[keeper.tools]`에서 `allow`와 `attached_loading`이 있으면 지웁니다. 남아 있으면 v0.96.0이 해당 Keeper 설정을 거절합니다. |
| VM 인터넷 스위치 | 스위치를 끕니다. 줄만 지우면 VM의 인터넷이 열린 채 남습니다. 닫는 명령은 [Firecracker 안내서](FIRECRACKER.md#vm-인터넷-켜고-끄기)에 있습니다. |
| 스킬 목록 `deferred` | `runtime.toml`의 `[skills]`에 `available-list = "deferred"`가 있으면 그 줄을 지웁니다. 남아 있으면 v0.96.0은 켜지지만 **Keeper에게 스킬이 하나도 보이지 않습니다.** |
| 웹훅의 `turn_context` | 웹훅 연결 설정에서 `turn_context`를 지웁니다. 남아 있으면 v0.96.0은 켜지지만 그 Add-on의 웹훅과 도구가 모두 동작하지 않습니다. |
| 공유 기억 질문 | `[runtime.exact_output_lanes.workspace_memory_reader]` 표를 지웁니다. |
| 맥 앱 | Keeper 설정의 `[keeper.tools]`에서 `mac_apps`를 지웁니다. `.masc/config/lane-addons/mac-apps.toml`도 지웁니다. |
| walk의 브라우저 | 해당 패치에서 `browser_look`, `sites`, `runtime`을 뺍니다. `runtime.toml`에서 `patch_walks.browser_max_concurrent`도 지웁니다. v0.97.0에서 새로 만든 작업 공간에는 이 키가 처음부터 들어 있습니다. |
| walk의 답 | 대기열에 있는 답을 Keeper가 모두 받게 합니다. 그 뒤 **그 Keeper가 walk의 답이 아닌 일을 하나 더 끝내게 합니다.** 짧은 대화 한 번이면 됩니다. 마지막으로 끝낸 일이 walk의 답이면 그 내용이 기록에 남아 v0.96.0이 켜지지 않습니다. |
| 측정값이나 Add-on 질문을 잇는 케이블 | 패치에서 `out.measured` 케이블을 뺍니다. TRPG가 아닌 Add-on의 `out.exact:` 케이블도 뺍니다. |
| 저장소 | `repositories.toml`에서 `default_branch`가 없는 줄에 기본 브랜치를 적습니다. |
| TRPG | [앞 판으로 되돌리기](trpg-table.md#앞-판으로-되돌리기)를 따릅니다. |

그다음 서버를 멈추고 v0.96.0을 설치합니다. 새로 켜기 전에 서버가 멈춘 상태에서 저장소를 검사합니다.

```sh
masc-deployment-preflight-helper validate-stores --base-path <작업 공간>
```

`rows=N refused=M`에서 `M`은 읽지 못한 항목 수입니다. 읽지 못한 항목이 있으면 마지막 오류에도 `(official-client session state=1)`처럼 이름과 수가 나옵니다. 부팅을 막을 수 있는 네 저장소는 사전 검사와 기동 로그에 아래 이름으로 표시됩니다.

| 사전 검사 | 기동 로그 |
| --- | --- |
| `official-client session state` | `official_client_session` |
| `keeper event queue` | `event_queue` |
| `memory OS current snapshot` | `memory_current` |
| `keeper meta` | `keeper_meta` |

사전 검사는 `keeper turn records` 같은 사전 검사 전용 저장소와 Lane Add-on 저장소도 확인합니다. 이 저장소에서 읽지 못한 항목이 있으면 사전 검사는 실패하지만, 그 항목 때문에 부팅이 거절되거나 아래 격리 명령으로 파일이 옮겨지지는 않습니다.

서버를 켭니다. 기동이 거절되면 **로그 파일 전체에서 `<이름> keeper=...` 줄**을 찾아 격리 여부를 판단합니다. `masc restart` 화면에는 로그의 마지막 20줄만 나옵니다.

- **부팅을 막은 항목이 모두 `official_client_session`이면** 아래 명령으로 켭니다. Claude Code·Codex·ACP의 세션 연결 파일을 옆으로 옮기고, 해당 Keeper는 새 대화로 이어 갑니다. 지난 대화 기록과 기억은 그대로입니다.

  ```sh
  masc restart --accept-store-quarantine --base-path <작업 공간>
  ```

- **다른 종류의 기록도 부팅을 막고 있으면** 위 명령을 쓰기 전에 원인을 확인합니다. 위 명령은 부팅을 막는 다른 종류의 파일도 옮깁니다. `event_queue`는 Keeper가 아직 받지 않은 일, `memory_current`는 기억, `keeper_meta`는 Keeper 자체의 기록입니다. walk 때문에 `event_queue`에서 막혔다면 새 버전으로 다시 켜서 위 표의 「walk의 답」대로 한 뒤 되돌립니다. 그 밖의 경우에는 파일을 복사해 두고 까닭부터 찾습니다.

되돌린 뒤에는 다음을 읽지 못합니다.

- v0.97.0에서 남긴 턴의 상세와 프롬프트. 그런 턴이 최근 200건에 남아 있는 동안은 그 Keeper의 대화 기록이 대시보드에서 열리지 않고, 추적 파일 정리도 멈춰 디스크 사용량이 늘어납니다.
- v0.97.0에서 저장한 MSX 체크포인트. 올리기 전에 복사해 둔 폴더를 씁니다.
- v0.97.0에서 Keeper가 내보낸 디자인 판의 파일 목록, 공유 기억 질문을 담아 저장한 프리셋, 새 까닭이 적힌 walk 기록, Goal의 기간별 측정 기록.
- walk가 맡았던 Add-on 요청. 실패로 끝납니다.

### Changed

- 모델이 쓰는 MSX와 DOS 도구를 `masc_machine_*` 18개로 합쳤습니다. 어느 기계인지는 `machine` 인자로 고르고, 키와 글자는 `masc_machine_press` 하나로 칩니다. 누가 어느 기계를 쓸 수 있는지는 그대로입니다. Keeper 설정의 `addon:masc_dos_press` 같은 줄도 그대로 통하고, `addon:masc_machine_press`라고 적으면 모든 기계에 걸립니다.
- DOS도 시간을 1/60초(`frames`)로 셉니다. 한 호출의 한도는 300에서 400으로 늘었습니다.

### Upgrade notes

- 서버와 기계 워커를 같은 커밋에서 함께 올려 주세요. 호스트에서 도는 워커는 `scripts/install-local-build.sh --machine-workers`로, 컨테이너는 DOS `0.2.11`과 MSX `0.2.23` 패키지와 이미지로 올립니다. `scripts/install.sh`만 돌리면 워커와 그 안의 스킬이 옛것으로 남습니다. 그러면 DOS와 MSX가 실패로 표시되어 대시보드의 게임 화면이 새로 고쳐지지 않고, DOS `step`에 적은 `frames`가 거절되고, 스킬이 없어진 도구 이름을 안내합니다. 전 버전으로 되돌릴 때도 서버와 워커를 함께 되돌려 주세요.
- Keeper 지시문이나 스킬에 `masc_msx_*`, `masc_dos_*`를 적어 두었다면 `masc_machine_*`와 `machine` 인자로 바꿔 주세요. 모델은 옛 이름을 부를 수 없습니다. 바뀐 이름에는 `masc_msx_load`의 `cart`(이제 `program`)와 DOS의 `steps`·`until_ready`(이제 `frames`)도 있습니다.

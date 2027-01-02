### Changed

- 모델이 쓰는 MSX와 DOS 도구를 `masc_machine_*` 18개로 합쳤습니다. 어느 기계인지는 `machine` 인자로 고르고, 키와 글자는 `masc_machine_press` 하나로 칩니다. 누가 어느 기계를 쓸 수 있는지는 그대로입니다. Keeper 설정의 `addon:masc_dos_press` 같은 줄도 그대로 통하고, `addon:masc_machine_press`라고 적으면 모든 기계에 걸립니다.
- DOS도 시간을 1/60초(`frames`)로 셉니다. 한 호출의 한도는 300에서 400으로 늘었습니다.

### Upgrade notes

- Keeper 지시문이나 스킬에 `masc_msx_*`, `masc_dos_*`를 적어 두었다면 `masc_machine_*`와 `machine` 인자로 바꿔 주세요. 모델은 옛 이름을 부를 수 없습니다. 바뀐 이름에는 `masc_msx_load`의 `cart`(이제 `program`)와 DOS의 `steps`·`until_ready`(이제 `frames`)도 있습니다.

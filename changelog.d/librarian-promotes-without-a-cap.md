### Upgrade notes

- 기억 기록(`<keeper>.memory-log.jsonl`)에 `"kind":"too_many_promotions"`가 적힌 줄이 있으면 새 버전이 그 줄을 읽지 못합니다. 마지막 줄이면 그 Keeper의 기억 저장소가 켜질 때 `Log_unreadable`로 멈추고, 그 앞의 줄이면 `validate-stores`가 거절합니다.
  - 서버를 멈추고 `rg -l --glob '*.memory-log.jsonl' '"kind":"too_many_promotions"' /path/to/workspace/.masc/config/keepers`를 실행하세요. 나오는 파일이 없으면 할 일이 없습니다.
  - 나온 파일은 다른 곳으로 옮기세요. 그 Keeper는 다음에 켤 때 저장된 기억을 그대로 둔 채 새 기록을 시작하고, 턴 기록을 처음부터 다시 읽습니다.

### Fixed

- 기억 사서가 정리 한 번에 다섯 번째부터의 공유 제안을 버리지 않습니다. 「한 번에 4개」 제한과, 넘으면 묶음 전체를 버리던 「한 묶음 32개」 제한을 없앴습니다.

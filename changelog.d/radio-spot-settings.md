### Upgrade notes

- 라디오를 올리기 전에 `spots.json`의 `kind`와 `mood`를 확인하세요. `ad-`, `cm-`, `promo-`, `teaser-`로 시작하는 ID나 밑줄을 쓴 ID도 종류를 지정하지 않습니다. 광고는 `"kind": "ad"`, 예고는 `"kind": "promo"`, 방송국 안내는 `"kind": "bumper"`로 적습니다. 생략하면 경고가 나오고 현재 기본값인 `bumper`를 씁니다. 이 경우 광고용 `cm` 대신 안내용 `default` 또는 `station` 음성이 선택될 수 있습니다.
- `mood`는 `jazz`, `soul`, `folk`, `ambient`, `funk` 중 하나를 쓰세요. 생략하면 광고는 `funk`, 예고는 `jazz`, 안내는 `soul`입니다. 별칭과 기본값은 패키지의 `spot-mix.toml`에 있습니다. `null`, 빈 문자열, `campaign`이나 `bright`처럼 목록에 없는 값은 고쳐야 합니다.
- 잘못된 값이 있으면 시작할 때 파일과 클립 ID, 필드, 허용값을 알리고 중단합니다. 방송 중 편집은 직전 정상 목록을 유지하며 명시적 `reload`도 거부합니다. 음성이나 모델 변경을 구별하도록 캐시 키가 바뀌어 다음 사용 때 클립을 한 번 다시 합성할 수 있습니다.

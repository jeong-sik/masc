### Fixed

- Keepers와 Patchbay에서 Keeper를 만들 때 개별 지시문을 함께 받아요. 지시문이 비었거나 예시 문구가 남아 있으면 저장하기 전에 알려 줘요.

### Upgrade notes

- 설정 API로 `keeper_create`를 호출할 때는 `keeper.instructions`에 맡길 일을 넣어 주세요. 지시문이 없으면 미리 보기와 저장 모두 422로 거절해요. 이미 지시문 없이 만든 Keeper는 설정에서 개별 지시문을 저장해 주세요.

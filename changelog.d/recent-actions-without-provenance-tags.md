### Upgrade notes

- `keeper.world.own_recent_actions.*`나 `keeper.observation.rejected_digest_*` 줄의 틀을 `{{provenance}}`를 넣어 고쳐 저장해 두었다면, 그 수정은 적용되지 않고 기본 문구가 나갑니다. 저장한 글은 남아 있습니다. `{{provenance}}`를 빼고 다시 저장하면 적용됩니다.

### Changed

- Keeper에게 나가는 「최근 행동」에서 줄마다 붙던 출처 표시(`[provenance: …]`)를 뺐습니다. 선택한 Task가 바뀌어도 이미 보낸 줄이 달라지지 않습니다. 「이미 거절됨」 목록은 도구와 입력이 같은 거절을 Task와 턴에 상관없이 한 줄로 세고, 횟수와 마지막 턴을 적습니다.

### Upgrade notes

- TRPG table 0.10.0은 앞 판으로 연 캠페인 기록을 읽지 못합니다. 서버를 멈추고 Add-on 상태 폴더의 `state/trpg-table`을 작업 공간 밖으로 옮긴 뒤 새 서버를 켜세요. 옛 캠페인은 이어서 할 수 없습니다. walk가 장면을 쓰게 하려면 켜기 전에 `runtime.toml`의 `[runtime.addon_exact_lanes.trpg-table.narrate]` 표도 지우세요. 그다음 옛 프리셋으로 만든 패치를 지우고 **TRPG 캠페인** 프리셋을 다시 적용한 뒤, walk마다 운영 Keeper를 고르고, 설치 선언의 `max_exact_in_flight`를 `5`로 바꾸세요. 순서는 [TRPG Add-on 사용법](docs/guides/trpg-table.md)의 「판을 올렸더니 캠페인이 없다」에 있습니다.

### Changed

- TRPG table은 이제 MCP 도구를 내지 않습니다. 장면, 자리마다 할 일, 다음 이야기를 `out.exact:<질문>` 잭으로 묻고, Patchbay 케이블로 이은 walk나 `runtime.toml`에 적은 모델이 답합니다. 모두 답하면 라운드가 저절로 닫히고, 캠페인이 끝나면 다음 이야기를 물어 새 캠페인을 엽니다. 운영자 말고 네 자리까지 앉습니다.

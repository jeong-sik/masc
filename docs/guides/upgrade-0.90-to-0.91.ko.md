# 0.90.0에서 0.91.0으로 올리기

괄호 안 번호는 근거가 되는 변경의 PR 번호입니다.

## 웹 검색 순서

**`runtime.toml`의 `[web_search]`에 `provider`나 `fallbacks`가 있으면 0.91.0을 켜기 전에 고칩니다.**
남아 있으면 서버가 설정 모드로도 켜지지 않아, 화면에서 고칠 수 없습니다 (#62604). 로그에는 키 이름과
`unknown Keeper runtime setting`이 남습니다. 기본 파일에는 이 키들이 없으니, 직접 적은 적이 없으면
할 일이 없습니다.

아래 명령이 고칠 줄을 찾습니다. `BASE`에는 작업 공간의 경로를 적습니다. 아무것도 나오지 않으면
이 절은 끝입니다.

```sh
BASE=/path/to/workspace
awk '/^[[:space:]]*\[/ { search = /^[[:space:]]*\[web_search\]/ }
  search && /^[[:space:]]*(provider|fallbacks|provider_order)[[:space:]]*=/ { print FNR ": " $0 }' \
  "$BASE/.masc/config/runtime.toml"
```

쓸 검색 서비스는 `provider_order` 하나에 차례대로 적습니다.

- `provider_order`가 이미 있으면 `provider`와 `fallbacks` 줄만 지웁니다. 0.90.0도 `provider_order`만
  썼습니다.
- 없으면 `provider`, `fallbacks`에 적은 순서대로 `provider_order = "tavily,exa"`처럼 적고 두 줄을
  지웁니다. 0.90.0은 적은 서비스가 모두 실패하면 키가 있는 다른 서비스도 썼습니다. 0.91.0은 적은
  서비스만 쓰므로, 계속 쓸 서비스는 뒤에 이어 적습니다.
- `auto`는 서비스 이름이 아니므로 옮겨 적지 않습니다. `provider = "auto"`만 있었으면 그 줄만 지웁니다.
- `provider_order`에 모르는 이름이 있어도 서버가 켜지지 않습니다. 0.90.0은 그 이름을 건너뛰었습니다.
  쓸 수 있는 이름은 `searxng`, `brave`, `brave_llm_context`, `tavily`, `exa`, `ollama`, `zai`입니다.

`masc web-search-setup`의 `--provider`와 `--fallbacks`도 없어졌습니다. `--provider-order`를 씁니다.

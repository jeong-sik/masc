### Added

- 문서 변환을 Docker 없이 Apple Container에서 할 수 있습니다. `[sandbox] document_renderer_runtime`을
  `apple_container`로 바꾸고 `masc document-renderer-setup`을 한 번 실행합니다. 기본값은 `docker`입니다.
  이전 버전의 masc는 이 키가 든 `runtime.toml`을 거절하므로, 새 버전을 켠 뒤에 바꿉니다.
  이미지를 만드는 VM은 `[sandbox] microvm_dns`에 적은 DNS로 인터넷 주소를 찾습니다.
  만드는 동안 진행 상황이 터미널에 나옵니다.

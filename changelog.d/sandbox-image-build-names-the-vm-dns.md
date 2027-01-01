### Fixed

- `masc sandbox-image --runtime apple_container`와 `masc setup`이 Apple Container로 이미지를 만들 때
  `[sandbox] microvm_dns`의 DNS를 넘깁니다. 비어 있으면 이 Mac의 첫 번째 DNS를 씁니다. 전에는 DNS를 넘기지
  않아서, 어떤 Mac에서는 패키지를 받지 못해 이미지를 만들 수 없었습니다.

### Changed

- `masc sandbox-image`가 `--base-path`를 받습니다. Apple Container로 만들 때만 그 작업 공간의 설정을 읽습니다.
  VM이 쓸 수 있는 DNS가 없으면 만들지 않고, 어느 설정을 채울지 알려 줍니다.

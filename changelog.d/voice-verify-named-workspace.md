### Changed

- `masc voice-verify`가 작업 공간이 아닌 폴더의 음성 설정에서는 `command`와 `api_key_env`를 받지 않습니다. `--base-path`로 지정했거나 기본으로 기록한 작업 공간의 설정만 받습니다. 그 밖의 폴더에서는 해당 업체를 거절하고, 어느 항목 때문인지와 고치는 방법을 알려 줍니다. `ELEVENLABS_API_KEY`를 쓰는 `elevenlabs_direct`도 같습니다. 작업 공간 안에서 옵션 없이 실행하던 경우에는 `--base-path .`를 붙이면 됩니다.

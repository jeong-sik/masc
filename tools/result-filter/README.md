# masc-result-filter

`keeper_artifact_read`의 `filter`가 도는 실행 파일이다. 저장된 결과 하나를 통째로 읽고 `jq` 식을 돌려 답만 낸다.

- `module/`은 필터다. `jaq`를 WebAssembly로 컴파일한다. import가 없어서 파일, 네트워크, 시계, 환경 변수를 쓸 수 없다. `now`와 `env` 같은 필터는 없다.
- `module/src/defs.jq`에는 `jaq`에 없는 `jq` 필터를 적는다. `@tsv`, `@csv`, `IN`, `INDEX`가 있다.
- `src/main.rs`는 모듈을 돌린다. 메모리, 실행량, 답 크기 한도를 인자로 받는다. 입력과 출력 형식은 그 파일 맨 위에 있다.
- `build.rs`가 모듈을 빌드하고 미리 컴파일해 실행 파일에 넣는다.

```sh
cargo test --release --locked
```

masc는 이 파일을 자기 실행 파일 옆에서만 찾는다. 한도는 `runtime.toml`의 `[result_filter]`에 있다.
`--licenses`는 들어 있는 패키지의 라이선스를 출력한다.

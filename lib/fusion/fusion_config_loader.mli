(** Fusion — runtime.toml [fusion] 섹션을 핸들러 시점에 로드한다.

    호출 시점에 파일 바이트를 다시 읽어 수정이 즉시 반영되게 하되,
    직전과 같은 바이트라면 Otoml 재파싱을 생략한다([Runtime_toml.parse_file]과
    같은 내용 키 캐시).

    경로 해석은 [Config_dir_resolver]의 SSOT API([inputs_from_env]/[resolve_with]/
    [runtime_toml_filename])를 재사용한다 — 경로 리터럴을 복제하지 않는다
    ([Keeper_runtime_config]의 내부 패턴과 동일). *)

(** [runtime_toml_path ~base_path] returns the runtime.toml path resolved with
    the same Config_dir_resolver recipe used by [load]. *)
val runtime_toml_path : base_path:string -> string

(** [load ~base_path]: workspace base path 기준으로 runtime.toml의 [fusion]을 로드.

    - runtime.toml 부재 → [Ok Fusion_config.disabled] (opt-in OFF 기본).
    - [fusion] 섹션 부재 → [Ok Fusion_config.disabled].
    - 파싱/검증 실패 → [Error msg] (silent default로 압축하지 않음). *)
val load : base_path:string -> (Fusion_policy.t, string) result

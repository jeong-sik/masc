(* Fusion — runtime.toml [fusion] 로딩 (구현).
   계약: fusion_config_loader.mli *)

(* base_path 기준 runtime.toml 절대경로. Config_dir_resolver SSOT 재사용
   (MASC_CONFIG_DIR override + <base_path>/.masc/config/ fallback 모두 honored). *)
let runtime_toml_path ~base_path : string =
  Config_dir_resolver.runtime_toml_path_for_base_path ~base_path

(* The reading of the runtime.toml bytes last parsed. Patchbay snapshots and
   Fusion runs call [load] on the caller's domain, where parsing a large
   runtime.toml via [Otoml.Parser] costs tens to hundreds of milliseconds and
   tens of megabytes of allocation. Callers still read the file bytes on each
   call so edits take effect immediately; unchanged bytes reuse the parsed
   policy without re-running Otoml. *)
type source_reading =
  | Parsed of (Fusion_policy.t, string) result
  | Duplicate_key of string

type kept_reading =
  { content : string
  ; reading : source_reading
  }

let last_reading : kept_reading option Atomic.t = Atomic.make None

let read_source content : source_reading =
  match Otoml.Parser.from_string content with
  | exception Otoml.Parse_error (_, msg) ->
    Parsed (Error (Printf.sprintf "runtime.toml parse error: %s" msg))
  | exception Otoml.Duplicate_key msg -> Duplicate_key msg
  | toml ->
    Parsed
      (match Fusion_config.of_toml toml with
       | Ok policy -> Ok policy
       | Error errs ->
         Error
           (Printf.sprintf
              "fusion config invalid: %s"
              (String.concat "; " (List.map Fusion_config.config_error_message errs))))
;;

let source_reading content : source_reading =
  match Atomic.get last_reading with
  | Some last when String.equal last.content content -> last.reading
  | Some _ | None ->
    let reading = read_source content in
    Atomic.set last_reading (Some { content; reading });
    reading
;;

let load ~base_path : (Fusion_policy.t, string) result =
  let path = runtime_toml_path ~base_path in
  if not (Sys.file_exists path) then Ok Fusion_config.disabled
  else
    match In_channel.with_open_bin path In_channel.input_all with
    | exception Sys_error msg -> Error (Printf.sprintf "runtime.toml read error: %s" msg)
    | content ->
      (match source_reading content with
       | Parsed result -> result
       | Duplicate_key msg -> raise (Otoml.Duplicate_key msg))

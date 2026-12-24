(* Fusion — runtime.toml [fusion] 로딩 (구현).
   계약: fusion_config_loader.mli *)

(* base_path 기준 runtime.toml 절대경로. Config_dir_resolver SSOT 재사용. *)
let runtime_toml_path ~base_path : string =
  Config_dir_resolver.runtime_toml_path_for_base_path ~base_path

(* The reading of the runtime.toml bytes last parsed. Patchbay snapshots and
   Fusion runs call [load] on the caller's domain, where parsing a large
   runtime.toml via [Otoml.Parser] costs tens to hundreds of milliseconds and
   tens of megabytes of allocation. Callers still read the file bytes on each
   call so edits take effect immediately; unchanged bytes reuse the parsed
   policy without re-running Otoml. *)
type kept_reading =
  { content : string
  ; reading : (Fusion_policy.t, string) result
  }

let last_reading : kept_reading option Atomic.t = Atomic.make None

let read_source content : (Fusion_policy.t, string) result =
  match Otoml.Parser.from_string_result content with
  | Error msg -> Error (Printf.sprintf "runtime.toml parse error: %s" msg)
  | Ok toml ->
    (match Fusion_config.of_toml toml with
     | Ok policy -> Ok policy
     | Error errs ->
       Error
         (Printf.sprintf
            "fusion config invalid: %s"
            (String.concat "; " (List.map Fusion_config.config_error_message errs))))
;;

let source_reading content : (Fusion_policy.t, string) result =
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
    | content -> source_reading content

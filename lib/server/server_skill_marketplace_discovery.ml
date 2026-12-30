module Config = Skill_marketplace_config
open Result.Syntax

type candidate =
  { provider : Config.provider
  ; label : string
  ; path : string
  }

type t = { candidates : candidate list; warnings : string list }

let load ~home file decode =
  match Fs_compat.load_owned_regular_file_prefix ~ownership_root:home
          ~max_bytes:Skill_source_config.skill_file_max_bytes (Filename.concat home file) with
  | Ok None -> Ok []
  | Ok (Some data) when not data.truncated -> decode data.content
  | Ok (Some _) | Error _ -> Error ()
;;

(* Parse only the registration map. Provider configuration can contain keys,
   commands and credentials. Neither parse errors nor the source are sent. *)
let codex home =
  load ~home "config.toml" @@ fun text ->
  let+ doc = Keeper_toml_loader.parse_toml text |> Result.map_error ignore in
  List.filter_map (fun (key, _) ->
    match Toml_line_editor.key_path_of_string key with
    | Some [ "marketplaces"; label; "source_type" ] ->
      let source = Toml_line_editor.render_path [ "marketplaces"; label; "source" ] in
      let field = Keeper_toml_loader.toml_string_opt doc in
      Some (match field key, field source with
        | Some "local", Some path -> Some (label, path)
        | Some "git", Some _ when Safe_identifier.is_portable_name label ->
          Some (label, Filename.concat (Filename.concat home ".tmp/marketplaces") label)
        | _ -> None)
    | _ -> None) doc
;;

let claude home =
  load ~home "plugins/known_marketplaces.json" @@ fun text ->
  try
    match Yojson.Safe.from_string text with
    | `Assoc fields ->
      Ok (List.map (fun (label, entry) ->
        Json_decode_fields.required_string_field entry "installLocation"
        |> Result.to_option |> Option.map (fun path -> label, path)) fields)
    | _ -> Error ()
  with Yojson.Json_error _ -> Error ()
;;

let discover ~base_path ~user_home ~codex_home ~claude_home =
  let candidates = ref [] and warnings = ref [] in
  let warn message = if not (List.mem message !warnings) then warnings := message :: !warnings in
  let add provider label path =
    match Config.root path with
    | Error detail -> warn detail
    | Ok path ->
      if not (List.exists (fun item -> item.provider = provider && item.path = path) !candidates)
      then candidates := { provider; label; path } :: !candidates
  in
  let registered provider entries =
    let invalid () = warn (Config.provider_name provider ^ "의 등록 목록을 일부 읽지 못했습니다.") in
    match entries with
    | Error () -> invalid ()
    | Ok rows ->
      List.iter (function None -> invalid () | Some (label, path) -> add provider label path) rows
  in
  let exists path kind =
    try Fs_compat.exact_path_kind ~follow:false path = Fs_compat.Exact_kind kind with
    | Unix.Unix_error _ | Sys_error _ -> false
  in
  let index provider label root file =
    if exists (Filename.concat root file) Unix.S_REG then add provider label root
  in
  let codex_index label root = index Codex label root ".agents/plugins/marketplace.json" in
  let agy label root =
    if exists root Unix.S_DIR then add Antigravity label root
  in
  Option.iter (fun home ->
    registered Codex (codex home);
    codex_index "openai-curated" (Filename.concat home ".tmp/plugins")) codex_home;
  Option.iter (fun home -> registered Claude (claude home)) claude_home;
  Option.iter (fun home ->
    codex_index "사용자 목록" home;
    agy "사용자 플러그인" (Filename.concat home ".gemini/config/plugins")) user_home;
  codex_index "작업 공간" base_path;
  index Claude "작업 공간" base_path ".claude-plugin/marketplace.json";
  agy "작업 공간 플러그인" (Filename.concat base_path ".agents/plugins");
  { candidates = List.rev !candidates; warnings = List.rev !warnings }
;;

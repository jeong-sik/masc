module Config = Skill_marketplace_config
module Discovery = Server_skill_marketplace_discovery
module Market = Skill_marketplace
module Fields = Json_decode_fields
module Edit = Toml_line_editor
module Revision = Runtime_config_projection
module Snapshot = Skill_catalog_snapshot
open Result.Syntax

let strings items = `List (List.map (fun item -> `String item) items)
let revision value = `String (Revision.config_source_revision_to_string value)

let registrations text =
  Skill_source_config.parse_text text
  |> Result.map (fun (config : Skill_source_config.t) -> config.marketplaces)
  |> Result.map_error (fun errors ->
    String.concat "\n" (List.map Skill_source_config.diagnostic_to_string errors))
;;

let observation ~base_path =
  let runtime_config_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  Runtime_config_file.load_config_observation ~runtime_config_path ()
;;

let inventory ~base_path =
  let* current = observation ~base_path in
  let* registered = registrations current.source_text in
  let discover () =
    let home client =
      Runtime_official_account.resolve_home ~client ~declaration:None |> Result.to_option
    in
    Discovery.discover ~base_path ~user_home:Config_dir_resolver.initial_env_home
      ~codex_home:(home Codex) ~claude_home:(home Claude_code)
  in
  let found =
    match Fs_compat.execution_context () with
    | Non_eio -> discover ()
    | Eio_fiber -> Systhread_host.run ~label:"discover local Skill marketplaces" discover
  in
  let unregistered (item : Discovery.candidate) =
    if List.exists (fun (m : Config.t) -> m.provider = item.provider && m.path = item.path) registered
    then None
    else Some (`Assoc [ "provider", `String (Config.provider_name item.provider)
                     ; "label", `String item.label; "path", `String item.path ])
  in
  Ok (`Assoc
    [ "revision", revision current.source_revision
    ; "registered", `List (List.map Config.to_yojson registered)
    ; "discovered", `List (List.filter_map unregistered found.candidates)
    ; "warnings", strings found.warnings
    ])
;;

let request body =
  let+ fields = Server_json_object_body.fields body in
  `Assoc fields
;;

let exact json required =
  Fields.object_fields ~context:"marketplace" ~required json |> Result.map ignore
;;

let location json =
  let* kind = Fields.required_string_field json "provider" in
  let* provider = Config.provider_of_string kind in
  let* path = Fields.required_string_field json "path" in
  let+ root = Config.root path in
  provider, root
;;

let plugin_json (plugin : Market.plugin) =
  let state, packages, reason =
    match plugin.availability with
    | Available dirs ->
      "available", List.concat_map (fun (dir : Market.directory) -> dir.packages) dirs, `Null
    | Blocked blocked ->
      let state = match blocked with
        | Remote -> "remote"
        | Disabled -> "disabled"
        | No_skills -> "no_skills"
        | Unavailable _ -> "unavailable"
      in
      state, [], `String (Market.unavailable_reason blocked)
  in
  `Assoc
    [ "name", `String plugin.name
    ; "display_name", Json_encode.string_opt plugin.display_name
    ; "description", Json_encode.string_opt plugin.description
    ; "state", `String state
    ; "packages", strings packages
    ; "reason", reason
    ]
;;

let inspect body =
  let* json = request body in
  let* () = exact json [ "provider"; "path" ] in
  let* provider, path = location json in
  let+ catalog = Market.inspect ~provider ~path in
  let diagnostic (d : Market.diagnostic) =
    `Assoc [ "entry", `String d.entry; "reason", `String d.reason ]
  in
  `Assoc [ "title", `String catalog.title
         ; "plugins", `List (List.map plugin_json catalog.plugins)
         ; "warnings", `List (List.map diagnostic catalog.warnings) ]
;;

type error = Conflict | Invalid of string
type operation = Register of Config.t | Select of string list | Remove
type change =
  { expected : Revision.config_source_revision
  ; id : string
  ; operation : operation
  }

let id change = change.id

let decode body =
  let* json = request body in
  let* action = Fields.required_string_field json "action" in
  let* id = Fields.required_string_field json "id" in
  let* text = Fields.required_string_field json "expected_revision" in
  let* expected = Revision.config_source_revision_of_hex text
    |> Result.map_error Agent_core_sha256.hex_error_to_string in
  let check keys = exact json ("action" :: "id" :: "expected_revision" :: keys) in
  let+ operation =
    match action with
    | "register" ->
      let* () = check [ "provider"; "path"; "plugins" ] in
      let* provider, path = location json in
      let* plugins = Fields.require_string_list json "plugins" in
      let+ config = Config.make ~id ~provider ~path ~plugins in
      Register config
    | "select" ->
      let* () = check [ "plugins" ] in
      let+ plugins = Fields.require_string_list json "plugins" in
      Select plugins
    | "remove" ->
      let+ () = check [] in
      Remove
    | _ -> Error "알 수 없는 마켓플레이스 작업입니다."
  in
  { expected; id; operation }
;;

let plan text change =
  let* before = registrations text in
  let same (item : Config.t) = String.equal item.id change.id in
  let existing = List.find_opt same before in
  let* next =
    match change.operation, existing with
    | Register _, Some _ -> Error "이미 사용 중인 ID입니다. 다른 ID를 입력하세요."
    | Register config, None ->
      if config.plugins = [] then (
        let* catalog = Market.inspect ~provider:config.provider ~path:config.path in
        match config.provider, catalog.plugins with
        | Config.Antigravity, [] ->
          Error "Antigravity 플러그인의 plugin.json 파일을 찾지 못했습니다."
        | (Config.Codex | Claude), _ | Antigravity, _ :: _ -> Ok (Some config))
      else Ok (Some config)
    | Select plugins, Some old ->
      let+ config = Config.make ~id:old.id ~provider:old.provider ~path:old.path ~plugins in
      Some config
    | Remove, Some _ -> Ok None
    | (Select _ | Remove), None -> Error "등록된 출처를 찾지 못했습니다."
  in
  let* text, expected, choices =
    match next with
    | None ->
      let+ text = Edit.remove_table_array_entry text ~path:Config.key ~id_key:"id" ~id:change.id
        |> Result.map_error Edit.refusal_message in
      text, List.filter (fun item -> not (same item)) before, []
    | Some item ->
      let* choices = Market.selected item in
      let added (choice : Market.selection) =
        not (Option.fold ~none:false ~some:(fun (old : Config.t) -> List.mem choice.plugin old.plugins) existing)
      in
      let* () = match List.find_map (fun (c : Market.selection) ->
        match c.packages with
        | Error detail when added c -> Some (c.plugin ^ " · " ^ detail)
        | Ok _ | Error _ -> None) choices with
        | Some detail -> Error detail
        | None -> Ok ()
      in
      let fields =
        [ "provider", Some (Edit.String (Config.provider_name item.provider))
        ; "path", Some (Edit.String item.path)
        ; "plugins", Some (Edit.String_list item.plugins)
        ]
      in
      let+ text = Edit.upsert_table_array_entry text ~path:Config.key ~id_key:"id" ~id:change.id ~fields
        |> Result.map_error Edit.entry_error_message in
      let expected = match existing with
        | None -> before @ [ item ]
        | Some _ -> List.map (fun old -> if same old then item else old) before
      in
      text, expected, choices
  in
  let* after = registrations text in
  if after = expected then Ok (text, choices)
  else Error "선택한 출처만 변경할 수 없어 저장하지 않았습니다."
;;

let commit ~base_path change =
  let invalid message = Invalid message in
  let* current = observation ~base_path |> Result.map_error invalid in
  if not (Revision.equal_config_source_revision current.source_revision change.expected)
  then Error Conflict
  else
    let* text, choices = plan current.source_text change |> Result.map_error invalid in
    let+ receipt = Runtime_config_commit.save_config_text_if_current
      ~runtime_config_path:current.path ~expected_source_path:current.path
      ~expected_source_revision:change.expected text
      |> Result.map_error (function
        | Revision.Config_source_conflict _ -> Conflict
        | Config_edit_failed message -> Invalid message)
    in
    receipt, choices
;;

let saved (receipt : Revision.config_commit_receipt) choices application =
  let includes id = List.exists (fun (c : Market.selection) -> c.source.id = id) choices in
  let count test items = List.length (List.filter test items) in
  let warnings =
    (match receipt.durability with
     | Durable -> []
     | Durability_unconfirmed _ -> [ "파일 교체 후 디스크 기록을 확인하지 못했습니다." ])
    @ (if receipt.lock_warnings = [] then [] else [ "설정 잠금 해제를 확인하지 못했습니다." ])
  in
  let published, warnings =
    match application with
    | Error _ -> `Null, "설정은 저장됐지만 작업 공간에 적용하지 못했습니다." :: warnings
    | Ok (Server_skill_snapshot_runtime.Superseded _) ->
      `Null, "저장 직후 설정이 다시 변경됐습니다. 목록을 다시 확인하세요." :: warnings
    | Ok (Applied { publication; _ }) ->
      let snapshot = Skill_catalog_snapshot_service.published_snapshot publication in
      match Snapshot.config_state snapshot with
      | Config_rejected _ | Config_unreadable _ ->
        `Null, "설정은 저장됐지만 Skill 목록을 구성하지 못했습니다." :: warnings
      | Configured _ ->
        (* A decoded document can still be unavailable to the Keeper, for
           example when it has frontmatter but no instruction body. *)
        let refused = count (fun (r : Snapshot.rejection) -> includes r.source_id)
            (Snapshot.rejections snapshot) in
        let active, shadowed, rejected =
          List.fold_left (fun ((active, shadowed, rejected) as totals)
              (entry : Keeper_skill_catalog.projected_entry) ->
            if not (includes entry.snapshot_entry.identity.source_id) then totals
            else match entry.effective, entry.projection with
              | false, _ -> active, shadowed + 1, rejected
              | true, Projected _ -> active + 1, shadowed, rejected
              | true, Entry_unavailable _ -> active, shadowed, rejected + 1)
            (0, 0, refused) (Keeper_skill_catalog.project_snapshot snapshot)
        in
        let problems = count (fun (s : Snapshot.source_scan) ->
          includes s.source.source.id && match s.observation with
          | Source_ready _ -> false
          | Source_not_directory _ | Source_missing _ | Source_unavailable _ | Source_unresolved _ ->
            true) (Snapshot.sources snapshot) in
        `Assoc [ "active", `Int active; "shadowed", `Int shadowed
               ; "rejected", `Int rejected; "unavailable", `Int problems ], warnings
  in
  `Assoc [ "revision", revision receipt.observation.source_revision
         ; "published", published; "warnings", strings warnings ]
;;

open Tool_args
open Keeper_meta_contract
open Keeper_meta_store
open Keeper_types_profile

let existing_path_json ?(candidates = []) path_opt =
  let exists =
    match path_opt with
    | Some path -> Fs_compat.file_exists path
    | None -> false
  in
  `Assoc
    [
      ("path", Json_encode.string_opt path_opt);
      ("exists", `Bool exists);
      ("candidates", `List (List.map (fun path -> `String path) candidates));
    ]

type selection = Named of string list | Discover of { after : string option; limit : int }

let ( let* ) = Result.bind

let selection (args : Yojson.Safe.t) =
  let module D = Tool_defaults.Masc_keeper_audit in
  let surface = "masc_keeper_audit" in
  match args with
  | `Assoc fields ->
    let* () =
      Json_util.reject_unknown_fields ~surface
        ~allowed:[ "name"; "names"; "limit"; "after"; "include_ok" ] fields
    in
    let* names =
      if List.mem_assoc "names" fields
      then Json_util.require_field_string_list ~surface "names" fields
      else Ok []
    in
    let* names =
      if List.mem_assoc "name" fields then
        let* name = Json_util.require_field_string ~surface "name" fields in
        Ok (name :: names)
      else Ok names
    in
    let* include_ok =
      match List.assoc_opt D.include_ok.key fields with
      | None -> Ok D.include_ok.default
      | Some (`Bool include_ok) -> Ok include_ok
      | Some _ -> Error "include_ok must be a boolean"
    in
    let* limit =
      match List.assoc_opt D.limit.key fields with
      | None -> Ok D.limit.default
      | Some (`Int n) -> Ok n
      | Some _ -> Error "limit must be an integer"
    in
    let* () = if limit > 0 then Ok () else Error "limit must be positive" in
    let* selected =
      match names with
      | _ :: _ ->
        let names = List.map String.trim names |> List.sort_uniq String.compare in
        if List.mem_assoc "after" fields then Error "after is only for discovery"
        else if List.for_all validate_name names then Ok (Named names)
        else Error "invalid keeper name in name or names"
      | [] when List.mem_assoc "names" fields -> Error "names must specify a keeper"
      | [] ->
        let* after =
          match List.assoc_opt "after" fields with
          | None -> Ok None
          | Some (`String name) when validate_name (String.trim name) -> Ok (Some (String.trim name))
          | Some _ -> Error "after must be a keeper name"
        in
        Ok (Discover { after; limit = min 500 limit })
    in
    Ok (selected, include_ok)
  | _ -> Error "expected keeper audit arguments"

let discover (config : Workspace.config) =
  let* stored = keeper_names_result config in
  let* declared =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
    let dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path in
    let open Keeper_types_profile_toml in
    match keeper_toml_files dir with
    | Error Directory_missing -> Ok []
    | Error ((Not_a_directory | Directory_unread _) as e) ->
      Error (keeper_directory_error_to_string ~dir e)
    | Ok paths ->
      Ok (List.filter_map (fun path ->
          keeper_toml_discovery_name (discover_keeper_toml_path path)
          |> Option.map Keeper_id.Keeper_name.to_string) paths)
  in
  let registered =
    Keeper_registry.all ~base_path:config.base_path ()
    |> List.map (fun (entry : Keeper_registry.registry_entry) -> entry.name)
  in
  Ok (List.sort_uniq String.compare (registered @ stored @ declared))

let requested_names config = function
  | Named names -> Ok (names, 0, None)
  | Discover { after; limit } ->
    let* all =
      try discover config with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn -> Error (Printexc.to_string exn)
    in
    let candidates =
      match after with
      | None -> all
      | Some cursor -> List.filter (fun name -> String.compare name cursor > 0) all
    in
    let page = List.take limit candidates in
    let remaining = List.length candidates - List.length page in
    let next = if remaining = 0 then None else List.nth_opt (List.rev page) 0 in
    Ok (page, remaining, next)

let status ~(config : Workspace.config) (meta : keeper_meta) =
  let lifecycle = Keeper_status_bridge.runtime_lifecycle_reading config meta in
  Keeper_status_runtime.keeper_health_state ~meta ~lifecycle
  |> Keeper_status_runtime.keeper_surface_status

(* The names of what an answer left out, as [masc_keeper_status] gives them
   (RFC keeper-events-reach-their-readers D7). *)
let withheld fields =
  "withheld", `List (List.map (fun (name, (_ : Yojson.Safe.t)) -> `String name) fields)

(* The paths and the settings of a Keeper go to a caller who may work on its
   sandbox. A Keeper can have a settings file before anybody registered it, and
   the audit is where an administrator looks for what is wrong with that file,
   so [holds_admin] is enough for a name the log does not know. *)
let may_see_the_host ~caller keeper =
  Keeper_access.judge_named_keeper
    ~caller
    ~scope:Keeper_access_scope.Sandbox_or_stop
    ~allow_unregistered_for_admin:true
    ~keeper
  |> Result.is_ok

let item ~caller ~(config : Workspace.config) requested_name =
  let meta_result = read_meta_resolved config requested_name in
  let resolved_name, runtime_meta, runtime_meta_error =
    match meta_result with
    | Ok (Some (name, meta)) -> (name, Some meta, None)
    | Ok None -> (requested_name, None, None)
    | Error msg -> (requested_name, None, Some msg)
  in
  let keeper_toml_candidate =
    Filename.concat
      (Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path)
      (resolved_name ^ ".toml")
  in
  let keeper_toml_path =
    match keeper_toml_path_opt_for_base_path ~base_path:config.base_path resolved_name with
    | Some path -> Some path
    | None -> Some keeper_toml_candidate
  in
  let keeper_toml_exists = Fs_compat.file_exists keeper_toml_candidate in
  let defaults_result =
    load_keeper_profile_defaults_result_for_base_path
      ~base_path:config.base_path
      resolved_name
  in
  let default_source =
    keeper_default_source_snapshot ~base_path:config.base_path resolved_name
  in
  let defaults =
    match defaults_result with
    | Ok defaults -> defaults
    | Error _ -> default_source.defaults
  in
  let config_error =
    match defaults_result with
    | Error error ->
      Some (keeper_toml_config_error_of_load_error ~keeper_name:resolved_name error)
    | Ok _ -> None
  in
  let default_source_kind = default_source.source_kind in
  let live_meta_path = keeper_meta_path config resolved_name in
  let live_meta_exists = Fs_compat.file_exists live_meta_path in
  let registry_entry =
    Keeper_registry.get ~base_path:config.base_path resolved_name
  in
  let keepalive_running =
    runtime_meta
    |> Option.map (Keeper_status_bridge.runtime_keepalive_running config)
  in
  let keepalive_started_at =
    match runtime_meta with
    | Some meta -> Keeper_status_bridge.runtime_keepalive_started_at config meta
    | None -> None
  in
  let runtime_status = runtime_meta |> Option.map (status ~config) in
  (* A profile that does not load declares no mode: [config_error] says why. *)
  let autoboot_enabled =
    match defaults_result with
    | Error _ -> None
    | Ok defaults ->
      let stored = Option.map (fun (meta : keeper_meta) -> meta.activation_mode) runtime_meta in
      Some
        Keeper_activation_mode.(
          restore_owner (effective ~declared:defaults.activation_mode ~stored))
  in
  let paused = runtime_meta |> Option.map (fun meta -> meta.paused) in
  let dormant_autoboot_disabled =
    match runtime_meta, autoboot_enabled, paused, registry_entry with
    | Some _, Some false, (Some false | None), None -> true
    | _ -> false
  in
  let issues =
    let add cond issue acc = if cond then issue :: acc else acc in
    []
    |> add (not keeper_toml_exists) "missing_keeper_toml"
    |> add (Option.is_some config_error) "config_invalid"
    |> add (not live_meta_exists) "missing_runtime_meta"
    |> add (Option.is_some runtime_meta_error) "runtime_meta_error"
    |> add
         (Option.is_some runtime_meta
          && Option.is_none registry_entry
          && not dormant_autoboot_disabled)
         "registry_missing"
    |> add
         (match paused with
          | Some true -> true
          | _ -> false)
         "keeper_paused"
    (* A Keeper that waits for an operator to start it is not registered. One
       that is registered was started, whatever its mode, so it must run. *)
    |> add
         (match paused, keepalive_running with
          | (Some false | None), Some false -> not dormant_autoboot_disabled
          | Some true, _ | _, (Some true | None) -> false)
         "keepalive_not_running"
    |> List.rev
  in
  let phase =
    registry_entry
    |> Option.map (fun (entry : Keeper_registry.registry_entry) ->
           Keeper_state_machine.phase_to_string entry.phase)
  in
  let identity =
    [
      ("name", `String resolved_name);
      ( "requested_name",
        if String.equal requested_name resolved_name then `Null
        else `String requested_name );
    ]
  in
  (* Where the files are on this computer, where the settings come from, and
     what a reader or a decoder said of a file, which quotes it. [issues] tells
     everyone which file is missing or does not read. *)
  let of_the_host =
    [
      ( "keeper_toml",
        existing_path_json ~candidates:[ keeper_toml_candidate ] keeper_toml_path );
      ("default_source_kind", Json_encode.string_opt default_source_kind);
      ("default_manifest_path", Json_encode.string_opt defaults.manifest_path);
      ( "config_error",
        Json_encode.option keeper_toml_config_error_to_json config_error );
      ( "runtime_meta",
        `Assoc
          [
            ("path", `String live_meta_path);
            ("exists", `Bool live_meta_exists);
            ("error", Json_encode.string_opt runtime_meta_error);
          ] );
    ]
  in
  let state =
    [
      ("registry_present", `Bool (Option.is_some registry_entry));
      ("phase", Json_encode.string_opt phase);
      ("runtime_status", Json_encode.string_opt runtime_status);
      ("autoboot_enabled", Json_encode.bool_opt autoboot_enabled);
      ("dormant", `Bool dormant_autoboot_disabled);
      ( "dormant_reason",
        if dormant_autoboot_disabled then `String "autoboot_disabled" else `Null );
      ("paused", Json_encode.bool_opt paused);
      ("keepalive_running", Json_encode.bool_opt keepalive_running);
      ("keepalive_started_at", Json_encode.float_opt keepalive_started_at);
      ("issues", `List (List.map (fun issue -> `String issue) issues));
      ("ok", `Bool (Stdlib.List.length issues = 0));
    ]
  in
  `Assoc
    (if may_see_the_host ~caller resolved_name then identity @ of_the_host @ state
     else identity @ state @ [ withheld of_the_host ])

let summary items =
  let issue_list item =
    match Option.value ~default:(`Null) (Json_util.assoc_member_opt "issues" item) with
    | `List issues ->
        List.filter_map
          (function
            | `String issue -> Some issue
            | _ -> None)
          issues
    | _ -> []
  in
  let has_issue issue item = List.mem issue (issue_list item) in
  let count pred =
    List.fold_left (fun acc item -> if pred item then acc + 1 else acc) 0 items
  in
  let count_issue issue = count (has_issue issue) in
  let count_bool_field field =
    count (fun item ->
        match Option.value ~default:(`Null) (Json_util.assoc_member_opt field item) with
        | `Bool true -> true
        | _ -> false)
  in
  let count_autoboot_disabled =
    count (fun item ->
        match Option.value ~default:(`Null) (Json_util.assoc_member_opt "autoboot_enabled" item) with
        | `Bool false -> true
        | _ -> false)
  in
  let ok_count =
    count (fun item ->
        match Option.value ~default:(`Null) (Json_util.assoc_member_opt "ok" item) with
        | `Bool true -> true
        | _ -> false)
  in
  `Assoc
    [
      ("total", `Int (List.length items));
      ("ok", `Int ok_count);
      ("with_issues", `Int (List.length items - ok_count));
      ("missing_keeper_toml", `Int (count_issue "missing_keeper_toml"));
      ("config_invalid", `Int (count_issue "config_invalid"));
      ("missing_keeper_prompt", `Int (count_issue "missing_keeper_prompt"));
      ("missing_runtime_meta", `Int (count_issue "missing_runtime_meta"));
      ("runtime_meta_error", `Int (count_issue "runtime_meta_error"));
      ("registry_missing", `Int (count_issue "registry_missing"));
      ("dormant_autoboot_disabled", `Int (count_bool_field "dormant"));
      ("autoboot_disabled", `Int count_autoboot_disabled);
      ("keeper_paused", `Int (count_issue "keeper_paused"));
      ("keepalive_not_running", `Int (count_issue "keepalive_not_running"));
    ]

let handle ~caller ~(config : Workspace.config) args : tool_result =
  match selection args with
  | Error message ->
    tool_result_error_data ~class_:Tool_result.Policy_rejection
      (error_assoc
         [ "error_code", `String (error_code_to_string Validation_error)
         ; "message", `String message ])
  | Ok (selected, include_ok) ->
    (match requested_names config selected with
     | Error detail ->
       Log.Keeper.warn "keeper_audit: keeper names unread: %s" detail;
       tool_result_error ~class_:Tool_result.Dependency_unavailable
         "Cannot enumerate keepers for the audit"
     | Ok (names, remaining, next) ->
       let audited_items = List.map (item ~caller ~config) names in
       let returned_items =
         if include_ok then audited_items
         else
           List.filter
             (fun item ->
               match Option.value ~default:(`Null) (Json_util.assoc_member_opt "ok" item) with
               | `Bool true -> false
               | _ -> true)
             audited_items
       in
       let resolution =
         Config_dir_resolver.resolve_for_base_path ~base_path:config.base_path
       in
       (* Where the workspace and its settings are on this computer belongs to no
          Keeper. *)
       let roots =
         [
           ( "roots",
             `Assoc
               [
                 ("base_path", `String config.base_path);
                 ("masc_root", `String (Workspace.masc_dir config));
                 ("config_resolution", Config_dir_resolver.to_json resolution);
               ] );
         ]
       in
       let shown_roots, left_out =
         if Keeper_access.holds_admin ~caller then roots, [] else [], [ withheld roots ]
       in
       let base_fields =
         (("tool", `String "masc_keeper_audit") :: shown_roots)
         @ [
             ("summary", summary audited_items);
             ("remaining_count", `Int remaining);
             ("next_after", Json_encode.string_opt next);
             ("returned_count", `Int (List.length returned_items));
             ("items", `List returned_items);
           ]
         @ left_out
       in
       tool_result_ok_data (ok_assoc base_fields))

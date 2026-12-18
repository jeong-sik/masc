module Http = Http_server_eio
module Policy = Keeper_fork_policy
module Settings = Keeper_fork_settings

let schema = "masc.keeper-fork-settings.v1"

let route path =
  let prefix = Server_dashboard_http_keeper_api_types.keeper_api_prefix in
  if not (String.starts_with ~prefix path) then None
  else
    let rest = String.sub path (String.length prefix) (String.length path - String.length prefix) in
    match String.split_on_char '/' rest with
    | [name; "forks"; "settings"] when name <> "" -> Some (Uri.pct_decode name)
    | _ -> None
;;

let respond status body reqd =
  Http.Response.bytes ~status
    ~headers:["cache-control","no-store"; "referrer-policy","no-referrer";
              "x-content-type-options","nosniff"]
    ~content_type:"application/json; charset=utf-8" (Yojson.Safe.to_string body) reqd
;;

let refuse status code ?(extra = []) reqd =
  respond status (`Assoc (("error", `String code) :: extra)) reqd
;;

let targets_json rows =
  `Assoc (List.map (fun (scope, outputs) ->
      scope, `List (List.map (fun output -> `String output) outputs)) rows)
;;

(* [identity] says whether the entry names the Keeper's current lifetime.
   An [unbound] entry grants nothing until a save writes the current id. *)
let view ~keeper ~uid ~sha256 policy =
  let row = Policy.entry policy ~keeper in
  let identity = match Policy.binding policy ~keeper ~uid with
    | Keeper_fork_report.Unconfigured -> "absent"
    | Configured _ -> "bound"
    | Unbound _ -> "unbound"
    | Unreadable -> "unreadable" in
  [ "schema", `String schema
  ; "keeper", `String keeper
  ; "sha256", `String sha256
  ; "identity", `String identity
  ; ( "settings",
      match row with
      | None -> `Null
      | Some (row : Policy.entry) ->
        `Assoc [ "slots", `Int row.slots
               ; "slack", targets_json row.slack
               ; "discord", targets_json row.discord
               ; "panels", targets_json row.panels ] )
  ]
;;

type request =
  { expected_sha256 : string
  ; settings : (int * Policy.targets * Policy.targets * Policy.targets) option
  }

let ( let* ) = Result.bind

let unique names = List.length (List.sort_uniq String.compare names) = List.length names

let only keys fields code =
  let names = List.map fst fields in
  if List.for_all (fun name -> List.mem name keys) names && unique names then Ok () else Error code
;;

let field name fields code =
  match List.assoc_opt name fields with Some value -> Ok value | None -> Error code
;;

let rec strings = function
  | [] -> Ok []
  | `String s :: rest -> let* tail = strings rest in Ok (s :: tail)
  | _ :: _ -> Error "invalid_fork_targets"
;;

let targets = function
  | `Assoc rows ->
    let* () = if unique (List.map fst rows) then Ok () else Error "invalid_fork_targets" in
    List.fold_right (fun (scope, value) acc ->
        let* tail = acc in
        match value with
        | `List items -> let* outputs = strings items in Ok ((scope, outputs) :: tail)
        | _ -> Error "invalid_fork_targets")
      rows (Ok [])
  | _ -> Error "invalid_fork_targets"
;;

let decode text =
  let* json = match Yojson.Safe.from_string text with
    | json -> Ok json
    | exception Yojson.Json_error _ -> Error "invalid_json" in
  let* fields = match json with `Assoc fields -> Ok fields | _ -> Error "invalid_fork_settings_request" in
  let* () = only ["expected_sha256"; "settings"] fields "invalid_fork_settings_request" in
  let* expected_sha256 = match List.assoc_opt "expected_sha256" fields with
    | Some (`String sha) when String_util.is_lowercase_sha256_hex sha -> Ok sha
    | Some _ | None -> Error "invalid_expected_sha256" in
  let* settings = match List.assoc_opt "settings" fields with
    | Some `Null -> Ok None
    | Some (`Assoc fields) ->
      let code = "invalid_fork_settings_request" in
      let* () = only ["slots"; "slack"; "discord"; "panels"] fields code in
      let* slots = match List.assoc_opt "slots" fields with
        | Some (`Int slots) -> Ok slots
        | Some _ | None -> Error "invalid_fork_slots" in
      let* slack = Result.bind (field "slack" fields code) targets in
      let* discord = Result.bind (field "discord" fields code) targets in
      let* panels = Result.bind (field "panels" fields code) targets in
      Ok (Some (slots, slack, discord, panels))
    | Some _ | None -> Error "invalid_fork_settings_request" in
  Ok { expected_sha256; settings }
;;

let handle_get state ~keeper reqd =
  match Keeper_id.Keeper_name.of_string keeper with
  | Error _ -> refuse `Bad_request "invalid_keeper_name" reqd
  | Ok name ->
    let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
    let read, uid = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Settings.read ~base_path, Keeper_storage.current_uid ~base_path name) in
    match read with
    | Ok { sha256; policy } -> respond `OK (`Assoc (view ~keeper ~uid ~sha256 policy)) reqd
    | Error (Unreadable { sha256; detail }) ->
      refuse `Conflict "fork_settings_unreadable"
        ~extra:["sha256", `String sha256; "detail", `String detail] reqd
    | Error (Read_failed detail) ->
      refuse `Service_unavailable "fork_settings_read_failed" ~extra:["detail", `String detail] reqd
;;

let handle_post state ~actor ~keeper reqd body =
  match Keeper_id.Keeper_name.of_string keeper, decode body with
  | Error _, _ -> refuse `Bad_request "invalid_keeper_name" reqd
  | Ok _, Error code -> refuse `Bad_request code reqd
  | Ok name, Ok { expected_sha256; settings } ->
    let config = Mcp_server.workspace_config state in
    let base_path = config.Workspace.base_path in
    let uid = Keeper_storage.current_uid ~base_path name in
    let row = match settings, uid with
      | None, _ -> Ok None
      | Some (slots, slack, discord, panels), Some uid ->
        Ok (Some { Policy.uid; slots; panels; slack; discord })
      | Some _, None -> Error () in
    match row with
    | Error () -> refuse `Conflict "fork_keeper_identity_unavailable" reqd
    | Ok row ->
      let now = Time_compat.now () in
      let result = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        Settings.save ~base_path ~now ~keeper:name ~expected_sha256 row) in
      match result with
      | Error (Stale { sha256 }) ->
        refuse `Conflict "fork_settings_stale" ~extra:["sha256", `String sha256] reqd
      | Error (Unreadable_file detail) ->
        refuse `Conflict "fork_settings_unreadable" ~extra:["detail", `String detail] reqd
      | Error (Rejected detail) ->
        refuse `Bad_request "invalid_fork_settings" ~extra:["detail", `String detail] reqd
      | Error (Store_failed detail) ->
        refuse `Service_unavailable "fork_settings_store_failed" ~extra:["detail", `String detail] reqd
      | Ok { after_sha256; changed; snapshot; policy } ->
        if changed then begin
          Audit_log.log_action config ~agent_id:actor ~action:Audit_log.RuntimeConfigWrite
            ~details:(`Assoc
                       [ "target", `String "keeper-forks"
                       ; "keeper", `String keeper
                       ; "snapshot_id", Option.fold ~none:`Null ~some:(fun s -> `String s) snapshot
                       ; "before_sha256", `String expected_sha256
                       ; "after_sha256", `String after_sha256 ])
            ~outcome:Audit_log.Success ();
          Keeper_fork_service.publish
            ~instance:(Server_observer_scope.instance_id (Mcp_server.workspace_scope state))
            ~keeper
        end;
        respond `OK
          (`Assoc (view ~keeper ~uid ~sha256:after_sha256 policy
                   @ [ "changed", `Bool changed
                     ; "snapshot", Option.fold ~none:`Null ~some:(fun s -> `String s) snapshot ]))
          reqd
;;

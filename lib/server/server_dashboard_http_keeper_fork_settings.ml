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

(* The paths [Workspace.validate_expected_workspace] compares a save with. *)
let workspace_identity (config : Workspace.config) =
  match Unix.realpath config.base_path, Unix.realpath (Workspace.masc_dir config) with
  | base, root -> Ok (`Assoc ["base_path", `String base; "masc_root", `String root])
  | exception Unix.Unix_error (error, operation, _) ->
    Error ("workspace paths: " ^ operation ^ ": " ^ Unix.error_message error)
;;

(* [identity] says whether the entry names the Keeper's current lifetime.
   An [unbound] entry grants nothing until a save writes the current id. *)
let view ~keeper ~uid ~workspace ~sha256 policy =
  let row = Policy.entry policy ~keeper in
  let identity = match Policy.binding policy ~keeper ~uid with
    | Keeper_fork_report.Unconfigured -> "absent"
    | Configured _ -> "bound"
    | Unbound _ -> "unbound"
    | Unreadable -> "unreadable" in
  [ "schema", `String schema
  ; "keeper", `String keeper
  ; "workspace", workspace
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

let optional = Option.fold ~none:`Null ~some:(fun text -> `String text)

let room_json (room : Keeper_fork_rooms.room) =
  `Assoc [ "workspace", `String room.workspace
         ; "workspace_name", optional room.workspace_name
         ; "channel", `String room.channel
         ; "channel_name", optional room.channel_name ]
;;

let rooms_json = function
  | Ok (rooms : Keeper_fork_rooms.t) ->
    `Assoc [ "state", `String "read"
           ; "slack", `List (List.map room_json rooms.slack)
           ; "discord", `List (List.map room_json rooms.discord)
           ; "unreadable", `Int rooms.unreadable ]
  | Error detail -> `Assoc [ "state", `String "unavailable"; "detail", `String detail ]
;;

type draft =
  { slots : int
  ; panels : Policy.targets
  ; slack : Policy.targets
  ; discord : Policy.targets
  }

type request = { expected_sha256 : string; settings : draft option }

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

(* [expected_workspace] is required: the version a save compares is only the
   file's hash, and another workspace's file can have the same one. *)
let decode json =
  let* fields = match json with `Assoc fields -> Ok fields | _ -> Error "invalid_fork_settings_request" in
  let* () = only ["expected_workspace"; "expected_sha256"; "settings"] fields
      "invalid_fork_settings_request" in
  let* _ = field "expected_workspace" fields "invalid_workspace_precondition" in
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
      Ok (Some { slots; panels; slack; discord })
    | Some _ | None -> Error "invalid_fork_settings_request" in
  Ok { expected_sha256; settings }
;;

let handle_get state ~keeper reqd =
  match Keeper_id.Keeper_name.of_string keeper with
  | Error _ -> refuse `Bad_request "invalid_keeper_name" reqd
  | Ok name ->
    let config = (Mcp_server.workspace_scope state).config in
    let base_path = config.Workspace.base_path in
    let workspace, read, uid, rooms = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      workspace_identity config, Settings.read ~base_path, Keeper_storage.current_uid ~base_path name,
      Keeper_fork_rooms.read ~base_path ~keeper:name) in
    match workspace, read with
    | Error detail, _ | _, Error (Read_failed detail) ->
      refuse `Service_unavailable "fork_settings_read_failed" ~extra:["detail", `String detail] reqd
    | Ok _, Error (Unreadable { sha256; detail }) ->
      refuse `Conflict "fork_settings_unreadable"
        ~extra:["sha256", `String sha256; "detail", `String detail] reqd
    | Ok workspace, Ok { sha256; policy } ->
      respond `OK (`Assoc (view ~keeper ~uid ~workspace ~sha256 policy @ [ "rooms", rooms_json rooms ])) reqd
;;

let entry_of ~uid { slots; panels; slack; discord } =
  Policy.make_entry ~uid ~slots ~panels ~slack ~discord
;;

(* The file is already replaced: an audit row that cannot be written must not
   also keep the change from the Fork card. *)
let record_change config ~actor ~keeper ~before ~after ~snapshot =
  match
    Audit_log.log_action config ~agent_id:actor ~action:Audit_log.RuntimeConfigWrite
      ~details:(`Assoc
                 [ "target", `String "keeper-forks"
                 ; "keeper", `String keeper
                 ; "snapshot_id", optional snapshot
                 ; "before_sha256", `String before
                 ; "after_sha256", `String after ])
      ~outcome:Audit_log.Success ()
  with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn ->
    Log.Keeper.warn ~keeper_name:keeper "fork settings audit row unwritten: %s"
      (Printexc.to_string exn)
;;

let handle_post state ~actor ~keeper reqd body =
  let scope = Mcp_server.workspace_scope state in
  let config = scope.config in
  let base_path = config.Workspace.base_path in
  match Keeper_id.Keeper_name.of_string keeper with
  | Error _ -> refuse `Bad_request "invalid_keeper_name" reqd
  | Ok name ->
    match Yojson.Safe.from_string body with
    | exception Yojson.Json_error _ -> refuse `Bad_request "invalid_json" reqd
    | json ->
      match decode json with
      | Error code -> refuse `Bad_request code reqd
      | Ok { expected_sha256; settings } ->
        match Workspace.validate_expected_workspace ~config json with
        | Error Workspace.Invalid_workspace_precondition ->
          refuse `Bad_request "invalid_workspace_precondition" reqd
        | Error Workspace.Workspace_precondition_failed ->
          refuse `Conflict "workspace_precondition_failed" reqd
        | Ok _ ->
          let uid, workspace = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            Keeper_storage.current_uid ~base_path name, workspace_identity config) in
          let row = match settings, uid with
            | None, _ -> Ok None
            | Some draft, Some uid ->
              entry_of ~uid draft
              |> Result.map Option.some
              |> Result.map_error (fun detail -> `Invalid detail)
            | Some _, None -> Error `No_identity in
          match row, workspace with
          | Error `No_identity, _ -> refuse `Conflict "fork_keeper_identity_unavailable" reqd
          | Error (`Invalid detail), _ ->
            refuse `Bad_request "invalid_fork_settings" ~extra:["detail", `String detail] reqd
          | Ok _, Error detail ->
            refuse `Service_unavailable "fork_settings_store_failed" ~extra:["detail", `String detail] reqd
          | Ok row, Ok workspace ->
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
                record_change config ~actor ~keeper ~before:expected_sha256 ~after:after_sha256 ~snapshot;
                Keeper_fork_service.publish ~instance:(Server_observer_scope.instance_id scope) ~keeper
              end;
              respond `OK
                (`Assoc (view ~keeper ~uid ~workspace ~sha256:after_sha256 policy
                         @ [ "changed", `Bool changed
                           ; "snapshot", optional snapshot ]))
                reqd
;;

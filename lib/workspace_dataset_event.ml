let event_type = Sse_event.Workspace_dataset.event_type

type browser_view =
  | Read
  | Scene of { scene_view : Browser_lane.scene_view; scope : Browser_lane.node_ref option }
  | Viewport

type browser_scope = {
  source : Browser_lane.Lane_name.t;
  client_id : string option;
  tab_id : int;
  view : browser_view;
}

type browser_observation = { scope : browser_scope; revision : string }

type dataset =
  | Repositories
  | Candle_ledger
  | Candle_shop_receipts
  | Backlog
  | Verification_requests
  | Keeper_metrics of { keeper : string }
  | Harness_verdicts
  | Goals
  | Runtime_config
  | Keeper_oauth_attempts of { keeper : string }
  | Clients
  | Account_emails
  | Provider_usage
  | Provider_standing
  | Runtime_alerts
  | Keeper_costs
  | Runtime_metrics
  | Machine_live of { machine : Machine_lane.t }
  | Memory_health of { keeper : string }
  | Memory_sources
  | World_memory
  | Play_seats
  | Dashboard_observation of Sse_event.Types.dashboard_observation_changed_payload
  | Play_room of { machine : Machine_lane.t }
  | Lane_addons of { instance_id : string }
  | Lane_addon_declarations
  | Browser_observation of browser_observation
  | Patchbay

let kind : dataset -> Sse_event.Workspace_dataset.kind = function
  | Repositories -> `Repositories
  | Candle_ledger -> `Candle_ledger
  | Candle_shop_receipts -> `Candle_shop_receipts
  | Backlog -> `Backlog
  | Verification_requests -> `Verification_requests
  | Keeper_metrics _ -> `Keeper_metrics
  | Harness_verdicts -> `Harness_verdicts
  | Goals -> `Goals
  | Runtime_config -> `Runtime_config
  | Keeper_oauth_attempts _ -> `Keeper_oauth_attempts
  | Clients -> `Clients
  | Account_emails -> `Account_emails
  | Provider_usage -> `Provider_usage
  | Provider_standing -> `Provider_standing
  | Runtime_alerts -> `Runtime_alerts
  | Keeper_costs -> `Keeper_costs
  | Runtime_metrics -> `Runtime_metrics
  | Machine_live _ -> `Machine_live
  | Memory_health _ -> `Memory_health
  | Memory_sources -> `Memory_sources
  | World_memory -> `World_memory
  | Play_seats -> `Play_seats
  | Dashboard_observation _ -> `Dashboard_observation
  | Play_room _ -> `Play_room
  | Lane_addons _ -> `Lane_addons
  | Lane_addon_declarations -> `Lane_addon_declarations
  | Browser_observation _ -> `Browser_observation
  | Patchbay -> `Patchbay

let dataset_to_wire dataset = Sse_event.Workspace_dataset.kind_to_wire (kind dataset)
let dataset_name = dataset_to_wire

let scene_view_name = function
  | Browser_lane.Content -> "content"
  | Browser_lane.Regions -> "regions"

let region_json (target : Browser_lane.node_ref) =
  `Assoc
    [ "documentId", `String target.document_id
    ; "nodeId", `String target.node_id ]

let browser_scope_fields (scope : browser_scope) =
  [ "source", `String (Browser_lane.Lane_name.to_wire scope.source)
  ; ( "clientId"
    , match scope.client_id with Some client -> `String client | None -> `Null )
  ; "tabId", `Int scope.tab_id ]
  @
  match scope.view with
  | Read -> [ "view", `String "read" ]
  | Viewport -> [ "view", `String "viewport" ]
  | Scene { scene_view; scope } ->
      [ "view", `String "scene"
      ; "sceneView", `String (scene_view_name scene_view)
      ; ( "scope"
        , match scope with Some target -> region_json target | None -> `Null ) ]

let browser_scope_query scope =
  let value = function
    | `String text -> text
    | `Int number -> string_of_int number
    | `Null -> "null"
    | (`Assoc _ | `List _ | `Bool _ | `Float _ | `Intlit _) as json ->
        Yojson.Safe.to_string json
  in
  Uri.encoded_of_query
    (browser_scope_fields scope
     |> List.filter (fun (name, json) -> not (String.equal name "clientId" && json = `Null))
     |> List.map (fun (name, json) -> name, [ value json ]))

let browser_scope_of_fields fields =
  let open Result.Syntax in
  let* source =
    match List.assoc_opt "source" fields with
    | Some (`String source) ->
        (match Browser_lane.Lane_name.of_wire source with
         | Some source -> Ok source
         | None -> Error (event_type ^ " browser_observation names an unknown source"))
    | Some _ | None -> Error (event_type ^ " browser_observation names no source")
  in
  let* client_id =
    match List.assoc_opt "clientId" fields with
    | Some `Null -> Ok None
    | Some (`String client) ->
        Browser_lane.client_id_of_string client
        |> Result.map (fun _ -> Some client)
        |> Result.map_error (fun detail -> event_type ^ " browser_observation: " ^ detail)
    | Some _ | None -> Error (event_type ^ " browser_observation names no client identity")
  in
  let* () =
    match source, client_id with
    | Browser_lane.Lane_name.Live, Some _ -> Ok ()
    | Browser_lane.Lane_name.Live, None ->
        Error (event_type ^ " browser_observation requires a live client")
  in
  let* tab_id =
    match List.assoc_opt "tabId" fields with
    | Some (`Int tab_id) when tab_id >= 0 -> Ok tab_id
    | Some _ | None -> Error (event_type ^ " browser_observation names no valid tab")
  in
  let* view =
    match List.assoc_opt "view" fields with
    | Some (`String "read") -> Ok Read
    | Some (`String "viewport") -> Ok Viewport
    | Some (`String "scene") ->
        let* scene_view =
          match List.assoc_opt "sceneView" fields with
          | Some (`String "content") -> Ok Browser_lane.Content
          | Some (`String "regions") -> Ok Browser_lane.Regions
          | Some _ | None -> Error (event_type ^ " browser_observation names no scene view")
        in
        let* scope =
          match List.assoc_opt "scope" fields with
          | Some `Null -> Ok None
          | Some json -> Browser_lane.node_ref_of_json json |> Result.map Option.some
          | None -> Error (event_type ^ " browser_observation names no scene scope")
        in
        Ok (Scene { scene_view; scope })
    | Some _ | None -> Error (event_type ^ " browser_observation names no read view")
  in
  Ok { source; client_id; tab_id; view }

let browser_observation_of_fields fields =
  let open Result.Syntax in
  (* A browser observation names each part of its target once. A field list
     that names one part twice does not say which value the sender meant, and
     reading the first of them would let a second, contradictory target ride
     along unread. Refuse it instead of picking one. *)
  let* () =
    let names = List.map fst fields in
    match
      List.find_opt
        (fun name -> List.length (List.filter (String.equal name) names) > 1)
        names
    with
    | None -> Ok ()
    | Some name ->
        Error
          (Printf.sprintf
             "%s browser_observation names %S more than once" event_type name)
  in
  let* scope = browser_scope_of_fields fields in
  let* revision =
    match List.assoc_opt "revision" fields with
    | Some (`String revision)
      when String.length revision = 64
           && String.for_all
                (fun char ->
                  (Char.compare char '0' >= 0 && Char.compare char '9' <= 0)
                  || (Char.compare char 'a' >= 0 && Char.compare char 'f' <= 0))
                revision -> Ok revision
    | Some _ | None -> Error (event_type ^ " browser_observation names no revision")
  in
  Ok { scope; revision }

let keeper_field = function
  | Repositories | Candle_ledger | Candle_shop_receipts | Backlog | Verification_requests | Harness_verdicts | Goals | Runtime_config
  | Clients | Account_emails | Provider_usage | Provider_standing | Runtime_alerts | Keeper_costs
  | Runtime_metrics | Memory_sources | World_memory | Play_seats | Patchbay
  | Lane_addon_declarations -> []
  | Machine_live { machine } | Play_room { machine } ->
      [ "machine", `String (Machine_lane.to_wire machine) ]
  | Lane_addons { instance_id } -> [ "instance_id", `String instance_id ]
  | Browser_observation { scope; revision } ->
      browser_scope_fields scope @ [ "revision", `String revision ]
  | Memory_health { keeper }
  | Keeper_metrics { keeper } | Keeper_oauth_attempts { keeper } ->
    [ "keeper", `String keeper ]
  | Dashboard_observation payload ->
      Sse_event.dashboard_observation_changed_payload_to_json payload
      |> Yojson.Safe.Util.to_assoc

let keeper_of_fields name fields =
  match List.assoc_opt "keeper" fields with
  | Some (`String keeper) when not (String.equal keeper "") -> Ok keeper
  | Some _ | None -> Error (event_type ^ " " ^ name ^ " names no keeper")

let instance_of_fields fields =
  match List.assoc_opt "instance_id" fields with
  | Some (`String instance_id) when not (String.equal instance_id "") -> Ok instance_id
  | Some _ | None -> Error (event_type ^ " lane_addons names no instance")

let machine_of_fields fields =
  let machine =
    match List.assoc_opt "machine" fields with
    | Some (`String name) -> Machine_lane.of_wire name
    | Some _ | None -> None
  in
  Option.to_result ~none:(event_type ^ " machine_live names no known machine") machine

let of_fields fields =
  match List.assoc_opt "dataset" fields with
  | Some (`String name) ->
    (match Sse_event.Workspace_dataset.kind_of_wire name with
     | None -> Error (event_type ^ " names an unknown dataset " ^ name)
     | Some `Repositories -> Ok Repositories
     | Some `Candle_ledger -> Ok Candle_ledger
     | Some `Candle_shop_receipts -> Ok Candle_shop_receipts
     | Some `Backlog -> Ok Backlog
     | Some `Verification_requests -> Ok Verification_requests
     | Some `Keeper_metrics ->
       Result.map (fun keeper -> Keeper_metrics { keeper }) (keeper_of_fields name fields)
     | Some `Harness_verdicts -> Ok Harness_verdicts
     | Some `Goals -> Ok Goals
     | Some `Runtime_config -> Ok Runtime_config
     | Some `Keeper_oauth_attempts ->
       Result.map (fun keeper -> Keeper_oauth_attempts { keeper }) (keeper_of_fields name fields)
     | Some `Clients -> Ok Clients
     | Some `Account_emails -> Ok Account_emails
     | Some `Provider_usage -> Ok Provider_usage
     | Some `Provider_standing -> Ok Provider_standing
     | Some `Runtime_alerts -> Ok Runtime_alerts
     | Some `Keeper_costs -> Ok Keeper_costs
     | Some `Runtime_metrics -> Ok Runtime_metrics
     | Some `Machine_live ->
       Result.map (fun machine -> Machine_live { machine }) (machine_of_fields fields)
     | Some `Memory_health ->
       Result.map (fun keeper -> Memory_health { keeper }) (keeper_of_fields name fields)
     | Some `Memory_sources -> Ok Memory_sources
     | Some `World_memory -> Ok World_memory
     | Some `Play_seats -> Ok Play_seats
     | Some `Dashboard_observation ->
       Sse_event.dashboard_observation_changed_payload_of_json (`Assoc fields)
       |> Result.map (fun payload -> Dashboard_observation payload)
     | Some `Play_room ->
       Result.map (fun machine -> Play_room { machine }) (machine_of_fields fields)
     | Some `Lane_addons ->
       Result.map (fun instance_id -> Lane_addons { instance_id }) (instance_of_fields fields)
     | Some `Browser_observation ->
       Result.map (fun observation -> Browser_observation observation)
          (browser_observation_of_fields fields)
     | Some `Patchbay -> Ok Patchbay
     | Some `Lane_addon_declarations -> Ok Lane_addon_declarations)
  | Some _ | None -> Error (event_type ^ " carries no dataset name")

(* What a dataset change is about (RFC keeper-events-reach-their-readers D3).
   [None]: the change names a Keeper whose name is not an engine name, so it is
   not sent ([Keeper_event_topic] logs it). *)
let about = function
  | Repositories | Candle_ledger | Candle_shop_receipts | Backlog | Verification_requests
  | Harness_verdicts | Goals | Runtime_config | Clients
  | Account_emails | Provider_usage | Provider_standing | Runtime_alerts | Keeper_costs
  | Runtime_metrics | Memory_sources | World_memory | Play_seats | Machine_live _ | Play_room _
  | Lane_addons _ | Lane_addon_declarations | Browser_observation _ | Patchbay ->
      Some Sse_about.Workspace
  | Keeper_metrics { keeper }
  | Keeper_oauth_attempts { keeper }
  | Memory_health { keeper } -> Keeper_event_topic.of_keeper_name keeper
  (* Even without the phase, a notice reveals when a pass was active.
     A Curator is per workspace. No narrower scope can represent it. *)
  | Dashboard_observation payload when payload.topic = `Memory_curator ->
    (match payload.scope with
     | `Workspace -> Some Sse_about.State_readers
     | `Keeper _ | `Operation _ | `Artifact _ -> None)
  | Dashboard_observation payload ->
    (match payload.Sse_event.Types.scope with
     | `Keeper keeper -> Keeper_event_topic.of_keeper_name keeper
     | `Operation { Sse_event.Types.keeper_name; operation_id = _ } ->
       Keeper_event_topic.of_keeper_name keeper_name
     | `Workspace | `Artifact _ -> Some Sse_about.Workspace)

let broadcast_dataset ~broadcast fields dataset =
  Option.iter
    (fun about ->
      broadcast ~about
        (`Assoc
          ([ "type", `String event_type; "dataset", `String (dataset_name dataset) ]
           @ keeper_field dataset @ fields
           @ [ "ts_unix", `Float (Time_compat.now ()) ])))
    (about dataset)

let event_name dataset = event_type ^ ":" ^ dataset_name dataset

let send ~broadcast fields dataset =
  Sse_announcement.send_from_writer ~event:(event_name dataset) (fun () ->
    broadcast_dataset ~broadcast fields dataset)

let to_observers ~about json = Sse.broadcast_to ~about Sse.Observers json

let announce_with_fields fields dataset = send ~broadcast:to_observers fields dataset

let announce dataset = announce_with_fields [] dataset

let announce_world_additions ~keeper =
  match Authz_types.Engine_name.of_string keeper with
  | Error _ -> announce World_memory
  | Ok added_by ->
    send ~broadcast:(fun ~about:_ json -> Sse.broadcast_observer_extension ~added_by json)
      [] World_memory

let announce_to_observer_sessions dataset =
  send ~broadcast:Sse.broadcast_to_sse_observers [] dataset

let announce_dashboard_observation ~scope topic =
  announce (Dashboard_observation { topic; scope })

let try_announce dataset =
  match broadcast_dataset ~broadcast:to_observers [] dataset with
  | () -> Ok ()
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    Sse_announcement.report_failure ~event:(event_name dataset) exn;
    Error exn

let announce_lane_addon ~instance_id ~visibility =
  announce_with_fields [ "visibility", visibility ] (Lane_addons { instance_id })

let install_store_observers ?before_backlog_announce () =
  Repo_store.install_written_observer (fun ~base_path:_ -> announce Repositories);
  (match before_backlog_announce with
   | None -> Workspace_backlog.install_committed_observer (fun ~base_path:_ -> announce Backlog)
   | Some invalidate ->
     Workspace_backlog.install_scoped_committed_observer (fun ~base_path ~committed_tasks_dir ->
       (match invalidate ~base_path ~committed_tasks_dir with
        | () -> ()
        | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
        | exception exn ->
          Log.TaskState.warn "backlog change observer failed before announcement for %s: %s"
            base_path (Printexc.to_string exn));
       announce Backlog));
  Keeper_oauth_pending.install_change_observer (fun ~base_path:_ ~keeper ->
    announce (Keeper_oauth_attempts { keeper }));
  (* The Clients roster draws what an agent record says (listed, type,
     status, current Task, Keeper) and what the workspace state lists as
     active. A heartbeat that moves only last_seen changes neither. *)
  Workspace_agent_record.install_rows_changed_observer (fun _ -> announce Clients);
  Keeper_types_profile.install_snapshots_invalidated_observer (fun () ->
    announce Patchbay)

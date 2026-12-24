open Lane_addon_types
module Lifecycle = Lane_addon_lifecycle
open Result.Syntax

type browser_service = {instance_id:string;owner:Lane_addon_tool_export.owner;
  installation:Lane_addon_tool_request_owner.installation;backend:Browser_lane.Backend.t;
  caller_opened:bool}
type browser_service_status = Browser_ready of browser_service
  | Browser_refresh_needed of browser_service | Browser_unavailable | Browser_retired

(* An enabled browser declaration that stands for no installation, with what
   the last configuration pass recorded against it. *)
type browser_unapplied = { unapplied_id : string; unapplied_issues : string list }
type browser_reading = { services : browser_service list; unready : Lane_addon_unready.t list }
(* The browser service a running entry offers, named by its installation,
   its export owner and the sources its package serves, and whether a caller
   opened it. *)
let browser_service_of (e : Lane_addon_instance.entry) connection = match e.Lane_addon_instance.package.worker_service with
  | Mcp_tools -> None
  | Browser_service backend -> Some {instance_id=e.Lane_addon_instance.instance_id;owner=connection.Lane_addon_instance.export_owner;
      installation=Lane_addon_instance.installation_for ~instance_id:e.Lane_addon_instance.instance_id e.Lane_addon_instance.configuration;backend;
      caller_opened=e.Lane_addon_instance.caller_opened}
(* Only an issue the pass recorded under the declaration's own id counts. A
   declaration with none is left out: nothing here says why it holds no
   installation. That leaves out a pass that applied nothing because the
   declaration directory or one of its files could not be read, or because
   the retained bindings could not be listed: its issue names the directory
   or the file, not a declaration. One binding record that cannot be read is
   different: it is recorded under each declaration it may belong to, so
   that declaration is named. A declaration that did not load, or that shares
   its id with another, is not in the snapshot and is left out. One that an
   installation still stands for is left out too, whether or not this caller
   reads that installation. [reads_declaration] is the rule Inspect lists
   declarations by. *)
let browser_unapplied m access =
  match m.Lane_addon_instance.configuration_status with
  | None -> []
  | Some reading ->
      reading.Lane_addon_instance.snapshot.declarations |> List.filter_map (fun (d : Lane_addon_config.declaration) ->
        let installed = List.exists (fun (e : Lane_addon_instance.entry) ->
          (match e.Lane_addon_instance.configuration with Some owner -> String.equal owner.Lane_addon_retained_binding.id d.id | None -> false)
          && (match Lane_addon_instance.readiness e with Lane_addon_instance.Ready _ | Lane_addon_instance.Unready _ -> true | Lane_addon_instance.Gone -> false)) (Lane_addon_instance.entries m) in
        let recorded = List.filter_map (fun (issue : Lane_addon_config.issue) ->
          if issue.id = Some d.id then Some issue.message else None) reading.Lane_addon_instance.issues in
        if d.enabled && Option.is_some (Lane_addon_config.browser_source d) && not installed
           && recorded <> [] && Lane_addon_binding_visibility.reads_declaration m ~access d.id
        then Some { unapplied_id = d.id; unapplied_issues = recorded }
        else None)
let browser_reading (reading : Lane_addon_instance.live_reading) =
  let services = reading.Lane_addon_instance.ready |> List.filter_map (fun ((e : Lane_addon_instance.entry), connection) -> browser_service_of e connection) in
  let unready = reading.Lane_addon_instance.unready |> List.filter (fun (unready : Lane_addon_unready.t) ->
    match unready.service with Browser_service _ -> true | Mcp_tools -> false) in
  { services; unready }
let browser_service_reading ~config ~access = Eio_context.run_on_owner_domain (fun () ->
  browser_reading (Lane_addon_exports.current_reading ~config ~access))
let browser_unapplied_reading ~config ~access = Eio_context.run_on_owner_domain (fun () ->
  match Hashtbl.find_opt Lane_addon_instance.managers (Lane_addon_instance.store_directory config) with
  | None -> []
  | Some m -> browser_unapplied m access)
let browser_services ~config ~access = (browser_service_reading ~config ~access).services
let browser_export_reading ~config ~access = Eio_context.run_on_owner_domain (fun () ->
  Lane_addon_exports.browser_reading_exports (Lane_addon_exports.current_reading ~config ~access))
(* Runs on the owner domain; both callers enter it through [with_tool_call_owner]. *)
let call_manager_browser_service m ~access ~(service:browser_service) ~command =
    let* ()=match command with
      | Browser_addon_wire.Retire | Download_claim _|Download_commit _|Download_release _ ->
          Error (Browser_addon_client.Unavailable "browser lifecycle and model ports belong to their host owner")
      | Snapshot|Upload_stage _|Upload_discard _|Poll _|Deliver _|Disconnect _|Issue _ -> Ok () in
    let* e,client=match Hashtbl.find_opt m.Lane_addon_instance.entries service.instance_id with
      | Some ({Lane_addon_instance.connection=Some connection;_} as e)
        when e.Lane_addon_instance.started && not e.Lane_addon_instance.stopping && Lane_addon_visibility.can_read access e.Lane_addon_instance.visibility
          && Lane_addon_tool_export.equal_owner connection.Lane_addon_instance.export_owner service.owner ->
          (match Lane_addon_instance.phase_of e,connection.Lane_addon_instance.worker.Lane_addon_instance.browser with
           | (Attached|Observing),Some client -> Ok (e,client)
           | Failed _,Some client when (match command with
               | Browser_addon_wire.Deliver _|Disconnect _|Upload_discard _ -> true
               | Snapshot|Retire|Upload_stage _|Download_claim _|Download_commit _|Download_release _|Poll _|Issue _ -> false) -> Ok (e,client)
           | (Attached|Observing|Failed _|Detaching|Detached),(None|Some _) ->
               Error (Browser_addon_client.Unavailable "original browser Add-on is unavailable"))
      | None|Some _ -> Error (Browser_addon_client.Unavailable "original browser Add-on was retired") in
    let* sw=match Eio_context.get_root_switch_opt () with
      | Some sw -> Ok sw
      | None -> Error (Browser_addon_client.Unavailable "browser Add-on background owner is unavailable") in
    (* A command that changes nothing (Browser_addon_wire.changes_nothing),
       such as a snapshot the host reads before it chooses a browser, leaves
       no effect whose outcome is unknown when its reply is lost; only its
       reader learns that it failed, and the worker keeps serving. *)
    let changes_nothing=Browser_addon_wire.changes_nothing command in
    let on_cancel_after_dispatch ()=match command with
      | Browser_addon_wire.Issue {only_if_idle=true;_} -> ()
      | Browser_addon_wire.Issue {only_if_idle=false;_} ->
        Browser_addon_client.revoke client;
        Lane_addon_tool_call.end_after_unknown_effect ~sw m e "browser call cancelled after dispatch; effect outcome unknown"
      | Snapshot|Retire|Upload_stage _|Upload_discard _|Download_claim _|Download_commit _|Download_release _|Poll _|Deliver _|Disconnect _ -> () in
    e.Lane_addon_instance.active_tool_calls<-e.Lane_addon_instance.active_tool_calls+1;
    Fun.protect ~finally:(fun () -> Lane_addon_instance_inputs.finish_tool_call m e 1) (fun () ->
      let result=Browser_addon_client.call client ~on_cancel_after_dispatch command in
      (match result with
       | Ok reply ->
           let changed=match reply with
             | Browser_addon_wire.Poll_result {state_id;_} -> Browser_addon_client.notice_poll_state client ~state_id
             | Issue_result _ -> not changes_nothing
             | Receipt -> (match command with Browser_addon_wire.Disconnect _ -> true
                 | Snapshot|Retire|Upload_stage _|Upload_discard _|Download_claim _|Download_commit _|Download_release _|Poll _|Deliver _|Issue _ -> false)
             | Snapshot_result _|Download_reply _|Service_refusal _ -> false in
           if changed && not e.Lane_addon_instance.stopping then Lane_addon_instance.wake e
       | Error (Browser_addon_client.Unavailable _) -> ()
       | Error (Browser_addon_client.Outcome_unknown detail) ->
           if not e.Lane_addon_instance.stopping && not changes_nothing then Lane_addon_instance_record.outcome_unknown m e detail);
      result)
let call_browser_service ~config ~access ~service ~command =
  Lane_addon_tool_call.with_tool_call_owner (fun () ->
    let root = Lane_addon_instance.store_directory config in
    match Hashtbl.find_opt Lane_addon_instance.managers root with
    | Some m -> call_manager_browser_service m ~access ~service ~command
    | None -> Error (Browser_addon_client.Unavailable "browser Add-on owner is unavailable"))
(* A consuming installation's [browser_document] source. The browser Add-on
   worker process holds the browser connections, so the read goes to the
   browser Add-on installation the source names. The answer and every refusal
   become the consuming worker's input, which can reach Keepers, so an unready
   installation is named by its caller rendering, never the operator's. *)
(* Whether the browser Add-on serving the bound client is the one a
   [browser_document] source names. Another installation serving the same
   client is not read in its place. As with [lane_output], the consumer's
   output must not reach more readers than the browser it reads. *)
type 'service document_service =
  | Document_service of 'service
  | No_browser_service
  | Another_installation_serves
  | Browser_narrower_than_consumer
let choose_document_service ~shared_storage ~visibility ~installation_id = function
  | None -> No_browser_service
  | Some (service, (installation : Lane_addon_tool_request_owner.installation), producer) ->
      let named = match installation with
        | Configuration id -> String.equal id installation_id
        | Manual _ -> false in
      if not named then Another_installation_serves
      else if Lane_addon_visibility.storage_input_allowed ~shared_storage producer && Lane_addon_visibility.visibility_covers visibility producer
      then Document_service service
      else Browser_narrower_than_consumer
(* A live document read uses the exact observed publisher. The same native
   identity conflict policy is used by public discovery and Page dispatch.
   At most one service publishes a route's client: two that list the same
   client are refused as a conflict. *)
let document_route_services ~services ~unready ~backend ~clients route =
  let live=List.filter (fun service -> Browser_addon_observation.serves_live (backend service)) services in
  let observed=List.map (fun service -> service,clients service) live in
  let identities=List.map (fun (service,observation) -> backend service,observation) observed
    @ List.map (fun backend -> backend,Browser_addon_observation.Unobserved_clients) unready in
  let knowledge=Browser_addon_observation.ego_identity_knowledge identities in
  match route with
  | Browser_lane.Live_route None -> (match knowledge,live with
      | Browser_addon_observation.Unknown_ego_identities,_ ->
          Error "live browser controller identities are incomplete; the document read requires an explicit observed non-Ego client"
      | Known_ego_identities,[] -> Ok None
      | Known_ego_identities,[service] -> Ok (Some service)
      | Known_ego_identities,_::_::_ -> Error "a live document read requires an explicit client when multiple workers are visible")
  | Live_route (Some client_id) ->
      let listed=List.concat_map (function
        | _,Browser_addon_observation.Observed_clients clients -> clients
        | _,Unobserved_clients -> []) observed in
      let conflicts=Browser_addon_observation.live_conflicts listed in
      (match List.find_opt (fun (client:Browser_lane.client_info) -> client.client_id=client_id) listed with
       | Some client ->
           let* ()=Browser_addon_observation.check_ego_identity knowledge client in
           (match List.find_opt (Browser_addon_observation.conflicts_with client) conflicts with
            | Some conflict -> Error (Browser_addon_observation.conflict_message conflict)
            (* No conflict names this client, so exactly one service lists it. *)
            | None -> Ok (List.find_map (function
                | service,Browser_addon_observation.Observed_clients clients
                  when List.exists (fun (client:Browser_lane.client_info) -> client.client_id=client_id) clients -> Some service
                | _,(Observed_clients _|Unobserved_clients) -> None) observed))
       | None -> Ok None)
let document_services m (reading : browser_reading) route =
  let clients (service : browser_service) = match Hashtbl.find_opt m.Lane_addon_instance.entries service.instance_id with
    | None -> Browser_addon_observation.Unobserved_clients
    | Some (e : Lane_addon_instance.entry) -> (match Browser_addon_observation.read e.Lane_addon_instance.output with
        | Ok published -> Browser_addon_observation.Observed_clients published.clients
        | Error _ -> Browser_addon_observation.Unobserved_clients) in
  let unready=List.filter_map (fun (source:Lane_addon_unready.t) -> match source.service with
    | Browser_service backend -> Some backend | Mcp_tools -> None) reading.unready in
  document_route_services ~services:reading.services ~unready ~backend:(fun (service : browser_service) -> service.backend)
    ~clients route
(* Why the named browser installation serves no document on this route: it is
   starting, failing or leaving; it is ready and lists no such client; or no
   installation this caller may read has that declaration id. *)
let named_browser_absence m (reading : browser_reading) ~installation_id =
  let named instance_id = match Hashtbl.find_opt m.Lane_addon_instance.entries instance_id with
    | Some ({Lane_addon_instance.configuration=Some owner;_} : Lane_addon_instance.entry) -> String.equal owner.Lane_addon_retained_binding.id installation_id
    | Some {Lane_addon_instance.configuration=None;_} | None -> false in
  match Lane_addon_unready.summary (List.filter (fun (unready : Lane_addon_unready.t) ->
      named unready.instance_id) reading.unready) with
  | Some summary -> summary
  | None ->
      if List.exists (fun (service : browser_service) -> named service.instance_id) reading.services
      then "browser Add-on installation " ^ installation_id ^ " does not serve the bound browser client"
      else "browser Add-on installation " ^ installation_id ^ " is not attached"
let read_browser_document m ~access ~visibility ~shared_storage ~installation_id ~route ~tab_id =
  Lane_addon_tool_call.with_tool_call_owner (fun () ->
    let reading=browser_reading (Lane_addon_instance.live_reading m access) in
    match document_services m reading route with
    | Error detail -> Error detail
    | Ok service ->
    let candidate=Option.bind service (fun (service:browser_service) ->
      Hashtbl.find_opt m.Lane_addon_instance.entries service.instance_id
      |> Option.map (fun (browser:Lane_addon_instance.entry) -> service, service.installation, browser.Lane_addon_instance.visibility)) in
    match choose_document_service ~shared_storage ~visibility ~installation_id candidate with
    | Document_service service ->
        (* The existing transport deadline; the worker never creates a
           session, selects another document or waits for a primary action. *)
        let command=Browser_addon_wire.Issue {route;verb=Browser_lane.Page_document {tab_id};
          actor=None;timeout_sec=Browser_lane.default_timeout_sec;only_if_idle=true} in
        (match call_manager_browser_service m ~access ~service ~command with
         | Ok (Browser_addon_wire.Issue_result (Ok answer)) -> Ok answer
         | Ok (Browser_addon_wire.Issue_result (Error error)) -> Error (Browser_lane.selection_error_message error)
         | Ok (Browser_addon_wire.Service_refusal {message;disposition=Browser_addon_wire.(Not_started|Outcome_unknown)}) ->
             Error message
         | Ok (Browser_addon_wire.(Snapshot_result _|Download_reply _|Poll_result _|Receipt)) ->
             Error "the browser Add-on answered the document read with another kind of reply"
         (* Transport detail names host sockets and exceptions; it goes to
            the operator log, and the reader gets the kind of failure. *)
         | Error (Browser_addon_client.Unavailable detail) ->
             Log.Misc.warn "Lane Add-on browser document read could not reach browser Add-on %s: %s"
               service.instance_id detail;
             Error "the browser Add-on could not be reached for the document read"
         | Error (Browser_addon_client.Outcome_unknown detail) ->
             Log.Misc.warn "Lane Add-on browser document read got no usable answer from browser Add-on %s: %s"
               service.instance_id detail;
             Error "the browser Add-on gave no usable answer to the document read")
    | No_browser_service -> Error (named_browser_absence m reading ~installation_id)
    | Another_installation_serves ->
        Error ("the bound browser client is served by a browser Add-on installation other than " ^ installation_id)
    | Browser_narrower_than_consumer when shared_storage -> Error Lane_addon_visibility.storage_input_error
    | Browser_narrower_than_consumer ->
        Error "the attached browser Add-on is visible to fewer readers than this installation's output, so its document is not read")
let browser_service_status ~config ~access ~instance_id = Eio_context.run_on_owner_domain (fun () ->
  let root = Lane_addon_instance.store_directory config in
  match Hashtbl.find_opt Lane_addon_instance.managers root with
  | None -> Browser_unavailable
  | Some m -> match Hashtbl.find_opt m.Lane_addon_instance.entries instance_id with
    | Some e when Lane_addon_visibility.can_read access e.Lane_addon_instance.visibility ->
        if e.Lane_addon_instance.stopping then Browser_retired else
        (match Lane_addon_instance.phase_of e with
         | Detaching|Detached -> Browser_retired
         | Failed _ ->
             (match e.Lane_addon_instance.connection with
              | Some connection when e.Lane_addon_instance.started ->
                  (match browser_service_of e connection with
                   | Some service -> Browser_refresh_needed service
                   | None -> Browser_unavailable)
              | None|Some _ -> Browser_unavailable)
         | Attached|Observing ->
             if not e.Lane_addon_instance.started then Browser_unavailable else
             match e.Lane_addon_instance.connection with
             | Some connection ->
                 (match browser_service_of e connection with
                  | Some service -> Browser_ready service
                  | None -> Browser_unavailable)
             | None -> Browser_unavailable)
    | Some _ -> Browser_unavailable
    | None ->
        (match Lane_addon_inventory.read_retained_binding m ~instance_id with
         | Error _ -> Browser_unavailable
         | Ok reading ->
             let named binding=Lane_addon_json.text binding.Lane_addon_retained_binding.binding_fields "instance_id"=Ok instance_id in
             if List.exists (fun fault -> fault.Lane_addon_retained_binding.fault_instance=Some instance_id) reading.Lane_addon_retained_binding.faults
             then Browser_unavailable else
             match List.filter named reading.Lane_addon_retained_binding.readable with
             | [binding] when Lane_addon_visibility.can_read access binding.Lane_addon_retained_binding.read_visibility ->
                 (match Lane_addon_retained_binding.lifecycle_of_fields binding.Lane_addon_retained_binding.binding_fields with
                  | Ok (Lifecycle.Detached _|Detaching _) -> Browser_retired
                  | Ok (Attached|Observing|Failed _) | Error _ -> Browser_unavailable)
             | []|[_]|(_::_::_) -> Browser_unavailable))

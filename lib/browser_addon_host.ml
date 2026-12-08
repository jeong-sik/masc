module R = Lane_addon_runtime
(* One browser service and its own browser command, if it advertises one.
   A service without it still serves its sources, so it is still counted
   when the host asks which service serves a source. *)
type served = { service : R.browser_service; export : R.tool_export option }
type t = {
  config : Workspace.config;
  access : Lane_addon_sources.access;
  principal : Lane_addon_call_context.principal;
  reserved : string list;
  services : served list;
}
open Result.Syntax
let nothing_attached="no browser Add-on is attached"
(* A declaration id and an issue are free text, and an issue may hold the
   punctuation this sentence joins with. Each is written as one JSON string so
   the reader can tell where it ends and how many there are. *)
let quoted text=Yojson.Safe.to_string (`String text)
(* What is said when no browser service serves: the installations that cannot
   serve now, or that nothing is attached, followed by what the last
   configuration pass recorded under each browser declaration that holds no
   installation. That list is read only here. The pass runs on the server's
   own schedule, so the answer says no restart is part of it. *)
let absent ~config ~access (reading:R.browser_reading) =
  let attached=match Lane_addon_unready.summary reading.unready with
    | Some reason -> reason
    | None -> nothing_attached in
  match R.browser_unapplied_reading ~config ~access with
  | [] -> attached
  | _::_ as unapplied -> Printf.sprintf
      "%s. %s. The server reads declarations again on its own schedule; no restart is involved"
      attached (String.concat ". " (List.map (fun (declaration:R.browser_unapplied) ->
        Printf.sprintf "Add-on declaration %s is not applied: %s" (quoted declaration.unapplied_id)
          (String.concat ", " (List.map quoted declaration.unapplied_issues))) unapplied))
(* Every browser service that serves now, each with its own export matched
   by instance and owner. No service at all is the only refusal here. *)
let connect ~config ~access ~principal ~reserved =
  let* ()=match principal with
    | Lane_addon_call_context.Anonymous -> Error (R.Host_refusal
        (Lane_addon_call_context.Rejected "browser calls require verified host authority"))
    | Keeper _|Authenticated_agent _|Host_actor _|Operator -> Ok () in
  let browser=R.browser_service_reading ~config ~access in
  let exports=R.browser_export_reading ~config ~access in
  let own (service:R.browser_service)=List.filter (fun (export:R.tool_export) ->
    export.instance_id=service.instance_id && export.tool.name=Browser_addon_tool.definition.name
    && Lane_addon_tool_export.equal_owner export.owner service.owner) exports in
  match browser.services with
  | [] -> Error (R.Unavailable (absent ~config ~access browser))
  | _::_ ->
    let services=List.map (fun service -> {service;export=match own service with
      | [export] -> Some export
      | []|_::_::_ -> None}) browser.services in
    Ok {config;access;principal;reserved;services}
(* A source is served by exactly one service or not at all: none, or two,
   leave that source alone unusable, and every other source is still chosen. *)
type backend_failure = No_service of Browser_lane.Backend.t | Several_services of Browser_lane.Backend.t
let backend_failure_message = function
  | No_service backend -> Printf.sprintf "no attached browser Add-on serves %s" (Browser_lane.Backend.to_wire backend)
  | Several_services backend -> Printf.sprintf
      "more than one attached browser Add-on serves %s, so it is not used until one is detached"
      (Browser_lane.Backend.to_wire backend)
let serves (served:served) backend=served.service.backend = backend
let for_backend t backend=match List.filter (fun served -> serves served backend) t.services with
  | [served] -> Ok served
  | [] -> Error (No_service backend)
  | _::_::_ -> Error (Several_services backend)
let call_served t (served:served) ~arguments = match served.export with
  | Some export -> Machine_addon_host.call ~principal:t.principal
      ~config:t.config ~access:t.access ~reserved:t.reserved ~export ~arguments
  | None -> Error (R.Unavailable "the browser Add-on serving this browser advertises no browser command")
let call t ~backend ~arguments = match for_backend t backend with
  | Ok served -> call_served t served ~arguments
  | Error failure -> Error (R.Unavailable (backend_failure_message failure))
let error_result ~start_time error =
  let class_,effect_disposition,detail=match error with
    | R.Unavailable detail -> Tool_result.Dependency_unavailable,Tool_result.Proven_pre_effect,detail
    | Outcome_unknown detail -> Tool_result.Runtime_failure,Tool_result.Effect_outcome_unknown,detail
    | Host_refusal refusal ->
        let class_,detail=match refusal with
          | Lane_addon_call_context.Rejected detail|Activity_disabled detail -> Tool_result.Workflow_rejection,detail
          | Unavailable detail|Activity_unobserved detail -> Tool_result.Dependency_unavailable,detail in
        class_,Tool_result.Proven_pre_effect,detail in
  Tool_result.make_err ~tool_name:Browser_addon_tool.definition.name ~start_time ~class_ ~effect_disposition detail
let snapshot_service ~config ~access ~service =
  let* reply=R.call_browser_service ~config ~access ~service ~command:Browser_addon_wire.Snapshot in
  match reply with
  | Browser_addon_wire.Snapshot_result value -> Ok value
  | Service_refusal {message;disposition=Not_started} -> Error (Browser_addon_client.Unavailable message)
  | Service_refusal {message;disposition=Outcome_unknown} -> Error (Browser_addon_client.Outcome_unknown message)
  | Download_reply _|Receipt|Issue_result _|Poll_result _ -> Error (Browser_addon_client.Outcome_unknown "unexpected browser snapshot reply")
let snapshot_of t (served:served) = snapshot_service ~config:t.config ~access:t.access ~service:served.service
let snapshot t ~backend = match for_backend t backend with
  | Ok served -> snapshot_of t served
  | Error failure -> Error (Browser_addon_client.Unavailable (backend_failure_message failure))
type snapshot_failure = Snapshot_unavailable of string | Snapshot_unreadable of string
(* Every caller-visible service's snapshot, read without choosing a browser or
   issuing a command. A worker that does not answer, answers unreadably or is
   not ready stays in the inventory as an issue instead of being left out. *)
let connection_inventory ~config ~access =
  let reading=R.browser_service_reading ~config ~access in
  match reading.services,reading.unready with
  | [],[] -> Error (Snapshot_unavailable (absent ~config ~access reading))
  | (_::_),_|[],(_::_) ->
    let module I=Browser_connection_inventory in
    let issues=List.map (fun (unready:Lane_addon_unready.t) ->
      I.Source_unready {instance_id=unready.instance_id;message=Lane_addon_unready.message unready}) reading.unready in
    let observations,issues=List.fold_left (fun (observations,issues) (service:R.browser_service) ->
      match snapshot_service ~config ~access ~service with
      | Error (Browser_addon_client.Unavailable detail|Outcome_unknown detail) ->
          Log.Misc.warn "Browser inventory could not read worker %s: %s" service.instance_id detail;
          observations,I.Source_unavailable {instance_id=service.instance_id;message="worker snapshot could not be read"}::issues
      | Ok value ->
        let decoded=let* _=Lane_addon_action.canonical value in Browser_addon_observation.decode_snapshot value in
        (match decoded with
         | Error message -> observations,I.Source_unreadable {instance_id=service.instance_id;message}::issues
         | Ok published -> {I.instance_id=service.instance_id;published}::observations,issues))
      ([],List.rev issues) reading.services in
    Ok (I.build ~observations:(List.rev observations) ~issues:(List.rev issues))
let published_of t served =
  match snapshot_of t served with
  | Error (Browser_addon_client.Unavailable detail|Outcome_unknown detail) -> Error (Snapshot_unavailable detail)
  | Ok value ->
    (let* _=Lane_addon_action.canonical value in Browser_addon_observation.decode_snapshot value)
    |> Result.map_error (fun detail -> Snapshot_unreadable detail)
(* What the host chooses from: each service's answer at the time of the
   request, asked side by side. A service that did not answer is left out of
   this choice only. Live clients are the clients of the services that serve
   a live source, with the service that listed each one. A worker answers only
   while it serves (decode_snapshot), so a live lane it reports is on. *)
type gathered = {
  published : Browser_addon_observation.published;
  selection : Browser_selection.snapshot;
  holders : (string * served) list;
  conflicts : Browser_addon_observation.live_conflict list;
  listed : Browser_lane.client_info list;
  incomplete : bool;
  ego_identities : Browser_addon_observation.ego_identity_knowledge;
  (* The live workers whose own snapshot reports an unavailable backend, each
     with that snapshot, so a lane-level recovery reaches the one worker that
     published the refusal. *)
  unavailable : (served * Browser_addon_observation.published) list;
}
(* [reach] names the services a request can go to; only those are asked, so
   a slow worker of another source does not hold the request up. Whether a
   live client is usable is judged among every service. *)
let gather t ~reach =
  let check_topology services=if List.exists (fun (service:R.browser_service) ->
    Browser_addon_observation.serves_live service.backend && not (List.exists (fun (served:served) ->
      served.service.instance_id=service.instance_id
      && Lane_addon_tool_export.equal_owner served.service.owner service.owner) t.services)) services
    then Error (Snapshot_unavailable "live browser services changed; reacquire the browser handle before selecting a Page")
    else Ok () in
  let current=R.browser_service_reading ~config:t.config ~access:t.access in
  let* ()=check_topology current.services in
  match List.filter reach t.services with
  | [] -> Error (Snapshot_unavailable "no attached browser Add-on serves the requested browser")
  | reached ->
  let answers=Eio.Fiber.List.map (fun served -> served,published_of t served) reached in
  (* Snapshot I/O yields to lifecycle reconciliation. Re-read once before
     selection so a newly ready or unready publisher cannot be omitted from
     the controller knowledge used below. This is not a lifecycle lease. *)
  let current=R.browser_service_reading ~config:t.config ~access:t.access in
  let* ()=check_topology current.services in
  match List.filter_map (fun (_,answer) -> Result.to_option answer) answers,answers with
  | [],(_,Error failure)::_ -> Error failure
  | [],((_,Ok _)::_|[]) -> Error (Snapshot_unavailable "no browser Add-on answered its snapshot")
  | _::_,_ ->
    let published=Browser_addon_observation.merge (List.map (fun ((served:served),answer) ->
      served.service.backend,Result.to_option answer) answers) in
    let live=List.filter_map (fun ((served:served),answer) -> match answer with
      | Ok (listed:Browser_addon_observation.published)
        when Browser_addon_observation.serves_live served.service.backend -> Some (served,listed)
      | Ok _|Error _ -> None) answers in
    let listed=List.concat_map (fun (_, (published:Browser_addon_observation.published)) -> published.clients) live in
    let conflicts=Browser_addon_observation.live_conflicts listed in
    let unready=List.filter_map (fun (unready:Lane_addon_unready.t) -> match unready.service with
      | Browser_service backend -> Some (backend,Browser_addon_observation.Unobserved_clients)
      | Mcp_tools -> None) current.unready in
    let identities=List.map (fun ((served:served),answer) -> served.service.backend,
      match answer with
      | Ok (published:Browser_addon_observation.published) -> Browser_addon_observation.Observed_clients published.clients
      | Error _ -> Browser_addon_observation.Unobserved_clients) answers @ unready in
    let ego_identities=Browser_addon_observation.ego_identity_knowledge identities in
    let incomplete=List.exists (fun (_,answer) -> Result.is_error answer) answers || unready<>[] in
    Ok {published;conflicts;listed;incomplete;ego_identities;
        unavailable=List.filter (fun (_, (listed:Browser_addon_observation.published)) -> listed.unavailable<>[]) live;
        selection={live_activity=(match live with [] -> Browser_lane.Unobserved | _::_ -> Browser_lane.Enabled);
          live_clients=published.clients;live_space_presence=published.space_presence};
        holders=List.concat_map (fun (served,(listed:Browser_addon_observation.published)) ->
          List.map (fun (client:Browser_lane.client_info) ->
            Browser_lane.client_id_to_string client.client_id,served) listed.clients) live}
let client_conflict gathered id =
  List.find_map (fun (client:Browser_lane.client_info) -> if client.client_id<>id then None else
    List.find_opt (Browser_addon_observation.conflicts_with client) gathered.conflicts) gathered.listed

let selection_snapshot t = gather t ~reach:(fun _ -> true) |> Result.map (fun gathered -> gathered.published,gathered.selection)
(* The service a chosen browser is run on. A client two services list cannot
   be told apart, so it is refused rather than sent to one of them. *)
let served_for gathered = function
  | Browser_selection.Connected (client:Browser_lane.client_info) ->
      let id=Browser_lane.client_id_to_string client.client_id in
      (match List.filter_map (fun (holder,served) -> if String.equal holder id then Some served else None) gathered.holders with
       | [served] -> Ok served
       | [] -> Error "no attached browser Add-on lists that browser client"
       | _::_::_ -> Error "more than one attached browser Add-on lists that browser client, so it is not used")
(* RFC-browser-ego-spaces 4.3. The runtime attaches the installation and
   waits for its worker; the connection it lists is read here, on a handle
   acquired after the attach so it holds the new service. A connection is
   answered only when it is its Space's one controller and every ego
   installation was observed: an installation that names a Space by its
   number is not known by name to the runtime, so a second controller of that
   Space is found here.

   Other installations come up and leave while this one is read: another
   caller opening another Space, a declaration applied. The reading waits
   for them to settle, and is taken again each time the installations are
   found changed after a reading that could not be answered. *)
type space_failure = Space_refused of string | Space_unavailable of string | Space_failed of string
type opened_space = { client : Browser_lane.client_info; already_open : bool; profile : string option }
let open_space ~config ~access ~principal ~reserved ~name ~profile =
  match principal with
  | Lane_addon_call_context.Anonymous -> Error (Space_refused "browser calls require verified host authority")
  | Keeper _|Authenticated_agent _|Host_actor _|Operator ->
  let installations ()=
    let reading=R.browser_service_reading ~config ~access in
    List.sort String.compare (List.map (fun (service:R.browser_service) -> service.instance_id) reading.services),
    List.sort String.compare (List.map (fun (unready:Lane_addon_unready.t) -> unready.instance_id) reading.unready) in
  let rec attempt ~replacing =
  let* opened=R.open_ego_space ~replacing ~config ~access ~name ~profile |> Result.map_error (function
    | R.Ego_space_not_started (R.Request_rejected detail) -> Space_refused detail
    | R.Ego_space_not_started (R.Runtime_failed detail) -> Space_unavailable detail
    | R.Ego_space_start_failed detail -> Space_failed detail) in
  (* What this call attached is removed when it cannot be answered. An
     installation that was already there is removed only as a second
     controller of its Space, and only when a caller opened it: the runtime
     leaves one the operator attached alone. *)
  let dropped ~second_controller detail=
    let removal=if not (opened.attached || second_controller) then "" else
      match R.abandon_ego_space ~config opened with
      | Ok true -> ". The installation a caller opened for it was removed"
      | Ok false -> ""
      | Error (R.Request_rejected reason|R.Runtime_failed reason) ->
          ". The installation a caller opened for it was not removed: " ^ reason in
    Error (Space_failed (Printf.sprintf "ego Space %s is not usable: %s%s" (quoted name) detail removal)) in
  let rec confirm () =
    R.await_ego_installations_settled ~config;
    let before=installations () in
    (* A reading that could not be answered while the installations changed
       under it says nothing about this Space. *)
    let again failure=if installations ()<>before then confirm () else failure () in
    match connect ~config ~access ~principal ~reserved with
    | Error (R.Unavailable _|Outcome_unknown _|Host_refusal _) ->
        again (fun () -> dropped ~second_controller:false "the browser services could not be read after it opened")
    | Ok host ->
      match gather host ~reach:(fun served -> Browser_addon_observation.serves_live served.service.backend) with
      | Error (Snapshot_unavailable detail|Snapshot_unreadable detail) ->
          again (fun () ->
            (* What a worker answered is the operator's to read, as in the
               connection inventory. *)
            Log.Misc.warn "Browser services could not be read after ego Space %s opened: %s" (quoted name) detail;
            dropped ~second_controller:false "its connection could not be read; the operator reads why in the server log")
      | Ok gathered ->
        let id (client:Browser_lane.client_info)=Browser_lane.client_id_to_string client.client_id in
        let mine=List.filter_map (fun (held,(served:served)) ->
          if String.equal served.service.instance_id opened.ego_service.instance_id then Some held else None) gathered.holders in
        (* Another service that lists the same connection adds a second
           record of it; that is a conflict of the one connection, found
           below, not a second connection. *)
        match List.sort_uniq (fun a b -> String.compare (id a) (id b))
                (List.filter (fun client -> List.mem (id client) mine) gathered.listed) with
        | [client] ->
            (match client_conflict gathered client.client_id with
             | Some conflict -> dropped ~second_controller:true
                 (Browser_addon_observation.conflict_message conflict
                  ^ "; BrowserTabs mode=connections lists the connection of the installation that keeps the Space")
             | None ->
               match Browser_addon_observation.check_ego_identity gathered.ego_identities client with
               | Error detail -> again (fun () -> dropped ~second_controller:false detail)
               | Ok () ->
                 (* An installation this caller does not read lists its Space
                    to others only, so it is not among the conflicts above. *)
                 match client.space with
                 | Some {Browser_lane.id;_}
                   when R.ego_space_declared_by_number ~config ~except:opened.ego_service.instance_id id ->
                     dropped ~second_controller:true (Printf.sprintf
                       "ego Space %d is declared by its number by another installation, and a Space has one controller; open a Space of another name" id)
                 | Some _|None -> Ok {client;already_open=not opened.attached;profile=opened.ego_profile})
        (* A Space that was finished, or that is gone from ego, leaves its
           installation serving no connection. The runtime replaces one a
           caller opened; asked once, so a new one that lists nothing either
           is an answer and not another round. *)
        | [] when not opened.attached && Option.is_none replacing && not gathered.incomplete ->
            attempt ~replacing:(Some opened.ego_service.instance_id)
        | [] -> again (fun () -> dropped ~second_controller:false "the installation that declares it lists no connection")
        | _::_::_ -> dropped ~second_controller:false "the installation that declares it lists more than one connection" in
  (* A caller that leaves before its connection is confirmed leaves an
     installation that may be a second controller of its Space. What this
     call attached is detached by the server. *)
  match confirm () with
  | answer -> answer
  | exception exn ->
      let backtrace=Printexc.get_raw_backtrace () in
      (if opened.attached then R.discard_ego_space ~config opened);
      Printexc.raise_with_backtrace exn backtrace in
  (* Neither a worker's start nor another installation's has a time limit of
     its own. The call is answered within the window a take_over is, the
     control that has a worker open its Space; past it the wait is cancelled,
     and the cancelled wait detaches what this call attached. *)
  let window=Browser_lane.reply_timeout_sec
    (Browser_lane.Page_act (Browser_lane.Action.Control Browser_lane.Action.Take_over)) in
  match Eio_context.get_clock_opt () with
  (* Without a clock the wait has no bound, so nothing is started. *)
  | None -> Error (Space_unavailable "an ego Space is opened only inside the running server, whose clock bounds the wait; nothing was started")
  | Some clock ->
    (* The window can run out in the very step the attempt finishes. The
       attempt is then not cancelled anywhere and nothing is detached, so
       its answer stands. *)
    let finished=ref None in
    match Eio.Time.with_timeout clock window (fun () ->
        let answer=attempt ~replacing:None in
        finished:=Some answer;
        Ok answer) with
    | Ok answer -> answer
    | Error `Timeout ->
      match !finished with
      | Some answer -> answer
      | None -> Error (Space_failed (Printf.sprintf
        "ego Space %s did not open within %.0f seconds, the window a take_over is answered in. What this call attached, if anything, is being detached. An ego installation that has not answered its start holds the others back; BrowserTabs mode=connections lists it"
        (quoted name) window))
type receipt = {binding:Browser_binding.t;data:Yojson.Safe.t;
  raw_result:Mcp_protocol.Mcp_types.tool_result}
let goal_space t ~goal_id = Browser_goal_space.find t.config ~goal_id
let goal_space_service t installation =
  match List.filter (fun (served:served) -> served.service.installation=installation) t.services with
  | [served] -> Ok served
  | [] -> Error (Browser_goal_space.Unavailable
      "the browser Add-on that published the Goal's Ego Space is not attached; no browser command was dispatched")
  | _::_::_ -> Error (Browser_goal_space.Conflict
      "multiple browser Add-ons publish the Goal's installation; no browser command was dispatched")
(* The binding names the installation whose service lists the connection, so
   a Space is bound only through the one service that serves it. *)
let bind_goal_space t ~goal_id ~client_id =
  let* gathered = gather t ~reach:(fun _ -> true) |> Result.map_error (function
    | Snapshot_unavailable detail -> Browser_goal_space.Unavailable detail
    | Snapshot_unreadable detail -> Browser_goal_space.Invalid detail) in
  let id=Browser_lane.client_id_to_string client_id in
  let holders=List.filter_map (fun (holder,(served:served)) ->
    if String.equal holder id then Some served else None) gathered.holders in
  let* ()=match client_conflict gathered client_id with
    | Some conflict -> Error (Browser_goal_space.Conflict (Browser_addon_observation.conflict_message conflict))
    | None -> Ok () in
  match List.find_opt (fun (client:Browser_lane.client_info) -> client.client_id=client_id) gathered.published.clients with
  | None -> Error (Browser_goal_space.Unavailable "clientId is not an observed browser connection")
  | Some {transport=Ego_task_space;space=None;_} ->
      Error (Browser_goal_space.Invalid "Goal Space binding requires an observed Ego Space connection")
  | Some ({transport=Browser_lane.Ego_task_space;space=Some space;_} as client) ->
    let* ()=Browser_addon_observation.check_ego_identity gathered.ego_identities client
      |> Result.map_error (fun detail -> Browser_goal_space.Unavailable detail) in
    match holders with
      | [served] ->
          let* _ = goal_space_service t served.service.installation in
          Browser_goal_space.bind t.config ~goal_id ~installation:served.service.installation
            ~space ~actor:(Lane_addon_call_context.actor_label t.principal)
      | [] -> Error (Browser_goal_space.Unavailable "no attached browser Add-on lists that browser client")
      | _::_::_ -> Error (Browser_goal_space.Conflict "more than one attached browser Add-on lists that browser client, so it is not used")
let route_arguments = function
  | Browser_lane.Live_route client -> ["lane",`String "live"] @
      (match client with None -> []|Some id -> ["clientId",`String (Browser_lane.client_id_to_string id)])
(* The worker states no browser identity; the receipt names the browser the
   host chose, in success and failure alike. *)
let stamp binding (result : Mcp_protocol.Mcp_types.tool_result) =
  match result.structured_content,Browser_binding.to_json binding with
  | Some (`Assoc fields),`Assoc identity ->
      let data=`Assoc (fields @ identity) in
      {result with structured_content=Some data;
        content=[Mcp_protocol.Mcp_types.TextContent {type_="text";text=Yojson.Safe.to_string data;annotations=None}]}
  | (None|Some _),_ -> result
let selection_detail ~clients error = `Assoc ["error",Browser_selection.error_to_json error;
  "clients",`List (List.map Browser_lane.client_json clients)]
(* Which Page action may run on a route that names no client. take_over alone
   may, on the live lane: the worker that published its Space as missing or
   user-owned is then the target, and it reads its own state again before it
   reopens or reclaims (see [resolve]). Every other control action names its
   client, and so does open_tab on lane=live; open_tab without a lane lets the
   host choose. The Keeper argument parser answers with this same rule. *)
let explicit_client_required =
  "live creation, control and Page management actions require an explicit observed clientId; \
   open_tab may leave out both lane and clientId to let the host choose, and take_over may leave out \
   clientId with lane=live to reopen or reclaim the Space its worker reported"
let act_route preference (action : Browser_lane.Action.t) =
  match preference,action with
  | Browser_selection.Exact (Browser_lane.Live_route None),Browser_lane.Action.Control Browser_lane.Action.Take_over -> Ok ()
  | Browser_selection.Exact (Browser_lane.Live_route None),
    (Browser_lane.Action.Open_tab _|Control (Hand_off|Space_status|List_spaces|Finish_space _|Wait_for_control _|Adopt_tab _|Release_tab _))
  | Automatic,Control (Hand_off|Take_over|Space_status|List_spaces|Finish_space _|Wait_for_control _|Adopt_tab _|Release_tab _) ->
      Error explicit_client_required
  | Exact (Live_route (Some _)),Control (Hand_off|Take_over|Space_status|List_spaces|Finish_space _|Wait_for_control _|Adopt_tab _|Release_tab _)
  | (Automatic|Exact (Live_route _)),(Open_tab _|On_tab _) -> Ok ()
(* A second controller of an Ego Space matters to a command that acts in that
   Space. The Profile and Space listing reads the browser's own lists through
   the connection and acts in no Space. *)
let acts_in_space = function
  | Browser_lane.Page_act (Browser_lane.Action.Control Browser_lane.Action.List_spaces) -> false
  | Browser_lane.Tabs_list|Page_read _|Page_document _|Page_downloads _|Page_cookies _|Page_network _|Page_console _
  | Page_capture _|Page_scene _|Page_snapshot _|Page_native_workflow _|Page_interact _|Page_goto _|Page_elements _
  | Page_context _
  | Page_act (Open_tab _|On_tab _
    |Control (Hand_off|Take_over|Space_status|Finish_space _|Wait_for_control _|Adopt_tab _|Release_tab _)) -> true
(* Choose from the worker's snapshot, then run the command once on the chosen
   route. A refusal after the snapshot is returned as the worker gave it; the
   host never sends the command to another browser. *)
let resolve ?goal_space ~required_actions t ~preference verb ~start_time =
  let fail ?metadata ?(data=`Null) ~class_ ~effect_disposition message =
    Error (Tool_result.make_err ~tool_name:Browser_addon_tool.definition.name ~start_time
      ?metadata ~data ~class_ ~effect_disposition message) in
  let refuse ?data detail=fail ?data ~class_:Tool_result.Workflow_rejection ~effect_disposition:Tool_result.Proven_pre_effect detail in
  let unchosen ~clients error=refuse ~data:(selection_detail ~clients error) (Browser_selection.error_message error) in
  let* ()=match verb,required_actions with
    | Browser_lane.Tabs_list,_ -> Ok ()
    | (Page_read _|Page_document _|Page_downloads _|Page_cookies _|Page_network _|Page_console _|Page_capture _|Page_scene _|Page_snapshot _|Page_native_workflow _|Page_interact _
      | Page_goto _|Page_elements _|Page_act _|Page_context _),[] -> Ok ()
    | (Page_read _|Page_document _|Page_downloads _|Page_cookies _|Page_network _|Page_console _|Page_capture _|Page_scene _|Page_snapshot _|Page_native_workflow _|Page_interact _
      | Page_goto _|Page_elements _|Page_act _|Page_context _),_::_ ->
        refuse "requiredActions applies only to initial tab discovery" in
  let* ()=match verb with
    | Browser_lane.Page_act action ->
        (match act_route preference action with Ok () -> Ok () | Error detail -> refuse detail)
    | Tabs_list|Page_read _|Page_document _|Page_downloads _|Page_cookies _|Page_network _|Page_console _|Page_capture _|Page_scene _|Page_snapshot _|Page_native_workflow _|Page_interact _
    | Page_goto _|Page_elements _|Page_context _ -> Ok () in
  match preference,required_actions with
    | Browser_selection.Exact (Browser_lane.Live_route None),[]
      when (match verb with
            | Browser_lane.Page_act action -> Browser_lane.Action.is_take_over action
            |Browser_lane.Tabs_list
            |Browser_lane.Page_read _|Page_document _|Page_downloads _|Page_cookies _|Page_network _|Page_console _
            | Page_capture _|Page_scene _|Page_snapshot _
            |Browser_lane.Page_native_workflow _|Page_interact _|Page_goto _|Page_elements _
            |Browser_lane.Page_context _ -> false) ->
      (* The route names no client because the lane has none: the worker
         that published the user-owned refusal or the missing Space is the
         target, and it checks its own state again before it recovers the
         Space. A worker that did
         not answer its snapshot does not join this choice: the target is
         the one refuser that did answer, and its own gate re-reads the
         refusal, so an unobserved second refuser can only stay unclaimed
         and visible, never be claimed by mistake. *)
      (match gather t ~reach:(fun (served:served) ->
         Browser_addon_observation.serves_live served.service.backend) with
       | Error (Snapshot_unavailable detail) ->
           fail ~class_:Tool_result.Dependency_unavailable ~effect_disposition:Tool_result.Proven_pre_effect
             ("browser snapshot is unavailable; no browser command was dispatched: " ^ detail)
       | Error (Snapshot_unreadable detail) ->
           fail ~class_:Tool_result.Runtime_failure ~effect_disposition:Tool_result.Proven_pre_effect
             ("browser snapshot is unreadable; no browser command was dispatched: " ^ detail)
       | Ok gathered ->
         (match gathered.unavailable with
          | [served,_] ->
              Ok (Browser_binding.of_lane
                {Browser_selection.route=Browser_lane.Live_route None;reason=Browser_selection.Explicit_browser},
                served)
          | [] ->
              refuse "take_over with lane=live and no clientId recovers an ego task space a worker reports as user-owned or missing; no live worker reports one"
          | _::_::_ ->
              refuse "more than one live worker reports an unavailable ego task space; inspect the inventory issues"))
    | (Automatic|Exact (Live_route _)),_ ->
      let reach=match preference with
        | Browser_selection.Automatic -> (fun _ -> true)
        | Exact (Browser_lane.Live_route _) ->
            (fun (served:served) -> Browser_addon_observation.serves_live served.service.backend) in
      let* gathered=match gather t ~reach with
        | Ok value -> Ok value
        | Error (Snapshot_unavailable detail) -> fail ~class_:Tool_result.Dependency_unavailable
            ~effect_disposition:Tool_result.Proven_pre_effect
            ("browser snapshot is unavailable; no browser command was dispatched: " ^ detail)
        | Error (Snapshot_unreadable detail) -> fail ~class_:Tool_result.Runtime_failure
            ~effect_disposition:Tool_result.Proven_pre_effect
            ("browser snapshot is unreadable; no browser command was dispatched: " ^ detail) in
      let published=gathered.published and snapshot=gathered.selection in
      let* ()=match preference,goal_space with
        | Browser_selection.Automatic,None when gathered.incomplete ->
            fail ~class_:Tool_result.Dependency_unavailable ~effect_disposition:Tool_result.Proven_pre_effect
              "browser worker observations are incomplete; no automatic browser fallback was dispatched"
        | (Automatic|Exact (Browser_lane.Live_route _)),(None|Some _) -> Ok () in
      (* A Goal Space resolves only among the connections the service of its
         own installation lists; the chosen client then meets the same
         native identity conflict refusal as an explicit one. *)
      let* preference=match goal_space with
        | None -> Ok preference
        | Some (binding:Browser_goal_space.t) ->
          (let* owner=goal_space_service t binding.installation in
           let listed=List.filter (fun (client:Browser_lane.client_info) ->
             let id=Browser_lane.client_id_to_string client.client_id in
             List.exists (fun (holder,(served:served)) -> String.equal holder id
               && String.equal served.service.instance_id owner.service.instance_id
               && Lane_addon_tool_export.equal_owner served.service.owner owner.service.owner)
               gathered.holders) gathered.listed in
           Browser_goal_space.resolve binding ~installation:owner.service.installation listed)
          |> Result.map (fun client_id -> Browser_selection.Exact (Browser_lane.Live_route (Some client_id)))
          |> Result.map_error (fun error -> Tool_result.make_err
              ~tool_name:Browser_addon_tool.definition.name ~start_time
              ~class_:Tool_result.Workflow_rejection ~effect_disposition:Tool_result.Proven_pre_effect
              (Browser_goal_space.error_message error)) in
      let* ()=match preference with
        | Exact (Browser_lane.Live_route (Some id)) ->
            (match client_conflict gathered id with
             | Some conflict -> refuse (Browser_addon_observation.conflict_message conflict)
             | None -> Ok ())
        | Automatic ->
            (match gathered.conflicts with
             | conflict::_ -> refuse (Browser_addon_observation.conflict_message conflict)
             | [] -> Ok ())
        | Exact (Browser_lane.Live_route None) -> Ok () in
      let* selected=Browser_selection.choose ~required_actions ~verb ~bound:(Browser_selection.bound verb) ~snapshot preference
        |> Result.fold ~ok:Result.ok ~error:(unchosen ~clients:published.clients) in
      let* browser=Browser_selection.target ~verb ~snapshot selected.route
        |> Result.fold ~ok:Result.ok ~error:(fun error -> refuse (Browser_lane.selection_error_message error)) in
      let* ()=match browser with
        | Browser_selection.Connected client ->
            if acts_in_space verb then
              Browser_addon_observation.check_ego_identity gathered.ego_identities client
              |> Result.map_error (fun detail -> Tool_result.make_err
                  ~tool_name:Browser_addon_tool.definition.name ~start_time
                  ~class_:Tool_result.Dependency_unavailable ~effect_disposition:Tool_result.Proven_pre_effect detail)
            else Ok () in
      let* ()=Browser_selection.require required_actions browser
        |> Result.fold ~ok:Result.ok ~error:(unchosen ~clients:published.clients) in
      let* served=served_for gathered browser |> Result.fold ~ok:Result.ok ~error:refuse in
      Ok (Browser_binding.of_browser selected browser,served)
(* Run the command once on the chosen service and route. *)
let invoke ?upload_id t served binding verb ~start_time =
  let grant=match upload_id with None -> []|Some id -> ["uploadId",`String id] in
  match call_served t served ~arguments:(`Assoc (route_arguments (Browser_binding.selected binding).route @ grant
      @ ["command",Browser_lane.verb_json verb])) with
  | Error error -> Error (error_result ~start_time error)
  | Ok result -> Ok (binding,stamp binding result)
let dispatch ?upload_id ~required_actions t ~preference verb ~start_time =
  let* binding,served=resolve ~required_actions t ~preference verb ~start_time in
  invoke ?upload_id t served binding verb ~start_time
(* The public command shape: a missing lane leaves the choice to the host. *)
let parse_command json =
  let* fields=match json with
    | `Assoc fields when List.for_all (fun (key,_) -> List.mem key ["lane";"clientId";"command";"requiredActions";"uploadId"]) fields
        && List.length fields=List.length (List.sort_uniq String.compare (List.map fst fields)) -> Ok fields
    | _ -> Error "browser command accepts only lane, clientId, command, requiredActions and uploadId" in
  let* client=match List.assoc_opt "clientId" fields with
    | None -> Ok None
    | Some (`String raw) -> Browser_lane.client_id_of_string raw |> Result.map Option.some
    | Some _ -> Error "clientId must be a canonical browser UUID" in
  let* preference,route=match List.assoc_opt "lane" fields,client with
    | None,None -> Ok (Browser_selection.Automatic,Browser_lane.Live_route None)
    | (None|Some (`String "live")),Some client ->
        let route=Browser_lane.Live_route (Some client) in Ok (Browser_selection.Exact route,route)
    | Some (`String "live"),None -> Ok (Browser_selection.Exact (Browser_lane.Live_route None),Browser_lane.Live_route None)
    | Some _,(None|Some _) -> Error "lane must name a browser backend; clientId belongs only to live" in
  let* raw=Option.to_result ~none:"command is required" (List.assoc_opt "command" fields) in
  let* verb=Browser_addon_wire.verb_of_json ~route raw in
  let* required_actions=match List.assoc_opt "requiredActions" fields with
    | None -> Ok []
    | Some value -> Browser_capabilities.parse_required_actions value in
  let* upload_id=match List.assoc_opt "uploadId" fields with
    | None -> Ok None
    | Some (`String raw) -> let* id=Browser_lane.client_id_of_string raw in Ok (Some (Browser_lane.client_id_to_string id))
    | Some _ -> Error "uploadId must be a canonical host grant UUID" in
  Ok (preference,verb,required_actions,upload_id)
let command t ~arguments =
  let start_time=Tool_timing.start () in
  match parse_command arguments with
  | Error detail -> Error (Tool_result.make_err ~tool_name:Browser_addon_tool.definition.name ~start_time
      ~class_:Tool_result.Workflow_rejection ~effect_disposition:Tool_result.Proven_pre_effect detail)
  | Ok (preference,verb,required_actions,upload_id) ->
      dispatch ?upload_id ~required_actions t ~preference verb ~start_time |> Result.map snd
let issue ?goal_space ?upload_paths ?(required_actions=[]) t ~preference verb =
  let start_time=Tool_timing.start () in
  let fail ?metadata ?(data=`Null) ~class_ ~effect_disposition message =
    Error (Tool_result.make_err ~tool_name:Browser_addon_tool.definition.name ~start_time
      ?metadata ~data ~class_ ~effect_disposition message) in
  let initial=match preference,verb with
    | Browser_selection.Automatic,Browser_lane.Tabs_list -> true
    | (Automatic|Exact (Live_route _)),
      (Tabs_list|Page_read _|Page_document _|Page_downloads _|Page_cookies _|Page_network _|Page_console _
      | Page_capture _|Page_scene _|Page_snapshot _
      |Page_native_workflow _|Page_interact _|Page_goto _|Page_elements _|Page_act _|Page_context _) -> false in
  let* ()=match goal_space with
    | None -> Ok ()
    | Some _ when initial -> Ok ()
    | Some _ -> fail ~class_:Tool_result.Workflow_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        "Goal Space defaults apply only to initial automatic discovery" in
  let upload=match verb with
    | Browser_lane.Page_act (Browser_lane.Action.On_tab {interaction=Upload {paths;_};_}) -> Some paths
    | Tabs_list|Page_read _|Page_document _|Page_downloads _|Page_cookies _|Page_network _|Page_console _|Page_capture _|Page_scene _|Page_snapshot _|Page_interact _|Page_native_workflow _
    | Page_goto _|Page_elements _
    |Page_act (Open_tab _|Control _|On_tab {interaction=Close_tab|Back|Forward|Reload|Stop_loading|Accept_dialog _|Dismiss_dialog|Set_cookie _|Delete_cookie _|Set_emulation _|Clear_emulation|Block_requests _|Unblock_requests;_})
    |Page_context _ -> None in
  (* The grant is staged for the exact route the command goes to: a live
     connection the worker runs, which the selection names. *)
  let preparation=match upload,upload_paths,preference with
    | None,None,_ -> Ok None
    | Some paths,Some supplied,Browser_selection.Exact (Browser_lane.Live_route (Some _) as route)
        when paths=supplied && Browser_lane.Upload_lease.pending ~paths ->
        Ok (Some (Uuidm.(to_string (v4_gen (Random.State.make_self_init ()) ())),route))
    | (None|Some _),(None|Some _),(Browser_selection.Automatic|Exact (Live_route _)) ->
        Error "upload requires an exact pending host snapshot batch and an explicit live browser" in
  let* upload_id=match preparation with
    | Ok id -> Ok id | Error detail -> fail ~class_:Tool_result.Workflow_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect detail in
  (* The browser is chosen first, so the grant is staged on, and discarded
     from, the service the command then goes to. *)
  let* binding,served=resolve ?goal_space ~required_actions t ~preference verb ~start_time in
  let discard ()=Option.iter (fun (id,_) -> Eio.Cancel.protect (fun () ->
    ignore (R.call_browser_service ~config:t.config ~access:t.access ~service:served.service
      ~command:(Browser_addon_wire.Upload_discard id)))) upload_id in
  Fun.protect ~finally:discard (fun () ->
  let* ()=match upload_id with
    | None -> Ok ()
    | Some (id,route) ->
      match R.call_browser_service ~config:t.config ~access:t.access ~service:served.service
        ~command:(Browser_addon_wire.Upload_stage {id;actor=Lane_addon_call_context.actor_label t.principal;
          route;verb}) with
      | Ok Browser_addon_wire.Receipt -> Ok ()
      | Ok (Browser_addon_wire.Snapshot_result _|Download_reply _|Poll_result _|Issue_result _|Service_refusal _) ->
        fail ~class_:Tool_result.Runtime_failure ~effect_disposition:Tool_result.Proven_pre_effect
          "worker upload staging was refused; no browser command was dispatched"
      | Error error -> fail ~class_:Tool_result.Dependency_unavailable ~effect_disposition:Tool_result.Proven_pre_effect
          (match error with Browser_addon_client.Unavailable detail|Outcome_unknown detail -> detail) in
  let* binding,result=invoke ?upload_id:(Option.map fst upload_id) t served binding verb ~start_time in
  let raw=Mcp_protocol.Mcp_types.tool_result_to_yojson result in
  if result.is_error=Some true then
    let class_,effect_disposition=Lane_addon_tool_result.failure result in
    let lead=match effect_disposition with
      | Tool_result.Proven_pre_effect -> "Browser command was refused before any effect. "
      | Tool_result.Proven_post_effect -> "Browser command failed after part of its effect; inspect its receipt before further input. "
      | Tool_result.Effect_outcome_unknown -> "Browser command failed and its effect is unknown; inspect its receipt before further input. " in
    fail ?metadata:result._meta ~data:raw ~class_ ~effect_disposition
      (lead ^ Agent_core.Mcp.text_of_tool_result result)
  else
  let decode ()=
    let* value=Option.to_result ~none:"browser command lacks structured content" result.structured_content in
    let* _=Lane_addon_action.canonical value in
    let* fields=match value with `Assoc fields -> Ok fields|_ -> Error "browser command receipt must be an object" in
    let identity_keys=["browserSelection";"browserConnection"] in
    let* reply=Browser_addon_wire.reply_of_json (`Assoc (List.filter (fun (key,_) -> not (List.mem key identity_keys)) fields)) in
    match reply with
    | Browser_addon_wire.Issue_result (Ok (Browser_lane.Answered (`Assoc payload))) ->
        (match List.assoc_opt "ok" payload,List.assoc_opt "data" payload with
         | Some (`Bool true),Some data -> Ok {binding;data;raw_result=result}
         | (None|Some _),(None|Some _) -> Error "browser success receipt lacks ok/data")
    | Issue_result (Ok (Answered _|Lane_absent|Timed_out|Refused _|Rejected_before_effect _)|Error _)
    | Service_refusal _|Receipt|Snapshot_result _|Download_reply _|Poll_result _ -> Error "unexpected successful browser command receipt" in
  match decode () with
  | Ok receipt -> Ok receipt
  | Error detail -> fail ?metadata:result._meta ~data:raw ~class_:Tool_result.Runtime_failure
      ~effect_disposition:Tool_result.Effect_outcome_unknown detail)

(* The browser's Profiles and task spaces are the same whichever ego
   connection reads them, so one is asked, once. Calls to one worker go out
   one at a time, and a command such as wait_for_control has no end of its
   own, so the listing is sent only to a connection the snapshot shows with
   no command in flight. With none it is refused at once: nothing bounds the
   wait behind another call, and a call given up after it was sent stops its
   installation. The choice is made before the command is sent and is not a
   retry: a connection that refuses or times out is not followed by another.
   The rows are the worker's; this adds to each Space the connection that
   serves it for this caller, which only the host's snapshot knows. *)
let no_ego_connection =
  "no ego browser connection is observed, so the browser's Profiles and task spaces cannot be listed; \
   BrowserTabs mode=connections says what is connected and what could not be read"
let no_free_ego_connection =
  "every ego browser connection is answering another command now, and the listing is read only through one that is \
   not; nothing was sent. Ask again, or open a task space of your own with BrowserAct open_space: the listing is \
   then read through its connection"
let list_spaces t =
  let start_time=Tool_timing.start () in
  let fail ~class_ ~effect_disposition message =
    Error (Tool_result.make_err ~tool_name:Browser_addon_tool.definition.name ~start_time
      ~class_ ~effect_disposition message) in
  let* published=match selection_snapshot t with
    | Ok (published,_) -> Ok published
    | Error (Snapshot_unavailable detail) -> fail ~class_:Tool_result.Dependency_unavailable
        ~effect_disposition:Tool_result.Proven_pre_effect detail
    | Error (Snapshot_unreadable detail) -> fail ~class_:Tool_result.Runtime_failure
        ~effect_disposition:Tool_result.Proven_pre_effect detail in
  let ego=List.filter (fun (client:Browser_lane.client_info) -> match client.transport with
    | Browser_lane.Ego_task_space -> true) published.clients in
  let idle (client:Browser_lane.client_info)=
    let id=Browser_lane.client_id_to_string client.client_id in
    List.exists (function
      | `Assoc fields ->
        (match List.assoc_opt "clientId" fields,List.assoc_opt "interactions" fields with
         | Some (`String row_id),Some (`List []) -> String.equal row_id id
         | (None|Some _),(None|Some _) -> false)
      | _ -> false) published.client_rows in
  match ego,List.filter idle ego with
  | [],_ -> fail ~class_:Tool_result.Workflow_rejection ~effect_disposition:Tool_result.Proven_pre_effect no_ego_connection
  | _::_,[] -> fail ~class_:Tool_result.Dependency_unavailable ~effect_disposition:Tool_result.Proven_pre_effect
      no_free_ego_connection
  | _::_,(asked:Browser_lane.client_info)::_ ->
    (* The listing has no effect to inspect, whatever became of it. *)
    let* receipt=issue t ~preference:(Browser_selection.Exact (Browser_lane.Live_route (Some asked.client_id)))
        (Browser_lane.Page_act (Browser_lane.Action.Control Browser_lane.Action.List_spaces))
      |> Result.map_error (fun result -> Tool_result.make_err
        ~tool_name:Browser_addon_tool.definition.name ~start_time
        ~class_:(match Tool_result.failure_class result with
          | Some class_ -> class_ | None -> Tool_result.Runtime_failure)
        ~effect_disposition:Tool_result.Proven_pre_effect
        ("the browser's Profiles and task spaces were not listed; the read changes nothing, so it can be asked again. "
         ^ Tool_result.message result)) in
    let serving id=List.find_map (fun (client:Browser_lane.client_info) -> match client.space with
      | Some (space:Browser_lane.ego_space) when space.id=id -> Some client.client_id
      | Some _|None -> None) published.clients in
    let with_connection = function
      | `Assoc fields ->
        (match List.assoc_opt "id" fields with
         | Some (`Int id) -> Ok (`Assoc (fields @ ["clientId",(match serving id with
             | Some client_id -> `String (Browser_lane.client_id_to_string client_id)
             | None -> `Null)]))
         | Some _|None -> Error "a listed task space has no number")
      | _ -> Error "a listed task space is not an object" in
    (* A list the worker could not read is null, with its reason among the
       issues; rows it could not read are set aside under their own names. *)
    let listed=match receipt.data with
      | `Assoc fields ->
        let rows_or_null name = match List.assoc_opt name fields with
          | Some (`List rows) -> Ok (Some rows)
          | Some `Null -> Ok None
          | Some _|None -> Error (name ^ " is neither a list nor null") in
        let rows name = match List.assoc_opt name fields with
          | Some (`List rows) -> Ok rows
          | Some _|None -> Error (name ^ " is not a list") in
        let* profiles=rows_or_null "profiles" in
        let* spaces=rows_or_null "spaces" in
        let* spaces=match spaces with
          | None -> Ok None
          | Some spaces ->
            List.fold_right (fun space rows -> let* rows=rows in let* row=with_connection space in Ok (row::rows))
              spaces (Ok [])
            |> Result.map Option.some in
        let* unreadable_profiles=rows "unreadableProfiles" in
        let* unreadable_spaces=rows "unreadableSpaces" in
        let* issues=rows "issues" in
        let list_or_null = function Some rows -> `List rows | None -> `Null in
        Ok ["profiles",list_or_null profiles;"spaces",list_or_null spaces;
          "unreadableProfiles",`List unreadable_profiles;"unreadableSpaces",`List unreadable_spaces;
          "issues",`List issues]
      | _ -> Error "the listing is not an object" in
    match listed with
    | Ok lists -> Ok (`Assoc (lists @ [
        "readThrough",`Assoc ["clientId",`String (Browser_lane.client_id_to_string asked.client_id);
          "space",(match asked.space with
            | Some (space:Browser_lane.ego_space) -> `Assoc ["id",`Int space.id;"name",`String space.name]
            | None -> `Null)]]))
    | Error detail -> fail ~class_:Tool_result.Runtime_failure ~effect_disposition:Tool_result.Proven_pre_effect
        ("the worker listed the browser's Profiles and task spaces in a shape this server cannot read: " ^ detail)

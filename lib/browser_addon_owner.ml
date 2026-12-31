module B = Browser_lane
module W = Browser_addon_wire

type phase = Serving | Retired
type ego_recovered = Reclaimed of {space_id:int; space_name:string} | Reopening of {space:string}
type cleanup = (unit, string) result Eio.Lazy.t
type ego_space = {
  space_observation : unit -> Browser_ego_space_observation.t option;
  space_presence : unit -> Browser_ego_space_observation.presence;
}
type t = {
  incarnation : string;
  gate : Eio.Mutex.t;
  mutable phase : phase;
  mutable clients : B.client_id list;
  (* The live connections this worker runs, one per transport. *)
  mutable live : (B.live_transport * cleanup) list;
  mutable ego_space : (B.client_id * ego_space) option;
  mutable unavailable : Browser_addon_observation.unavailable list;
  (* Recovers the ego Space the worker published as unavailable: receives
     that record, answers with the Space it reclaimed, the name it is opening
     again, or why neither happened and whether a claim may have run. Set by
     the live ego backend between cycles; one recovery runs at a time. *)
  mutable ego_recovery : (Browser_addon_observation.unavailable -> (ego_recovered, Browser_outcome_laws.told * string) result) option;
  mutable ego_claim_active : bool;
  mutable uploads : Browser_addon_uploads.t option;
  mutable downloads : Browser_addon_downloads.t option;
  retired : unit Eio.Promise.t;
  retire : unit Eio.Promise.u;
}
let process_claimed = Atomic.make false
let incarnation t = t.incarnation
let is_retired t = match t.phase with Serving -> false | Retired -> true
let create ~incarnation =
  match B.client_id_of_string incarnation with
  | Error message -> Error message
  | Ok _ ->
    if not (Atomic.compare_and_set process_claimed false true) then
      Error "a browser owner already exists in this process"
    else
      let retired, retire = Eio.Promise.create () in
      let t = {incarnation;gate=Eio.Mutex.create ();phase=Serving;clients=[];live=[];ego_space=None;unavailable=[];ego_recovery=None;ego_claim_active=false;uploads=None;downloads=None;retired;retire} in
      B.install_activity_observer (Some (fun lane -> match t.phase,lane with
        | Serving,B.Lane_name.Live -> B.Enabled
        | Retired,B.Lane_name.Live -> B.Disabled));
      Ok t
let refusal disposition message = W.Service_refusal {message;disposition}
let admission t incarnation =
  if not (String.equal t.incarnation incarnation) then Error (refusal W.Not_started "wrong browser worker incarnation")
  else match t.phase with Serving -> Ok () | Retired -> Error (refusal W.Not_started "browser worker is retired")
let with_admission t incarnation run =
  Eio.Mutex.use_rw ~protect:true t.gate (fun () ->
    Result.bind (admission t incarnation) (fun () -> run ()))
let snapshot t = `Assoc ([
  "state",`String (match t.phase with Serving -> "serving" | Retired -> "retired");
  "clients",`List (List.map (fun (client : B.client_info) ->
    let space_observation,space_presence=match t.ego_space with
      | Some (client_id,ego_space) when client_id=client.client_id ->
        ego_space.space_observation (),Some (ego_space.space_presence ())
      | None|Some _ -> None,None in
    Browser_addon_observation.publish_client client ~space_observation ~space_presence) (B.connected_clients ()))]
  @ (match t.unavailable with [] -> [] | items ->
      ["unavailable",`List (List.map Browser_addon_observation.unavailable_to_json items)]))
let mark_ego_unavailable t record =
  (* What is published is what the other side reads, so a record it cannot
     read is refused here. *)
  let readable = Browser_addon_observation.(unavailable_of_json (unavailable_to_json record)) in
  Eio.Mutex.use_rw ~protect:true t.gate (fun () -> match t.phase, t.unavailable with
    | Retired,_ -> Error "browser owner is retired"
    | Serving,_ :: _ -> Error "ego unavailability is already published"
    | Serving,[] -> Result.map (fun record -> t.unavailable <- [record]) readable)
let clear_ego_unavailable t =
  Eio.Mutex.use_rw ~protect:true t.gate (fun () ->
    t.unavailable <- [])
let attach_ego_recovery t claim =
  Eio.Mutex.use_rw ~protect:true t.gate (fun () -> match t.phase, t.ego_recovery with
    | Retired,_ -> Error "browser owner is retired"
    | Serving,Some _ -> Error "ego recovery is already attached"
    | Serving,None -> t.ego_recovery <- Some claim; Ok ())
let detach_ego_recovery t =
  Eio.Mutex.use_rw ~protect:true t.gate (fun () ->
    t.ego_recovery <- None)
let attach_uploads t uploads =
  Eio.Mutex.use_rw ~protect:true t.gate (fun () -> match t.phase,t.uploads with
    | Retired,_ -> Error "browser owner is retired"
    | Serving,Some _ -> Error "browser upload broker is already attached"
    | Serving,None -> t.uploads<-Some uploads;Ok ())
let admitted_uploads t incarnation = with_admission t incarnation (fun () ->
  match t.uploads with Some uploads -> Ok uploads
    | None -> Error (refusal W.Not_started "browser upload broker is unavailable"))
let cleanup_uploads t = match t.uploads with
  | None -> Ok ()
  | Some uploads -> Systhread_host.run ~label:__FUNCTION__ (fun () -> Browser_addon_uploads.cleanup uploads)
let attach_downloads t downloads =
  Eio.Mutex.use_rw ~protect:true t.gate (fun () -> match t.phase,t.downloads with
    | Retired,_ -> Error "browser owner is retired"
    | Serving,Some _ -> Error "browser download broker is already attached"
    | Serving,None -> t.downloads<-Some downloads;Ok ())
let publish_download t path = match t.phase,t.downloads with
  | Retired,_ -> Error "browser download broker is retired"
  | Serving,None -> Error "browser download broker is unavailable"
  | Serving,Some downloads -> Browser_addon_downloads.publish downloads path
let cleanup_downloads t = match t.downloads with
  | None -> Ok ()
  | Some downloads -> Systhread_host.run ~label:__FUNCTION__ (fun () -> Browser_addon_downloads.cleanup downloads)
let owned_cleanup backend cleanup =
  Eio.Lazy.from_fun ~cancel:`Protect (fun () -> match cleanup () with
    | result -> result
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception _ -> Error (backend ^ " backend cleanup raised; settlement is unconfirmed"))
let attach_live ?ego_space t ~client_id ~cleanup =
  Eio.Mutex.use_rw ~protect:true t.gate (fun () -> match t.phase with
    | Retired -> Error "browser owner is retired"
    | Serving ->
      if not (List.mem client_id t.clients) then Error "live client was not registered by this owner"
      else match List.find_opt (fun (client:B.client_info) -> client.client_id=client_id) (B.active_clients ()) with
        | Some {transport=B.Ego_task_space as transport;_} ->
          let name = "live " ^ B.live_transport_to_string transport in
          (* One connection per transport at a time. One that ended, as a
             connection whose ego Space went missing does, keeps its cleanup
             here so retirement still settles it, and lets the next attach. *)
          let serving (other:B.client_info) = other.client_id <> client_id
            && other.transport = transport && List.mem other.client_id t.clients in
          if List.exists serving (B.active_clients ()) then Error ("an owned " ^ name ^ " connection is already attached")
          else
            (* This worker disconnects its own connection when it ends, so
               the lane stops timing it. *)
            (match transport,ego_space with
             | B.Ego_task_space,(None | Some _) ->
               Result.map (fun () ->
                 t.live <- (transport, owned_cleanup name cleanup) :: t.live;
                 t.ego_space <- (match ego_space with None -> t.ego_space | Some ego_space -> Some (client_id,ego_space));
                 (* A live connection serving again ends every refusal this
                    owner published about the lane. *)
                 t.unavailable <- [])
               (B.hold_client ~client_id))
        | None -> Error "owned live client is not an active connection this worker runs")
let revoke t =
  Eio.Mutex.use_rw ~protect:true t.gate (fun () ->
    match t.phase with
    | Retired -> ()
    | Serving ->
      t.phase <- Retired;
      t.ego_space <- None;
      t.ego_recovery <- None;
      t.ego_claim_active <- false;
      Option.iter Browser_addon_uploads.revoke t.uploads;
      Option.iter Browser_addon_downloads.revoke t.downloads;
      Eio.Promise.resolve t.retire ();
      List.iter (fun client_id -> B.disconnect_client ~client_id) t.clients;
      t.clients <- [])
let cleanup t =
  (* Never hold admission while joining resources. A failing backend cannot skip
     stopping the other, and a cancelled Retire cannot abandon an owned cleanup.
     The lazy values retain the original result rather than replaying teardown. *)
  Eio.Cancel.protect (fun () ->
    let live =
      match List.filter_map (fun result -> match result with Ok () -> None | Error detail -> Some detail)
              (Eio.Fiber.List.map (fun (_, cleanup) -> Eio.Lazy.force cleanup) t.live) with
      | [] -> Ok ()
      | errors -> Error (String.concat "; " errors) in
    let uploads=cleanup_uploads t in
    let downloads=match t.downloads with
      | None -> Ok ()
      | Some downloads -> (match live with
          | Ok () -> cleanup_downloads t
          | Error _ ->
              Systhread_host.run ~label:__FUNCTION__ (fun () -> Browser_addon_downloads.abandon downloads)) in
    let errors=List.filter_map (function Ok () -> None | Error detail -> Some detail)
      [live;uploads;downloads] in
    match errors with [] -> W.Receipt
      | _::_ -> refusal W.Outcome_unknown (String.concat "; " errors))
let waiting t ~disposition run =
  Watched_work.run run ~watcher:(fun () ->
    Eio.Promise.await t.retired;
    refusal disposition "browser worker retired during the request")
let bind_downloads t ~actor ~route ~verb answer = match verb,answer with
  | B.Page_downloads _,Ok (B.Answered (`Assoc fields)) ->
      (match actor,t.downloads,List.assoc_opt "ok" fields,List.assoc_opt "data" fields with
       | Some actor,Some downloads,Some (`Bool true),Some data ->
           (match Systhread_host.run ~label:__FUNCTION__ (fun () -> Browser_addon_downloads.bind downloads ~actor ~route ~verb data) with
            | Ok data -> Ok (B.Answered (`Assoc (List.map (fun (key,value) -> key,(if key="data" then data else value)) fields)))
            | Error detail -> Ok (B.Refused ("download transfer preparation failed: " ^ detail)))
       | (Some _|None),(Some _|None),(Some _|None),(Some _|None) -> answer)
  | (B.Tabs_list|Page_read _|Page_document _|Page_downloads _|Page_cookies _|Page_network _|Page_console _|Page_capture _|Page_scene _|Page_snapshot _|Page_interact _|Page_native_workflow _
    | Page_goto _|Page_elements _|Page_act _
    |Page_context _),
    (Ok (B.Answered _|Lane_absent|Timed_out|Refused _|Rejected_before_effect _)|Error _) -> answer
type upload_admission = Ordinary | Scoped_upload
let issue t ~incarnation ~upload_admission ~route ~verb ~actor ~timeout_sec ~only_if_idle =
  let allowed=match verb,upload_admission with
    | B.Page_downloads _,(Ordinary|Scoped_upload) when Option.is_none actor || Option.is_none t.downloads ->
        Error (refusal W.Not_started "downloads require the original host caller and attached artifact broker")
    | B.Page_act (B.Action.On_tab {interaction=B.Action.Upload _;_}),Ordinary ->
        Error (refusal W.Not_started "upload requires its private host snapshot grant")
    | (B.Tabs_list|Page_read _|Page_document _|Page_downloads _|Page_cookies _|Page_network _|Page_console _|Page_capture _|Page_scene _|Page_snapshot _|Page_interact _|Page_native_workflow _
      | Page_goto _|Page_elements _
      |Page_act (Open_tab _|Control _|On_tab {interaction=Close_tab|Back|Forward|Reload|Stop_loading|Accept_dialog _|Dismiss_dialog|Set_cookie _|Delete_cookie _|Set_emulation _|Clear_emulation|Block_requests _|Unblock_requests;_})
      |Page_context _),(Ordinary|Scoped_upload)
    | Page_act (On_tab {interaction=Upload _;_}),Scoped_upload -> Ok () in
  match allowed with Error reply -> reply | Ok () ->
    (* take_over without a client recovers the ego Space this worker
       published as unavailable: one whose task ended while the operator
       held it, one ego no longer lists, or one whose end is not confirmed.
       Every other live execution still names its client. *)
    let reclaim = match route with
      | B.Live_route None ->
          (match verb with
           | B.Page_act action -> B.Action.is_take_over action
           | B.Tabs_list
           |B.Page_read _|B.Page_document _|B.Page_downloads _|B.Page_cookies _|B.Page_network _|B.Page_console _
           | B.Page_capture _|B.Page_scene _|B.Page_snapshot _
           |B.Page_native_workflow _|B.Page_interact _|B.Page_goto _|B.Page_elements _
           |B.Page_context _ -> false)
      | B.Live_route (Some _) -> false in
    if reclaim then
      (* The claim answers in seconds, so only this state read holds the
         gate; the claim itself runs like any other browser command, and
         after it the backend reconnects on its own. The published refusal
         must name exactly one Space, and only one claim runs at a time:
         the SDK has not promised what a second claim of the same Space
         does, so it is refused instead of raced. *)
      (match with_admission t incarnation (fun () ->
         match t.ego_recovery, t.unavailable, t.ego_claim_active with
         | _, _, true ->
             Error (refusal W.Not_started "a task Space reclaim is already running on this worker")
         | Some recover,
           [(Browser_addon_observation.Ego_user_owned_name {ids=[_]; _}
            | Ego_space_missing _ | Ego_end_unconfirmed _) as published], false ->
             (* The mark rides the same gate as the check, so a second
                request cannot pass between reading and marking. *)
             t.ego_claim_active <- true;
             Ok (recover, published)
         | Some _, [Browser_addon_observation.Ego_user_owned_name {space; ids; _}], false ->
             Error (refusal W.Not_started (Printf.sprintf
               "the refused task Space name %S matches %d Spaces, so one is not chosen for the operator"
               space (List.length ids)))
         | Some _, ([] | _ :: _ :: _), false ->
             Error (refusal W.Not_started "this worker published no ego task Space to take back; inspect the lane's inventory")
         | None, _, false -> Error (refusal W.Not_started "worker execution requires a selected clientId")) with
       | Error reply -> reply
       | Ok (recover, published) ->
           Fun.protect
             ~finally:(fun () -> Eio.Cancel.protect (fun () ->
               Eio.Mutex.use_rw ~protect:true t.gate (fun () -> t.ego_claim_active <- false)))
             (fun () -> waiting t ~disposition:W.Outcome_unknown (fun () ->
                (* The host reads a success as [ok: true] with [data]
                   (Browser_addon_host.issue), so the recovery answer is
                   built by the envelope every live page answer uses. *)
                let taken_over fields = W.Issue_result (Ok (B.Answered
                  (Browser_live_peer.payload (Ok (`Assoc (("action",`String "take_over") :: fields)))))) in
                match recover published with
                | Ok (Reclaimed {space_id; space_name}) ->
                    taken_over ["spaceId",`Int space_id;"spaceName",`String space_name;"reclaimed",`Bool true]
                | Ok (Reopening {space}) ->
                    taken_over ["spaceName",`String space;"reopening",`Bool true]
                | Error (told, detail) ->
                    refusal (match told with
                      | Browser_outcome_laws.Nothing_done -> W.Not_started
                      | Not_known -> W.Outcome_unknown) detail)))
    else
    (match with_admission t incarnation (fun () ->
      match route with
      | B.Live_route None -> Error (refusal W.Not_started "worker execution requires a selected clientId")
      | B.Live_route (Some _) ->
        B.resolve_target ~verb route |> Result.map_error (fun error -> W.Issue_result (Error error))) with
     | Error reply -> reply
     | Ok target -> waiting t ~disposition:W.Outcome_unknown (fun () ->
         W.Issue_result (if only_if_idle then
           match verb with
           | B.Page_document {tab_id} -> B.issue_document_if_idle ~target ~tab_id ~timeout_sec
           | Page_act (B.Action.Control Space_status) ->
             (match target with B.Live_client client -> B.issue_live ~only_if_idle:true client ~verb ~timeout_sec)
           | B.Tabs_list|Page_read _|Page_downloads _|Page_cookies _|Page_network _|Page_console _|Page_capture _|Page_scene _|Page_snapshot _|Page_interact _|Page_native_workflow _
           | Page_goto _|Page_elements _
           | Page_act (Open_tab _|On_tab _|Control (Hand_off|Take_over|List_spaces|Finish_space _|Wait_for_control _|Adopt_tab _|Release_tab _))
           | Page_context _ ->
             Ok (B.Rejected_before_effect "idle admission supports document reads and space_status only")
         else B.issue_for_actor ~actor ~target ~verb ~timeout_sec
         |> bind_downloads t ~actor ~route ~verb)))

let dispatch_upload t ~id ~actor ~route ~verb =
  match admitted_uploads t t.incarnation with
  | Error reply -> reply
  | Ok uploads ->
    match Browser_addon_uploads.with_claim uploads ~id ~actor ~route ~verb (fun verb ->
      issue t ~incarnation:t.incarnation ~upload_admission:Scoped_upload ~route ~verb
        ~actor:(Some actor)
        ~timeout_sec:(B.reply_timeout_sec verb)
        ~only_if_idle:false) with
    | Ok reply -> reply | Error detail -> refusal W.Not_started detail

let dispatch t (request : W.request) =
  match request.command with
  | W.Retire ->
    if request.incarnation<>t.incarnation then refusal W.Not_started "wrong browser worker incarnation"
    else (revoke t;cleanup t)
  | W.Snapshot ->
    (match with_admission t request.incarnation (fun () -> Ok (snapshot t)) with
     | Error reply -> reply | Ok value -> W.Snapshot_result value)
  | W.Upload_stage {id;actor;route;verb} ->
    (match admitted_uploads t request.incarnation with
     | Error reply -> reply
     | Ok uploads ->
       match Systhread_host.run ~label:"browser-upload-stage" (fun () -> Browser_addon_uploads.stage uploads ~id ~actor ~route ~verb) with
       | Ok () -> W.Receipt | Error detail -> refusal W.Not_started detail)
  | W.Upload_discard id ->
    (match admitted_uploads t request.incarnation with
     | Error reply -> reply
     | Ok uploads -> Systhread_host.run ~label:"browser-upload-discard" (fun () -> Browser_addon_uploads.discard uploads ~id);W.Receipt)
  | W.Download_claim {id;actor;route;verb} ->
    (match with_admission t request.incarnation (fun () ->
      match t.downloads with Some downloads -> Ok downloads
      | None -> Error (refusal W.Not_started "browser download broker is unavailable")) with
     | Error reply -> reply
     | Ok downloads -> (match Systhread_host.run ~label:"browser-download-claim" (fun () -> Browser_addon_downloads.claim downloads ~id ~actor ~route ~verb) with
         | Ok claim -> W.Download_reply claim | Error detail -> refusal W.Not_started detail))
  | W.Download_commit {id;actor;route;verb;receipt} ->
    if request.incarnation<>t.incarnation then refusal W.Not_started "wrong browser worker incarnation"
    else (match t.downloads with
      | None -> refusal W.Not_started "browser download broker is unavailable"
      | Some downloads -> (match Systhread_host.run ~label:"browser-download-commit" (fun () ->
          Browser_addon_downloads.commit downloads ~id ~actor ~route ~verb ~receipt) with
          | Ok () -> W.Receipt | Error detail -> refusal W.Outcome_unknown detail))
  | W.Download_release {id;actor;route;verb} ->
    if request.incarnation<>t.incarnation then refusal W.Not_started "wrong browser worker incarnation"
    else (match t.downloads with
      | None -> refusal W.Not_started "browser download broker is unavailable"
      | Some downloads -> (match Systhread_host.run ~label:"browser-download-release" (fun () ->
          Browser_addon_downloads.release downloads ~id ~actor ~route ~verb) with
          | Ok () -> W.Receipt | Error detail -> refusal W.Outcome_unknown detail))
  | W.Poll {client;window_sec} ->
    (match with_admission t request.incarnation (fun () ->
      match B.register client with
      | Error error -> Error (refusal W.Not_started (B.registration_refusal_to_wire error))
      | Ok connected ->
        if not (List.exists (fun id -> Uuidm.equal id client.client_id) t.clients) then
          t.clients <- client.client_id :: t.clients;
        Ok connected) with
     | Error reply -> reply
     | Ok client -> waiting t ~disposition:W.Not_started (fun () ->
         match B.take_registered_command ~client ~window_sec with
         | Ok command ->
           let state_id=Agent_core_sha256.hex (Yojson.Safe.to_string (snapshot t)) in
           W.Poll_result {command;state_id}
         | Error error -> refusal W.Not_started (B.registration_refusal_to_wire error)))
  | W.Deliver {client_id;id;payload} ->
    (match with_admission t request.incarnation (fun () -> B.deliver_result ~client_id ~id ~payload
      |> Result.map_error (refusal W.Not_started)) with
     | Error reply -> reply | Ok () -> W.Receipt)
  | W.Disconnect client_id ->
    (match with_admission t request.incarnation (fun () ->
       B.disconnect_client ~client_id;
       (* The next connection to this Space has the same number, and what this
          one saw of the Space is not that one's. *)
       t.ego_space <- (match t.ego_space with
         | Some (served,_) when Uuidm.equal served client_id -> None
         | Some _ | None as other -> other);
       Ok ()) with
     | Error reply -> reply | Ok () -> W.Receipt)
  | W.Issue {route;verb;actor;timeout_sec;only_if_idle} ->
    issue t ~incarnation:request.incarnation ~upload_admission:Ordinary
      ~route ~verb ~actor ~timeout_sec ~only_if_idle

(* A live connection this worker runs asks the owner with the wire commands,
   without leaving the process. *)
let live t command = dispatch t {W.incarnation=t.incarnation;command}
let poll_live t ~client ~window_sec = match live t (W.Poll {client;window_sec}) with
  | W.Poll_result {command;_} -> Ok command
  | W.Service_refusal {message;_} -> if is_retired t then Ok None else Error message
  | W.Snapshot_result _|Download_reply _|Receipt|Issue_result _ -> Error "unexpected reply to a live poll"
let live_request_window t ~client_id ~id =
  Eio.Mutex.use_ro t.gate (fun () ->
    match t.phase with
    | Retired -> B.No_live_waiter
    | Serving ->
      if List.mem client_id t.clients then B.live_request_window ~client_id ~id
      else B.No_live_waiter)
let deliver_live t ~client_id ~id ~payload = match live t (W.Deliver {client_id;id;payload}) with
  | W.Receipt -> Ok ()
  | W.Service_refusal {message;_} -> Error message
  | W.Snapshot_result _|Download_reply _|Poll_result _|Issue_result _ -> Error "unexpected reply to a live delivery"
let disconnect_live t client_id = ignore (live t (W.Disconnect client_id))

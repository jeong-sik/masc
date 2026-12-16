module Context = Keeper_librarian_context
module References = Set.Make (String)

module Schedules = Map.Make (String)

type observed = Available of Keeper_event_queue_state.pending_selection | Held

let schedules ~base_path ~keeper_name = lazy (
  let open Result.Syntax in
  let+ view = Keeper_event_queue_persistence.delivery_view_result
      ~base_path ~keeper_name ~order:`Queue in
  let index = List.fold_left (fun index (s : Keeper_event_queue_state.pending_selection) ->
    if Option.is_some (Keeper_event_queue.scheduled_wake s.source)
    then Schedules.add s.source.post_id (Available s) index
    else index) Schedules.empty view.deliverable in
  List.fold_left (fun index ((s : Keeper_event_queue_state.pending_selection), _) ->
    Schedules.add s.source.post_id Held index) index view.held)

type reader =
  { base_path : string
  ; keeper_name : string
  ; backlog : (Masc_domain.backlog, string) result Lazy.t
  ; schedules : (observed Schedules.t, string) result Lazy.t
  ; mutable meta : (Keeper_meta_contract.keeper_meta option, string) result option
  }

let reader ~base_path ~keeper_name =
  let backlog = lazy (Workspace_backlog.read_backlog_r (Workspace.default_config base_path)) in
  { base_path; keeper_name; backlog; meta = None; schedules = schedules ~base_path ~keeper_name }

let with_meta ~(config : Workspace.config) ~keeper_name meta =
  let backlog = lazy (Workspace_backlog.read_backlog_r config) in
  { base_path=config.base_path; keeper_name; backlog; meta=Some (Ok (Some meta))
  ; schedules = schedules ~base_path:config.base_path ~keeper_name }

(* Queue observers do not run through the Owner's profile refresh. Resolve
   the effective TOML aliases here rather than using its cached projection. *)
let effective_meta reader =
  match reader.meta with
  | Some result -> result
  | None ->
    let result =
      Keeper_meta_store.read_effective_meta
        (Workspace.default_config reader.base_path)
        reader.keeper_name
    in
    reader.meta <- Some result;
    result

type withheld =
  | Board_source_unreadable
  | Event_source_undecodable
  | Invalid_event_time
  | Invalid_verdict
  | Superseded_rejection
  | Rejection_authority_unavailable
  | Schedule_superseded
  | Schedule_history_unavailable

let rejection reader (row : Keeper_event_queue.completion_authority_rejection) =
  let module Outbox = Workspace_task_rejection_outbox in
  match Result.bind (Lazy.force reader.backlog) (fun backlog ->
    Outbox.standing_in_backlog backlog
      ~task_id:row.car_task_id ~verification_id:row.car_verification_id
      ~producer:reader.keeper_name ~reason:row.car_reason ~authority:row.car_authority)
  with
  | Ok Current -> Ok ()
  | Ok Obsolete -> Error Superseded_rejection
  | Error _ -> Error Rejection_authority_unavailable

let schedule reader ~reference (stimulus : Keeper_event_queue.stimulus) =
  match Lazy.force reader.schedules with
  | Error _ -> Error Schedule_history_unavailable
  | Ok index ->
    match Schedules.find_opt stimulus.post_id index with
    | Some Held -> Error Schedule_history_unavailable
    | None -> Error Schedule_superseded
    | Some (Available current) ->
      if Keeper_event_queue_time.exact current.source stimulus
         && String.equal (Context.source_of_event current).reference (reference ())
      then Ok ()
      else Error Schedule_superseded

let check reader ~reference (stimulus : Keeper_event_queue.stimulus) =
  let open Result.Syntax in
  let* () = Keeper_verdict_input.check stimulus |> Result.map_error (fun _ -> Invalid_verdict) in
  if not (Keeper_event_queue_time.finite stimulus) then Error Invalid_event_time
  else match stimulus.payload with
  | Keeper_event_queue.Completion_authority_rejected row -> rejection reader row
  | Board_routing_pending _ -> Error Board_source_unreadable
  | Board_signal _ | Board_attention _ ->
    (match effective_meta reader with
     | Ok (Some meta) when Keeper_board_audience.can_project_queued_stimulus ~meta stimulus ->
       Ok ()
     | Ok (Some _) | Ok None | Error _ -> Error Board_source_unreadable)
  | Schedule_due _ -> schedule reader ~reference stimulus
  | Bootstrap | Fusion_completed _
  | Connector_attention _ | Hitl_resolved _ | Ask_answered _
  | Task_outcome _ | Task_cancelled _
  | Workspace_message _ | Delegate_completed _ | Composition_completed _
  | Tool_result_ready _ | Owned_job_completed _ | Check_run_finished _ | Fork_completed _ | Patchbay_event _ -> Ok ()

let check_selection reader (selection : Keeper_event_queue_state.pending_selection) =
  check reader selection.source ~reference:(fun () -> (Context.source_of_event selection).reference)

let shown reader (snapshot : Context.snapshot) =
  let sources, withheld =
    List.fold_left
      (fun (sources, withheld) (source : Context.source) ->
         match Context.stimulus_of_source source with
         | None -> source :: sources, withheld
         | Some (Error _) -> sources, Event_source_undecodable :: withheld
         | Some (Ok stimulus) ->
           (match check reader stimulus ~reference:(fun () -> source.reference) with
            | Ok () -> source :: sources, withheld
            | Error reason -> sources, reason :: withheld))
      ([], [])
      snapshot.sources
  in
  let sources = List.rev sources in
  let allowed =
    List.fold_left
      (fun set (source : Context.source) -> References.add source.reference set)
      References.empty
      sources
  in
  let pockets =
    List.filter
      (fun (pocket : Context.pocket) ->
         (* A shrunk pocket can still carry text from a removed source. *)
         Keeper_working_context_laws.visible (pocket.completeness = Current)
           (fun reference -> References.mem reference allowed) pocket.sources)
      snapshot.pockets
  in
  { snapshot with sources; pockets }, List.rev withheld

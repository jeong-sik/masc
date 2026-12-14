module Context = Keeper_librarian_context
module References = Set.Make (String)

type reader =
  { base_path : string
  ; keeper_name : string
  ; backlog : (Masc_domain.backlog, string) result Lazy.t
  ; mutable meta : (Keeper_meta_contract.keeper_meta option, string) result option
  }

let reader ~base_path ~keeper_name =
  let backlog = lazy (Workspace_backlog.read_backlog_r (Workspace.default_config base_path)) in
  { base_path; keeper_name; backlog; meta = None }

let with_meta ~(config : Workspace.config) ~keeper_name meta =
  let backlog = lazy (Workspace_backlog.read_backlog_r config) in
  { base_path=config.base_path; keeper_name; backlog; meta=Some (Ok (Some meta)) }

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

let check reader (stimulus : Keeper_event_queue.stimulus) =
  let open Result.Syntax in
  let* () = Keeper_verdict_input.check stimulus |> Result.map_error (fun _ -> Invalid_verdict) in
  let* () = if Float.is_finite stimulus.arrived_at then Ok () else Error Invalid_event_time in
  match stimulus.payload with
  | Keeper_event_queue.Completion_authority_rejected row -> rejection reader row
  | Board_routing_pending _ -> Error Board_source_unreadable
  | Board_signal _ | Board_attention _ ->
    (match effective_meta reader with
     | Ok (Some meta) when Keeper_board_audience.can_project_queued_stimulus ~meta stimulus ->
       Ok ()
     | Ok (Some _) | Ok None | Error _ -> Error Board_source_unreadable)
  | Schedule_due wake ->
    if Float.is_finite wake.due_at then Ok () else Error Invalid_event_time
  | Bootstrap | Fusion_completed _
  | Connector_attention _ | Hitl_resolved _ | Ask_answered _
  | Task_outcome _ | Task_cancelled _
  | Workspace_message _ | Delegate_completed _ | Composition_completed _
  | Tool_result_ready _ | Owned_job_completed _ -> Ok ()

let can_project reader stimulus = Result.is_ok (check reader stimulus)

let shown reader (snapshot : Context.snapshot) =
  let sources, withheld =
    List.fold_left
      (fun (sources, withheld) (source : Context.source) ->
         match Context.stimulus_of_source source with
         | None -> source :: sources, withheld
         | Some (Error _) -> sources, Event_source_undecodable :: withheld
         | Some (Ok stimulus) ->
           (match check reader stimulus with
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

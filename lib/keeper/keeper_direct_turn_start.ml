open Keeper_meta_contract
module Outcome = Keeper_request_outcome
module Native = Keeper_direct_native_continuation

type t =
  { meta : keeper_meta
  ; profile_defaults : Keeper_types_profile.keeper_profile_defaults
  ; publication_recovery : Keeper_publication_recovery_availability.turn_context
  ; keeper_turn_id : int
  ; turn_ref : Ids.Turn_ref.t
  ; dispatch_snapshot : Runtime.keeper_dispatch_snapshot
  ; base_dir : string
  ; binding : Native.binding
  ; operation : Keeper_chat_operation.t
  ; source : Keeper_chat_operation_payload.decoded_source
  ; resume : Keeper_turn_resume.t
  ; approval : Keeper_direct_gate_continuation.admission option
  ; input_restarts_used : int
  }

let resources_unavailable failure =
  let detail = Keeper_publication_recovery_scope.failure_to_string failure in
  let resource =
    match failure with
    | Keeper_publication_recovery_scope.Registry_entry_not_found _ ->
      Keeper_request_failure.Registry_entry_missing
    | Keeper_publication_recovery_scope.Registry_entry_unhealthy _ ->
      Keeper_request_failure.Registry_entry_unhealthy
  in
  Outcome.failed ~failure_class:Tool_result.Dependency_unavailable
    (Keeper_request_failure.Turn_resources_unavailable { resource; detail })
;;

let owned_operation ~base_path ~keeper_name operation_id =
  let open Result.Syntax in
  let* found =
    Keeper_owner_registry.exact_operation ~base_path ~keeper_name operation_id
    |> Result.map_error Keeper_owner_registry.command_error_to_string
  in
  match found with
  | None -> Error "direct native admission has no owning operation"
  | Some operation ->
    let+ source = Keeper_chat_operation_payload.source_of_json operation.source in
    operation, source
;;

(* The Owner can claim a chat or delegation before the heartbeat fiber starts.
   Use the registration's deadline without taking the heartbeat's wake, and
   re-read the actual lane after sleeping. A stop or replacement must not
   release a request onto stale turn resources. *)
let ready_resources ~(ctx : _ Keeper_types_profile.context) ~keeper_name ~operation_id =
  let open Result.Syntax in
  let config = ctx.config in
  let resolve () =
    Keeper_publication_recovery_scope.resolve_turn_resources
      ~provider:ctx.publication_recovery_provider ~base_path:config.base_path ~keeper_name
    |> Result.map_error resources_unavailable
  in
  let* ({ Keeper_publication_recovery_scope.entry; _ } as resources) = resolve () in
  if not (Keeper_lane_start.waiting_for_addons entry.lane_start)
  then Ok resources
  else
    let unavailable detail =
      Error
        (Outcome.failed ~failure_class:Tool_result.Dependency_unavailable
           (Keeper_request_failure.Turn_resources_unavailable
              { resource = Registry_entry_unhealthy; detail }))
    in
    (* The operation already owns the slot. The request has no admitted
       trace yet. This writer shows only the wait. The admitted turn gets
       its own redaction snapshot, trace and provider preview as usual. *)
    let show_wait sleep =
      let writer = Keeper_turn_preview.reset ~base_path:config.base_path ~keeper_name
          ~execution_scope:(Some (Keeper_execution_scope_id.direct_operation operation_id))
          ~turn_ref:None ~now:(Time_compat.now ())
          ~redaction:(Keeper_secret_redaction.snapshot_waiting ~base_path:config.base_path ~keeper_name)
      in
      Keeper_turn_preview.with_preparation_result ~writer:(Some writer)
        ~turn_ref:None ~phase:Addon_start_wait sleep
    in
    let rec await ~first =
      let wait =
        Keeper_lane_addon_runtime.wait_before_turn ~config ~keeper_name entry.lane_start
      in
      let* ({ Keeper_publication_recovery_scope.entry = current; _ } as ready) = resolve () in
      if not (Keeper_lane.Id.equal (Keeper_lane.id current.lane) (Keeper_lane.id entry.lane))
      then unavailable "Keeper lane changed while waiting for Add-ons"
      else if Atomic.get current.fiber_stop
      then unavailable "Keeper lane stopped while waiting for Add-ons"
      else
        match wait with
        | None -> Ok ready
        | Some seconds ->
          let sleep () =
            Eio.Time.sleep ctx.clock seconds;
            await ~first:false
          in
          if first then show_wait sleep else sleep ()
    in
    await ~first:true
;;

let admit ~(ctx : _ Keeper_types_profile.context) ~keeper_turn_id ~operation_id keeper_name =
  let open Result.Syntax in
  let config = ctx.config in
  let base_path = config.base_path in
  let* known =
    Keeper_turn_setup.ensure_keeper_exists ~ctx ~name:keeper_name
    |> Result.map_error (Outcome.unknown_keeper ~keeper_name)
  in
  let* { Keeper_publication_recovery_scope.entry; publication_recovery } =
    ready_resources ~ctx ~keeper_name:known.name ~operation_id
  in
  let* profile_defaults, meta =
    Keeper_unified_turn_pre_dispatch.turn_profile_and_meta ~base_path ~entry_meta:entry.meta
    |> Result.map_error (fun error -> Outcome.of_core_error error)
  in
  (* RFC-0233 §7: the turn's join key is made once, from the admitted trace and
     the number the Owner allocated. {!Keeper_agent_run.run_turn} gets the same
     number, so the turn's record carries the same pair. Every failure below
     names it. *)
  let session_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  let turn_ref = Ids.Turn_ref.make ~trace_id:session_id ~absolute_turn:keeper_turn_id in
  Keeper_turn_preview_owner.note_turn_ref turn_ref;
  let dispatch_snapshot = Runtime.keeper_dispatch_snapshot ~keeper_name:meta.name in
  let base_dir = Keeper_types_profile.session_base_dir config in
  let unloaded detail =
    Outcome.unpersisted ~turn_ref Keeper_request_failure.Continuation_load detail
  in
  let* operation, source =
    owned_operation ~base_path ~keeper_name:meta.name operation_id |> Result.map_error unloaded
  in
  let binding : Native.binding =
    { base_path
    ; keeper_name = meta.name
    ; operation_id
    ; execution_digest = operation.execution_digest
    ; session_dir = Filename.concat base_dir session_id
    ; session_id
    }
  in
  let* resume, approval =
    Keeper_turn_resume.load ~config ~meta ~binding
    |> Result.map_error (function
      | Keeper_turn_resume.Unloadable detail -> unloaded detail
      | Keeper_turn_resume.Handed_to_next_turn left ->
        Outcome.handed_over ~keeper_name:meta.name ~turn_ref left)
  in
  let+ input_restarts_used =
    if Keeper_turn_resume.goes_on resume
    then Ok 0
    else
      Keeper_direct_input_restart.begin_ ~base_path ~keeper_name:meta.name ~operation_id
      |> Result.map_error unloaded
  in
  { meta
  ; profile_defaults
  ; publication_recovery
  ; keeper_turn_id
  ; turn_ref
  ; dispatch_snapshot
  ; base_dir
  ; binding
  ; operation
  ; source
  ; resume
  ; approval
  ; input_restarts_used
  }
;;

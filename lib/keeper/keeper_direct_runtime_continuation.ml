open Result.Syntax
module Owner = Keeper_owner_registry
module Semantic = Keeper_semantic_execution
module Checkpoint = Keeper_checkpoint_store
module Snapshot = Keeper_repetition_snapshot
module Continued = Keeper_continued_history

type admission =
  { installed : Keeper_turn_history.installed
  ; recovery_input : Keeper_checkpoint_ref.t option
  ; observed : Semantic.runtime_retry
  ; lane : Keeper_walk_order.deferred_runtime_lane
  }

let installed admission = admission.installed
let recovery_input admission = admission.recovery_input
let lane admission = admission.lane
let owner_result result = Result.map_error Owner.command_error_to_string result

let validate_scope_of_context ~operation_id context =
  let* snapshot = Keeper_repetition_scope.load context
    |> Result.map_error Keeper_repetition_snapshot.error_to_string in
  match Keeper_repetition_snapshot.active snapshot with
  | Some scope when Keeper_execution_scope_id.equal scope
      (Keeper_execution_scope_id.direct_operation operation_id) -> Ok ()
  | Some _ | None -> Error "checkpoint does not own this direct operation's active execution scope"

let validate_scope ~operation_id (checkpoint : Agent_core.Checkpoint.t) =
  validate_scope_of_context ~operation_id checkpoint.context

let load_owned ~operation_id ~session_dir ~session_id =
  let* snapshot = Keeper_turn_history.load_last_turn_snapshot ~session_dir ~session_id
    |> Result.map_error (fun _ -> "direct continuation canonical checkpoint is unavailable or invalid") in
  let* () = validate_scope ~operation_id
      (Keeper_turn_history.checkpoint (Keeper_turn_history.snapshot_history snapshot)) in
  Ok snapshot

let has_route ~keeper_name assignment_id =
  match Keeper_meta_contract.runtime_route ~keeper_name with
  | Ok route -> String.equal route assignment_id
  | Error (_ : Keeper_meta_contract.missing_runtime_route) -> false

let rebase_retry ~keeper_name (retry : Semantic.runtime_retry) =
  let* assignment_id =
    Keeper_meta_contract.runtime_route ~keeper_name
    |> Result.map_error (fun missing ->
      "current direct retry assignment is unavailable: "
      ^ Keeper_meta_contract.missing_runtime_route_to_string missing)
  in
  match Runtime.resolve_assignment_for_keeper ~keeper_name assignment_id with
  | `Missing -> Error "current direct retry assignment is unavailable"
  | `Lane lane ->
    (match
       Runtime_lane.walk_ids
         (Runtime.lane_walk ~keeper_name ~spill:(Runtime.spill_of_keeper ~keeper_name) lane)
     with
     | [] -> Error "current direct retry assignment has no candidates"
     | next_runtime_id :: later_runtime_ids ->
       Semantic.runtime_retry ~not_before:None ~checkpoint:retry.checkpoint
         ~assignment_id ~failed_runtime_id:retry.failed_runtime_id
         ~next_runtime_id ~later_runtime_ids)

let restore_retry ~keeper_name (retry : Semantic.runtime_retry) =
  if not (has_route ~keeper_name retry.assignment_id)
  then rebase_retry ~keeper_name retry
  else
    match Runtime.resolve_assignment_for_keeper ~keeper_name retry.assignment_id with
    | `Missing -> Error "saved direct retry assignment is unavailable"
    | `Lane lane ->
      let walked =
        Runtime_lane.walk_ids
          (Runtime.lane_walk ~keeper_name ~spill:(Runtime.spill_of_keeper ~keeper_name) lane)
      in
      (* The saved suffix names where the resumed walk starts; a candidate the
         walk no longer calls (spare ones included) drops out of it. Keep the
         surviving suffix's order and deadline; restart cannot reconstruct its
         live witness. *)
      match List.filter (fun id -> List.exists (String.equal id) walked)
          (retry.next_runtime_id :: retry.later_runtime_ids) with
      | [] -> Error "saved direct retry has no remaining candidate in its assignment"
      | next_runtime_id :: later_runtime_ids ->
        Semantic.runtime_retry ~not_before:retry.not_before ~checkpoint:retry.checkpoint
          ~assignment_id:retry.assignment_id ~failed_runtime_id:retry.failed_runtime_id
          ~next_runtime_id ~later_runtime_ids

let restored_lane (retry : Semantic.runtime_retry) =
  Keeper_walk_order.restore_deferred_runtime_lane
    ~assignment_id:retry.assignment_id ~failed_runtime_id:retry.failed_runtime_id
    ~next_runtime_id:retry.next_runtime_id ~later_runtime_ids:retry.later_runtime_ids
    ~failure:(Agent_core.Error.Internal "restored checkpointed direct runtime continuation")

let rec retry_wait ~keeper_name ~dispatch_snapshot ~lane ~now ~observed =
  let current_snapshot = Runtime.keeper_dispatch_snapshot ~keeper_name in
  let dispatch_changed = not (Runtime.same_keeper_dispatch dispatch_snapshot current_snapshot)
    || not (has_route ~keeper_name lane.Keeper_walk_order.assignment_id) in
  let* retry, next_lane = if dispatch_changed then
      let* retry = rebase_retry ~keeper_name observed in
      Ok (retry, restored_lane retry)
    else Ok (observed, lane) in
  let update_wait ~not_before =
    let* replacement = Semantic.runtime_retry ~not_before ~checkpoint:retry.checkpoint
      ~assignment_id:retry.assignment_id ~failed_runtime_id:retry.failed_runtime_id
      ~next_runtime_id:retry.next_runtime_id ~later_runtime_ids:retry.later_runtime_ids in
    Ok (Keeper_owner.Update_retry_wait {replacement;
      next_wait=retry_wait ~keeper_name ~dispatch_snapshot:current_snapshot ~lane:next_lane})
  in
  (* RFC-provider-path-rest §6.1 (K3): a narrowed walk whose every candidate
     was inside a provider-stated wait holds its own [release_at] while the
     dispatch snapshot is unchanged, even when a wider assignment sibling is
     serving. A report can shorten this wait for the same model paths.
     Once [release_at] elapses (or the dispatch snapshot changes),
     re-read the walk rest normally. *)
  let stated_walk_release =
    if dispatch_changed then None
    else
      match
        Keeper_runtime_failure_route.route_of_error
          ~boundary:Keeper_runtime_failure_route.Agent_core_execution
          lane.Keeper_walk_order.failure
      with
      | Keeper_runtime_failure_route.Wait_for_stated_release { release_at; waiting_on }
        when Float.compare now release_at < 0 ->
        Some (waiting_on, release_at)
      | Keeper_runtime_failure_route.Wait_for_stated_release _
      | Keeper_runtime_failure_route.Retry_after_observed _
      | Keeper_runtime_failure_route.Rotate_now _
      | Keeper_runtime_failure_route.Exhausted_visible_alive _ -> None
  in
  match stated_walk_release with
  | Some (_, release_at) when Option.exists (fun saved -> Float.compare saved release_at > 0)
                           retry.not_before ->
    (* The checkpoint also carries a later deadline than this walk.
       A change to the walk alone cannot retire that deadline. *)
    Ok Keeper_owner.Keep_retry_wait
  | Some (waiting_on, release_at) ->
    let { Keeper_walk_rest.release_at = revised; _ } =
      Keeper_walk_rest.stated_walk_rest ~now ~waiting_on ~release_at (Some lane)
    in
    if Float.compare revised now <= 0 then update_wait ~not_before:None
    else if Option.equal Float.equal retry.not_before (Some revised) then Ok Keeper_owner.Keep_retry_wait
    else update_wait ~not_before:(Some revised)
  | None ->
    let next_rest =
      Keeper_walk_rest.deferred_lane_rest ~keeper_name
        ~spill:(Runtime.spill_of_keeper ~keeper_name) ~now next_lane
    in
    match dispatch_changed, next_rest with
    | false, Keeper_walk_rest.Walk_waits_until { release_at; _ }
      when Option.fold ~none:false ~some:(fun saved -> Float.compare saved release_at >= 0)
             retry.not_before ->
      Ok Keeper_owner.Keep_retry_wait
    | _, (Keeper_walk_rest.Walk_waits_until _ | Keeper_walk_rest.Walk_head_serving _) ->
      (* Another request can extend the rest of the very same path. Keep
         the checkpoint and persist the observed absolute release before
         the owner considers the queued operation claimable. *)
      let not_before = match next_rest with
        | Keeper_walk_rest.Walk_waits_until {release_at; _} -> Some release_at
        | Keeper_walk_rest.Walk_head_serving _ -> None in
      update_wait ~not_before

(* The checkpoint installation and the Owner's consumption of the retry
   are separate writes. If the first one survives alone, the restored
   scope is already active. Recognise its instruction by its stored owner,
   never by parsing the prompt. The turn still checks the installed head
   and the single open message before closing. *)
let recovery_key = "masc.direct_runtime_retry"

let rec ends_in_recovery ~operation_id (messages : Agent_core.Types.message list) =
  match messages with
  | [] -> false
  | [message] ->
    message.origin = Recovery_instruction && message.role = User
    && (match message.metadata with
        | [key, `String id] ->
          String.equal key recovery_key
          && String.equal id (Keeper_chat_operation.Operation_id.to_string operation_id)
        | _ -> false)
  | _ :: rest -> ends_in_recovery ~operation_id rest

let load ~base_path ~keeper_name ~operation_id ~session_dir ~session_id ~from =
  let* pending = Owner.direct_runtime_retry ~base_path ~keeper_name ~operation_id |> owner_result in
  match pending with
  | None -> Ok None
  | Some observed ->
    (* Retention belongs to the reference's original trace in the admitted
       session root, even if the Keeper has since started another trace. *)
    let original_session_dir = Filename.concat (Filename.dirname session_dir)
      (Keeper_id.Trace_id.to_string observed.checkpoint.trace_id) in
    let refusal = function
      | Continued.Current_unavailable _ -> "current direct runtime checkpoint is unavailable"
      | Continued.Stopped_at_unavailable _ -> Printf.sprintf
        "original direct runtime checkpoint is unavailable or invalid (operation=%s trace=%s turn=%d sha256=%s); continuation cannot be replayed"
        (Keeper_chat_operation.Operation_id.to_string operation_id)
        (Keeper_id.Trace_id.to_string observed.checkpoint.trace_id)
        observed.checkpoint.turn_count (Agent_core_sha256.to_hex observed.checkpoint.sha256)
      | Continued.Not_continued -> "current history no longer retains the original direct runtime input and effects"
      | Continued.Scope_unrestored error -> Snapshot.error_to_string error in
    let* original = Checkpoint.load_retained_exact_head ~session_dir:original_session_dir
        ~reference:observed.checkpoint
      |> Result.map_error (fun error -> refusal (Continued.Stopped_at_unavailable error)) in
    let original_context = original.Checkpoint.retained_context in
    let* () = validate_scope_of_context ~operation_id original_context in
    let* scope = Keeper_repetition_scope.load original_context
      |> Result.map_error Snapshot.error_to_string in
    let* continued = Continued.read ~session_dir ~session_id ~from ~operation_id
        ~stopped_in:original_session_dir ~stopped_at:original ~scope
      |> Result.map_error refusal in
    (* Restoring the scope and appending a recovery instruction would change
       later turns even if this retry can no longer run. Check before reading
       the old input or installing it in the current conversation. *)
    let* _ = restore_retry ~keeper_name observed in
    let* instruction =
      if continued.Continued.scope_was_active then Ok None
      else
        let* operation = Owner.exact_operation ~base_path ~keeper_name operation_id |> owner_result in
        (match Option.bind operation (fun operation -> operation.Keeper_chat_operation.input) with
         | None -> Error "original direct runtime operation input is unavailable"
         | Some input ->
           let* decoded = Keeper_chat_operation_payload.input_of_json input in
           let* instructions = Keeper_chat_operation_payload.render_guidance decoded.guidance in
           let original_request = match instructions with
             | None -> decoded.message
             | Some instructions -> decoded.message ^ "\n\nOriginal turn instructions:\n" ^ instructions in
           let id = Keeper_chat_operation.Operation_id.to_string operation_id in
           let resume = Agent_core.Types.make_message ~origin:Recovery_instruction ~role:User
             ~metadata:[recovery_key, `String id] [Text (Printf.sprintf
             "Resume the original direct operation %s below. The preceding history includes its completed tool effects and newer shared work. Preserve those results and continue only the remaining work; do not repeat completed writes, Board posts, or peer requests.\nOriginal admitted input:\n%s"
             id original_request)] in
           Ok (Some resume)) in
    let* installed, reference =
      Continued.install_with_reference ~keeper_name ~session_dir
        ~adds:(Option.to_list instruction) continued
      |> Result.map_error (fun _ -> "current-history direct runtime admission is not durably confirmed") in
    let recovery_input =
      if Option.is_some instruction || ends_in_recovery ~operation_id continued.checkpoint.messages
      then Some reference
      else None in
    (* Reading the input and installing the checkpoint can yield. Resolve
       from the durable retry again so a new assignment owns the dispatch. *)
    let* dispatch_retry = restore_retry ~keeper_name observed in
    let lane = restored_lane dispatch_retry
      |> Keeper_walk_order.resumed_runtime_lane ~keeper_name
           ~spill:(Runtime.spill_of_keeper ~keeper_name) ~now:(Time_compat.now ()) in
    Ok (Some {installed; recovery_input; observed; lane})

let consume ~base_path ~keeper_name ~operation_id admission =
  Owner.resume_direct_runtime_retry ~base_path ~keeper_name ~operation_id
    ~observed:admission.observed |> owner_result

(* When a deferred chat retry becomes claimable, and what holds it until then.
   A retry is claimable when the next dispatch the heartbeat would make is
   (RFC-provider-path-rest §3.4). Both lanes read
   [Keeper_walk_rest.next_dispatch_after_failure], so they answer one failure
   the same way: a suffix whose walk head serves is claimable now; a resting
   head keeps the retry until its release ([After_path_rest]), and the Owner
   re-reads that rest while the retry cools. Claiming a retry on a resting path
   re-issues a refused call in a tight loop (the chat lane retry storm of the
   2026-09-10 drain investigation).
   A connection that never opened or a broken token count may leave the
   same path immediately callable. The walk marks those unsent stalls at
   deferral. Each repeat waits the configured stall interval, as long as
   the operation owns its checkpoint. There is no separate retry limit for
   a count. After a handoff only an explicitly untried path can take
   the turn at once. A new head after demotion can be an earlier failure. *)
type retry_start =
  | Claimable_now
  | After_path_rest of float
  | After_stall_interval of float

let retry_start_walking ?keeper_name ~spill ~now (lane : Keeper_walk_order.deferred_runtime_lane) =
  let route =
    Keeper_runtime_failure_route.route_of_error
      ~boundary:Keeper_runtime_failure_route.Agent_core_execution
      lane.failure
  in
  match
    Keeper_walk_rest.next_dispatch_after_failure
      ?keeper_name
      ~spill
      ~now
      ~route
      ~assignment_id:lane.assignment_id
      (Some lane)
  with
  | Some (Keeper_walk_rest.Wait_until { release_at; waiting_on = _; basis = _ }) ->
    After_path_rest release_at
  | Some (Keeper_walk_rest.Dispatch_now { runtime_id }) ->
    let stall () =
      After_stall_interval
        (now +. Env_config_keeper.KeeperKeepalive.stall_retry_interval_sec ())
    in
    (match lane.retry_pacing with
     | Keeper_walk_order.Follow_standing -> Claimable_now
     | Stall_before_retry -> stall ()
     | Stalled_handoff ->
       (match Keeper_walk_order.resumed_member lane runtime_id with
        | Untried -> Claimable_now
        | Retry_of_tried | Failed_last -> stall ()))
  | None -> Claimable_now

(* A Keeper's deferred retry walks as that Keeper: its spread order and, for an
   operator Keeper, the spare lane. *)
let retry_start ~keeper_name ~now lane =
  retry_start_walking ~keeper_name ~spill:(Runtime.spill_of_keeper ~keeper_name) ~now lane

let not_before_of_start = function
  | Claimable_now -> None
  | After_path_rest at | After_stall_interval at -> Some at

let defer ~base_path ~keeper_name ~operation_id ~session_dir ~session_id ~dispatch_snapshot
    (lane : Keeper_walk_order.deferred_runtime_lane) =
  let* snapshot = load_owned ~operation_id ~session_dir ~session_id in
  let* () = Keeper_turn_history.retain ~session_dir snapshot
    |> Checkpoint.require_confirmed_installation
    |> Result.map ignore
    |> Result.map_error (fun _ -> "direct runtime checkpoint retention is not durably confirmed") in
  let checkpoint = Keeper_turn_history.snapshot_reference snapshot in
  let start = retry_start ~keeper_name ~now:(Time_compat.now ()) lane in
  let not_before = not_before_of_start start in
  let* continuation = Semantic.runtime_retry ~not_before ~checkpoint ~assignment_id:lane.assignment_id
    ~failed_runtime_id:lane.failed_runtime_id ~next_runtime_id:lane.next_runtime_id
    ~later_runtime_ids:lane.later_runtime_ids in
  let* operation = Owner.exact_operation ~base_path ~keeper_name operation_id |> owner_result in
  match operation with
  | None -> Error "direct operation disappeared before continuation commit"
  | Some operation ->
    Owner.defer_direct_runtime_retry ~base_path ~keeper_name ~operation_id
      ~execution_digest:operation.execution_digest ~continuation
      ~retry_wait:(match start with
        | After_path_rest _ -> Some (retry_wait ~keeper_name ~dispatch_snapshot ~lane)
        | Claimable_now | After_stall_interval _ -> None)
    |> owner_result |> Result.map (fun _ -> ())

module For_testing = struct
  let validate_scope = validate_scope
  type nonrec retry_start = retry_start =
    | Claimable_now
    | After_path_rest of float
    | After_stall_interval of float
  let retry_start ~now lane = retry_start_walking ~spill:Runtime.Own_assignment_only ~now lane
  let retry_wait = retry_wait
  let restore_retry = restore_retry
end

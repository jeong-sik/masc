open Result.Syntax
module Owner = Keeper_owner_registry
module Semantic = Keeper_semantic_execution
module Checkpoint = Keeper_checkpoint_store
module Snapshot = Keeper_repetition_snapshot

type admission =
  { checkpoint : Agent_core.Checkpoint.t
  ; observed : Semantic.runtime_retry
  ; lane : Keeper_turn_driver.deferred_runtime_lane
  }

let checkpoint admission = admission.checkpoint
let lane admission = admission.lane
let owner_result result = Result.map_error Owner.command_error_to_string result

let validate_scope ~operation_id (checkpoint : Agent_core.Checkpoint.t) =
  let* snapshot = Keeper_repetition_scope.load checkpoint.context
    |> Result.map_error Keeper_repetition_snapshot.error_to_string in
  match Keeper_repetition_snapshot.active snapshot with
  | Some scope when Keeper_execution_scope_id.equal scope
      (Keeper_execution_scope_id.direct_operation operation_id) -> Ok ()
  | Some _ | None -> Error "checkpoint does not own this direct operation's active execution scope"

let load_owned ~operation_id ~session_dir ~session_id =
  let* snapshot = Checkpoint.load_agent_core_exact_snapshot ~session_dir ~session_id
    |> Result.map_error (fun _ -> "direct continuation canonical checkpoint is unavailable or invalid") in
  let* () = validate_scope ~operation_id (Checkpoint.exact_snapshot_checkpoint snapshot) in
  Ok snapshot

let current_assignment keeper_name =
  match Runtime.runtime_id_for_keeper keeper_name with
  | Some assignment -> assignment
  | None ->
    (match Runtime_account_access.engine_keeper_admission keeper_name with
     | Runtime_account_access.Registered_operator_keeper -> Runtime.get_default_route ()
     | Runtime_account_access.Active_person_keeper _
     | Runtime_account_access.Owner_disabled _
     | Runtime_account_access.Unregistered_keeper
     | Runtime_account_access.Authz_uncertain -> "")

let rebase_retry ~keeper_name (retry : Semantic.runtime_retry) =
  let assignment_id = current_assignment keeper_name in
  match Runtime.resolve_assignment_for_keeper ~keeper_name assignment_id with
  | `Missing -> Error "current direct retry assignment is unavailable"
  | `Unavailable missing -> Error (Runtime.missing_catalog_model_to_string missing)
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
  if not (String.equal (current_assignment keeper_name) retry.assignment_id)
  then rebase_retry ~keeper_name retry
  else
    match Runtime.resolve_assignment_for_keeper ~keeper_name retry.assignment_id with
    | `Missing -> Error "saved direct retry assignment is unavailable"
    | `Unavailable missing -> Error (Runtime.missing_catalog_model_to_string missing)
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
  Keeper_turn_driver.restore_deferred_runtime_lane
    ~assignment_id:retry.assignment_id ~failed_runtime_id:retry.failed_runtime_id
    ~next_runtime_id:retry.next_runtime_id ~later_runtime_ids:retry.later_runtime_ids
    ~failure:(Agent_core.Error.Internal "restored checkpointed direct runtime continuation")

let rec retry_wait ~keeper_name ~dispatch_snapshot ~lane ~now ~observed =
  let current_snapshot = Runtime.keeper_dispatch_snapshot ~keeper_name in
  let dispatch_changed = not (Runtime.same_keeper_dispatch dispatch_snapshot current_snapshot)
    || not (String.equal (current_assignment keeper_name) lane.Keeper_turn_driver.assignment_id) in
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
          lane.Keeper_turn_driver.failure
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
    let { Keeper_turn_driver.release_at = revised; _ } =
      Keeper_turn_driver.stated_walk_rest ~now ~waiting_on ~release_at (Some lane)
    in
    if Float.compare revised now <= 0 then update_wait ~not_before:None
    else if Option.equal Float.equal retry.not_before (Some revised) then Ok Keeper_owner.Keep_retry_wait
    else update_wait ~not_before:(Some revised)
  | None ->
    let next_rest =
      Keeper_turn_driver.deferred_lane_rest ~keeper_name
        ~spill:(Runtime.spill_of_keeper ~keeper_name) ~now next_lane
    in
    match dispatch_changed, next_rest with
    | false, Keeper_turn_driver.Walk_waits_until { release_at; _ }
      when Option.fold ~none:false ~some:(fun saved -> Float.compare saved release_at >= 0)
             retry.not_before ->
      Ok Keeper_owner.Keep_retry_wait
    | _, (Keeper_turn_driver.Walk_waits_until _ | Keeper_turn_driver.Walk_head_serving _) ->
      (* Another request can extend the rest of the very same path. Keep
         the checkpoint and persist the observed absolute release before
         the owner considers the queued operation claimable. *)
      let not_before = match next_rest with
        | Keeper_turn_driver.Walk_waits_until {release_at; _} -> Some release_at
        | Keeper_turn_driver.Walk_head_serving _ -> None in
      update_wait ~not_before

let load ~base_path ~keeper_name ~operation_id ~session_dir ~session_id =
  let* pending = Owner.direct_runtime_retry ~base_path ~keeper_name ~operation_id |> owner_result in
  match pending with
  | None -> Ok None
  | Some observed ->
    (* Retention belongs to the reference's original trace in the admitted
       session root, even if the Keeper has since started another trace. *)
    let original_session_dir = Filename.concat (Filename.dirname session_dir)
      (Keeper_id.Trace_id.to_string observed.checkpoint.trace_id) in
    let* original = Checkpoint.load_retained_exact_snapshot ~session_dir:original_session_dir ~reference:observed.checkpoint
      |> Result.map_error (fun _ -> Printf.sprintf
        "original direct runtime checkpoint is unavailable or invalid (operation=%s trace=%s turn=%d sha256=%s); continuation cannot be replayed"
        (Keeper_chat_operation.Operation_id.to_string operation_id)
        (Keeper_id.Trace_id.to_string observed.checkpoint.trace_id)
        observed.checkpoint.turn_count observed.checkpoint.sha256) in
    let original_checkpoint = Checkpoint.exact_snapshot_checkpoint original in
    let* () = validate_scope ~operation_id original_checkpoint in
    let* current = Checkpoint.load_agent_core_exact_snapshot ~session_dir ~session_id
      |> Result.map_error (fun _ -> "current direct runtime checkpoint is unavailable") in
    let checkpoint = Checkpoint.exact_snapshot_checkpoint current in
    let* () =
      if List_util.is_prefix ~equal:( = ) original_checkpoint.messages checkpoint.messages
      then Ok ()
      else Error "current history no longer retains the original direct runtime input and effects" in
    let* source = Keeper_repetition_scope.load original_checkpoint.context
      |> Result.map_error Snapshot.error_to_string in
    let* target = Keeper_repetition_scope.load checkpoint.context
      |> Result.map_error Snapshot.error_to_string in
    let scope = Keeper_execution_scope_id.direct_operation operation_id in
    let* frame = Snapshot.restore_scope ~scope ~source ~target
      |> Result.map_error Snapshot.error_to_string in
    (* Restoring the scope and appending a recovery instruction would change
       later turns even if this retry can no longer run. Check before reading
       the old input or installing it in the current conversation. *)
    let* _ = restore_retry ~keeper_name observed in
    let* messages = match Snapshot.active target with
      | Some active when Keeper_execution_scope_id.equal active scope -> Ok checkpoint.messages
      | Some _ | None ->
        let* operation = Owner.exact_operation ~base_path ~keeper_name operation_id |> owner_result in
        (match Option.bind operation (fun operation -> operation.Keeper_chat_operation.input) with
         | None -> Error "original direct runtime operation input is unavailable"
         | Some input ->
           let* decoded = Keeper_chat_operation_payload.input_of_json input in
           let original_request = match decoded.turn_instructions with
             | None -> decoded.message
             | Some instructions -> decoded.message ^ "\n\nOriginal turn instructions:\n" ^ instructions in
           let resume = Agent_core.Types.make_message ~origin:Recovery_instruction ~role:User [Text (Printf.sprintf
             "Resume the original direct operation %s below. The preceding history includes its completed tool effects and newer shared work. Preserve those results and continue only the remaining work; do not repeat completed writes, Board posts, or peer requests.\nOriginal admitted input:\n%s"
             (Keeper_chat_operation.Operation_id.to_string operation_id)
             original_request)] in
           Ok (checkpoint.messages @ [resume])) in
    let context = Agent_core.Context.copy checkpoint.context ~eio:true in
    Keeper_repetition_scope.save context frame;
    let checkpoint = {checkpoint with Agent_core.Checkpoint.context; messages} in
    let* () = Checkpoint.save_agent_core_if_source ~keeper_name ~session_dir
        ~expected_source_ref:(Checkpoint.exact_snapshot_reference current)
        ~boundary:Agent_core.Checkpoint_objects.Turn_continues checkpoint
      |> Checkpoint.require_confirmed_installation
      |> Result.map ignore
      |> Result.map_error (fun _ -> "current-history direct runtime admission is not durably confirmed") in
    (* Reading the input and installing the checkpoint can yield. Resolve
       from the durable retry again so a new assignment owns the dispatch. *)
    let* dispatch_retry = restore_retry ~keeper_name observed in
    let lane = restored_lane dispatch_retry
      |> Keeper_turn_driver.resumed_runtime_lane ~keeper_name
           ~spill:(Runtime.spill_of_keeper ~keeper_name) ~now:(Time_compat.now ()) in
    Ok (Some {checkpoint; observed; lane})

let consume ~base_path ~keeper_name ~operation_id admission =
  Owner.resume_direct_runtime_retry ~base_path ~keeper_name ~operation_id
    ~observed:admission.observed |> owner_result

(* When a deferred chat retry becomes claimable, and what holds it until then.
   A retry is claimable when the next dispatch the heartbeat would make is
   (RFC-provider-path-rest §3.4). Both lanes read
   [Keeper_turn_driver.next_dispatch_after_failure], so they answer one failure
   the same way: a suffix whose walk head serves is claimable now; a resting
   head keeps the retry until its release ([After_path_rest]), and the Owner
   re-reads that rest while the retry cools. Claiming a retry on a resting path
   re-issues a refused call in a tight loop (the chat lane retry storm of the
   2026-09-10 drain investigation).
   A connection that did not open marks no path (#38403), so the walk head
   still serves after it. When that head is the runtime that could not
   connect, the retry waits the stall retry interval, the wait the heartbeat
   lane takes after the same failure with no suffix to hand over
   ([After_stall_interval]). No path standing releases it early: the path
   never received the request, so its standing says nothing about this
   host's network. A suffix whose head is another candidate is claimable at
   once, as the heartbeat lane continues on it. *)
type retry_start =
  | Claimable_now
  | After_path_rest of float
  | After_stall_interval of float

let retry_start_walking ?keeper_name ~spill ~now (lane : Keeper_turn_driver.deferred_runtime_lane) =
  let route =
    Keeper_runtime_failure_route.route_of_error
      ~boundary:Keeper_runtime_failure_route.Agent_core_execution
      lane.failure
  in
  match
    Keeper_turn_driver.next_dispatch_after_failure
      ?keeper_name
      ~spill
      ~now
      ~route
      ~assignment_id:lane.assignment_id
      (Some lane)
  with
  | Some (Keeper_turn_driver.Wait_until { release_at; waiting_on = _; basis = _ }) ->
    After_path_rest release_at
  | Some (Keeper_turn_driver.Dispatch_now { runtime_id }) ->
    if Keeper_runtime_failure_route.route_connection_not_opened route
       && String.equal runtime_id lane.failed_runtime_id
    then
      After_stall_interval
        (now +. Env_config_keeper.KeeperKeepalive.stall_retry_interval_sec ())
    else Claimable_now
  | None -> Claimable_now

(* A Keeper's deferred retry walks as that Keeper: its spread order and, for an
   operator Keeper, the spare lane. *)
let retry_start ~keeper_name ~now lane =
  retry_start_walking ~keeper_name ~spill:(Runtime.spill_of_keeper ~keeper_name) ~now lane

let not_before_of_start = function
  | Claimable_now -> None
  | After_path_rest at | After_stall_interval at -> Some at

let defer ~base_path ~keeper_name ~operation_id ~session_dir ~session_id ~dispatch_snapshot
    (lane : Keeper_turn_driver.deferred_runtime_lane) =
  let* snapshot = load_owned ~operation_id ~session_dir ~session_id in
  let* () = Checkpoint.retain_exact_snapshot ~session_dir snapshot
    |> Checkpoint.require_confirmed_installation
    |> Result.map ignore
    |> Result.map_error (fun _ -> "direct runtime checkpoint retention is not durably confirmed") in
  let checkpoint = Checkpoint.exact_snapshot_reference snapshot in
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
  let current_assignment = current_assignment
  let validate_scope = validate_scope
  type nonrec retry_start = retry_start =
    | Claimable_now
    | After_path_rest of float
    | After_stall_interval of float
  let retry_start ~now lane = retry_start_walking ~spill:Runtime.Own_assignment_only ~now lane
  let retry_wait = retry_wait
  let restore_retry = restore_retry
end

open Keeper_shutdown_types

module String_map = Map.Make (String)

type error =
  | Already_exists of string
  | Not_found of string
  | Io_error of string
  | Decode_error of string
  | Invalid_operation of Keeper_shutdown_types.invariant_error
  | Identity_mismatch of string
  | Revision_conflict of
      { expected : int
      ; actual : int
      }
  | Supersession_phase_mismatch of Keeper_shutdown_types.t
  | Supersession_intent_mismatch of Keeper_shutdown_types.t
  | Invalid_supersession_actor of string

type persist_blocked_result =
  | State_preserved of Keeper_shutdown_types.t
  | Blocked_persisted of Keeper_shutdown_types.t

type supersede_blocked_result =
  | Superseded_persisted of Keeper_shutdown_types.t
  | Superseded_already_persisted of Keeper_shutdown_types.t

(* What the operator is releasing. [Blocked_operator_stop] carries no
   effect-duplication risk: the shutdown worker failed, so the turn it was
   finalizing did not proceed. [Unreconciled_turn] does: the process ended
   without a lane receipt while that turn was in flight, so its external
   effects may or may not have landed. The two are kept apart here so the
   durable [Superseded] record states which one an operator signed off on —
   the prior phase is overwritten by the supersession, so the turn cannot be
   recovered from the record afterwards. *)
type superseded_admission =
  | Blocked_operator_stop
  | Blocked_dashboard_purge
  | Unreconciled_turn of Keeper_shutdown_types.active_turn

type operator_metadata_supersession_token =
  { base_path : string
  ; keeper_name : string
  ; operation_id : Operation_id.t
  ; expected_revision : int
  ; actor : string
  ; superseded_admission : superseded_admission
  }

type corrupt_record =
  { keeper_name : string
  ; operation_id : Operation_id.t
  ; path : string
  ; error : error
  }

type inventory_entry =
  | Operation of Keeper_shutdown_types.t
  | Corrupt_record of corrupt_record

let canonical_corrupt_operation_ids inventory =
  inventory
  |> List.fold_left
       (fun selected -> function
          | Operation _ -> selected
          | Corrupt_record corrupt ->
            let operation_id =
              match String_map.find_opt corrupt.keeper_name selected with
              | None -> corrupt.operation_id
              | Some existing ->
                if
                  String.compare
                    (Operation_id.to_string corrupt.operation_id)
                    (Operation_id.to_string existing)
                  < 0
                then corrupt.operation_id
                else existing
            in
            String_map.add corrupt.keeper_name operation_id selected)
       String_map.empty
  |> String_map.bindings
;;

let error_to_string = function
  | Already_exists path -> Printf.sprintf "shutdown operation already exists: %s" path
  | Not_found path -> Printf.sprintf "shutdown operation not found: %s" path
  | Io_error detail -> Printf.sprintf "shutdown operation I/O failed: %s" detail
  | Decode_error detail -> Printf.sprintf "shutdown operation decode failed: %s" detail
  | Invalid_operation error ->
    Printf.sprintf
      "shutdown operation invariant failed: %s"
      (Keeper_shutdown_types.invariant_error_to_string error)
  | Identity_mismatch detail ->
    Printf.sprintf "shutdown operation identity mismatch: %s" detail
  | Revision_conflict { expected; actual } ->
    Printf.sprintf
      "shutdown operation revision conflict: expected %d, actual %d"
      expected
      actual
  | Supersession_phase_mismatch operation ->
    Printf.sprintf
      "shutdown operation is not an operator-supersedable blocked operation: keeper=%s operation=%s"
      operation.keeper_name
      (Operation_id.to_string operation.operation_id)
  | Supersession_intent_mismatch operation ->
    Printf.sprintf
      "shutdown operation cleanup intent cannot be superseded by metadata update: keeper=%s operation=%s reason=%s"
      operation.keeper_name
      (Operation_id.to_string operation.operation_id)
      (cleanup_reason_label operation.cleanup_intent.reason)
  | Invalid_supersession_actor detail ->
    Printf.sprintf "shutdown supersession actor is invalid: %s" detail
;;

type lock_access =
  | Read
  | Write

(* Per-key cross-context mutex registry. Shutdown operations are read and
   mutated by Eio fibers (lifecycle, HTTP, boot recovery) and pruned on a
   non-Eio OS systhread by [Server_runtime_startup_maintenance.startup_sweep_orphan_hygiene].
   [Eio.Mutex.use_rw ~protect:true] performs [Eio__core__Cancel.Get_context]
   even when uncontended and [Eio.Mutex.use_ro] suspends through an Eio effect
   when contended, both raising [Effect.Unhandled] on a systhread.
   [Cross_context_mutex] preserves cooperative cancellation-safe locking for
   Eio fibers (deferring cancellation on [Write] via [with_durable_lock])
   while serializing cleanly with non-Eio OS threads and Domains. *)
type operation_lock =
  { mutex : Cross_context_mutex.t
  ; mutable users : int
  }

let operation_locks : (string, operation_lock) Hashtbl.t = Hashtbl.create 16
let operation_locks_mutex = Stdlib.Mutex.create ()

let acquire_operation_lock key =
  Stdlib.Mutex.protect operation_locks_mutex (fun () ->
    match Hashtbl.find_opt operation_locks key with
    | Some lock ->
      lock.users <- lock.users + 1;
      lock
    | None ->
      let lock = { mutex = Cross_context_mutex.create (); users = 1 } in
      Hashtbl.add operation_locks key lock;
      lock)
;;

let release_operation_lock key lock =
  Stdlib.Mutex.protect operation_locks_mutex (fun () ->
    lock.users <- lock.users - 1;
    if lock.users = 0
    then
      match Hashtbl.find_opt operation_locks key with
      | Some current when current == lock -> Hashtbl.remove operation_locks key
      | Some _ | None -> ())
;;

let with_operation_lock ~access key f =
  let lock = acquire_operation_lock key in
  Fun.protect
    ~finally:(fun () -> release_operation_lock key lock)
    (fun () ->
       match access with
       | Write -> Cross_context_mutex.with_durable_lock lock.mutex f
       | Read -> Cross_context_mutex.with_lock lock.mutex f)
;;

let records_dir (config : Workspace.config) =
  Filename.concat (Workspace.keepers_runtime_dir config)
    (Common.keeper_runtime_store_dirname Common.Keeper_shutdown_operations)
;;

(* Prefixing the portable Keeper name makes the path component reversible and
   keeps the valid names [.] and [..] from becoming directory traversal. The
   one-byte codec also stays below the existing [<keeper>.json] meta-path
   overhead for every name that current persistence can represent. *)
let owner_dir_prefix = "_"

let owner_dir_name_of_keeper_name keeper_name =
  if Safe_identifier.is_portable_name keeper_name
  then Ok (owner_dir_prefix ^ keeper_name)
  else
    Error
      (Identity_mismatch
         (Safe_identifier.portable_name_error ~field:"shutdown Keeper owner"))
;;

let keeper_name_of_owner_dir_name owner_dir_name =
  let prefix_length = String.length owner_dir_prefix in
  if
    String.length owner_dir_name > prefix_length
    && String.equal
         (String.sub owner_dir_name 0 prefix_length)
         owner_dir_prefix
  then
    let keeper_name =
      String.sub
        owner_dir_name
        prefix_length
        (String.length owner_dir_name - prefix_length)
    in
    if Safe_identifier.is_portable_name keeper_name
    then Ok keeper_name
    else
      Error
        (Safe_identifier.portable_name_error ~field:"shutdown Keeper owner")
  else
    Error
      (Printf.sprintf
         "shutdown Keeper owner directory must use the %S codec"
         owner_dir_prefix)
;;

let keeper_records_dir config keeper_name =
  owner_dir_name_of_keeper_name keeper_name
  |> Result.map (fun owner_dir_name ->
    Filename.concat
      (records_dir config)
      owner_dir_name)
;;

let path ~config ~keeper_name operation_id =
  keeper_records_dir config keeper_name
  |> Result.map (fun keeper_dir ->
    Filename.concat
      keeper_dir
      (Keeper_shutdown_types.Operation_id.to_string operation_id ^ ".json"))
;;

let path_for_operation ~config (operation : Keeper_shutdown_types.t) =
  path
    ~config
    ~keeper_name:operation.keeper_name
    operation.operation_id
;;

let with_keeper_inventory_lock ~access ~config ~keeper_name f =
  match keeper_records_dir config keeper_name with
  | Error _ as error -> error
  | Ok keeper_dir -> with_operation_lock ~access keeper_dir f
;;

;;


let active_turn_to_json turn =
  `Assoc
    [ ( "lane"
      , match turn.lane with
        | None -> `Null
        | Some lane -> `String (admission_lane_to_string lane) )
    ; "admitted_at", Json_encode.float_opt turn.admitted_at
    ; "observed_turn_id", Json_encode.int_opt turn.observed_turn_id
    ; "observation_started_at", Json_encode.float_opt turn.observation_started_at
    ]
;;

let turn_disposition_to_json = function
  | No_inflight_turn -> `Assoc [ "kind", `String "no_inflight_turn" ]
  | Inflight_effect_unknown turn ->
    `Assoc
      [ "kind", `String "inflight_effect_unknown"
      ; "active_turn", active_turn_to_json turn
      ]
;;

let failure_to_json failure =
  `Assoc
    [ "stage", `String (failure_stage_to_string failure.stage)
    ; "detail", `String failure.detail
    ]
;;

let task_ids_to_json task_ids =
  `List
    (List.map
       (fun task_id -> `String (Keeper_id.Task_id.to_string task_id))
       task_ids)
;;

let cleanup_evidence_to_json evidence =
  `Assoc
    [ "settled_task_ids", task_ids_to_json evidence.settled_task_ids
    ; "pending_confirms_removed", `Int evidence.pending_confirms_removed
    ; ( "meta_snapshot_digest"
      , `String
          (Keeper_meta_json.Snapshot_digest.to_string
             evidence.meta_snapshot_digest) )
    ]
;;

let completion_receipt_to_json = function
  | Completion_delivery_failed { action; detail } ->
    `Assoc ["kind", `String "delivery_failed";
      "action", `String (completion_action_to_string action); "detail", `String detail]
  | Completion_not_requested -> `Assoc [ "kind", `String "not_requested" ]
  | Completion_pending action ->
    `Assoc
      [ "kind", `String "pending"
      ; "action", `String (completion_action_to_string action)
      ]
  | Completion_delivered action ->
    `Assoc
      [ "kind", `String "delivered"
      ; "action", `String (completion_action_to_string action)
      ]
;;

let finalization_evidence_to_json evidence =
  `Assoc
    [ "cleanup", cleanup_evidence_to_json evidence.cleanup
    ; "meta_removed", `Bool evidence.meta_removed
    ; "session_removed", `Bool evidence.session_removed
    ; "registry_unregistered", `Bool evidence.registry_unregistered
    ; "completion", completion_receipt_to_json evidence.completion
    ]
;;

let boot_replay_abandonment_to_json = function
  | Newer_operation operation_id ->
    `Assoc
      [ "kind", `String "newer_operation"
      ; "operation_id", `String (Operation_id.to_string operation_id)
      ]
  | Keeper_trace_changed -> `Assoc [ "kind", `String "keeper_trace_changed" ]
  | Keeper_claimed_new_tasks task_ids ->
    `Assoc
      [ "kind", `String "keeper_claimed_new_tasks"
      ; "task_ids", task_ids_to_json task_ids
      ]
;;

let supersession_to_json = function
  | Operator_blocked_purge_released { actor } ->
    `Assoc
      [ "kind", `String "operator_blocked_purge_released"
      ; "actor", `String actor
      ]
  | Operator_metadata_update { actor } ->
    `Assoc
      [ "kind", `String "operator_metadata_update"
      ; "actor", `String actor
      ]
  | Operator_reconciliation_accepted { actor; unreconciled_turn } ->
    `Assoc
      [ "kind", `String "operator_reconciliation_accepted"
      ; "actor", `String actor
      ; "unreconciled_turn", active_turn_to_json unreconciled_turn
      ]
  | Boot_replay_abandoned { blocked; abandonment } ->
    `Assoc
      [ "kind", `String "boot_replay_abandoned"
      ; "blocked", failure_to_json blocked
      ; "abandonment", boot_replay_abandonment_to_json abandonment
      ]
;;

let lane_ownership_to_json = function
  | Registered_lane lane_id ->
    `Assoc
      [ "kind", `String "registered_lane"
      ; "lane_id", `String (Keeper_lane.Id.to_string lane_id)
      ]
  | Dormant_meta -> `Assoc [ "kind", `String "dormant_meta" ]
;;

let cleanup_reason_to_json = function
  | Operator_stop_retain_meta ->
    `Assoc [ "kind", `String "operator_stop_retain_meta" ]
  | Operator_stop_remove_meta ->
    `Assoc [ "kind", `String "operator_stop_remove_meta" ]
  | Supervisor_cleanup ->
    `Assoc [ "kind", `String "supervisor_cleanup" ]
  | Dashboard_keeper_purge context ->
    `Assoc
      [ "kind", `String "dashboard_keeper_purge"
      ; "requested_name", `String context.requested_name
      ]
;;

let phase_to_json = function
  | Prepared -> `Assoc [ "kind", `String "prepared" ]
  | Joining_lanes -> `Assoc [ "kind", `String "joining_lanes" ]
  | Joined_idle -> `Assoc [ "kind", `String "joined_idle" ]
  | Finalizing_tasks settled_task_ids ->
    `Assoc
      [ "kind", `String "finalizing_tasks"
      ; "settled_task_ids", task_ids_to_json settled_task_ids
      ]
  | Cleanup_ready evidence ->
    `Assoc
      [ "kind", `String "cleanup_ready"
      ; "evidence", cleanup_evidence_to_json evidence
      ]
  | Reconciliation_required turn ->
    `Assoc
      [ "kind", `String "reconciliation_required"
      ; "active_turn", active_turn_to_json turn
      ]
  | Operator_absence_acknowledged ack ->
    `Assoc
      [ "kind", `String "operator_absence_acknowledged"
      ; "finalization", finalization_evidence_to_json ack.finalization
      ; "prior_revision", `Int ack.prior_revision
      ; "prior_updated_at", `String ack.prior_updated_at
      ; "prior_operation_sha256", `String ack.prior_operation_sha256
      ; "actor", `String ack.actor
      ; "reason", `String ack.reason
      ; "acknowledged_at", `String ack.acknowledged_at
      ; "backlog_version", `Int ack.backlog_version
      ]
  | Owner_absent absence ->
    `Assoc
      [ "kind", `String "owner_absent"
      ; "finalization", finalization_evidence_to_json absence.finalization
      ; "observed_at", `String absence.observed_at
      ]
  | Finalized evidence ->
    `Assoc
      [ "kind", `String "finalized"
      ; "evidence", finalization_evidence_to_json evidence
      ]
  | Blocked failure ->
    `Assoc
      [ "kind", `String "blocked"
      ; "failure", failure_to_json failure
      ]
  | Superseded supersession ->
    `Assoc
      [ "kind", `String "superseded"
      ; "supersession", supersession_to_json supersession
      ]
;;

let lane_outcome_to_json = function
  | Lane_completed -> `Assoc [ "kind", `String "completed" ]
  | Lane_shutdown_requested -> `Assoc [ "kind", `String "shutdown_requested" ]
  | Lane_cancelled_by_parent detail ->
    `Assoc
      [ "kind", `String "cancelled_by_parent"
      ; "detail", `String detail
      ]
  | Lane_failed detail ->
    `Assoc
      [ "kind", `String "failed"
      ; "detail", `String detail
      ]
;;

let terminal_to_json = function
  | Terminal_stopped -> `Assoc [ "kind", `String "stopped" ]
  | Terminal_crashed detail ->
    `Assoc
      [ "kind", `String "crashed"
      ; "detail", `String detail
      ]
;;

let join_evidence_to_json evidence =
  `Assoc
    [ "lane_outcome", lane_outcome_to_json evidence.lane_outcome
    ; "terminal", terminal_to_json evidence.terminal
    ; ( "cleanup_error"
      , match evidence.cleanup_error with
        | None -> `Null
        | Some detail -> `String detail )
    ]
;;

let to_json operation =
  `Assoc
    [ "schema_version", `Int operation.schema_version
    ; "revision", `Int operation.revision
    ; "operation_id", `String (Operation_id.to_string operation.operation_id)
    ; "keeper_name", `String operation.keeper_name
    ; "lane_ownership", lane_ownership_to_json operation.lane_ownership
    ; "trace_id", `String (Keeper_id.Trace_id.to_string operation.trace_id)
    ; "actor", `String operation.actor
    ; ( "cleanup_intent"
      , `Assoc
          [ "reason", cleanup_reason_to_json operation.cleanup_intent.reason
          ; "remove_session", `Bool operation.cleanup_intent.remove_session
          ] )
    ; "turn_disposition", turn_disposition_to_json operation.turn_disposition
    ; "expected_backlog_version", `Int operation.expected_backlog_version
    ; "owned_task_ids", task_ids_to_json operation.owned_task_ids
    ; ( "join_evidence"
      , match operation.join_evidence with
        | None -> `Null
        | Some evidence -> join_evidence_to_json evidence )
    ; "phase", phase_to_json operation.phase
    ; "created_at", `String operation.created_at
    ; "updated_at", `String operation.updated_at
    ]
;;

let decode_error field expected =
  Decode_error (Printf.sprintf "%s must be %s" field expected)
;;

let assoc field = function
  | `Assoc fields ->
    (match List.assoc_opt field fields with
     | Some value -> Ok value
     | None -> Error (Decode_error (Printf.sprintf "missing field %s" field)))
  | _ -> Error (decode_error field "inside an object")
;;

let string field json =
  match assoc field json with
  | Ok (`String value) -> Ok value
  | Ok _ -> Error (decode_error field "a string")
  | Error _ as error -> error
;;

let int field json =
  match assoc field json with
  | Ok (`Int value) -> Ok value
  | Ok _ -> Error (decode_error field "an integer")
  | Error _ as error -> error
;;

let bool field json =
  match assoc field json with
  | Ok (`Bool value) -> Ok value
  | Ok _ -> Error (decode_error field "a boolean")
  | Error _ as error -> error
;;

let optional_int field json =
  match assoc field json with
  | Ok `Null -> Ok None
  | Ok (`Int value) -> Ok (Some value)
  | Ok _ -> Error (decode_error field "an integer or null")
  | Error _ as error -> error
;;

let optional_float field json =
  match assoc field json with
  | Ok `Null -> Ok None
  | Ok (`Float value) -> Ok (Some value)
  | Ok (`Int value) -> Ok (Some (float_of_int value))
  | Ok _ -> Error (decode_error field "a number or null")
  | Error _ as error -> error
;;

let optional_string field json =
  match assoc field json with
  | Ok `Null -> Ok None
  | Ok (`String value) -> Ok (Some value)
  | Ok _ -> Error (decode_error field "a string or null")
  | Error _ as error -> error
;;

open Result.Syntax

let validate_operation operation =
  let* () = Keeper_shutdown_types.validate operation
    |> Result.map_error (fun error -> Invalid_operation error) in
  match operation.phase with
  | Operator_absence_acknowledged ack ->
    (* The digest names the record the acknowledgement replaced: the original
       [Finalized] observation, or boot recovery's [Owner_absent] observation
       of the same finalization. An [Owner_absent] record's [observed_at] is
       its [updated_at], so both are rebuilt from the retained fields alone. *)
    let replaced phase =
      { operation with revision = ack.prior_revision
      ; updated_at = ack.prior_updated_at; phase } in
    let digest_of record =
      Agent_core_sha256.hex (Yojson.Safe.to_string (to_json record)) in
    let candidates =
      [ replaced (Finalized ack.finalization)
      ; replaced (Owner_absent
          { finalization = ack.finalization; observed_at = ack.prior_updated_at }) ] in
    if List.exists
         (fun record -> String.equal (digest_of record) ack.prior_operation_sha256)
         candidates
    then Ok ()
    else
      Error (Invalid_operation (Invalid_absence_acknowledgement
        "retained original shutdown observation digest differs"))
  | Prepared | Joining_lanes | Joined_idle | Finalizing_tasks _ | Cleanup_ready _
  | Reconciliation_required _ | Finalized _ | Owner_absent _ | Blocked _ | Superseded _ -> Ok ()
;;

let active_turn_of_json json =
  let* lane =
    match assoc "lane" json with
    | Ok `Null -> Ok None
    | Ok (`String lane_wire) ->
      admission_lane_of_string lane_wire
      |> Result.map Option.some
      |> Result.map_error (fun e -> Decode_error e)
    | Ok _ -> Error (decode_error "lane" "a string or null")
    | Error _ as error -> error
  in
  let* admitted_at = optional_float "admitted_at" json in
  let* observed_turn_id = optional_int "observed_turn_id" json in
  let* observation_started_at = optional_float "observation_started_at" json in
  Ok { lane; admitted_at; observed_turn_id; observation_started_at }
;;

let turn_disposition_of_json json =
  let* kind = string "kind" json in
  match kind with
  | "no_inflight_turn" -> Ok No_inflight_turn
  | "inflight_effect_unknown" ->
    let* active_json = assoc "active_turn" json in
    let* turn = active_turn_of_json active_json in
    Ok (Inflight_effect_unknown turn)
  | value -> Error (Decode_error (Printf.sprintf "unknown turn disposition: %S" value))
;;

let failure_of_json json =
  let* stage_wire = string "stage" json in
  let* stage = failure_stage_of_string stage_wire |> Result.map_error (fun e -> Decode_error e) in
  let* detail = string "detail" json in
  Ok { stage; detail }
;;

let task_ids_field_of_json field json =
  match assoc field json with
  | Error _ as error -> error
  | Ok (`List values) ->
    List.fold_left
      (fun result value ->
         let* task_ids = result in
         match value with
         | `String raw ->
           let* task_id =
             Keeper_id.Task_id.of_string raw
             |> Result.map_error (fun e -> Decode_error e)
           in
           Ok (task_id :: task_ids)
         | _ -> Error (decode_error (field ^ "[]") "a string"))
      (Ok [])
      values
    |> Result.map List.rev
  | Ok _ -> Error (decode_error field "an array")
;;

let cleanup_evidence_of_json json =
  let* settled_task_ids = task_ids_field_of_json "settled_task_ids" json in
  let* pending_confirms_removed = int "pending_confirms_removed" json in
  let* meta_snapshot_digest_wire = string "meta_snapshot_digest" json in
  let* meta_snapshot_digest =
    Keeper_meta_json.Snapshot_digest.of_string meta_snapshot_digest_wire
    |> Result.map_error (fun detail -> Decode_error detail)
  in
  Ok { settled_task_ids; pending_confirms_removed; meta_snapshot_digest }
;;

let completion_receipt_of_json json =
  let* kind = string "kind" json in
  match kind with
  | "not_requested" -> Ok Completion_not_requested
  | "delivery_failed" ->
    let* action_wire = string "action" json in
    let* action = completion_action_of_string action_wire
      |> Result.map_error (fun detail -> Decode_error detail) in
    let* detail = string "detail" json in
    Ok (Completion_delivery_failed { action; detail })
  | "pending" ->
    let* action_wire = string "action" json in
    let* action =
      completion_action_of_string action_wire
      |> Result.map_error (fun detail -> Decode_error detail)
    in
    Ok (Completion_pending action)
  | "delivered" ->
    let* action_wire = string "action" json in
    let* action =
      completion_action_of_string action_wire
      |> Result.map_error (fun detail -> Decode_error detail)
    in
    Ok (Completion_delivered action)
  | value ->
    Error
      (Decode_error
         (Printf.sprintf "unknown shutdown completion receipt: %S" value))
;;

let finalization_evidence_of_json json =
  let* cleanup_json = assoc "cleanup" json in
  let* cleanup = cleanup_evidence_of_json cleanup_json in
  let* meta_removed = bool "meta_removed" json in
  let* session_removed = bool "session_removed" json in
  let* registry_unregistered = bool "registry_unregistered" json in
  let* completion_json = assoc "completion" json in
  let* completion = completion_receipt_of_json completion_json in
  Ok
    { cleanup
    ; meta_removed
    ; session_removed
    ; registry_unregistered
    ; completion
    }
;;

let boot_replay_abandonment_of_json json =
  let* kind = string "kind" json in
  match kind with
  | "newer_operation" ->
    let* operation_id_wire = string "operation_id" json in
    let* operation_id =
      Operation_id.of_string operation_id_wire
      |> Result.map_error (fun e -> Decode_error e)
    in
    Ok (Newer_operation operation_id)
  | "keeper_trace_changed" -> Ok Keeper_trace_changed
  | "keeper_claimed_new_tasks" ->
    let* task_ids = task_ids_field_of_json "task_ids" json in
    Ok (Keeper_claimed_new_tasks task_ids)
  | value ->
    Error
      (Decode_error
         (Printf.sprintf "unknown shutdown boot replay abandonment: %S" value))
;;

let supersession_of_json json =
  let* kind = string "kind" json in
  match kind with
  | "operator_blocked_purge_released" ->
    let* actor = string "actor" json in
    Ok (Operator_blocked_purge_released { actor })
  | "operator_metadata_update" ->
    let* actor = string "actor" json in
    Ok (Operator_metadata_update { actor })
  | "operator_reconciliation_accepted" ->
    let* actor = string "actor" json in
    let* turn_json = assoc "unreconciled_turn" json in
    let* unreconciled_turn = active_turn_of_json turn_json in
    Ok (Operator_reconciliation_accepted { actor; unreconciled_turn })
  | "boot_replay_abandoned" ->
    let* blocked_json = assoc "blocked" json in
    let* blocked = failure_of_json blocked_json in
    let* abandonment_json = assoc "abandonment" json in
    let* abandonment = boot_replay_abandonment_of_json abandonment_json in
    Ok (Boot_replay_abandoned { blocked; abandonment })
  | value ->
    Error
      (Decode_error
         (Printf.sprintf "unknown shutdown supersession: %S" value))
;;

let phase_of_json json =
  let* kind = string "kind" json in
  match kind with
  | "prepared" -> Ok Prepared
  | "joining_lanes" -> Ok Joining_lanes
  | "joined_idle" -> Ok Joined_idle
  | "finalizing_tasks" ->
    let* settled_task_ids = task_ids_field_of_json "settled_task_ids" json in
    Ok (Finalizing_tasks settled_task_ids)
  | "cleanup_ready" ->
    let* evidence_json = assoc "evidence" json in
    let* evidence = cleanup_evidence_of_json evidence_json in
    Ok (Cleanup_ready evidence)
  | "reconciliation_required" ->
    let* active_json = assoc "active_turn" json in
    let* turn = active_turn_of_json active_json in
    Ok (Reconciliation_required turn)
  | "operator_absence_acknowledged" ->
    let* finalization_json = assoc "finalization" json in
    let* finalization = finalization_evidence_of_json finalization_json in
    let* prior_revision = int "prior_revision" json in
    let* prior_updated_at = string "prior_updated_at" json in
    let* prior_operation_sha256 = string "prior_operation_sha256" json in
    let* actor = string "actor" json in
    let* reason = string "reason" json in
    let* acknowledged_at = string "acknowledged_at" json in
    let* backlog_version = int "backlog_version" json in
    Ok (Operator_absence_acknowledged
      { finalization; prior_revision; prior_updated_at; prior_operation_sha256; actor; reason;
        acknowledged_at; backlog_version })
  | "owner_absent" ->
    let* finalization_json = assoc "finalization" json in
    let* finalization = finalization_evidence_of_json finalization_json in
    let* observed_at = string "observed_at" json in
    Ok (Owner_absent { finalization; observed_at })
  | "finalized" ->
    let* evidence_json = assoc "evidence" json in
    let* evidence = finalization_evidence_of_json evidence_json in
    Ok (Finalized evidence)
  | "blocked" ->
    let* failure_json = assoc "failure" json in
    let* failure = failure_of_json failure_json in
    Ok (Blocked failure)
  | "superseded" ->
    let* supersession_json = assoc "supersession" json in
    let* supersession = supersession_of_json supersession_json in
    Ok (Superseded supersession)
  | value -> Error (Decode_error (Printf.sprintf "unknown shutdown phase: %S" value))
;;

let lane_outcome_of_json json =
  let* kind = string "kind" json in
  match kind with
  | "completed" -> Ok Lane_completed
  | "shutdown_requested" -> Ok Lane_shutdown_requested
  | "cancelled_by_parent" ->
    let* detail = string "detail" json in
    Ok (Lane_cancelled_by_parent detail)
  | "failed" ->
    let* detail = string "detail" json in
    Ok (Lane_failed detail)
  | value -> Error (Decode_error (Printf.sprintf "unknown lane outcome: %S" value))
;;

let terminal_of_json json =
  let* kind = string "kind" json in
  match kind with
  | "stopped" -> Ok Terminal_stopped
  | "crashed" ->
    let* detail = string "detail" json in
    Ok (Terminal_crashed detail)
  | value -> Error (Decode_error (Printf.sprintf "unknown terminal outcome: %S" value))
;;

let join_evidence_of_json json =
  let* lane_json = assoc "lane_outcome" json in
  let* lane_outcome = lane_outcome_of_json lane_json in
  let* terminal_json = assoc "terminal" json in
  let* terminal = terminal_of_json terminal_json in
  let* cleanup_error = optional_string "cleanup_error" json in
  Ok { lane_outcome; terminal; cleanup_error }
;;

let optional_join_evidence_of_json json =
  match assoc "join_evidence" json with
  | Ok `Null -> Ok None
  | Ok evidence_json -> join_evidence_of_json evidence_json |> Result.map Option.some
  | Error _ as error -> error
;;

let lane_ownership_of_json json =
  let* kind = string "kind" json in
  match kind with
  | "registered_lane" ->
    let* lane_id_wire = string "lane_id" json in
    Keeper_lane.Id.of_string lane_id_wire
    |> Result.map (fun lane_id -> Registered_lane lane_id)
    |> Result.map_error (fun detail -> Decode_error detail)
  | "dormant_meta" -> Ok Dormant_meta
  | value ->
    Error
      (Decode_error
         (Printf.sprintf "unknown shutdown lane ownership: %S" value))
;;

let cleanup_reason_of_json json =
  let* kind = string "kind" json in
  match kind with
  | "operator_stop_retain_meta" -> Ok Operator_stop_retain_meta
  | "operator_stop_remove_meta" -> Ok Operator_stop_remove_meta
  | "supervisor_cleanup" -> Ok Supervisor_cleanup
  | "dashboard_keeper_purge" ->
    let* requested_name = string "requested_name" json in
    Ok (Dashboard_keeper_purge { requested_name })
  | value ->
    Error
      (Decode_error (Printf.sprintf "unknown shutdown cleanup reason: %S" value))
;;

let of_json json =
  let* decoded_schema_version = int "schema_version" json in
  let* () =
    if Int.equal decoded_schema_version schema_version
    then Ok ()
    else
      Error
        (Decode_error
           (Printf.sprintf
              "unsupported shutdown schema version: %d"
              decoded_schema_version))
  in
    let* operation_id_wire = string "operation_id" json in
    let* revision = int "revision" json in
    let* operation_id =
      Operation_id.of_string operation_id_wire
      |> Result.map_error (fun e -> Decode_error e)
    in
    let* keeper_name = string "keeper_name" json in
    let* lane_ownership_json = assoc "lane_ownership" json in
    let* lane_ownership = lane_ownership_of_json lane_ownership_json in
    let* trace_id_wire = string "trace_id" json in
    let* trace_id =
      Keeper_id.Trace_id.of_string trace_id_wire
      |> Result.map_error (fun e -> Decode_error e)
    in
    let* actor = string "actor" json in
    let* cleanup_json = assoc "cleanup_intent" json in
    let* reason_json = assoc "reason" cleanup_json in
    let* reason = cleanup_reason_of_json reason_json in
    let* remove_session = bool "remove_session" cleanup_json in
    let* turn_json = assoc "turn_disposition" json in
    let* turn_disposition = turn_disposition_of_json turn_json in
    let* expected_backlog_version = int "expected_backlog_version" json in
    let* owned_task_ids = task_ids_field_of_json "owned_task_ids" json in
    let* join_evidence = optional_join_evidence_of_json json in
    let* phase_json = assoc "phase" json in
    let* phase = phase_of_json phase_json in
    let* created_at = string "created_at" json in
    let* updated_at = string "updated_at" json in
    let operation =
      { schema_version
      ; revision
      ; operation_id
      ; keeper_name
      ; lane_ownership
      ; trace_id
      ; actor
      ; cleanup_intent = { reason; remove_session }
      ; turn_disposition
      ; expected_backlog_version
      ; owned_task_ids
      ; join_evidence
      ; phase
      ; created_at
      ; updated_at
      }
    in
    let* () = validate_operation operation in
    Ok operation
;;

let contextualize_error operation_path = function
  | Decode_error detail -> Decode_error (Printf.sprintf "%s: %s" operation_path detail)
  | Io_error detail -> Io_error (Printf.sprintf "%s: %s" operation_path detail)
  | Identity_mismatch detail ->
    Identity_mismatch (Printf.sprintf "%s: %s" operation_path detail)
  | ( Already_exists _
    | Not_found _
    | Invalid_operation _
    | Revision_conflict _
    | Supersession_phase_mismatch _
    | Supersession_intent_mismatch _
    | Invalid_supersession_actor _ ) as error ->
    error
;;

let load_path_unlocked ~operation_path ~keeper_name ~operation_id =
  if not (Fs_compat.file_exists operation_path)
  then Error (Not_found operation_path)
  else
    try
      let operation_result =
        Fs_compat.load_file operation_path
        |> Yojson.Safe.from_string
        |> of_json
        |> Result.map_error (contextualize_error operation_path)
      in
      match operation_result with
      | Error _ as error -> error
      | Ok operation
        when String.equal keeper_name operation.keeper_name
             && Operation_id.equal operation_id operation.operation_id -> Ok operation
      | Ok operation ->
        Error
          (Identity_mismatch
             (Printf.sprintf
                "%s: path owner=%s operation=%s, payload owner=%s operation=%s"
                operation_path
                keeper_name
                (Operation_id.to_string operation_id)
                operation.keeper_name
                (Operation_id.to_string operation.operation_id)))
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | Yojson.Json_error detail ->
      Error (Decode_error (Printf.sprintf "%s: %s" operation_path detail))
    | exn ->
      Error
        (Io_error
           (Printf.sprintf "%s: %s" operation_path (Printexc.to_string exn)))
;;

let persist_new ~config operation =
  let* () = validate_operation operation in
  let* operation_path = path_for_operation ~config operation in
  with_keeper_inventory_lock
    ~access:Write
    ~config
    ~keeper_name:operation.keeper_name
    (fun () ->
       with_operation_lock ~access:Write operation_path (fun () ->
         if Fs_compat.file_exists operation_path
         then Error (Already_exists operation_path)
         else
           Keeper_fs.save_json_atomic operation_path (to_json operation)
           |> Result.map_error (fun detail -> Io_error detail)))
;;

type terminal_delete_outcome =
  | Terminal_deleted
  | Terminal_retained

(* Unsettled completion retains its admission fence. Dashboard deletion
   records additionally remain as operator-visible receipts after delivery. *)
let reclaimable_terminal_phase (operation : Keeper_shutdown_types.t) =
  match operation.cleanup_intent.reason, operation.phase with
  (* The operator-facing deletion inventory consumes these receipts after
     the Keeper itself disappears, including across server restarts. *)
  | Dashboard_keeper_purge _, _ -> false
  | (Operator_stop_retain_meta, phase) | (Operator_stop_remove_meta, phase)
  | (Supervisor_cleanup, phase) -> match phase with
  | Keeper_shutdown_types.Owner_absent _
  | Keeper_shutdown_types.Operator_absence_acknowledged _ -> false
  | Keeper_shutdown_types.Superseded _ -> true
  | Keeper_shutdown_types.Finalized
      { completion = (Keeper_shutdown_types.Completion_pending _ | Completion_delivery_failed _); _ } -> false
  | Keeper_shutdown_types.Finalized
      { completion =
          ( Keeper_shutdown_types.Completion_not_requested
          | Keeper_shutdown_types.Completion_delivered _ )
      ; _
      } -> true
  | Keeper_shutdown_types.Prepared
  | Keeper_shutdown_types.Joining_lanes
  | Keeper_shutdown_types.Joined_idle
  | Keeper_shutdown_types.Finalizing_tasks _
  | Keeper_shutdown_types.Cleanup_ready _
  | Keeper_shutdown_types.Reconciliation_required _
  | Keeper_shutdown_types.Blocked _ -> false
;;

let try_rmdir_empty_owner_dir keeper_dir =
  match Unix.lstat keeper_dir with
  | stat when stat.Unix.st_kind = Unix.S_DIR ->
    (try
       Unix.rmdir keeper_dir;
       true
     with
     | Unix.Unix_error _ -> false)
  | _ -> false
  | exception Unix.Unix_error _ -> false
;;

let scan_keeper_dir ~inventory_locked ~config ~keeper_name =
  let* dir = keeper_records_dir config keeper_name in
  match Fs_compat.path_kind ~follow:false dir with
  | Fs_compat.Missing -> Ok []
  | Fs_compat.Other ->
    Error
      (Decode_error
         (Printf.sprintf
            "shutdown store owner entry is not a directory: %s"
            dir))
  | Fs_compat.Directory ->
    let with_inventory f =
      if inventory_locked then f () else with_operation_lock ~access:Read dir f
    in
    with_inventory (fun () ->
    (try
      Fs_compat.read_dir dir
      |> List.fold_left
           (fun result filename ->
              let* entries = result in
              if not (Filename.check_suffix filename ".json")
              then
                Error
                  (Decode_error
                     (Printf.sprintf
                        "unexpected shutdown store entry for Keeper %s: %s"
                        keeper_name
                        filename))
              else
                let raw_id = Filename.chop_suffix filename ".json" in
                let* operation_id =
                  Operation_id.of_string raw_id
                  |> Result.map_error (fun e -> Decode_error e)
                in
                let operation_path = Filename.concat dir filename in
                let entry =
                  with_operation_lock ~access:Read operation_path (fun () ->
                    match
                      load_path_unlocked
                        ~operation_path
                        ~keeper_name
                        ~operation_id
                    with
                    | Ok operation -> Operation operation
                    | Error error ->
                      Corrupt_record
                        { keeper_name; operation_id; path = operation_path; error })
                in
                Ok (entry :: entries))
           (Ok [])
      |> Result.map List.rev
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn -> Error (Io_error (Printexc.to_string exn))))
;;

(* A settled record is what keeps a [Blocked] sibling from replaying when it is
   newer than the sibling, or when their order is unknown because both were
   created in the same second. Without it the sibling becomes its Keeper's
   newest operation, and the next replay applies a stop the operator already
   moved past. An unreadable sibling may be such a stop, so it is an error
   rather than an absent one. *)
let holds_back_replayable_sibling operation inventory =
  List.fold_left
    (fun holds_back entry ->
       let* holds_back = holds_back in
       match entry with
       | Operation sibling ->
         Ok
           (holds_back
            || (Option.is_some (boot_replay sibling)
                && not (created_after sibling operation)))
       | Corrupt_record corrupt -> Error corrupt.error)
    (Ok false)
    inventory
;;

let delete_terminal ~config ~keeper_name ~operation_id =
  let* keeper_dir = keeper_records_dir config keeper_name in
  let* operation_path = path ~config ~keeper_name operation_id in
  with_keeper_inventory_lock
    ~access:Write
    ~config
    ~keeper_name
    (fun () ->
       (* Read before taking this record's lock: the scan locks each record. *)
       let* inventory = scan_keeper_dir ~inventory_locked:true ~config ~keeper_name in
       let outcome =
         with_operation_lock ~access:Write operation_path (fun () ->
           if not (Fs_compat.file_exists operation_path)
           then Ok Terminal_deleted
           else
             match
               load_path_unlocked ~operation_path ~keeper_name ~operation_id
             with
             | Error error -> Error error
             | Ok operation when not (reclaimable_terminal_phase operation) ->
               Ok Terminal_retained
             | Ok operation ->
               let* holds_back = holds_back_replayable_sibling operation inventory in
               if holds_back
               then Ok Terminal_retained
               else (
                 match
                   Keeper_fs.remove_file_durable
                     ~ownership_root:config.Workspace.base_path
                     operation_path
                 with
                 | Ok () -> Ok Terminal_deleted
                 | Error error ->
                   Error
                     (Io_error
                        (Keeper_fs.durable_remove_error_to_string error))))
       in
       (match outcome with
        | Ok Terminal_deleted -> ignore (try_rmdir_empty_owner_dir keeper_dir)
        | Ok Terminal_retained | Error _ -> ());
       outcome)
;;

let replace ~config ~expected_revision operation =
  let* () = validate_operation operation in
  let* () = match operation.phase with
    | Operator_absence_acknowledged _ -> Error (Invalid_operation
        (Invalid_absence_acknowledgement "use the explicit absence acknowledgement transaction"))
    | Prepared | Joining_lanes | Joined_idle | Finalizing_tasks _ | Cleanup_ready _
    | Reconciliation_required _ | Finalized _ | Owner_absent _ | Blocked _ | Superseded _ -> Ok () in
  let* operation_path = path_for_operation ~config operation in
  with_keeper_inventory_lock
    ~access:Write
    ~config
    ~keeper_name:operation.keeper_name
    (fun () ->
       with_operation_lock ~access:Write operation_path (fun () ->
         match
           load_path_unlocked
             ~operation_path
             ~keeper_name:operation.keeper_name
             ~operation_id:operation.operation_id
         with
         | Error _ as error -> error
         | Ok existing when not (Int.equal existing.revision expected_revision) ->
           Error
             (Revision_conflict
                { expected = expected_revision; actual = existing.revision })
         | Ok _ when not (Int.equal operation.revision (expected_revision + 1)) ->
           Error
             (Revision_conflict
                { expected = expected_revision + 1
                ; actual = operation.revision
                })
         | Ok { phase = Operator_absence_acknowledged _; _ } ->
           Error (Invalid_operation (Invalid_absence_acknowledgement
             "acknowledged shutdown evidence is immutable"))
         | Ok existing when Keeper_shutdown_types.immutable_fields_equal existing operation ->
           Keeper_fs.save_json_atomic operation_path (to_json operation)
           |> Result.map_error (fun detail -> Io_error detail)
         | Ok
             { phase =
                 ( Prepared
                 | Joining_lanes
                 | Joined_idle
                 | Finalizing_tasks _
                 | Cleanup_ready _
                 | Reconciliation_required _
                 | Finalized _
                 | Owner_absent _
                 | Blocked _
                 | Superseded _ )
             ; _
             } ->
           Error
             (Identity_mismatch
                (Operation_id.to_string operation.operation_id))))
;;

let prepare_operator_metadata_supersession
      ~config
      ~keeper_name
      ~operation_id
      ~actor
  =
  let base_path =
    Keeper_registry_types.canonical_base_path_exn config.Workspace.base_path
  in
  let* actor =
    Workspace.validate_agent_name actor
    |> Result.map_error (fun detail -> Invalid_supersession_actor detail)
  in
  let* operation_path = path ~config ~keeper_name operation_id in
  match
    with_operation_lock ~access:Read operation_path (fun () ->
      load_path_unlocked ~operation_path ~keeper_name ~operation_id)
  with
  | Error _ as error -> error
  | Ok
      ({ phase = Blocked _
       ; cleanup_intent = { reason = Operator_stop_retain_meta; _ }
       ; revision
       ; _ } as _operation) ->
    Ok
      { base_path
      ; keeper_name
      ; operation_id
      ; expected_revision = revision
      ; actor
      ; superseded_admission = Blocked_operator_stop
      }
    (* #25491: a [Reconciliation_required] fence had no release path at all —
       the worker and boot recovery deliberately refuse to assume the turn's
       effects landed, and the operator was refused too, which left the keeper
       with no reachable state at all.
       #25522 later taught boot recovery to settle the phase automatically
       ([settled_reconciliation_state]); this operator route remains as the
       manual release for records whose boot-settle persist failed. *)
  | Ok
      ({ phase = Reconciliation_required turn
       ; cleanup_intent = { reason = Operator_stop_retain_meta; _ }
       ; revision
       ; _ } as _operation) ->
    Ok
      { base_path
      ; keeper_name
      ; operation_id
      ; expected_revision = revision
      ; actor
      ; superseded_admission = Unreconciled_turn turn
      }
  | Ok
      ({ phase = Superseded (Operator_blocked_purge_released _)
       ; revision
       ; _ } as _operation) ->
    (* Idempotent: a second release of the same purge re-mints the same token
       rather than reporting a phase mismatch. *)
    Ok
      { base_path
      ; keeper_name
      ; operation_id
      ; expected_revision = revision
      ; actor
      ; superseded_admission = Blocked_dashboard_purge
      }
  | Ok
      ({ phase = Superseded (Operator_metadata_update _ | Operator_reconciliation_accepted _)
       ; revision
       ; _ } as _operation) ->
    Ok
      { base_path
      ; keeper_name
      ; operation_id
      ; expected_revision = revision
      ; actor
      ; superseded_admission = Blocked_operator_stop
      }
  (* A purge whose worker died in [Joining_lanes] holds the admission fence,
     and that fence is what stops its own reissue: meta cannot be materialized
     while it is held, and [Keeper_dashboard_purge.resolve] needs that meta to
     build a target. Releasing it is the only exit, and it is as safe here as
     for an operator stop -- the phase, not the intent, is what says the work
     failed. *)
  | Ok
      ({ phase = Blocked _
       ; cleanup_intent = { reason = Dashboard_keeper_purge _; _ }
       ; revision
       ; _ } as _operation) ->
    Ok
      { base_path
      ; keeper_name
      ; operation_id
      ; expected_revision = revision
      ; actor
      ; superseded_admission = Blocked_dashboard_purge
      }
  | Ok
      ({ phase = Blocked _
       ; cleanup_intent =
           { reason = Operator_stop_remove_meta | Supervisor_cleanup; _ }
       ; _
       } as operation) ->
    Error (Supersession_intent_mismatch operation)
  | Ok
      (( { phase =
             ( Prepared
             | Joining_lanes
             | Joined_idle
             | Finalizing_tasks _
             | Cleanup_ready _
             | Finalized _
             | Owner_absent _
             | Operator_absence_acknowledged _
             | Superseded (Boot_replay_abandoned _) )
         ; _
         }
       | { phase = Reconciliation_required _
         ; cleanup_intent =
             { reason =
                 ( Operator_stop_remove_meta
                 | Supervisor_cleanup
                 | Dashboard_keeper_purge _ )
             ; _
             }
         ; _
         } ) as operation) -> Error (Supersession_phase_mismatch operation)
;;

let supersession_token_operation_id (token : operator_metadata_supersession_token) =
  token.operation_id

let supersede_blocked_operator_stop ~config ~token ~now =
  let config_base_path =
    Keeper_registry_types.canonical_base_path_exn config.Workspace.base_path
  in
  if not (String.equal config_base_path token.base_path)
  then
    Error
      (Identity_mismatch
         (Printf.sprintf
            "supersession token BasePath mismatch: expected=%s actual=%s"
            token.base_path
            config_base_path))
  else
  let operation_path =
    path
      ~config
      ~keeper_name:token.keeper_name
      token.operation_id
  in
  let* operation_path = operation_path in
  with_keeper_inventory_lock
    ~access:Write
    ~config
    ~keeper_name:token.keeper_name
    (fun () ->
       with_operation_lock ~access:Write operation_path (fun () ->
         match
           load_path_unlocked
             ~operation_path
             ~keeper_name:token.keeper_name
             ~operation_id:token.operation_id
         with
         | Error _ as error -> error
         | Ok
             ({ phase =
                  Superseded
                    ( Operator_metadata_update _
                    | Operator_reconciliation_accepted _
                    | Operator_blocked_purge_released _ )
              ; _ } as existing) ->
           Ok (Superseded_already_persisted existing)
         | Ok
             ({ phase = Blocked _ | Reconciliation_required _
              ; cleanup_intent = { reason = Operator_stop_retain_meta; _ }
              ; _ } as existing)
         | Ok
             ({ phase = Blocked _
              ; cleanup_intent = { reason = Dashboard_keeper_purge _; _ }
              ; _ } as existing) ->
           if not (Int.equal existing.revision token.expected_revision)
           then
             Error
               (Revision_conflict
                  { expected = token.expected_revision; actual = existing.revision })
           else
             (* The recorded supersession follows the token minted at preflight,
                not the phase re-read here: preflight is what the operator acted
                on, and the revision check above proves nothing changed since. *)
             let supersession =
               match token.superseded_admission with
               | Blocked_operator_stop ->
                 Operator_metadata_update { actor = token.actor }
               | Blocked_dashboard_purge ->
                 Operator_blocked_purge_released { actor = token.actor }
               | Unreconciled_turn unreconciled_turn ->
                 Operator_reconciliation_accepted
                   { actor = token.actor; unreconciled_turn }
             in
             let superseded =
               { existing with
                 revision = existing.revision + 1
               ; phase = Superseded supersession
               ; updated_at = now ()
               }
             in
             Keeper_fs.save_json_atomic operation_path (to_json superseded)
             |> Result.map_error (fun detail -> Io_error detail)
             |> Result.map (fun () -> Superseded_persisted superseded)
         | Ok
             ({ phase = Blocked _
              ; cleanup_intent =
                  { reason = Operator_stop_remove_meta | Supervisor_cleanup; _ }
              ; _
              } as existing) ->
           Error (Supersession_intent_mismatch existing)
         | Ok
             (( { phase =
                    ( Prepared
                    | Joining_lanes
                    | Joined_idle
                    | Finalizing_tasks _
                    | Cleanup_ready _
                    | Finalized _
                    | Owner_absent _
                    | Operator_absence_acknowledged _
                    | Superseded (Boot_replay_abandoned _) )
                ; _
                }
              | { phase = Reconciliation_required _
                ; cleanup_intent =
                    { reason =
                        ( Operator_stop_remove_meta
                        | Supervisor_cleanup
                        | Dashboard_keeper_purge _ )
                    ; _
                    }
                ; _
                } ) as existing) -> Error (Supersession_phase_mismatch existing)))
;;

let persist_blocked_latest ~config ~identity ~failure ~now =
  let* () = validate_operation identity in
  let* operation_path = path_for_operation ~config identity in
  with_keeper_inventory_lock
    ~access:Write
    ~config
    ~keeper_name:identity.keeper_name
    (fun () ->
       with_operation_lock ~access:Write operation_path (fun () ->
         match
           load_path_unlocked
             ~operation_path
             ~keeper_name:identity.keeper_name
             ~operation_id:identity.operation_id
         with
         | Error _ as error -> error
         | Ok existing
           when not
                  (Keeper_shutdown_types.immutable_fields_equal existing identity) ->
           Error (Identity_mismatch (Operation_id.to_string identity.operation_id))
         | Ok existing ->
           (match existing.phase with
            | Finalized _ | Blocked _ | Reconciliation_required _ | Superseded _
            | Owner_absent _ | Operator_absence_acknowledged _ ->
              Ok (State_preserved existing)
            | Prepared | Joining_lanes | Joined_idle | Finalizing_tasks _
            | Cleanup_ready _ ->
              let blocked =
                { existing with
                  revision = existing.revision + 1
                ; phase = Blocked failure
                ; updated_at = now ()
                }
              in
              Keeper_fs.save_json_atomic operation_path (to_json blocked)
              |> Result.map_error (fun detail -> Io_error detail)
              |> Result.map (fun () -> Blocked_persisted blocked))))
;;

let load ~config ~keeper_name operation_id =
  let* operation_path = path ~config ~keeper_name operation_id in
  with_operation_lock ~access:Read operation_path (fun () ->
    load_path_unlocked ~operation_path ~keeper_name ~operation_id)
;;

let corrupt_operation_id_for_keeper ~config ~keeper_name =
  let* inventory = scan_keeper_dir ~inventory_locked:false ~config ~keeper_name in
  Ok
    (canonical_corrupt_operation_ids inventory
     |> List.assoc_opt keeper_name)
;;

let scan_inventory ~config =
  let dir = records_dir config in
  try
    match Fs_compat.path_kind ~follow:false dir with
    | Fs_compat.Missing -> Ok []
    | Fs_compat.Other ->
      Error
        (Decode_error
           (Printf.sprintf
              "shutdown store inventory is not a directory: %s"
              dir))
    | Fs_compat.Directory ->
      Fs_compat.read_dir dir
      |> List.fold_left
           (fun result owner_dir_name ->
              let* entries = result in
              let owner_path = Filename.concat dir owner_dir_name in
              let* validated_name =
                keeper_name_of_owner_dir_name owner_dir_name
                |> Result.map_error (fun detail ->
                  Decode_error
                    (Printf.sprintf
                       "shutdown store entry has no isolatable Keeper owner: %s (%s)"
                       owner_path
                       detail))
              in
              let* keeper_entries =
                scan_keeper_dir ~inventory_locked:false ~config ~keeper_name:validated_name
              in
              Ok (List.rev_append keeper_entries entries))
           (Ok [])
      |> Result.map List.rev
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error (Io_error (Printexc.to_string exn))
;;

type prune_report =
  { pruned_operations : int
  ; pruned_empty_dirs : int
  }

let prune_terminal_and_empty_dirs ?now ~config ~older_than_seconds () =
  (* NDT-OK: retention of settled shutdown records is explicitly wall-clock mtime based. *)
  let now = match now with Some ts -> ts | None -> Unix.gettimeofday () in
  let cutoff = now -. Float.max 0.0 older_than_seconds in
  let* entries = scan_inventory ~config in
  let corrupt_keepers =
    List.filter_map
      (function
        | Operation _ -> None
        | Corrupt_record corrupt -> Some corrupt.keeper_name)
      entries
  in
  let pruned_operations = ref 0 in
  let pruned_empty_dirs = ref 0 in
  List.iter
    (function
      | Corrupt_record _ -> ()
      | Operation operation ->
        if (not (List.mem operation.keeper_name corrupt_keepers))
           && reclaimable_terminal_phase operation
        then (
          match
            path_for_operation ~config operation, keeper_records_dir config operation.keeper_name
          with
          | Ok operation_path, Ok keeper_dir ->
            let eligible =
              match Unix.lstat operation_path with
              | stat when stat.Unix.st_kind = Unix.S_REG -> stat.Unix.st_mtime <= cutoff
              | _ -> false
              | exception Unix.Unix_error _ -> false
            in
            if eligible
            then (
              let dir_existed_before =
                match Unix.lstat keeper_dir with
                | stat when stat.Unix.st_kind = Unix.S_DIR -> true
                | _ -> false
                | exception Unix.Unix_error _ -> false
              in
              match
                delete_terminal
                  ~config
                  ~keeper_name:operation.keeper_name
                  ~operation_id:operation.operation_id
              with
              | Ok Terminal_deleted ->
                incr pruned_operations;
                if dir_existed_before
                then (
                  match Unix.lstat keeper_dir with
                  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> incr pruned_empty_dirs
                  | _ -> ())
              | Ok Terminal_retained | Error _ -> ())
          | Error _, _ | _, Error _ -> ()))
    entries;
  let dir = records_dir config in
  (match Fs_compat.path_kind ~follow:false dir with
   | Fs_compat.Directory ->
     (match Fs_compat.read_dir dir with
      | owner_dirs ->
        List.iter
          (fun owner_dir_name ->
             match keeper_name_of_owner_dir_name owner_dir_name with
             | Error _ -> ()
             | Ok keeper_name ->
               if not (List.mem keeper_name corrupt_keepers)
               then
                 ignore
                   (with_keeper_inventory_lock ~access:Write ~config ~keeper_name (fun () ->
                      if try_rmdir_empty_owner_dir (Filename.concat dir owner_dir_name)
                      then incr pruned_empty_dirs;
                      Ok ())))
          owner_dirs
      | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
      | exception _ -> ())
   | Fs_compat.Missing | Fs_compat.Other -> ());
  Ok { pruned_operations = !pruned_operations; pruned_empty_dirs = !pruned_empty_dirs }
;;

let list_for_keeper ~config ~keeper_name =
  let* inventory = scan_keeper_dir ~inventory_locked:false ~config ~keeper_name in
  inventory
  |> List.fold_left
       (fun result entry ->
          let* operations = result in
          match entry with
          | Operation operation -> Ok (operation :: operations)
          | Corrupt_record corrupt -> Error corrupt.error)
       (Ok [])
  |> Result.map List.rev
;;

type absence_acknowledgement_result =
  | Absence_acknowledged of Keeper_shutdown_types.t
  | Absence_already_acknowledged of Keeper_shutdown_types.t

let acknowledge_absent_owner ~config ~keeper_name ~operation_id
    ~expected_revision ~check_inventory ~decide =
  let* operation_path = path ~config ~keeper_name operation_id in
  with_keeper_inventory_lock ~access:Write ~config ~keeper_name (fun () ->
    let* inventory = scan_keeper_dir ~inventory_locked:true ~config ~keeper_name in
    with_operation_lock ~access:Write operation_path (fun () ->
      let* current = load_path_unlocked ~operation_path ~keeper_name ~operation_id in
      match check_inventory inventory with
      | Error error -> Ok (Error error)
      | Ok () ->
      match current.phase with
      | Operator_absence_acknowledged ack
        when expected_revision = ack.prior_revision || expected_revision = current.revision ->
        Ok (Ok (Absence_already_acknowledged current))
      | ( Prepared
        | Joining_lanes
        | Joined_idle
        | Finalizing_tasks _
        | Cleanup_ready _
        | Reconciliation_required _
        | Finalized _
        | Owner_absent _
        | Operator_absence_acknowledged _
        | Blocked _
        | Superseded _ )
        when current.revision <> expected_revision ->
        Error (Revision_conflict { expected = expected_revision; actual = current.revision })
      | Prepared
      | Joining_lanes
      | Joined_idle
      | Finalizing_tasks _
      | Cleanup_ready _
      | Reconciliation_required _
      | Finalized _
      | Owner_absent _
      | Operator_absence_acknowledged _
      | Blocked _
      | Superseded _ ->
        match decide current inventory with
        | Error error -> Ok (Error error)
        | Ok (acknowledgement : absent_owner_acknowledgement) ->
          let* () =
            match current.phase with
            | Finalized evidence when evidence = acknowledgement.finalization -> Ok ()
            | Owner_absent { finalization; _ }
              when finalization = acknowledgement.finalization -> Ok ()
            | Prepared | Joining_lanes | Joined_idle | Finalizing_tasks _ | Cleanup_ready _
            | Reconciliation_required _ | Operator_absence_acknowledged _ | Blocked _ | Superseded _
            | (Finalized _|Owner_absent _) -> Error (Invalid_operation
                (Invalid_absence_acknowledgement "acknowledgement must retain original Finalized evidence"))
          in
          let acknowledged =
            { current with revision = current.revision + 1
            ; updated_at = acknowledgement.acknowledged_at
            ; phase = Operator_absence_acknowledged acknowledgement }
          in
          let* () = validate_operation acknowledged in
          let* () = Keeper_fs.save_json_atomic operation_path (to_json acknowledged)
            |> Result.map_error (fun detail -> Io_error detail) in
          Ok (Ok (Absence_acknowledged acknowledged))))
;;

type task_settlement_retry_plan =
  { backlog_version : int
  ; receipted_task_ids : Keeper_id.Task_id.t list
  }

type task_settlement_retry_result =
  | Task_settlement_retry_prepared of Keeper_shutdown_types.t
  | Task_settlement_retry_ineligible of Keeper_shutdown_types.t

let task_settlement_retry_eligible operation =
  let dormant = match operation.lane_ownership with
    | Dormant_meta -> true | Registered_lane _ -> false in
  let idle = match operation.turn_disposition with
    | No_inflight_turn -> true | Inflight_effect_unknown _ -> false in
  let blocked = match operation.phase with
    | Blocked { stage = Task_settlement; _ } -> true
    | Blocked { stage = (Task_discovery | Record_persist | Turn_cancel | Lane_cancel
        | Turn_join | Lane_join | Record_update | Unhandled_worker
        | Pending_confirm_cleanup | Approval_summary_retirement | Meta_read
        | Meta_update | Meta_remove | Session_remove | Registry_unregister); _ }
    | Prepared | Joining_lanes | Joined_idle | Finalizing_tasks _ | Cleanup_ready _
    | Reconciliation_required _ | Finalized _ | Owner_absent _
    | Operator_absence_acknowledged _ | Superseded _ -> false in
  dormant && idle && blocked
;;

let prepare_task_settlement_retry ~config ~keeper_name ~operation_id
    ~expected_revision ~decide =
  let* operation_path = path ~config ~keeper_name operation_id in
  with_keeper_inventory_lock ~access:Write ~config ~keeper_name (fun () ->
    let* inventory = scan_keeper_dir ~inventory_locked:true ~config ~keeper_name in
    with_operation_lock ~access:Write operation_path (fun () ->
      let* current = load_path_unlocked ~operation_path ~keeper_name ~operation_id in
      if current.revision <> expected_revision then
        Error (Revision_conflict { expected = expected_revision; actual = current.revision })
      else if not (task_settlement_retry_eligible current) then
        Ok (Ok (Task_settlement_retry_ineligible current))
      else match decide current inventory with
        | Error error -> Ok (Error error)
        | Ok plan ->
          let ids = plan.receipted_task_ids in
          let valid_ids = List.for_all (fun id ->
            List.exists (Keeper_id.Task_id.equal id) current.owned_task_ids) ids
            && List.length ids = List.length (List.sort_uniq
              (fun left right -> String.compare (Keeper_id.Task_id.to_string left)
                (Keeper_id.Task_id.to_string right)) ids) in
          if plan.backlog_version < 0 || not valid_ids then
            Ok (Ok (Task_settlement_retry_ineligible current))
          else
            let prepared = { current with revision = current.revision + 1
              ; expected_backlog_version = plan.backlog_version
              ; phase = Finalizing_tasks ids; updated_at = Masc_domain.now_iso () } in
            let* () = validate_operation prepared in
            let* () = Keeper_fs.save_json_atomic operation_path (to_json prepared)
              |> Result.map_error (fun detail -> Io_error detail) in
            Ok (Ok (Task_settlement_retry_prepared prepared))))
;;

module For_testing = struct
  let with_operation_write_lock ~config ~keeper_name operation_id f =
    let* operation_path = path ~config ~keeper_name operation_id in
    Ok (with_operation_lock ~access:Write operation_path f)
  ;;

  let operation_lock_users ~config ~keeper_name operation_id =
    let* operation_path = path ~config ~keeper_name operation_id in
    Ok
      (Stdlib.Mutex.protect operation_locks_mutex (fun () ->
         match Hashtbl.find_opt operation_locks operation_path with
         | Some lock -> lock.users
         | None -> 0))
  ;;
end

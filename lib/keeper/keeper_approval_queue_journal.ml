open Keeper_approval_queue_rules
open Keeper_approval_queue_result
open Keeper_approval_queue_codec
open Keeper_approval_queue_registry
open Keeper_approval_queue_persist

type resolve_error =
  | Human_resolution_required of string
  | Not_found of string
  | Already_resolved of string
  | Delivery_failed of
      { approval_id : string
      ; reason : string
      }
  | Persistence_failed of
      { approval_id : string
      ; storage_error : storage_error
      }

let resolve_error_to_string = function
  | Human_resolution_required id ->
    Printf.sprintf "approval %s requires one decision from an identified human" id
  | Not_found id -> Printf.sprintf "approval %s not found" id
  | Already_resolved id -> Printf.sprintf "approval %s already resolved" id
  | Delivery_failed { approval_id; reason } ->
    Printf.sprintf "approval %s resolution delivery failed: %s" approval_id reason
  | Persistence_failed { approval_id; storage_error } ->
    Printf.sprintf
      "approval %s queue persistence failed: %s"
      approval_id
      (storage_error_to_string storage_error)
;;

module Resolution_claims = Set_util.StringSet

let resolution_claims : Resolution_claims.t Atomic.t =
  Atomic.make Resolution_claims.empty
;;

let rec claim_resolution id =
  let claims = Atomic.get resolution_claims in
  if Resolution_claims.mem id claims
  then false
  else
    let claimed = Resolution_claims.add id claims in
    if Atomic.compare_and_set resolution_claims claims claimed
    then true
    else claim_resolution id
;;

let release_resolution_claim id =
  atomic_update resolution_claims (fun claims -> Resolution_claims.remove id claims)
;;

let resolve_store_readiness_error ~base_path ~approval_id =
  match next_sequence_lifecycle ~base_path with
  | Ready _ -> Ok ()
  | Unavailable storage_error ->
    Error (Persistence_failed { approval_id; storage_error })
  | Uninstalled ->
    let storage_error =
      { path = pending_store_path ~base_path
      ; reason =
          "gate_pending store is not installed; resolution requires a completed install"
      }
    in
    Error (Persistence_failed { approval_id; storage_error })
;;

type resolution_target =
  | Pending_resolution of pending_approval
  | Journaled_resolution of persisted_delivery

(* Both maps and store readiness are one observation. Callers hold the queue
   authority lock; no callback, audit append or delivery runs in this region. *)
let resolution_target_unlocked ~base_path ~id =
  match resolve_store_readiness_error ~base_path ~approval_id:id with
  | Error _ as error -> error
  | Ok () ->
    (match SMap.find_opt id (Atomic.get pending) with
     | Some entry when String.equal entry.audit_base_path base_path ->
       Ok (Pending_resolution entry)
     | Some _ -> Error (Not_found id)
     | None ->
       (match SMap.find_opt id (Atomic.get deliveries) with
        | Some delivery when String.equal delivery.entry.audit_base_path base_path ->
          Ok (Journaled_resolution delivery)
        | Some _ | None -> Error (Not_found id)))
;;

type prepared_resolution =
  | Newly_journaled of persisted_delivery
  | Previously_journaled of persisted_delivery

type resolution_origin =
  | Reviewed_by of Authz_types.User_id.t
  | Policy_decision of Keeper_approval_queue_rules_types.decision_source * string option

let resolution_identity = function
  | Reviewed_by user ->
    Keeper_approval_queue_rules_types.Human_operator, Some (Authz_types.User_id.to_string user)
  | Policy_decision (source, created_by) -> source, created_by
;;

let journal_resolution ~(expected : pending_approval) ~origin ~base_path ~id ~decision ~remember_rule ~rule_expires_at =
  let source, created_by = resolution_identity origin in
  (* A person's answer arrives with the account that gave it. A policy can
     only bring the judge's. *)
  let may_answer operation =
    let module Grant = Keeper_approval_queue_grant in
    match
      origin, Grant.review_answer ~operation ~source ~created_by ~remember_rule
    with
    | Reviewed_by _, Some (Grant.Answered_by_person _)
    | Policy_decision _, Some Grant.Answered_by_judge -> true
    | Reviewed_by _, (Some Grant.Answered_by_judge | None)
    | Policy_decision _, (Some (Grant.Answered_by_person _) | None) -> false
  in
  with_pending_store_lock (fun () ->
    match resolution_target_unlocked ~base_path ~id with
    | Error _ as error -> error
    | Ok (Pending_resolution entry | Journaled_resolution { entry; _ })
      (* A review can be recorded for work with no reply address. Recording
         it must never turn that missing address into a usable grant route. *)
      when not
        (Int.equal entry.sequence expected.sequence
         && String.equal entry.keeper_name expected.keeper_name
         && String.equal entry.tool_name expected.tool_name
         && String.equal entry.input_hash expected.input_hash
         && Keeper_continuation_channel.same_record
              entry.continuation_channel expected.continuation_channel) ->
      Error (Not_found id)
    | Ok (Pending_resolution entry | Journaled_resolution { entry; _ })
      when Keeper_gate_types.is_scoped_review entry.tool_name
           && not (may_answer entry.tool_name) ->
      Error (Human_resolution_required id)
    | Ok (Journaled_resolution delivery) -> Ok (Previously_journaled delivery)
    | Ok (Pending_resolution entry) ->
      let open Result.Syntax in
      let* resolution_sequence =
        match next_sequence_lifecycle ~base_path with
        | Ready sequence when sequence < max_int -> Ok sequence
        | Ready _ -> Error (Persistence_failed { approval_id = id; storage_error =
            { path = pending_store_path ~base_path
            ; reason = "approval sequence exhausted its integer representation" } })
        | Unavailable storage_error -> Error (Persistence_failed { approval_id = id; storage_error })
        | Uninstalled -> Error (Persistence_failed { approval_id = id; storage_error =
            { path = pending_store_path ~base_path; reason = "approval store is not installed" } })
      in
      let remember_rule =
        match decision with
        | Decision.Approve -> remember_rule
        | Decision.Reject _ -> false
      in
      let rule_expires_at = if remember_rule then rule_expires_at else None in
      let delivery =
        { entry
        ; resolution_sequence
        ; decision
        ; source
        ; remember_rule
        ; rule_expires_at
        ; created_by
        ; progress = Unspent
          (* NDT-OK: the journal owns the decision time; the [Resolved] row
             is stamped with it so a retry finds that row's day file. *)
        ; resolved_at = Unix.gettimeofday ()
          (* Durable before the append is tried, in this same write. *)
        ; ledger = Ledger_append_pending
        }
      in
      let updated_pending = SMap.remove id (Atomic.get pending) in
      let updated_deliveries = SMap.add id delivery (Atomic.get deliveries) in
      (match
         persist_snapshot_with_sequence_unlocked
           ~base_path
           ~next_sequence:(resolution_sequence + 1)
           ~pending_map:updated_pending
           ~delivery_map:updated_deliveries
       with
       | Error storage_error ->
         Error (Persistence_failed { approval_id = id; storage_error })
       | Ok () ->
         Atomic.set next_sequences
           (SMap.add base_path (resolution_sequence + 1) (Atomic.get next_sequences));
         write_pending updated_pending;
         Atomic.set deliveries updated_deliveries;
         Ok (Newly_journaled delivery)))
;;

open Keeper_approval_queue_rules
open Keeper_approval_queue_result
open Keeper_approval_queue_codec
open Keeper_approval_queue_registry
open Keeper_approval_queue_persist

type approved_delivery_lookup =
  | Approved_delivery_unconsumed of persisted_delivery
  | Approved_delivery_consumed of persisted_delivery

type grant_consumption_commit =
  | Consumption_without_audit of grant_consumption
  | Consumption_with_audit of persisted_delivery

type review_answer =
  | Answered_by_person of string
  | Answered_by_judge

type review =
  { reviewed_entry : pending_approval
  ; answer : review_answer
  ; reviewed_sequence : int
  }

let review_answer ~operation ~source ~created_by ~remember_rule =
  match Keeper_gate_types.scoped_review operation with
  | None -> None
  | Some _ when remember_rule -> None
  | Some who ->
    (match who, source, created_by with
     | (Keeper_gate_types.Person_only | Keeper_gate_types.Judge_first), Human_operator, Some reviewer
       when String.trim reviewer <> "" ->
       Some (Answered_by_person reviewer)
     | Keeper_gate_types.Judge_first, Auto_judge, Some _ -> Some Answered_by_judge
     | Keeper_gate_types.Judge_first, Auto_judge, None
     | Keeper_gate_types.Person_only, Auto_judge, (Some _ | None)
     | (Keeper_gate_types.Person_only | Keeper_gate_types.Judge_first), (Human_operator | Always_allowed), (Some _ | None) ->
       None)
;;

let review_of_delivery (delivery : persisted_delivery) =
  let entry = delivery.entry in
  review_answer ~operation:entry.tool_name ~source:delivery.source
    ~created_by:delivery.created_by ~remember_rule:delivery.remember_rule
  |> Option.map (fun answer ->
       { reviewed_entry = entry; answer; reviewed_sequence = delivery.resolution_sequence })
;;

let same_answer left right =
  match left, right with
  | Answered_by_person left, Answered_by_person right -> String.equal left right
  | Answered_by_judge, Answered_by_judge -> true
  | Answered_by_person _, Answered_by_judge | Answered_by_judge, Answered_by_person _ -> false
;;

let grant_workspace_mismatch ~base_path approval_id stored_base_path =
  Grant_workspace_mismatch
    { approval_id
    ; requested_base_path = base_path
    ; stored_base_path
    }
;;

let approved_delivery_unlocked ~base_path ~id =
  match SMap.find_opt base_path (Atomic.get unavailable_stores) with
  | Some error -> Error (Grant_store_unavailable error)
  | None ->
    (match SMap.find_opt id (Atomic.get deliveries) with
     | Some delivery ->
       let stored_base_path = delivery.entry.audit_base_path in
       if not (String.equal stored_base_path base_path)
       then Error (grant_workspace_mismatch ~base_path id stored_base_path)
       else
         (match delivery.decision with
          | Decision.Approve ->
            if delivery.grant_consumed
            then Ok (Approved_delivery_consumed delivery)
            else Ok (Approved_delivery_unconsumed delivery)
          | Decision.Reject _ ->
            Error (Grant_resolution_not_approved id))
     | None ->
       (match SMap.find_opt id (Atomic.get pending) with
        | Some entry ->
          if String.equal entry.audit_base_path base_path
          then Error (Grant_still_pending id)
          else
            Error
              (grant_workspace_mismatch
                 ~base_path
                 id
                 entry.audit_base_path)
        | None -> Error (Grant_resolution_missing id)))
;;

let approved_resolution_request ~base_path ~id =
  with_pending_store_lock (fun () ->
    match approved_delivery_unlocked ~base_path ~id with
    | Error _ as error -> error
    | Ok (Approved_delivery_consumed _) -> Ok None
    | Ok (Approved_delivery_unconsumed delivery) ->
      Ok
        (Some
           { keeper_name = delivery.entry.keeper_name
           ; tool_name = delivery.entry.tool_name
           ; input = delivery.entry.input
           }))
;;

(* The same keeper and exact continuation own both the opportunity to
   act and the receipt ending that opportunity. Only settlement may read
   an already spent review. *)
let review_on_route ~base_path ~id ~keeper_name ~channel ~spent =
  with_pending_store_lock (fun () ->
    match approved_delivery_unlocked ~base_path ~id with
    | Error _ as error -> error
    | Ok (Approved_delivery_consumed _) when not spent -> Ok None
    | Ok (Approved_delivery_unconsumed delivery | Approved_delivery_consumed delivery) ->
      if String.equal keeper_name delivery.entry.keeper_name
         && Keeper_continuation_channel.same_route channel delivery.entry.continuation_channel
      then Ok (review_of_delivery delivery)
      else Ok None)
;;

let approved_review ~base_path ~id ~keeper_name ~channel =
  review_on_route ~base_path ~id ~keeper_name ~channel ~spent:false
;;

let approved_resolution_state ~base_path ~id =
  with_pending_store_lock (fun () ->
    match approved_delivery_unlocked ~base_path ~id with
    | Error _ as error -> error
    | Ok (Approved_delivery_consumed _) -> Ok Resolution_consumed
    | Ok (Approved_delivery_unconsumed _) -> Ok Resolution_unconsumed)
;;

let matches_request (entry : pending_approval) ~keeper_name ~tool_name ~fingerprint =
  String.equal entry.keeper_name keeper_name
  && String.equal entry.tool_name tool_name
  && String.equal entry.input_hash fingerprint
;;

(* The Gate has just consumed this request. Read its durable origin rather
   than trusting the route on the wake. This lookup neither spends a grant
   nor grants one. Keep the queue lock out of all caller authorization. *)
let consumed_resolution_origin ~base_path ~id ~keeper_name ~tool_name ~input =
  let fingerprint = Keeper_approval_request_fingerprint.request_fingerprint input in
  with_pending_store_lock (fun () ->
    match approved_delivery_unlocked ~base_path ~id with
    | Ok (Approved_delivery_consumed { entry; source; created_by; replay_outcome = None; _ })
      when matches_request entry ~keeper_name ~tool_name ~fingerprint ->
      let human = match source with
        | Human_operator -> created_by
        | Always_allowed | Auto_judge -> None
      in
      Some (entry.continuation_channel, human)
    | Ok (Approved_delivery_consumed _ | Approved_delivery_unconsumed _) | Error _ -> None)
;;

(* Whatever was decided, and also while nothing is: this asks who asked. *)
let asked_in ~base_path ~id =
  with_pending_store_lock (fun () ->
    let entry =
      match SMap.find_opt id (Atomic.get deliveries) with
      | Some delivery -> Some delivery.entry
      | None -> SMap.find_opt id (Atomic.get pending)
    in
    match entry with
    | Some entry when String.equal entry.audit_base_path base_path -> entry.origin.turn_ref
    | Some (_ : pending_approval) | None -> None)
;;

let approved_resolution_delivery ~base_path ~id =
  with_pending_store_lock (fun () ->
    match approved_delivery_unlocked ~base_path ~id with
    | Error _ as error -> error
    | Ok (Approved_delivery_unconsumed delivery) ->
      Ok
        { request =
            { keeper_name = delivery.entry.keeper_name
            ; tool_name = delivery.entry.tool_name
            ; input = delivery.entry.input
            }
        ; state = Resolution_unconsumed
        ; replay_outcome = delivery.replay_outcome
        }
    | Ok (Approved_delivery_consumed delivery) ->
      Ok
        { request =
            { keeper_name = delivery.entry.keeper_name
            ; tool_name = delivery.entry.tool_name
            ; input = delivery.entry.input
            }
        ; state = Resolution_consumed
        ; replay_outcome = delivery.replay_outcome
        })
;;

let resolution_replay_outcome_equal left right =
  match left, right with
  | Replay_applied left, Replay_applied right
  | Replay_applied_with_warning left, Replay_applied_with_warning right
  | Replay_failed left, Replay_failed right
  | Replay_indeterminate left, Replay_indeterminate right ->
    left.artifact_ref = right.artifact_ref
    && List.map (fun reference -> Tool_output.normalized_artifact_ref_to_json
          (Tool_output.with_preview reference "")) left.retained_artifacts
       = List.map (fun reference -> Tool_output.normalized_artifact_ref_to_json
          (Tool_output.with_preview reference "")) right.retained_artifacts
  | Replay_applied _, Replay_failed _
  | Replay_applied _, Replay_applied_with_warning _
  | Replay_applied _, Replay_indeterminate _
  | Replay_applied_with_warning _, Replay_applied _
  | Replay_applied_with_warning _, Replay_failed _
  | Replay_applied_with_warning _, Replay_indeterminate _
  | Replay_failed _, Replay_applied _
  | Replay_failed _, Replay_applied_with_warning _
  | Replay_failed _, Replay_indeterminate _
  | Replay_indeterminate _, Replay_applied _
  | Replay_indeterminate _, Replay_applied_with_warning _
  | Replay_indeterminate _, Replay_failed _ ->
    false
;;

let record_consumed_resolution_replay ~base_path ~id ~outcome =
  with_pending_store_lock (fun () ->
    match SMap.find_opt base_path (Atomic.get replay_projection_errors) with
    | Some error -> Error (Grant_replay_projection_unavailable error)
    | None ->
      (match approved_delivery_unlocked ~base_path ~id with
       | Error _ as error -> error
       | Ok (Approved_delivery_unconsumed _) ->
         Error (Grant_replay_not_consumed id)
       | Ok (Approved_delivery_consumed delivery) ->
         (match delivery.replay_outcome with
          | Some existing when resolution_replay_outcome_equal existing outcome ->
            Ok Replay_already_recorded
          | Some _ -> Error (Grant_replay_outcome_conflict id)
          | None ->
            let updated_delivery =
              { delivery with replay_outcome = Some outcome }
            in
            let updated_deliveries =
              SMap.add id updated_delivery (Atomic.get deliveries)
            in
            (match
               save_replay_results_file_unlocked
                 ~base_path
                 ~delivery_map:updated_deliveries
             with
             | Error error ->
               Error (Grant_replay_projection_unavailable error)
             | Ok Fsync_completed ->
               Atomic.set deliveries updated_deliveries;
               (match durable_state_for ~base_path with
                | None -> ()
                | Some durable when SMap.mem id durable.durable_deliveries ->
                  set_durable_state
                    ~base_path
                    { durable with
                      durable_deliveries =
                        SMap.add id updated_delivery durable.durable_deliveries
                    }
                | Some _ -> ());
               Ok Replay_recorded
             | Ok (Visible_sync_unconfirmed reason) ->
               let error =
                 { path = replay_results_store_path ~base_path
                 ; reason
                 }
               in
               Error (Grant_replay_projection_unavailable error)))))
;;

(* The approval can be reloaded while its caller checks permissions.
   Revalidate its identity in the same critical section as consumption. *)
let matches_review review (delivery : persisted_delivery) =
  match review with
  | None -> not (Keeper_gate_types.is_scoped_review delivery.entry.tool_name)
  | Some review ->
    (match review_of_delivery delivery with
     | None -> false
     | Some current ->
       current.reviewed_sequence = review.reviewed_sequence
       && same_answer current.answer review.answer
       && Keeper_continuation_channel.same_route current.reviewed_entry.continuation_channel
            review.reviewed_entry.continuation_channel)
;;

(* A reviewer check can yield to a wake or to another request for review.
   Publish only the outstanding work observed after that check. *)
let review_wait_id review =
  let entry = review.reviewed_entry in
  let base_path = entry.audit_base_path in
  with_pending_store_lock (fun () ->
    match approved_delivery_unlocked ~base_path ~id:entry.id with
    | Error _ as error -> error
    | Ok (Approved_delivery_unconsumed delivery) ->
      Ok (if matches_review (Some review) delivery then Some entry.id else None)
    | Ok (Approved_delivery_consumed _) ->
      Ok (Keeper_approval_queue_state.find_pending_id_in_map (Atomic.get pending)
            ~base_path ~keeper_name:entry.keeper_name ~tool_name:entry.tool_name
            ~input_hash:entry.input_hash ~origin:entry.origin ~task_id:entry.task_id
            ~goal_id:entry.goal_id ~continuation_channel:entry.continuation_channel))
;;

let consume
      ~review
      ~base_path
      ~id
      ~keeper_name
      ~tool_name
      ~input
  =
  let fingerprint = Keeper_approval_request_fingerprint.request_fingerprint input in
  let result =
    with_pending_store_lock (fun () ->
      match approved_delivery_unlocked ~base_path ~id with
      | Error error -> Error error
      | Ok (Approved_delivery_consumed _) ->
        Ok (Consumption_without_audit Consumption_already_committed)
      | Ok (Approved_delivery_unconsumed delivery) ->
        if not (matches_review review delivery
                && matches_request delivery.entry ~keeper_name ~tool_name ~fingerprint)
        then Ok (Consumption_without_audit Consumption_not_matching)
        else
          let consumed_delivery = { delivery with grant_consumed = true } in
          let updated_deliveries =
            SMap.add id consumed_delivery (Atomic.get deliveries)
          in
          (match
             persist_snapshot_unlocked
               ~base_path
               ~pending_map:(Atomic.get pending)
               ~delivery_map:updated_deliveries
           with
           | Error error -> Error (Grant_store_unavailable error)
           | Ok () ->
             Atomic.set deliveries updated_deliveries;
             Ok (Consumption_with_audit delivery)))
  in
  match result with
  | Error _ as error -> error
  | Ok (Consumption_without_audit consumption) -> Ok consumption
  | Ok (Consumption_with_audit delivery) ->
    let entry = delivery.entry in
    let audit_receipt =
      Keeper_approval.Audit.record
        ~base_path
        ~event_type:Keeper_approval.Audit.Grant_consumed
        ~id
        ~keeper_name:entry.keeper_name
        ~tool_name:entry.tool_name
        ?turn_id:entry.turn_id
        ?task_id:entry.task_id
        ?goal_id:entry.goal_id
        ~source_approval_id:id
        ~decision_source:delivery.source
        ~decision:Decision.Approve
        ()
    in
    Ok (Consumption_committed audit_receipt)
;;

let consume_approved_resolution = consume ~review:None

let consume_review review =
  let entry = review.reviewed_entry in
  consume ~review:(Some review) ~base_path:entry.audit_base_path ~id:entry.id
    ~keeper_name:entry.keeper_name ~tool_name:entry.tool_name ~input:entry.input
;;

let close_review ~base_path ~id ~keeper_name ~channel =
  match review_on_route ~base_path ~id ~keeper_name ~channel ~spent:true with
  | Error _ as error -> error
  | Ok None -> Ok Consumption_not_matching
  | Ok (Some review) -> consume_review review
;;

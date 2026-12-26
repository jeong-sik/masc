open Keeper_approval_queue_rules
open Keeper_approval_queue_result
open Keeper_approval_queue_codec
open Keeper_approval_queue_registry
open Keeper_approval_queue_persist

type grant_consumption_commit =
  | Consumption_without_audit of grant_consumption
  | Consumption_with_audit of persisted_delivery

type 'person answer = 'person Scoped_review_laws.answer =
  | Answered_by_person of 'person
  | Answered_by_judge

type review_answer = string answer

type review =
  { reviewed_entry : pending_approval
  ; answer : review_answer
  ; reviewed_sequence : int
  }

let review_answer ~operation ~source ~created_by ~remember_rule =
  let by_whom =
    match source with
    | Human_operator -> Scoped_review_laws.A_person
    | Auto_judge -> Scoped_review_laws.The_judge
    | Always_allowed -> Scoped_review_laws.A_standing_rule
  in
  let named =
    Option.bind created_by (fun name -> if String.trim name = "" then None else created_by)
  in
  Option.bind (Keeper_gate_types.scoped_review operation) (fun asked ->
    Scoped_review_laws.answer_of asked by_whom named remember_rule)
;;

let review_of_delivery (delivery : persisted_delivery) =
  let entry = delivery.entry in
  review_answer ~operation:entry.tool_name ~source:delivery.source
    ~created_by:delivery.created_by ~remember_rule:delivery.remember_rule
  |> Option.map (fun answer ->
       { reviewed_entry = entry; answer; reviewed_sequence = delivery.resolution_sequence })
;;

let review_read_elsewhere entry answer ~sequence =
  { reviewed_entry = entry; answer; reviewed_sequence = sequence }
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
          | Decision.Approve -> Ok delivery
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

let request_of_delivery (delivery : persisted_delivery) : approved_resolution_request =
  { keeper_name = delivery.entry.keeper_name
  ; tool_name = delivery.entry.tool_name
  ; input = delivery.entry.input
  }
;;

let approved_resolution_request ~base_path ~id =
  with_pending_store_lock (fun () ->
    approved_delivery_unlocked ~base_path ~id
    |> Result.map (fun delivery ->
      if is_spent delivery then None else Some (request_of_delivery delivery)))
;;

(* The same keeper and exact continuation own both the opportunity to
   act and the receipt ending that opportunity. Only settlement may read
   an already spent review. *)
let review_on_route ~base_path ~id ~keeper_name ~channel ~spent =
  with_pending_store_lock (fun () ->
    match approved_delivery_unlocked ~base_path ~id with
    | Error _ as error -> error
    | Ok delivery when is_spent delivery && not spent -> Ok None
    | Ok delivery ->
      if String.equal keeper_name delivery.entry.keeper_name
         && Keeper_continuation_channel.same_route channel delivery.entry.continuation_channel
      then Ok (review_of_delivery delivery)
      else Ok None)
;;

let approved_review ~base_path ~id ~keeper_name ~channel =
  review_on_route ~base_path ~id ~keeper_name ~channel ~spent:false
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
    | Ok { entry; source; created_by; progress = Spent None; _ }
      when matches_request entry ~keeper_name ~tool_name ~fingerprint ->
      let human = match source with
        | Human_operator -> created_by
        | Always_allowed | Auto_judge -> None
      in
      Some (entry.continuation_channel, human)
    | Ok { progress = Unspent | Spent (_ : resolution_replay_outcome option); _ }
    | Error _ -> None)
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

let decided_by ~base_path ~id =
  with_pending_store_lock (fun () ->
    match SMap.find_opt id (Atomic.get deliveries) with
    | Some delivery when String.equal delivery.entry.audit_base_path base_path ->
      Some delivery.source
    | Some (_ : persisted_delivery) | None -> None)
;;

let approved_resolution_delivery ~base_path ~id =
  with_pending_store_lock (fun () ->
    approved_delivery_unlocked ~base_path ~id
    |> Result.map (fun (delivery : persisted_delivery) : approved_resolution_delivery ->
      { request = request_of_delivery delivery; progress = delivery.progress }))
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
       | Ok delivery ->
         (match delivery.progress with
          | Unspent -> Error (Grant_replay_not_consumed id)
          | Spent (Some existing) when resolution_replay_outcome_equal existing outcome ->
            Ok Replay_already_recorded
          | Spent (Some _) -> Error (Grant_replay_outcome_conflict id)
          | Spent None ->
            let updated_delivery =
              { delivery with progress = Spent (Some outcome) }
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
let matches_review checked (delivery : persisted_delivery) =
  let stored = review_of_delivery delivery in
  let same_row =
    match checked, stored with
    | Some checked, Some stored ->
      stored.reviewed_sequence = checked.reviewed_sequence
      && Keeper_continuation_channel.same_route stored.reviewed_entry.continuation_channel
           checked.reviewed_entry.continuation_channel
    | Some _, None | None, (Some _ | None) -> false
  in
  let answer = Option.map (fun (review : review) -> review.answer) in
  Scoped_review_laws.may_spend String.equal
    (Keeper_gate_types.review_operation delivery.entry.tool_name)
    (answer checked) (answer stored) same_row
;;

(* A reviewer check can yield to a wake or to another request for review.
   Publish only the outstanding work observed after that check. *)
let review_wait_id review =
  let entry = review.reviewed_entry in
  let base_path = entry.audit_base_path in
  with_pending_store_lock (fun () ->
    match approved_delivery_unlocked ~base_path ~id:entry.id with
    | Error _ as error -> error
    | Ok delivery when not (is_spent delivery) ->
      Ok (if matches_review (Some review) delivery then Some entry.id else None)
    | Ok (_ : persisted_delivery) ->
      Ok (Keeper_approval_queue_state.find_pending_id_in_map (Atomic.get pending)
            ~base_path ~keeper_name:entry.keeper_name ~tool_name:entry.tool_name
            ~input_hash:entry.input_hash ~origin:entry.origin ~task_id:entry.task_id
            ~goal_id:entry.goal_id ~continuation_channel:entry.continuation_channel))
;;

let spend
      ~audited_as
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
      | Ok delivery when is_spent delivery ->
        Ok (Consumption_without_audit Consumption_already_committed)
      | Ok delivery ->
        if not (matches_review review delivery
                && matches_request delivery.entry ~keeper_name ~tool_name ~fingerprint)
        then Ok (Consumption_without_audit Consumption_not_matching)
        else
          let consumed_delivery = { delivery with progress = Spent None } in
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
        ~event_type:audited_as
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

let consume_approved_resolution =
  spend ~audited_as:Keeper_approval.Audit.Grant_consumed ~review:None

let close_approved_resolution =
  spend ~audited_as:Keeper_approval.Audit.Grant_closed_unused ~review:None

let spend_review ~audited_as review =
  let entry = review.reviewed_entry in
  spend ~audited_as ~review:(Some review) ~base_path:entry.audit_base_path ~id:entry.id
    ~keeper_name:entry.keeper_name ~tool_name:entry.tool_name ~input:entry.input
;;

let consume_review = spend_review ~audited_as:Keeper_approval.Audit.Grant_consumed

let close_review ~base_path ~id ~keeper_name ~channel =
  match review_on_route ~base_path ~id ~keeper_name ~channel ~spent:true with
  | Error _ as error -> error
  | Ok None -> Ok Consumption_not_matching
  | Ok (Some review) ->
    spend_review ~audited_as:Keeper_approval.Audit.Grant_closed_unused review
;;

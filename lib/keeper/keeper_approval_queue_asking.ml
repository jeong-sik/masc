module Wire = Keeper_approval_queue_wire
module Grant = Keeper_approval_queue_grant
module Delivery = Keeper_approval_queue_delivery
module Submit = Keeper_approval_queue_submit
module Query = Keeper_approval_queue_query
open Keeper_approval_queue_result

type ask = Wire.question -> (Yojson.Safe.t, string) result

let elsewhere : ask option Atomic.t = Atomic.make None

(* What is not asked for by name fails instead of finding an empty queue. *)
let hold_elsewhere ~base_path ask =
  Keeper_approval_queue_registry.(
    with_pending_store_lock (fun () ->
      mark_store_unavailable_unlocked ~base_path
        { path = pending_store_path ~base_path; reason = "the masc server holds this queue" }));
  Atomic.set elsewhere (Some ask)
;;

let answer (question : Wire.question) (codec : 'answer Wire.codec) ~failed ~here =
  match Atomic.get elsewhere with
  | None -> here ()
  | Some ask ->
    (match Result.bind (ask question) codec.decode with
     | Ok answer -> answer
     | Error reason -> failed reason)
;;

let storage_failed ~base_path reason : storage_error =
  { path = Keeper_approval_queue_registry.pending_store_path ~base_path; reason }
;;

let no_storage ~base_path reason = Error (storage_failed ~base_path reason)
let no_grant ~base_path reason = Error (Grant_store_unavailable (storage_failed ~base_path reason))

(* A read whose caller cannot tell a failure from an absence. *)
let absent what reason =
  Log.Keeper.error "approvals: %s was not read: %s" what reason;
  None
;;

let asked ~tool_name ~input ~origin ~task_id ~goal_id ~continuation_channel : Wire.asked =
  { call = { tool_name; input }; origin; task_id; goal_id; continuation_channel }
;;

let open_request ~keeper_name ~tool_name ~input ~base_path ~origin ?task_id ?goal_id
    ?continuation_channel ()
  =
  answer
    (Open_request
       (asked ~tool_name ~input ~origin ~task_id ~goal_id ~continuation_channel))
    Wire.open_request ~failed:(no_storage ~base_path)
    ~here:
      (Submit.open_request ~keeper_name ~tool_name ~input ~base_path ~origin ?task_id ?goal_id
         ?continuation_channel)
;;

let submit_pending ~keeper_name ~tool_name ~input ~call_summary ~base_path ?turn_id ~origin
    ?request_context ?observation ?cable_handover ?task_id ?goal_id ?continuation_channel ()
  =
  answer
    (Submit
       { asked =
           asked ~tool_name ~input ~origin ~task_id ~goal_id ~continuation_channel
       ; call_summary
       ; turn_id
       ; request_context
       ; observation
       ; cable_handover
       })
    Wire.submitted ~failed:(no_storage ~base_path)
    ~here:
      (Submit.submit_pending ~keeper_name ~tool_name ~input ~call_summary ~base_path ?turn_id
         ~origin ?request_context ?observation ?cable_handover ?task_id ?goal_id
         ?continuation_channel)
;;

let start_judge ~base_path ~keeper_name ~tool_name ~approval_id reason ~here =
  answer
    (Start_judge { tool_name; approval_id; reason })
    Wire.judge_started ~failed:(no_storage ~base_path) ~here
;;

let person_refusal ~keeper_name ~tool_name ~input ~base_path =
  answer
    (Person_refusal { tool_name; input })
    Wire.person_refusal ~failed:(absent "a person's refusal")
    ~here:(fun () -> Submit.person_refusal ~keeper_name ~tool_name ~input ~base_path)
;;

let approved_resolution_request ~base_path ~id =
  answer (Approved_request id) Wire.approved_request ~failed:(no_grant ~base_path)
    ~here:(fun () -> Grant.approved_resolution_request ~base_path ~id)
;;

let approved_resolution_delivery ~base_path ~id =
  answer (Approved_delivery id) Wire.approved_delivery ~failed:(no_grant ~base_path)
    ~here:(fun () -> Grant.approved_resolution_delivery ~base_path ~id)
;;

let consume_approved_resolution ~base_path ~id ~keeper_name ~tool_name ~input =
  answer
    (Consume { approval_id = id; call = { tool_name; input } })
    Wire.consumed ~failed:(no_grant ~base_path)
    ~here:(fun () ->
      Grant.consume_approved_resolution ~base_path ~id ~keeper_name ~tool_name ~input)
;;

let record_consumed_resolution_replay ~base_path ~id ~outcome =
  answer
    (Record_replay { approval_id = id; outcome })
    Wire.replay_recorded ~failed:(no_grant ~base_path)
    ~here:(fun () -> Grant.record_consumed_resolution_replay ~base_path ~id ~outcome)
;;

let consumed_resolution_origin ~base_path ~id ~keeper_name ~tool_name ~input =
  answer
    (Consumed_origin { approval_id = id; call = { tool_name; input } })
    Wire.consumed_origin ~failed:(absent "where a decided call was asked")
    ~here:(fun () ->
      Grant.consumed_resolution_origin ~base_path ~id ~keeper_name ~tool_name ~input)
;;

let asked_in ~base_path ~id =
  answer (Asked_in id) Wire.asked_in ~failed:(absent "the turn that asked")
    ~here:(fun () -> Grant.asked_in ~base_path ~id)
;;

let approved_review ~base_path ~id ~keeper_name ~channel =
  answer
    (Approved_review { approval_id = id; channel })
    Wire.approved_review ~failed:(no_grant ~base_path)
    ~here:(fun () -> Grant.approved_review ~base_path ~id ~keeper_name ~channel)
;;

let base_path_of (review : Grant.review) = review.reviewed_entry.audit_base_path

let review_wait_id review =
  answer (Review_wait review) Wire.review_wait
    ~failed:(no_grant ~base_path:(base_path_of review))
    ~here:(fun () -> Grant.review_wait_id review)
;;

let consume_review review =
  answer (Consume_review review) Wire.consumed
    ~failed:(no_grant ~base_path:(base_path_of review))
    ~here:(fun () -> Grant.consume_review review)
;;

let observe_waiting_request ~base_path ~id =
  let read =
    answer (Waiting_request id) Wire.waiting_request ~failed:(no_storage ~base_path)
      ~here:(fun () ->
        Query.observe_waiting_request ~base_path ~id
        |> Result.map
             (Option.map (fun { Query.waiting_request; waiting_decision } ->
                waiting_request, waiting_decision)))
  in
  Result.map
    (Option.map (fun (waiting_request, waiting_decision) ->
       { Query.waiting_request; waiting_decision }))
    read
;;

let get_pending_entry_for_workspace ~base_path ~id =
  answer (Pending_entry id) Wire.pending_entry ~failed:(no_storage ~base_path)
    ~here:(fun () -> Query.get_pending_entry_for_workspace ~base_path ~id)
;;

let pending_entries_of_keeper ~base_path ~keeper_name =
  answer Entries Wire.entries_of_keeper
    ~failed:(fun reason : Wire.entries_of_keeper ->
      { revision = 0; entries = no_storage ~base_path reason })
    ~here:(fun () -> Query.pending_entries_of_keeper ~base_path ~keeper_name)
;;

let pending_count_for_keeper_in_workspace ~base_path ~keeper_name =
  (pending_entries_of_keeper ~base_path ~keeper_name).entries
  |> Result.map (fun (entries, _) -> List.length entries)
;;

let ensure_resolution_chat_projection ~base_path ~keeper_name ~approval_id ~tool_name ~decision =
  answer
    (Resolution_row { approval_id; tool_name; decision })
    Wire.row_written ~failed:Result.error
    ~here:(fun () ->
      Delivery.ensure_resolution_chat_projection ~base_path ~keeper_name ~approval_id ~tool_name
        ~decision)
;;

let ensure_replay_chat_projection ~base_path ~keeper_name ~approval_id ~tool_name ~outcome =
  answer
    (Replay_row { approval_id; tool_name; outcome })
    Wire.row_written ~failed:Result.error
    ~here:(fun () ->
      Delivery.ensure_replay_chat_projection ~base_path ~keeper_name ~approval_id ~tool_name
        ~outcome)
;;

let ensure_settled_continuation_chat_projection ~base_path ~keeper_name ~keep_unused ~resolution =
  answer
    (Settled_continuation { keep_unused; resolution })
    Wire.continuation_settled ~failed:Result.error
    ~here:(fun () ->
      Delivery.ensure_settled_continuation_chat_projection ~base_path ~keeper_name ~keep_unused
        ~resolution)
;;

let ensure_failed_continuation_on ~base_path ~keeper_name ~keep_unused ~resolution ~route =
  answer
    (Failed_continuation { settlement = { keep_unused; resolution }; route })
    Wire.continuation_settled ~failed:Result.error
    ~here:(fun () ->
      Delivery.ensure_failed_continuation_chat_projection ~base_path ~keeper_name ~keep_unused
        ~resolution ~route)
;;

let ensure_failed_continuation_chat_projection ~base_path ~keeper_name ~keep_unused ~resolution
    ~route
  =
  ensure_failed_continuation_on ~base_path ~keeper_name ~keep_unused ~resolution
    ~route:(Keeper_approval_queue_projection.failed_route route)
;;

let settle_called_off ~base_path ~keeper_name ~resolution =
  answer
    (Called_off resolution)
    Wire.row_written ~failed:Result.error
    ~here:(fun () -> Delivery.settle_called_off ~base_path ~keeper_name ~resolution)
;;

let approval_is_spent ~base_path (resolution : Keeper_event_queue.hitl_resolution) =
  match resolution.decision with
  | Hitl_rejected _ -> Ok false
  | Hitl_approved ->
    approved_resolution_delivery ~base_path ~id:resolution.approval_id
    |> Result.map (fun (delivery : approved_resolution_delivery) ->
      match delivery.progress with
      | Spent _ -> true
      | Unspent -> false)
;;

(* {1 The answers of the process that holds the queue} *)

let in_queue ~base_path ~keeper_name ~start_judge (question : Wire.question) : Yojson.Safe.t =
  let say (codec : _ Wire.codec) answer = codec.encode answer in
  match question with
  | Open_request { call = { tool_name; input }; origin; task_id; goal_id; continuation_channel } ->
    say Wire.open_request
      (Submit.open_request ~keeper_name ~tool_name ~input ~base_path ~origin ?task_id ?goal_id
         ?continuation_channel ())
  | Submit
      { asked =
          { call = { tool_name; input }; origin; task_id; goal_id; continuation_channel }
      ; call_summary
      ; turn_id
      ; request_context
      ; observation
      ; cable_handover
      } ->
    say Wire.submitted
      (Submit.submit_pending ~keeper_name ~tool_name ~input ~call_summary ~base_path ?turn_id
         ~origin ?request_context ?observation ?cable_handover ?task_id ?goal_id
         ?continuation_channel ())
  | Start_judge { tool_name; approval_id; reason } ->
    say Wire.judge_started (start_judge ~base_path ~keeper_name ~tool_name ~approval_id reason)
  | Person_refusal { tool_name; input } ->
    say Wire.person_refusal (Submit.person_refusal ~keeper_name ~tool_name ~input ~base_path)
  | Approved_request id ->
    say Wire.approved_request (Grant.approved_resolution_request ~base_path ~id)
  | Approved_delivery id ->
    say Wire.approved_delivery (Grant.approved_resolution_delivery ~base_path ~id)
  | Consume { approval_id = id; call = { tool_name; input } } ->
    say Wire.consumed
      (Grant.consume_approved_resolution ~base_path ~id ~keeper_name ~tool_name ~input)
  | Record_replay { approval_id = id; outcome } ->
    say Wire.replay_recorded (Grant.record_consumed_resolution_replay ~base_path ~id ~outcome)
  | Consumed_origin { approval_id = id; call = { tool_name; input } } ->
    say Wire.consumed_origin
      (Grant.consumed_resolution_origin ~base_path ~id ~keeper_name ~tool_name ~input)
  | Asked_in id -> say Wire.asked_in (Grant.asked_in ~base_path ~id)
  | Approved_review { approval_id = id; channel } ->
    say Wire.approved_review (Grant.approved_review ~base_path ~id ~keeper_name ~channel)
  | Review_wait review -> say Wire.review_wait (Grant.review_wait_id review)
  | Consume_review review -> say Wire.consumed (Grant.consume_review review)
  | Waiting_request id ->
    say Wire.waiting_request
      (Query.observe_waiting_request ~base_path ~id
       |> Result.map
            (Option.map (fun { Query.waiting_request; waiting_decision } ->
               waiting_request, waiting_decision)))
  | Pending_entry id ->
    say Wire.pending_entry (Query.get_pending_entry_for_workspace ~base_path ~id)
  | Entries ->
    say Wire.entries_of_keeper (Query.pending_entries_of_keeper ~base_path ~keeper_name)
  | Resolution_row { approval_id; tool_name; decision } ->
    say Wire.row_written
      (Delivery.ensure_resolution_chat_projection ~base_path ~keeper_name ~approval_id ~tool_name
         ~decision)
  | Replay_row { approval_id; tool_name; outcome } ->
    say Wire.row_written
      (Delivery.ensure_replay_chat_projection ~base_path ~keeper_name ~approval_id ~tool_name
         ~outcome)
  | Settled_continuation { keep_unused; resolution } ->
    say Wire.continuation_settled
      (Delivery.ensure_settled_continuation_chat_projection ~base_path ~keeper_name ~keep_unused
         ~resolution)
  | Failed_continuation { settlement = { keep_unused; resolution }; route } ->
    say Wire.continuation_settled
      (Delivery.ensure_failed_continuation_chat_projection ~base_path ~keeper_name ~keep_unused
         ~resolution ~route)
  | Called_off resolution ->
    say Wire.row_written (Delivery.settle_called_off ~base_path ~keeper_name ~resolution)
;;

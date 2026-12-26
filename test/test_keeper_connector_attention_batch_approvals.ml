open Alcotest
open Masc
open Test_keeper_connector_attention_batch_fixture

module Q = Keeper_event_queue

let approve_grant_exn ~base_path ~keeper_name ~request =
  let approval_id =
    match
      Keeper_approval_queue.submit_pending ~origin:Keeper_approval_origin.unavailable
        ~keeper_name ~tool_name:"external-effect"
        ~input:(`Assoc [ "request", `String request ])
        ~call_summary:None ~base_path ()
    with
    | Ok submission -> submission.approval_id
    | Error error -> fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
  in
  (match
     Keeper_approval_queue.resolve_with_policy
       ~base_path ~id:approval_id
       ~decision:Keeper_approval_queue_rules_types.Decision.Approve
       ~source:Keeper_approval_queue_rules_types.Human_operator ()
   with
   | Ok _ -> ()
   | Error error -> fail (Keeper_approval_queue.resolve_error_to_string error));
  approval_id
;;

let test_model_issued_hitl_continues_individually () =
  with_hitl_ctx "hitl-model-issued-singleton" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let first_id = approve_grant_exn ~base_path ~keeper_name ~request:"first" in
    let second_id = approve_grant_exn ~base_path ~keeper_name ~request:"second" in
    let first, second =
      match Keeper_registry_event_queue.snapshot_result ~base_path keeper_name with
      | Ok queue ->
        (match Q.to_list queue with
         | [ first; second ] ->
           let approval_id (source : Q.stimulus) =
             match source.payload with
             | Q.Hitl_resolved resolution -> resolution.approval_id
             | _ -> fail "resolution enqueued a non-HITL source"
           in
           check (list string) "both real grants are queued in resolution order"
             [ first_id; second_id ] [ approval_id first; approval_id second ];
           first, second
         | _ -> fail "two approvals must produce two durable wakes")
      | Error detail -> fail detail
    in
    let intake =
      Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
        ~ctx
        ~meta_after_triage:meta
    in
    check int "a model-issued operation continues individually" 1 (Keeper_heartbeat_source_batch.count intake.source_batch);
    check
      (list string)
      "the first model-issued operation fences the next approval"
      [ first.post_id ]
      (List.map (fun (source : Q.stimulus) -> source.post_id) (Keeper_heartbeat_source_batch.stimuli intake.source_batch));
    check int "only the admitted source reaches settlement" 1
      (List.length (Keeper_heartbeat_source_batch.selections intake.source_batch));
    (match (Keeper_heartbeat_source_batch.selections intake.source_batch) with
     | [ selection ] ->
       (match
          Keeper_registry_event_queue.terminalize_pending_turn_completed_result
            ~base_path
            keeper_name
            ~applied_at:1000.0
            ~selection
        with
        | Ok
            (Keeper_registry_event_queue.Turn_source_acked
               ( Keeper_registry_event_queue.Acked _
               | Keeper_registry_event_queue.Already_acked _ )) -> ()
        | Ok
            (Keeper_registry_event_queue.Turn_source_acked
               (Keeper_registry_event_queue.Ack_committed_followup_failed { detail; _ })) ->
          failf "first approval ACK follow-up failed: %s" detail
        | Ok Keeper_registry_event_queue.Turn_selection_withdrawn ->
          fail "first approval ACK found its selection withdrawn"
        | Error detail -> failf "first approval ACK failed: %s" detail)
     | _ -> fail "one HITL intake must carry one ACK selection");
    let queued =
      match Keeper_registry_event_queue.snapshot_result ~base_path keeper_name with
      | Ok queue -> Q.to_list queue
      | Error detail -> failf "queue reload failed: %s" detail
    in
    check
      (list string)
      "ACK removes only the replayed approval; the second remains durable"
      [ second.post_id ]
      (List.map (fun (source : Q.stimulus) -> source.post_id) queued);
    let next =
      Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
        ~ctx
        ~meta_after_triage:meta
    in
    check
      (list string)
      "the next turn admits the remaining exact approval"
      [ second.post_id ]
      (List.map (fun (source : Q.stimulus) -> source.post_id) (Keeper_heartbeat_source_batch.stimuli next.source_batch)))
;;

let consume_host_replay_fixture ~base_path ~keeper_name (id, tool_name, input) =
  ignore (Keeper_approval_queue.consume_approved_resolution ~base_path ~id ~keeper_name ~tool_name ~input
    |> Result.map_error Keeper_approval_queue_result.grant_error_to_string |> hitl_ok);
  let artifact = Keeper_gate_replay.For_testing.persist_replay_artifact ~base_path
    ("durable fixture result for " ^ id) |> hitl_ok in
  ignore (Keeper_approval_queue.record_consumed_resolution_replay ~base_path ~id
    ~outcome:(Keeper_approval_queue_result.Replay_applied
        { artifact_ref = artifact; retained_artifacts = [] })
    |> Result.map_error Keeper_approval_queue_result.grant_error_to_string |> hitl_ok)
;;

let poison_only_approval_key ~base_path ~keeper_name approval_id =
  let path = Keeper_chat_store.chat_path ~base_dir:base_path ~keeper_name in
  let contents = In_channel.with_open_bin path In_channel.input_all in
  let duplicate = String.split_on_char '\n' contents |> List.find_map (fun line ->
    if String.equal line "" then None else
    let fields = Yojson.Safe.from_string line |> Yojson.Safe.Util.to_assoc in
    match Keeper_chat_delivery_identity.delivery_provenance_of_fields fields with
    | Ok (Some { delivery_key = Keeper_chat_delivery_identity.Approval_lifecycle id
               ; transcript_slot = Keeper_chat_delivery_identity.Approval_request })
      when String.equal approval_id (Keeper_chat_delivery_identity.Request_id.to_string id) ->
      Some (Yojson.Safe.to_string (`Assoc
        (("id", `String ("duplicate-" ^ approval_id)) :: List.remove_assoc "id" fields)))
    | _ -> None) |> Option.get in
  let channel = open_out_gen [ Open_wronly; Open_append; Open_binary ] 0o600 path in
  Fun.protect ~finally:(fun () -> close_out channel)
    (fun () -> output_string channel (duplicate ^ "\n"))
;;

let row_ends ~projections selection =
  let acknowledged = ref false in
  ignore (Keeper_heartbeat_loop.For_testing.settle_hitl_selection ~projections
    ~acknowledge:(fun ~selection:_ -> acknowledged := true; None) selection);
  !acknowledged
;;

let test_fresh_hitl_cohort_settles_and_acks_each_input () =
  List.iter (fun case ->
    with_hitl_ctx "hitl-fresh-cohort-ack" (fun ~base_path ~keeper_name ~meta ~ctx ->
      let channel = Keeper_continuation_channel.unrouted "cohort fixture" in
      let first = approve_host_replay ~base_path ~keeper_name ~channel "first request" in
      let second = approve_host_replay ~base_path ~keeper_name ~channel "second request" in
      let first_id, _, _ = first and second_id, _, _ = second in
      let intake = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
        ~ctx ~meta_after_triage:meta in
      let stimuli = Keeper_heartbeat_source_batch.stimuli intake.source_batch in
      check (list string) "one turn admits both fresh exact inputs in queue order"
        [ first_id; second_id ] (List.map hitl_id stimuli);
      let batch = Keeper_heartbeat_loop.For_testing.select_hitl_resolutions
        ~base_path ~keeper_name
        ~turn_input:(Keeper_heartbeat_source_batch.for_turn
          ~channel:Keeper_world_observation.Reactive intake.source_batch)
        ~peek:(fun () -> fail "a peek must never add to an admitted HITL vector")
        |> Result.map_error Keeper_hitl_resolution_batch.join_error_to_string |> hitl_ok in
      let third_id, _, _ = approve_host_replay ~base_path ~keeper_name ~channel "later request" in
      consume_host_replay_fixture ~base_path ~keeper_name first;
      (match case with
       | `Second_unconsumed -> ()
       | `Both_ready | `First_projection_fails -> consume_host_replay_fixture ~base_path ~keeper_name second);
      (match case with
       | `First_projection_fails -> poison_only_approval_key ~base_path ~keeper_name first_id
       | `Both_ready | `Second_unconsumed -> ());
      let projections = Keeper_heartbeat_loop.For_testing.settle_hitl_continuations
        ~base_path ~keeper_name ~cycle_outcome:(Some (completed_outcome meta))
        ~resolutions:(Keeper_hitl_resolution_batch.resolutions batch) in
      check (list string) "each input keeps its own projection result"
        [ first_id; second_id ]
        (List.map (fun ((resolution : Q.hitl_resolution), _) -> resolution.approval_id) projections);
      let selected = Keeper_heartbeat_source_batch.selections intake.source_batch
        |> List.filter (row_ends ~projections) in
      let expected_acked = match case with
        | `Both_ready -> [ first_id; second_id ]
        | `Second_unconsumed -> [ first_id ]
        | `First_projection_fails -> [ second_id ] in
      check (list string) "only each input's recorded continuation authorizes its ACK"
        expected_acked (List.map (fun (selection : Keeper_event_queue_state.pending_selection) ->
          hitl_id selection.source) selected);
      List.iter (fun selection -> match Keeper_registry_event_queue.terminalize_pending_turn_completed_result
          ~base_path keeper_name ~applied_at:1000.0 ~selection with
        | Ok (Keeper_registry_event_queue.Turn_source_acked
            (Keeper_registry_event_queue.Acked _ | Already_acked _)) -> ()
        | Error detail -> fail detail
        | Ok _ -> fail "an exact admitted source failed to ACK") selected;
      let expected_pending = match case with
        | `Both_ready -> [ third_id ]
        | `Second_unconsumed -> [ second_id; third_id ]
        | `First_projection_fails -> [ first_id; third_id ] in
      check (list string) "failed, unconsumed and unselected wakes remain durable"
        expected_pending (hitl_queue ~base_path ~keeper_name |> List.map hitl_id)))
    [ `Both_ready; `Second_unconsumed; `First_projection_fails ]
;;

(* The Keeper makes the approved call itself. A turn that stopped at a
   checkpoint before that call goes on in the next turn, so the approval and its
   row wait for that one. The turn that ends the work closes the approval. *)
let test_a_checkpoint_keeps_the_approval_of_a_call_not_made_yet () =
  with_hitl_ctx "hitl-checkpoint-unused" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let approval_id = approve_grant_exn ~base_path ~keeper_name ~request:"not made yet" in
    let intake = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
      ~ctx ~meta_after_triage:meta in
    let selection : Keeper_event_queue_state.pending_selection =
      match Keeper_heartbeat_source_batch.selections intake.source_batch with
      | [ selection ] -> selection
      | [] | _ :: _ :: _ -> fail "one approval did not open one turn" in
    let resolution = match selection.source.payload with
      | Q.Hitl_resolved resolution -> resolution
      | _ -> fail "the turn was not opened by the approval" in
    let row_may_leave_after cycle_outcome =
      let projections = Keeper_heartbeat_loop.For_testing.settle_hitl_continuations
        ~base_path ~keeper_name ~cycle_outcome:(Some cycle_outcome) ~resolutions:[ resolution ] in
      row_ends ~projections selection in
    let progress () =
      (Keeper_approval_queue.approved_resolution_delivery ~base_path ~id:approval_id
       |> Result.map_error Keeper_approval_queue_result.grant_error_to_string |> hitl_ok).progress in
    check bool "the next turn is told of the approval again" false
      (row_may_leave_after (Keeper_heartbeat_loop_cycle.Checkpointed { meta }));
    check bool "the approval is still good for its call" true (progress () = Unspent);
    check bool "the end of the work takes the row" true
      (row_may_leave_after (completed_outcome meta));
    check bool "the approval is closed" true (progress () = Spent None))
;;

let test_incompatible_hitl_fences_the_later_ready_suffix () =
  with_hitl_ctx "hitl-route-fence" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let no_reply = Keeper_continuation_channel.unrouted "no reply" in
    let routed = Keeper_continuation_channel.discord ~guild_id:None ~channel_id:"other-room"
      ~parent_channel_id:None ~thread_id:None ~reply_to_message_id:"original-message"
      ~user_id:"operator" () |> hitl_ok in
    let first, _, _ = approve_host_replay ~base_path ~keeper_name ~channel:no_reply "first" in
    ignore (approve_host_replay ~base_path ~keeper_name ~channel:routed "incompatible second");
    ignore (approve_host_replay ~base_path ~keeper_name ~channel:no_reply "compatible third");
    let intake = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
      ~ctx ~meta_after_triage:meta in
    check (list string) "a later matching route cannot pass an incompatible ready input"
      [ first ] (Keeper_heartbeat_source_batch.stimuli intake.source_batch |> List.map hitl_id);
    check int "intake alone consumes no exact grant wake" 3
      (List.length (hitl_queue ~base_path ~keeper_name)))
;;

let test_changed_admitted_hitl_vector_is_not_replaced_by_a_peek () =
  with_hitl_ctx "hitl-vector-revalidation" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let channel = Keeper_continuation_channel.unrouted "revalidation fixture" in
    let first = approve_host_replay ~base_path ~keeper_name ~channel "first" in
    let second_id, _, _ = approve_host_replay ~base_path ~keeper_name ~channel "second" in
    let intake = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
      ~ctx ~meta_after_triage:meta in
    check int "both fresh inputs were actually admitted" 2
      (Keeper_heartbeat_source_batch.count intake.source_batch);
    consume_host_replay_fixture ~base_path ~keeper_name first;
    (match Keeper_heartbeat_loop.For_testing.select_hitl_resolutions
       ~base_path ~keeper_name
      ~turn_input:(Keeper_heartbeat_source_batch.for_turn
        ~channel:Keeper_world_observation.Reactive intake.source_batch)
      ~peek:(fun () -> fail "a peek must not repair an incompatible actual vector") with
     | Error _ -> () | Ok _ -> fail "changed actual input vector bypassed revalidation");
    let delivery = Keeper_approval_queue.approved_resolution_delivery ~base_path ~id:second_id
      |> Result.map_error Keeper_approval_queue_result.grant_error_to_string |> hitl_ok in
    check bool "the unstarted sibling grant remains untouched" true
      (delivery.progress = Unspent);
    check int "revalidation acknowledges neither wake" 2
      (List.length (hitl_queue ~base_path ~keeper_name)))
;;

let approve_call ~base_path ~keeper_name ~tool_name ~call channel =
  let submission = Keeper_approval_queue.submit_pending
    ~origin:Keeper_approval_origin.unavailable ~base_path ~keeper_name ~tool_name
    ~input:(`Assoc [ "call", `String call ]) ~call_summary:None
    ~continuation_channel:channel ()
    |> Result.map_error Keeper_approval_queue_result.storage_error_to_string |> hitl_ok in
  ignore (Keeper_approval_queue.resolve_with_policy ~base_path ~id:submission.approval_id
    ~decision:Keeper_approval_queue_rules_types.Decision.Approve
    ~source:Keeper_approval_queue_rules_types.Auto_judge ~created_by:"auto_judge:run" ()
    |> Result.map_error Keeper_approval_queue.resolve_error_to_string |> hitl_ok);
  submission.approval_id
;;

(* A rule can ask about every call of a long list. The approvals that wait
   together open one turn, not one each. *)
let test_approved_reviewed_calls_open_one_turn () =
  with_hitl_ctx "hitl-reviewed-together" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let home = Keeper_continuation_channel.keeper ~keeper_name |> hitl_ok in
    let approve call = approve_call ~base_path ~keeper_name
      ~tool_name:(Keeper_gate.scoped_review_operation Judge_first) ~call home in
    let first = approve "label one" in
    let second = approve "label two" in
    let third = approve "label three" in
    let taken = (Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
      ~ctx ~meta_after_triage:meta).source_batch in
    check (list string) "one turn takes every approval" [ first; second; third ]
      (List.map hitl_id (Keeper_heartbeat_source_batch.stimuli taken)))
;;

(* A turn can end after its first call: an answer that it posts ends it, and so
   does a client that fails after it. The approvals of the calls behind that one
   go to the next turn, which a finished turn opens at once. A turn that makes no
   call lets one go. *)
let test_a_turn_that_ended_early_leaves_the_other_approvals () =
  let module Loop = Keeper_heartbeat_loop in
  List.iter (fun (ended_with, finished) ->
    with_hitl_ctx "hitl-reviewed-left" (fun ~base_path ~keeper_name ~meta ~ctx ->
      let home = Keeper_continuation_channel.keeper ~keeper_name |> hitl_ok in
      let approve call = approve_call ~base_path ~keeper_name
        ~tool_name:(Keeper_gate.scoped_review_operation Judge_first) ~call home in
      let first = approve "post one" in
      let second = approve "post two" in
      let third = approve "post three" in
      let use id =
        ignore (Keeper_approval_queue_grant.close_review ~base_path ~id ~keeper_name ~channel:home
          |> Result.map_error Keeper_approval_queue_result.grant_error_to_string |> hitl_ok) in
      let turn ~told ~makes ~more =
        let taken = (Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
          ~ctx ~meta_after_triage:meta).source_batch in
        check (list string) "the turn is told of" told
          (List.map hitl_id (Keeper_heartbeat_source_batch.stimuli taken));
        let resolutions = List.filter_map (fun (source : Q.stimulus) ->
          match source.payload with
          | Q.Hitl_resolved resolution -> Some resolution
          | _ -> None) (Keeper_heartbeat_source_batch.stimuli taken) in
        List.iter use makes;
        let projections = Keeper_heartbeat_loop.For_testing.settle_hitl_continuations
          ~base_path ~keeper_name ~cycle_outcome:(Some (ended_with meta)) ~resolutions in
        (* A failed turn acknowledges no row. The next intake drops the row of
           an approval that is settled. *)
        let complete selection =
          if not finished then None
          else Loop.For_testing.settle_hitl_selection ~projections selection
            ~acknowledge:(fun ~selection ->
              Keeper_registry_event_queue.terminalize_pending_turn_completed_result
                ~base_path keeper_name ~applied_at:1000.0 ~selection
              |> Loop.turn_terminal_settlement ~label:"fixture" |> Option.some) in
        let batch = Loop.settle_turn_batch ~complete
          (Keeper_heartbeat_source_batch.selections taken) in
        check bool "the next turn starts at once" (finished && more)
          (Loop.For_testing.next_cycle_starts_now ~after_failure:None
             ~rollover:Loop.No_rollover ~stimuli_acked:(Loop.batch_settled batch)
             ~pending_stimulus:(fun () -> Loop.For_testing.pending_stimulus_remains
               ~ctx ~keeper_name ~waiting_for_slack:false)) in
      turn ~told:[ first; second; third ] ~makes:[ second ] ~more:true;
      turn ~told:[ first; third ] ~makes:[] ~more:true;
      turn ~told:[ third ] ~makes:[ third ] ~more:false;
      turn ~told:[] ~makes:[] ~more:false;
      check int "no approval is left" 0 (List.length (hitl_queue ~base_path ~keeper_name))))
    [ completed_outcome, true
    ; ( failed_outcome ~source_disposition:Keeper_unified_turn.Follow_failure_route
          ~route:(Keeper_runtime_failure_route.Rotate_now
            { rotate = Keeper_runtime_failure_route.No_progress_truncated })
          ~deferred_runtime_lane:None
      , false ) ]
;;

(* The Gate lets a reviewed call through only on the route where it was asked.
   Its decision opens a turn of that thread while other news waits, and a turn
   that runs elsewhere does not borrow it. The Gate matches any other call by
   its input alone, so that approval is lent. *)
let test_a_reviewed_call_is_approved_in_its_own_thread () =
  with_hitl_ctx "hitl-own-thread" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let module Batch = Keeper_heartbeat_source_batch in
    let thread = Keeper_continuation_channel.dashboard ~thread_id:"asked-here" |> hitl_ok in
    let approve = approve_call ~base_path ~keeper_name in
    let review = Keeper_gate.scoped_review_operation Judge_first in
    let intake () = (Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
      ~ctx ~meta_after_triage:meta).source_batch in
    let input = Batch.for_turn ~channel:Keeper_world_observation.Reactive in
    let news = board_attention_stimulus ~label:"news" ~arrived_at:1. in
    enqueue_exn ~base_path keeper_name news;
    let reviewed = approve ~tool_name:review ~call:"publish" thread in
    let decided = intake () in
    check (list string) "the decision does not share its turn" [ reviewed ]
      (List.map hitl_id (Batch.stimuli decided));
    check bool "its turn runs where the call was asked" true
      (Option.equal Keeper_continuation_channel.same_route (Some thread)
         (Keeper_unified_turn.continuation_channel_of_wake ~keeper_name
            (Batch.wake (input decided))));
    complete_batch ~base_path ~keeper_name ~meta decided;
    let elsewhere = intake () in
    check (list string) "the news has the next turn" [ news.post_id ]
      (List.map (fun (s : Q.stimulus) -> s.post_id) (Batch.stimuli elsewhere));
    let lent approval_id channel =
      Keeper_heartbeat_loop.For_testing.select_hitl_resolutions
        ~base_path ~keeper_name ~turn_input:(input elsewhere)
        ~peek:(fun () -> Some Q.{ approval_id; decision = Hitl_approved; channel })
      |> Result.map_error Keeper_hitl_resolution_batch.join_error_to_string |> hitl_ok
      |> Keeper_hitl_resolution_batch.resolutions
      |> List.map (fun (resolution : Q.hitl_resolution) -> resolution.approval_id) in
    check (list string) "a reviewed call of another thread is not lent" [] (lent reviewed thread);
    let home = Keeper_continuation_channel.keeper ~keeper_name |> hitl_ok in
    let at_home = approve ~tool_name:review ~call:"note" home in
    check (list string) "one that was asked in this lane is lent" [ at_home ]
      (lent at_home home);
    let ordinary = approve ~tool_name:"external-effect" ~call:"run" thread in
    check (list string) "a call that the Gate matches by its input is lent" [ ordinary ]
      (lent ordinary thread))
;;

let suites =
  [ ( "approvals"
    , [ test_case
            "model-issued HITL resolutions continue individually"
            `Quick
            test_model_issued_hitl_continues_individually
      ; test_case "fresh HITL cohorts settle and acknowledge each exact input" `Quick
            test_fresh_hitl_cohort_settles_and_acks_each_input
      ; test_case "a checkpoint keeps the approval of a call not made yet" `Quick
            test_a_checkpoint_keeps_the_approval_of_a_call_not_made_yet
      ; test_case "incompatible HITL input fences its ready suffix" `Quick
            test_incompatible_hitl_fences_the_later_ready_suffix
      ; test_case "changed admitted HITL vector cannot fall back to a peek" `Quick
            test_changed_admitted_hitl_vector_is_not_replaced_by_a_peek
      ; test_case "approved reviewed calls open one turn" `Quick
            test_approved_reviewed_calls_open_one_turn
      ; test_case "a turn that ended early leaves the other approvals" `Quick
            test_a_turn_that_ended_early_leaves_the_other_approvals
      ; test_case "a reviewed call is approved in its own thread" `Quick
            test_a_reviewed_call_is_approved_in_its_own_thread
      ] )
  ]

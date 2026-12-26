open Alcotest
open Masc
open Test_keeper_connector_attention_batch_fixture

module Q = Keeper_event_queue

let transient_retry_route =
  Keeper_runtime_failure_route.Retry_after_observed
    { retry_class = Keeper_runtime_failure_route.Network_transient
    ; retry_after = None
    }
;;

let deterministic_route =
  Keeper_runtime_failure_route.Exhausted_visible_alive
    { terminal = Keeper_runtime_failure_route.Deterministic_request }
;;

let connector_event_ids_of_queue queue =
  Q.to_list queue
  |> List.filter_map (fun (s : Q.stimulus) ->
       match s.Q.payload with
       | Q.Connector_attention { event_id; _ } -> Some event_id
       | Q.Board_signal _ | Q.Board_routing_pending _ | Q.Board_attention _ | Q.Bootstrap
       | Q.Schedule_due _ | Q.Hitl_resolved _
      | Q.Ask_answered _
       | Q.Completion_authority_rejected _
       | Q.Task_outcome _
       | Q.Task_cancelled _ | Q.Workspace_message _
       | Q.Delegate_completed _ | Q.Composition_completed _ | Q.Tool_result_ready _ | Q.Check_run_finished _
       | Q.Fork_completed _
       | Q.Patchbay_event _ -> None)
  |> List.sort String.compare
;;

(* Adversarial review P1-2: the turn-completion/failure batch disposition
   was inline in keeper_heartbeat_loop.ml's closure, reachable only through
   the full Eio ctx + durable registry harness — a regression from
   per-selection disposition back to primary-only would still pass every
   selection/consumption test in this file, because none of them drove the
   actual decision function. Now that the decision is the pure
   [Keeper_heartbeat_loop.batch_disposition_of_cycle_outcome], pin its
   branches directly: no queue, no Eio, no registry. *)
let test_batch_disposition_of_cycle_outcome_pure_branches () =
  let meta = test_meta "batch-disposition-pure" in
  (match
     Keeper_heartbeat_loop.batch_disposition_of_cycle_outcome
       (Some (completed_outcome meta))
   with
   | Keeper_heartbeat_loop.Batch_ack_completed
     -> ()
   | _ ->
     fail "Completed must drive Batch_ack_completed");
  (match
     Keeper_heartbeat_loop.batch_disposition_of_cycle_outcome
       (Some
          (Keeper_heartbeat_loop_cycle.Checkpointed { meta }))
   with
   | Keeper_heartbeat_loop.Batch_ack_attention_only -> ()
   | _ ->
     fail
       "durable-stimulus checkpoint must advance attention-only sources before the newer source");
  List.iter
    (fun (outcome : Keeper_heartbeat_loop_cycle.cycle_outcome option) ->
       match Keeper_heartbeat_loop.batch_disposition_of_cycle_outcome outcome with
       | Keeper_heartbeat_loop.Batch_no_action -> ()
       | _ -> fail "a non-terminal or absent cycle outcome must drive Batch_no_action")
    [ None
    ; Some
        (failed_outcome
           ~source_disposition:Keeper_unified_turn.Follow_failure_route
           ~route:transient_retry_route
           ~deferred_runtime_lane:None
           meta)
    ; Some
        (failed_outcome
           ~source_disposition:Keeper_unified_turn.Follow_failure_route
           ~route:deterministic_route
           ~deferred_runtime_lane:None
           meta)
    ; Some (Keeper_heartbeat_loop_cycle.Input_required meta)
    ; Some (Keeper_heartbeat_loop_cycle.Cancelled meta)
    ; Some (Keeper_heartbeat_loop_cycle.Skipped meta)
    ]
;;

(* Channel A has 3 pending Connector_attention + channel B
   has 2, interleaved on the queue (A1, B1, A2, B2, A3) so the batch filter
   must select past channel B's entries, not just take a prefix. One intake
   admits A's 3 in arrival order; B's 2 stay queued untouched. *)
let test_batch_admits_same_conversation_in_arrival_order_leaves_other_channel_queued
      ()
  =
  with_ctx "connector-batch-channels" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let a1 =
      connector_attention_stimulus ~base_path ~keeper_name ~channel_id:"chan-A"
        ~message_id:"a1" ~arrived_at:1.0 ~content:"MARK-CHAN-A-1"
    in
    let b1 =
      connector_attention_stimulus ~base_path ~keeper_name ~channel_id:"chan-B"
        ~message_id:"b1" ~arrived_at:1.5 ~content:"MARK-CHAN-B-1"
    in
    let a2 =
      connector_attention_stimulus ~base_path ~keeper_name ~channel_id:"chan-A"
        ~message_id:"a2" ~arrived_at:2.0 ~content:"MARK-CHAN-A-2"
    in
    let b2 =
      connector_attention_stimulus ~base_path ~keeper_name ~channel_id:"chan-B"
        ~message_id:"b2" ~arrived_at:2.5 ~content:"MARK-CHAN-B-2"
    in
    let a3 =
      connector_attention_stimulus ~base_path ~keeper_name ~channel_id:"chan-A"
        ~message_id:"a3" ~arrived_at:3.0 ~content:"MARK-CHAN-A-3"
    in
    List.iter (enqueue_exn ~base_path keeper_name) [ a1; b1; a2; b2; a3 ];
    let intake =
      Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
        ~ctx
        ~meta_after_triage:meta
    in
    check int "channel A's 3 pending messages are all admitted in one turn" 3
      (Keeper_heartbeat_source_batch.count intake.source_batch);
    check
      (list string)
      "consumed_stimuli are exactly channel A's, in arrival order"
      [ a1.Q.post_id; a2.Q.post_id; a3.Q.post_id ]
      (List.map (fun (s : Q.stimulus) -> s.Q.post_id) (Keeper_heartbeat_source_batch.stimuli intake.source_batch));
    check int "consumed_selections mirrors the same batch" 3
      (List.length (Keeper_heartbeat_source_batch.selections intake.source_batch));
    check
      (list string)
      "consumed_selections carries channel A's sources, in arrival order"
      [ a1.Q.post_id; a2.Q.post_id; a3.Q.post_id ]
      (List.map
         (fun (s : Keeper_event_queue_state.pending_selection) -> s.source.Q.post_id)
         (Keeper_heartbeat_source_batch.selections intake.source_batch));
    check int "the turn context carries all 3 observations" 3
      (List.length intake.pending_board_events);
    List.iteri
      (fun i marker ->
         match List.nth_opt intake.pending_board_events i with
         | None -> failf "missing pending_board_event at index %d" i
         | Some (ev : Keeper_world_observation.pending_board_event) ->
           check bool
             (Printf.sprintf "observation %d carries %s in arrival order" i marker)
             true
             (contains ~needle:marker (Option.get ev.preview)))
      [ "MARK-CHAN-A-1"; "MARK-CHAN-A-2"; "MARK-CHAN-A-3" ];
    let queued =
      match Keeper_registry_event_queue.snapshot_result ~base_path keeper_name with
      | Ok queue -> queue
      | Error detail -> failf "queue reload failed: %s" detail
    in
    check int
      "intake alone never acks: all 5 durable entries are still pending" 5
      (Q.length queued);
    check
      (list string)
      "channel B's 2 messages remain queued, untouched by A's batch"
      [ b1.Q.post_id; b2.Q.post_id ]
      (connector_event_ids_of_queue queued
       |> List.filter (fun id -> List.mem id [ b1.Q.post_id; b2.Q.post_id ])
       |> List.sort String.compare))
;;

(* A permanently unavailable Board source sitting between two
   same-conversation Connector_attention entries must be retired without
   blocking the connector batch or appearing as actionable turn input. *)
let test_batch_retires_permanent_board_poison_between_connector_matches () =
  with_ctx "connector-batch-mixed" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let a1 =
      connector_attention_stimulus ~base_path ~keeper_name ~channel_id:"chan-A"
        ~message_id:"a1" ~arrived_at:1.0 ~content:"MARK-MIXED-1"
    in
    let board = board_distractor_stimulus ~post_id:"board-distractor" ~arrived_at:2.0 in
    let a2 =
      connector_attention_stimulus ~base_path ~keeper_name ~channel_id:"chan-A"
        ~message_id:"a2" ~arrived_at:3.0 ~content:"MARK-MIXED-2"
    in
    List.iter (enqueue_exn ~base_path keeper_name) [ a1; board; a2 ];
    let intake =
      Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
        ~ctx
        ~meta_after_triage:meta
    in
    check int "only the two connector entries are admitted, not the board signal"
      2 (Keeper_heartbeat_source_batch.count intake.source_batch);
    check
      (list string)
      "batch is exactly the two connector entries, in arrival order"
      [ a1.Q.post_id; a2.Q.post_id ]
      (List.map (fun (s : Q.stimulus) -> s.Q.post_id) (Keeper_heartbeat_source_batch.stimuli intake.source_batch));
    let queued () =
      match Keeper_registry_event_queue.snapshot_result ~base_path keeper_name with
      | Ok queue -> queue
      | Error detail -> failf "queue reload failed: %s" detail
    in
    let board_pending () =
      List.exists
        (fun (s : Q.stimulus) -> String.equal s.Q.post_id "board-distractor")
        (Q.to_list (queued ()))
    in
    (* A Discord conversation takes a turn of its own (RFC
       a-keeper-asks-in-discord-and-edits-its-own-post D1), so its turn does
       not read the board row between its two messages. The next turn does,
       and retires it as permanently missing. *)
    check int "the conversation's turn leaves the board row and its connectors pending" 3
      (Q.length (queued ()));
    check bool "the board row waits for a turn of its own" true (board_pending ());
    complete_batch ~base_path ~keeper_name ~meta intake.source_batch;
    let next =
      Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
        ~ctx
        ~meta_after_triage:meta
    in
    check int "the next turn admits no source" 0
      (Keeper_heartbeat_source_batch.count next.source_batch);
    check bool "the next turn retires the permanently missing board source" false
      (board_pending ());
    check int "nothing is left pending" 0 (Q.length (queued ())))
;;

(* Batch admitted, then the turn fails with a transient
   provider failure. Unlike the earlier version of this test (which
   assumed [Defer_to_queue_tail] and mutated the queue), the disposition here
   comes from a REAL
   [Keeper_heartbeat_loop_cycle.cycle_outcome] fixture through
   [Keeper_heartbeat_loop.batch_disposition_of_cycle_outcome] — the exact
   function [keeper_heartbeat_loop.ml] now calls. Provider/runtime failure is
   not authority to rewrite any input row, so the whole batch must remain
   byte-for-byte pending. *)
let test_batch_turn_failure_leaves_every_member_queued () =
  with_ctx "connector-batch-failure" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let a1 =
      connector_attention_stimulus ~base_path ~keeper_name ~channel_id:"chan-A"
        ~message_id:"a1" ~arrived_at:1.0 ~content:"MARK-FAIL-1"
    in
    let a2 =
      connector_attention_stimulus ~base_path ~keeper_name ~channel_id:"chan-A"
        ~message_id:"a2" ~arrived_at:2.0 ~content:"MARK-FAIL-2"
    in
    let a3 =
      connector_attention_stimulus ~base_path ~keeper_name ~channel_id:"chan-A"
        ~message_id:"a3" ~arrived_at:3.0 ~content:"MARK-FAIL-3"
    in
    List.iter (enqueue_exn ~base_path keeper_name) [ a1; a2; a3 ];
    let intake =
      Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
        ~ctx
        ~meta_after_triage:meta
    in
    check int "all 3 admitted as one batch" 3 (Keeper_heartbeat_source_batch.count intake.source_batch);
    check int "consumed_selections mirrors the batch" 3
      (List.length (Keeper_heartbeat_source_batch.selections intake.source_batch));
    let failed_cycle_outcome =
      failed_outcome
        ~source_disposition:Keeper_unified_turn.Follow_failure_route
        ~route:transient_retry_route
        ~deferred_runtime_lane:None
        meta
    in
    (match
       Keeper_heartbeat_loop.batch_disposition_of_cycle_outcome
         (Some failed_cycle_outcome)
     with
     | Keeper_heartbeat_loop.Batch_no_action -> ()
     | Keeper_heartbeat_loop.Batch_ack_completed
     | Keeper_heartbeat_loop.Batch_ack_attention_only ->
       fail "a failed turn must leave every admitted source pending");
    let queued =
      match Keeper_registry_event_queue.snapshot_result ~base_path keeper_name with
      | Ok queue -> queue
      | Error detail -> failf "queue reload failed: %s" detail
    in
    check int "turn failure loses nothing: all 3 batch members remain queued" 3
      (Q.length queued);
    check
      (list string)
      "no partial ack: the exact same 3 events remain, none dropped"
      (List.sort String.compare [ a1.Q.post_id; a2.Q.post_id; a3.Q.post_id ])
      (connector_event_ids_of_queue queued))
;;

let test_batch_completion_acks_every_member () =
  with_ctx "connector-batch-completion" (fun ~base_path ~keeper_name ~meta ~ctx ->
    let a1 =
      connector_attention_stimulus ~base_path ~keeper_name ~channel_id:"chan-A"
        ~message_id:"a1" ~arrived_at:1.0 ~content:"MARK-DONE-1"
    in
    let a2 =
      connector_attention_stimulus ~base_path ~keeper_name ~channel_id:"chan-A"
        ~message_id:"a2" ~arrived_at:2.0 ~content:"MARK-DONE-2"
    in
    let a3 =
      connector_attention_stimulus ~base_path ~keeper_name ~channel_id:"chan-A"
        ~message_id:"a3" ~arrived_at:3.0 ~content:"MARK-DONE-3"
    in
    List.iter (enqueue_exn ~base_path keeper_name) [ a1; a2; a3 ];
    let intake =
      Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
        ~ctx
        ~meta_after_triage:meta
    in
    check int "all 3 admitted as one batch" 3 (Keeper_heartbeat_source_batch.count intake.source_batch);
    check int "consumed_selections mirrors the batch" 3
      (List.length (Keeper_heartbeat_source_batch.selections intake.source_batch));
    (match
       Keeper_heartbeat_loop.batch_disposition_of_cycle_outcome
         (Some (completed_outcome meta))
     with
     | Keeper_heartbeat_loop.Batch_ack_completed ->
       let acked =
         List.for_all
           (fun (selection : Keeper_event_queue_state.pending_selection) ->
              match
                Keeper_registry_event_queue.terminalize_pending_turn_completed_result
                  ~base_path
                  keeper_name
                  ~applied_at:1000.0
                  ~selection
              with
              | Ok
                  (Keeper_registry_event_queue.Turn_source_acked
                     ( Keeper_registry_event_queue.Acked _
                     | Keeper_registry_event_queue.Already_acked _ )) -> true
              | Ok
                  (Keeper_registry_event_queue.Turn_source_acked
                     (Keeper_registry_event_queue.Ack_committed_followup_failed
                        { detail; _ })) ->
                failf "ack follow-up failed for %s: %s" selection.source.Q.post_id detail
              | Ok Keeper_registry_event_queue.Turn_selection_withdrawn ->
                failf "ack found %s withdrawn" selection.source.Q.post_id
              | Error detail ->
                failf "ack failed for %s: %s" selection.source.Q.post_id detail)
           (Keeper_heartbeat_source_batch.selections intake.source_batch)
       in
       check bool "every batch member acks cleanly" true acked
     | Keeper_heartbeat_loop.Batch_ack_attention_only ->
       fail "a completed turn was classified as a checkpoint yield"
     | Keeper_heartbeat_loop.Batch_no_action ->
       fail "a completed, addressed outcome must drive Batch_ack_completed");
    let queued =
      match Keeper_registry_event_queue.snapshot_result ~base_path keeper_name with
      | Ok queue -> queue
      | Error detail -> failf "queue reload failed: %s" detail
    in
    check int "turn completion acks all 3 batch members: none remain queued" 0
      (Q.length queued))
;;

(* A batch wake is one conversation's backlog, so it continues on that
   conversation. *)
let wake_channel ~channel_id ~message_id =
  match
    Keeper_continuation_channel.discord
      ~guild_id:(Some "guild-batch")
      ~channel_id
      ~parent_channel_id:None
      ~thread_id:None
      ~reply_to_message_id:message_id
      ~user_id:"user-batch"
      ()
  with
  | Ok channel -> channel
  | Error detail -> failf "channel fixture failed: %s" detail
;;

let wake_payload ~channel_id ~message_id : Q.stimulus_payload =
  Q.Connector_attention
    { event_id = Printf.sprintf "evt-%s-%s" channel_id message_id
    ; channel = wake_channel ~channel_id ~message_id
    }
;;

let test_batch_wake_continues_on_its_newest_member () =
  let wake =
    Keeper_registry.Woken
      [ wake_payload ~channel_id:"C-batch" ~message_id:"m1"
      ; wake_payload ~channel_id:"C-batch" ~message_id:"m2"
      ]
  in
  match Keeper_unified_turn.continuation_channel_of_wake ~keeper_name:"batch-keeper" wake with
  | None -> fail "a batched conversation wake must continue on its conversation"
  | Some channel ->
    check bool "the newest member's route" true
      (Keeper_continuation_channel.same_route channel
         (wake_channel ~channel_id:"C-batch" ~message_id:"m2"));
    check bool "the conversation every member shares" true
      (Keeper_continuation_channel.same_conversation channel
         (wake_channel ~channel_id:"C-batch" ~message_id:"m1"))
;;

let test_single_payload_wake_keeps_its_channel () =
  match
    Keeper_unified_turn.continuation_channel_of_wake ~keeper_name:"batch-keeper"
      (Keeper_registry.Woken [ wake_payload ~channel_id:"C-one" ~message_id:"m1" ])
  with
  | None -> fail "a single connector payload must continue on its channel"
  | Some channel ->
    check bool "same route as the payload" true
      (Keeper_continuation_channel.same_route channel
         (wake_channel ~channel_id:"C-one" ~message_id:"m1"))
;;

let test_batch_spanning_conversations_routes_nowhere () =
  let none label wake =
    match Keeper_unified_turn.continuation_channel_of_wake ~keeper_name:"batch-keeper" wake with
    | None -> ()
    | Some _ -> failf "%s must not route" label
  in
  none "two conversations"
    (Keeper_registry.Woken
       [ wake_payload ~channel_id:"C-a" ~message_id:"m1"
       ; wake_payload ~channel_id:"C-b" ~message_id:"m1"
       ]);
  none "empty wake" (Keeper_registry.Woken []);
  none "proactive tick" Keeper_registry.Proactive_tick
;;

(* Intake admits every ready non-connector payload into a connector batch, so
   a batch may mix kinds. Kinds that carry the same conversation are one
   continuation; a member without a channel is not part of any conversation
   and takes the route away from the whole batch. *)
let test_batch_of_mixed_kinds_in_one_conversation_routes_there () =
  let wake =
    Keeper_registry.Woken
      [ Q.Ask_answered
          { ask_id = "ask-1"; channel = wake_channel ~channel_id:"C-mixed" ~message_id:"m0" }
      ; wake_payload ~channel_id:"C-mixed" ~message_id:"m1"
      ]
  in
  match Keeper_unified_turn.continuation_channel_of_wake ~keeper_name:"batch-keeper" wake with
  | None -> fail "mixed kinds in one conversation must continue on it"
  | Some channel ->
    check bool "the last member's route" true
      (Keeper_continuation_channel.same_route channel
         (wake_channel ~channel_id:"C-mixed" ~message_id:"m1"));
    check bool "the conversation the answered ask shares" true
      (Keeper_continuation_channel.same_conversation channel
         (wake_channel ~channel_id:"C-mixed" ~message_id:"m0"))
;;

let test_batch_with_a_channel_less_member_routes_nowhere () =
  match
    Keeper_unified_turn.continuation_channel_of_wake ~keeper_name:"batch-keeper"
      (Keeper_registry.Woken
         [ wake_payload ~channel_id:"C-batch" ~message_id:"m1"
         ; Q.Bootstrap
         ; wake_payload ~channel_id:"C-batch" ~message_id:"m2"
         ])
  with
  | None -> ()
  | Some _ -> fail "a channel-less member must take the route from the batch"
;;

let suites =
  [ ( "settling a batch"
    , [ test_case
            "admits a channel's whole backlog in arrival order, leaves other \
             channels queued"
            `Quick
            test_batch_admits_same_conversation_in_arrival_order_leaves_other_channel_queued
      ; test_case
            "retires permanent Board poison between connector matches"
            `Quick
            test_batch_retires_permanent_board_poison_between_connector_matches
      ; test_case
            "turn failure leaves the whole batch pending: no partial ack"
            `Quick
            test_batch_turn_failure_leaves_every_member_queued
      ; test_case
            "turn completion acks every batch member, not only the primary"
            `Quick
            test_batch_completion_acks_every_member
      ; test_case
            "pins every branch of the pure disposition function"
            `Quick
            test_batch_disposition_of_cycle_outcome_pure_branches
      ] )
  ; ( "continuation_channel_of_wake"
    , [ test_case
            "a batched conversation wake continues on its newest member"
            `Quick
            test_batch_wake_continues_on_its_newest_member
      ; test_case
            "a single payload wake keeps its channel"
            `Quick
            test_single_payload_wake_keeps_its_channel
      ; test_case
            "a batch spanning conversations routes nowhere"
            `Quick
            test_batch_spanning_conversations_routes_nowhere
      ; test_case
            "mixed kinds in one conversation continue on it"
            `Quick
            test_batch_of_mixed_kinds_in_one_conversation_routes_there
      ; test_case
            "a channel-less member takes the route from the batch"
            `Quick
            test_batch_with_a_channel_less_member_routes_nowhere
      ] )
  ]

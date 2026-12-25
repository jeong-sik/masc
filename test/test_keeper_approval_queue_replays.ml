open Test_keeper_approval_queue_fixture

module AQ = Masc.Keeper_approval_queue

module Rule_types = Keeper_approval_queue_rules_types

module Event_queue_persistence = Keeper_event_queue_persistence
module Reaction_ledger = Masc.Keeper_reaction_ledger

(* One click is one decision. The keeper is not running, so the delivery
   stays journaled and every boot replays it; the ledger must still hold one
   [resolved] row for the approval, not one per boot (#37964). *)
let test_boot_replay_does_not_record_the_decision_again () =
  let base_path = temp_dir () in
  let keeper_name = "queue-replay-ledger" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let id =
         submit
           ~base_path
           ~keeper_name
           ~input:(`Assoc [ "target", `String "ledger" ])
       in
       (match aq_resolve ~base_path ~id ~decision:Rule_types.Decision.Approve with
        | Ok () -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       let resolved_rows_for_id () =
         let history =
           Keeper_approval.Audit.list_recent_resolved
             ~base_path
             ~now_ts:(Unix.gettimeofday ())
             ~window_minutes:60
             ()
           |> resolved_history_exn
         in
         let open Yojson.Safe.Util in
         List.length
           (List.filter
              (fun row -> String.equal (row |> member "id" |> to_string) id)
              history.resolved_rows)
       in
       Alcotest.(check int) "the decision is on the ledger once" 1
         (resolved_rows_for_id ());
       AQ.For_testing.reset_runtime_state ();
       let report = install_exn ~base_path in
       Alcotest.(check int) "the boot replayed the delivery" 1
         report.replayed_deliveries;
       Alcotest.(check int) "the replay did not record a second decision" 1
         (resolved_rows_for_id ());
       AQ.For_testing.reset_runtime_state ();
       let report = install_exn ~base_path in
       Alcotest.(check int) "a second boot replays it again" 1
         report.replayed_deliveries;
       Alcotest.(check int) "and still records nothing new" 1
         (resolved_rows_for_id ()))
;;

(* A keeper meta file that is not JSON makes the durable wake enqueue fail
   after the journal has already moved the approval out of [pending]. *)
let break_keeper_meta ~base_path ~keeper_name =
  let meta_path =
    Masc.Keeper_types_profile.keeper_meta_path
      (Masc.Workspace.default_config base_path)
      keeper_name
  in
  Out_channel.with_open_text meta_path (fun out -> output_string out "{")
;;

let resolve_expecting_delivery_failure ~base_path ~id =
  match aq_resolve ~base_path ~id ~decision:Rule_types.Decision.Approve with
  | Error (AQ.Delivery_failed _) -> ()
  | Ok () -> Alcotest.fail "the wake enqueue was expected to fail"
  | Error error -> Alcotest.fail (AQ.resolve_error_to_string error)
;;

let resolve_exn ~base_path ~id =
  match aq_resolve ~base_path ~id ~decision:Rule_types.Decision.Approve with
  | Ok () -> ()
  | Error error -> Alcotest.fail (AQ.resolve_error_to_string error)
;;

(* The decision reaches the ledger when it is journaled, before the wake. A
   first delivery that fails leaves exactly that one row, and the operator's
   second press and a boot replay only send the wake again. *)
let test_failed_first_delivery_already_has_the_decision_on_the_ledger () =
  let base_path = temp_dir () in
  let keeper_name = "queue-failed-delivery-ledger" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let id =
         submit
           ~base_path
           ~keeper_name
           ~input:(`Assoc [ "target", `String "failed-delivery" ])
       in
       break_keeper_meta ~base_path ~keeper_name;
       resolve_expecting_delivery_failure ~base_path ~id;
       Alcotest.(check int) "the journaled decision is on the ledger" 1
         (resolved_rows_for_approval ~base_path id);
       ensure_keeper_exists ~base_path ~keeper_name;
       resolve_exn ~base_path ~id;
       Alcotest.(check int) "the second press adds no row" 1
         (resolved_rows_for_approval ~base_path id);
       AQ.For_testing.reset_runtime_state ();
       let report = install_exn ~base_path in
       Alcotest.(check int) "the boot replayed the delivery" 1
         report.replayed_deliveries;
       Alcotest.(check int) "the replay adds no row" 1
         (resolved_rows_for_approval ~base_path id))
;;

(* The same failed first delivery, then the keeper is gone before the next
   boot. The replay retires the delivery as having no recipient and writes
   nothing: the decision was on the ledger from the journal on. *)
let test_retiring_replay_of_a_failed_delivery_adds_no_row () =
  let base_path = temp_dir () in
  let keeper_name = "queue-retire-ledger" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let id =
         submit
           ~base_path
           ~keeper_name
           ~input:(`Assoc [ "target", `String "retire" ])
       in
       break_keeper_meta ~base_path ~keeper_name;
       resolve_expecting_delivery_failure ~base_path ~id;
       Sys.remove
         (Masc.Keeper_types_profile.keeper_meta_path
            (Masc.Workspace.default_config base_path)
            keeper_name);
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       Alcotest.(check int) "the decision is on the ledger once" 1
         (resolved_rows_for_approval ~base_path id);
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       Alcotest.(check int) "a later boot adds no row" 1
         (resolved_rows_for_approval ~base_path id))
;;

(* The first delivery fails and the keeper's retried call consumes the grant
   before any later completion runs. A consumed grant is never replayed and
   gets no wake, but its decision is already on the ledger. *)
let test_consumed_grant_after_failed_delivery_has_the_decision () =
  let base_path = temp_dir () in
  let keeper_name = "queue-consumed-ledger" in
  let input = `Assoc [ "target", `String "consumed" ] in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let id = submit ~base_path ~keeper_name ~input in
       break_keeper_meta ~base_path ~keeper_name;
       resolve_expecting_delivery_failure ~base_path ~id;
       (match
          AQ.consume_approved_resolution
            ~base_path
            ~id
            ~keeper_name
            ~tool_name:"external-effect"
            ~input
        with
        | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _) -> ()
        | Ok (Masc.Keeper_approval_queue_result.Consumption_already_committed | Masc.Keeper_approval_queue_result.Consumption_not_matching) ->
          Alcotest.fail "the journaled grant was not consumed"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       Alcotest.(check int) "the consumed grant's decision is on the ledger" 1
         (resolved_rows_for_approval ~base_path id);
       ensure_keeper_exists ~base_path ~keeper_name;
       AQ.For_testing.reset_runtime_state ();
       let report = install_exn ~base_path in
       Alcotest.(check int) "a consumed grant is not replayed" 0
         report.replayed_deliveries;
       resolve_exn ~base_path ~id;
       Alcotest.(check int) "a later press adds no row" 1
         (resolved_rows_for_approval ~base_path id))
;;

let test_persisted_delivery_replays_before_origin_wake () =
  let base_path = temp_dir () in
  let keeper_name = "queue-replay-origin" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let id =
         submit
           ~base_path
           ~keeper_name
           ~input:(`Assoc [ "target", `String "replay" ])
       in
       let pending_entry =
         match read_pending_snapshot ~base_path with
         | `Assoc fields ->
           (match List.assoc_opt "pending" fields with
            | Some (`List [ entry ]) -> entry
            | _ -> Alcotest.fail "expected one persisted pending entry")
         | _ -> Alcotest.fail "expected pending snapshot object"
       in
       write_pending_snapshot
         ~base_path
         (`Assoc
             [ "version", `Int 14
            ; "generation", `Int 1
            ; "next_sequence", `Int 3
            ; "pending", `List []
            ; ( "deliveries"
              , `List
                  [ `Assoc
                      [ "entry", pending_entry
                      ; "resolution_sequence", `Int 2
                      ; "decision", `Assoc [ "kind", `String "approve" ]
                      ; "source", `String "human_operator"
                      ; "remember_rule", `Bool false
                      ; "created_by", `Null
                      ; "grant_consumed", `Bool false
                      ; "resolved_at", `Float 1.0
                      ; "ledger", `String "recorded"
                      ]
                  ] )
            ]);
       AQ.For_testing.reset_runtime_state ();
       let report = install_exn ~base_path in
       Alcotest.(check int) "no pending restored" 0 report.loaded_pending;
       Alcotest.(check int) "delivery replayed" 1 report.replayed_deliveries;
       let resolution =
         match durable_resolution_opt ~base_path ~keeper_name ~approval_id:id with
         | Some resolution -> resolution
         | None -> Alcotest.fail "replayed delivery did not reach origin queue"
       in
       let open Yojson.Safe.Util in
       let snapshot = read_pending_snapshot ~base_path in
       Alcotest.(check int) "unconsumed delivery remains journaled" 1
         (snapshot |> member "deliveries" |> to_list |> List.length);
       (match
          AQ.consume_approved_resolution
            ~base_path
            ~id
            ~keeper_name
            ~tool_name:"external-effect"
            ~input:(`Assoc [ "target", `String "replay" ])
        with
        | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _) -> ()
        | Ok (Masc.Keeper_approval_queue_result.Consumption_already_committed | Masc.Keeper_approval_queue_result.Consumption_not_matching) ->
          Alcotest.fail "replayed exact grant was not consumed"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       let snapshot = read_pending_snapshot ~base_path in
       Alcotest.(check int) "consumption tombstone remains explicit" 1
         (snapshot |> member "deliveries" |> to_list |> List.length);
       Alcotest.(check bool) "consumption tombstone is committed" true
         (snapshot
          |> member "deliveries"
          |> to_list
          |> List.hd
          |> member "grant_consumed"
          |> to_bool);
       drop_resolution ~base_path ~keeper_name resolution)
;;

let test_observed_delivery_preserves_grant_without_replaying_wake () =
  let base_path = temp_dir () in
  let keeper_name = "queue-acked-replay-origin" in
  let input = `Assoc [ "target", `String "acked-replay" ] in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let id = submit ~base_path ~keeper_name ~input in
       (match
          aq_resolve
            ~base_path
            ~id
            ~decision:Rule_types.Decision.Approve
        with
        | Ok () -> ()
        | Error error ->
          Alcotest.fail (AQ.resolve_error_to_string error));
       let resolution =
         match
           durable_resolution_opt
             ~base_path
             ~keeper_name
             ~approval_id:id
         with
         | Some resolution -> resolution
         | None -> Alcotest.fail "HITL wake was not durably queued"
       in
       let selection =
         match
           select_queue_entry
             ~base_path
             ~keeper_name
             ~now:(Unix.gettimeofday ())
             ~ready:(fun _ -> true)
         with
       | Ok (Some selection) -> selection
       | Ok None -> Alcotest.fail "HITL wake was not durably queued"
       | Error detail -> Alcotest.fail detail
       in
       Reaction_ledger.record_event_queue_turn_started
         ~base_path
         ~keeper_name
         selection.source;
       (match
          Event_queue_persistence.ack_pending_result
            ~base_path
            ~keeper_name
            ~selection
            ()
        with
        | Ok () -> ()
        | Error detail -> Alcotest.fail detail);
       let post_id =
         Keeper_event_queue.hitl_resolution_post_id resolution
       in
       (match
          Reaction_ledger.event_queue_delivery_seen_for_source_result
            ~base_path
            ~keeper_name
            ~post_id
            ~stimulus_kind:Reaction_ledger.Hitl_resolved
        with
        | Ok true -> ()
        | Ok false ->
          Alcotest.failf
            "turn-started delivery evidence was not found: %s"
            (Reaction_ledger.summary_for_keeper
               ~base_path
               ~keeper_name
               ~limit:10
             |> Yojson.Safe.to_string)
        | Error error ->
          Alcotest.fail
            (Reaction_ledger.event_queue_reaction_evidence_error_to_string
               error));
       AQ.For_testing.reset_runtime_state ();
       let report = install_exn ~base_path in
       Alcotest.(check int)
         "observed wake is not replayed"
         0
         report.replayed_deliveries;
       Alcotest.(check bool)
         "observed wake stays absent after ack"
         true
         (Option.is_none
            (durable_resolution_opt
               ~base_path
               ~keeper_name
               ~approval_id:id));
       (match AQ.approved_resolution_request ~base_path ~id with
        | Ok (Some _) -> ()
        | Ok None ->
          Alcotest.fail "wake acknowledgement consumed the exact grant"
        | Error error ->
          Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       (match
          AQ.consume_approved_resolution
            ~base_path
            ~id
            ~keeper_name
            ~tool_name:"external-effect"
            ~input
        with
        | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _) -> ()
        | Ok
            ( Masc.Keeper_approval_queue_result.Consumption_already_committed
            | Masc.Keeper_approval_queue_result.Consumption_not_matching ) ->
          Alcotest.fail "preserved exact grant was not consumable"
       | Error error ->
          Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error)))
;;

let test_cancelled_delivery_preserves_grant_without_replaying_wake () =
  let base_path = temp_dir () in
  let keeper_name = "queue-cancelled-replay-origin" in
  let input = `Assoc [ "target", `String "cancelled-replay" ] in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let id = submit ~base_path ~keeper_name ~input in
       (match
          aq_resolve
            ~base_path
            ~id
            ~decision:Rule_types.Decision.Approve
        with
        | Ok () -> ()
        | Error error ->
          Alcotest.fail (AQ.resolve_error_to_string error));
       let resolution =
         durable_resolution_opt
           ~base_path
           ~keeper_name
           ~approval_id:id
         |> require_some "HITL wake was not durably queued"
       in
       let selection =
         select_queue_entry
           ~base_path
           ~keeper_name
           ~now:(Unix.gettimeofday ())
           ~ready:(fun _ -> true)
         |> function
         | Ok (Some selection) -> selection
         | Ok None -> Alcotest.fail "HITL wake was not selectable"
         | Error detail -> Alcotest.fail detail
       in
       let cancellation : Keeper_event_queue_state.accepted_cancellation =
         { source = selection.source
         ; source_incarnation = selection.admitted_revision
         ; operator_operation_id = "cancel-approved-wake"
         ; reason = "source Keeper was removed"
         }
       in
       let receipt =
         match
           Event_queue_persistence.cancel_pending_accepted_result
             ~base_path
             ~keeper_name
             ~applied_at:(Unix.gettimeofday ())
             ~cancellation
             ()
         with
         | Ok (Event_queue_persistence.Transition_applied receipt)
         | Ok (Event_queue_persistence.Transition_already_applied receipt) ->
           receipt
         | Ok
             (Event_queue_persistence.Transition_committed_followup_failed
                { detail; _ }) ->
           Alcotest.fail detail
         | Error detail -> Alcotest.fail detail
       in
       (match
          Reaction_ledger.project_event_queue_transition_outbox_result
            ~base_path
            ~keeper_name
            ~expected_transition_id:receipt.transition_id
        with
        | Ok () -> ()
        | Error detail -> Alcotest.fail detail);
       let post_id =
         Keeper_event_queue.hitl_resolution_post_id resolution
       in
       (match
          Reaction_ledger.event_queue_delivery_seen_for_source_result
            ~base_path
            ~keeper_name
            ~post_id
            ~stimulus_kind:Reaction_ledger.Hitl_resolved
        with
        | Ok true -> ()
        | Ok false ->
          Alcotest.fail "accepted cancellation was not delivery evidence"
        | Error error ->
          Alcotest.fail
            (Reaction_ledger.event_queue_reaction_evidence_error_to_string
               error));
       AQ.For_testing.reset_runtime_state ();
       let report = install_exn ~base_path in
       Alcotest.(check int)
         "cancelled wake is not replayed"
         0
         report.replayed_deliveries;
       Alcotest.(check bool)
         "cancelled wake stays absent after restart"
         true
         (Option.is_none
            (durable_resolution_opt
               ~base_path
               ~keeper_name
               ~approval_id:id));
       match AQ.approved_resolution_request ~base_path ~id with
       | Ok (Some _) -> ()
       | Ok None ->
         Alcotest.fail "wake cancellation consumed the exact grant"
       | Error error ->
         Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error))
;;

let test_one_delivery_replay_failure_does_not_stop_others () =
  let base_path = temp_dir () in
  let keeper_name = "queue-independent-replay" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let first_id, second_id, successful_id =
         List.init 3 (fun index ->
           submit ~base_path ~keeper_name ~input:(`Assoc [ "target", `Int index ]))
         |> List.sort (fun left right -> String.compare right left)
         |> function
         | [ first; second; third ] -> first, second, third
         | _ -> Alcotest.fail "three approvals expected"
       in
       let pending_entries =
         let open Yojson.Safe.Util in
         read_pending_snapshot ~base_path |> member "pending" |> to_list
       in
       let entry_for id =
         let open Yojson.Safe.Util in
         match
           List.find_opt
             (fun json -> String.equal (json |> member "id" |> to_string) id)
             pending_entries
         with
         | Some entry -> entry
         | None -> Alcotest.fail ("missing persisted entry " ^ id)
       in
       let entry_at sequence id =
         match entry_for id with
         | `Assoc fields ->
           `Assoc (("sequence", `Int sequence) :: List.remove_assoc "sequence" fields)
         | _ -> Alcotest.fail "persisted entry object expected"
       in
       write_pending_snapshot
         ~base_path
         (`Assoc
             [ "version", `Int 14
            ; "generation", `Int 1
            ; "next_sequence", `Int 7
            ; "pending", `List []
            ; ( "deliveries"
              , `List
                  [ delivery_json
                      ~entry:(entry_at 1 first_id)
                      ~resolution_sequence:4
                      ~remember_rule:true
                  ; delivery_json
                      ~entry:(entry_at 2 second_id)
                      ~resolution_sequence:5
                      ~remember_rule:true
                  ; delivery_json
                      ~entry:(entry_at 3 successful_id)
                      ~resolution_sequence:6
                      ~remember_rule:false
                  ] )
            ]);
       let rules_path = AQ.For_testing.always_allowed_store_path ~base_path in
       ensure_dir (Filename.dirname rules_path);
       Unix.mkdir rules_path 0o755;
       AQ.For_testing.reset_runtime_state ();
       let report = install_exn ~base_path in
       Alcotest.(check int) "independent delivery replayed" 1 report.replayed_deliveries;
       Alcotest.(check int)
         "two replay failures reported"
         2
         (List.length report.delivery_replay_failures);
       Alcotest.(check (list string))
         "replay failures preserve durable sequence"
         [ first_id; second_id ]
         (List.map (fun failure -> failure.Masc.Keeper_approval_queue_result.approval_id) report.delivery_replay_failures);
       Alcotest.(check bool) "later delivery reached origin" true
         (Option.is_some
            (durable_resolution_opt
               ~base_path
               ~keeper_name
               ~approval_id:successful_id));
       List.iter
         (fun approval_id ->
            match durable_resolution_opt ~base_path ~keeper_name ~approval_id with
            | Some resolution -> drop_resolution ~base_path ~keeper_name resolution
            | None -> ())
         [ first_id; second_id; successful_id ])
;;

let suites =
  [ ( "replays after a restart"
    , [ Alcotest.test_case
            "delivery journal replays"
            `Quick
            test_persisted_delivery_replays_before_origin_wake
      ; Alcotest.test_case
            "a boot replay does not record the decision again"
            `Quick
            test_boot_replay_does_not_record_the_decision_again
      ; Alcotest.test_case
            "a failed first delivery already has the decision on the ledger"
            `Quick
            test_failed_first_delivery_already_has_the_decision_on_the_ledger
      ; Alcotest.test_case
            "a retiring replay of a failed delivery adds no row"
            `Quick
            test_retiring_replay_of_a_failed_delivery_adds_no_row
      ; Alcotest.test_case
            "a grant consumed after a failed delivery has the decision"
            `Quick
            test_consumed_grant_after_failed_delivery_has_the_decision
      ; Alcotest.test_case
            "observed delivery preserves grant without replaying wake"
            `Quick
            test_observed_delivery_preserves_grant_without_replaying_wake
      ; Alcotest.test_case
            "cancelled delivery preserves grant without replaying wake"
            `Quick
            test_cancelled_delivery_preserves_grant_without_replaying_wake
      ; Alcotest.test_case
            "one replay failure does not stop others"
            `Quick
            test_one_delivery_replay_failure_does_not_stop_others
      ] )
  ]

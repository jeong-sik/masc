open Test_keeper_approval_queue_fixture

module AQ = Masc.Keeper_approval_queue

module Rule_types = Keeper_approval_queue_rules_types

module Gate = Masc.Keeper_gate

module Chat_store = Masc.Keeper_chat_store
module World_observation = Masc.Keeper_world_observation

let test_pending_store_lock_serializes_eio_fibers () =
  Eio_main.run @@ fun _environment ->
  let first_entered, signal_first_entered = Eio.Promise.create () in
  let second_attempted, signal_second_attempted = Eio.Promise.create () in
  let release_first, signal_release_first = Eio.Promise.create () in
  let order = ref [] in
  Eio.Fiber.all
    [ (fun () ->
        AQ.For_testing.with_pending_store_lock (fun () ->
          order := "first_entered" :: !order;
          Eio.Promise.resolve signal_first_entered ();
          Eio.Promise.await release_first;
          order := "first_released" :: !order))
    ; (fun () ->
        Eio.Promise.await first_entered;
        Eio.Promise.resolve signal_second_attempted ();
        AQ.For_testing.with_pending_store_lock (fun () ->
          order := "second_entered" :: !order))
    ; (fun () ->
        Eio.Promise.await second_attempted;
        Eio.Promise.resolve signal_release_first ())
    ];
  Alcotest.(check (list string))
    "second fiber enters only after the yielding durable transition releases"
    [ "first_entered"; "first_released"; "second_entered" ]
    (List.rev !order)
;;

let test_dedup_never_merges_distinct_origins () =
  let base_path = temp_dir () in
  let keeper_name = "queue-distinct-origin" in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let input = `Assoc [ "target", `String "same-action" ] in
       let dashboard_a =
         Keeper_continuation_channel.dashboard ~thread_id:"thread-a"
         |> Result.get_ok
       in
       let dashboard_b =
         Keeper_continuation_channel.dashboard ~thread_id:"thread-b"
         |> Result.get_ok
       in
       let first =
         submit_with_context
           ~turn_id:1
           ~continuation_channel:dashboard_a
           ~base_path
           ~keeper_name
           ~input
           ()
       in
       let same =
         submit_with_context
           ~turn_id:1
           ~continuation_channel:dashboard_a
           ~base_path
           ~keeper_name
           ~input
           ()
       in
       Alcotest.(check string) "same origin deduplicates" first same;
       (* The turn that asked is provenance, not origin: a next-turn retry
          of the same call folds onto the approval already pending (#28866).
          Before this change turn 2 here minted a second approval, and on
          2026-08-16 that shape produced three approvals and three replays
          of one identical web_search into the same context. *)
       let retried_next_turn =
         submit_with_context
           ~turn_id:2
           ~continuation_channel:dashboard_a
           ~base_path
           ~keeper_name
           ~input
           ()
       in
       Alcotest.(check string)
         "next-turn retry folds onto the pending approval"
         first
         retried_next_turn;
       let another_channel =
         submit_with_context
           ~turn_id:1
           ~continuation_channel:dashboard_b
           ~base_path
           ~keeper_name
           ~input
           ()
       in
       Alcotest.(check bool) "distinct origin has its own request" true
         (not (String.equal first another_channel));
       List.iter (reject_and_cleanup ~base_path) [ first; another_channel ])
;;

let test_logical_origin_survives_approval_and_reopen () =
 let base_path = temp_dir () in
 AQ.For_testing.reset_runtime_state ();
 Keeper_approval.Audit.For_testing.reset_store ();
 Fun.protect ~finally:(fun () -> AQ.For_testing.reset_runtime_state (); Keeper_approval.Audit.For_testing.reset_store (); cleanup_dir base_path) (fun () ->
  ignore (install_exn ~base_path);
  let keeper_name = "actual-queue-origin" in
  ensure_keeper_exists ~base_path ~keeper_name;
  let input = `Assoc ["target", `String "document"] in
  let origin id turn =
   let operation_id = match Keeper_operation_id.of_string id with Ok x -> x | Error e -> Alcotest.fail e in
   Keeper_approval_origin.direct_operation ~operation_id ~turn_ref:(Ids.Turn_ref.make ~trace_id:"origin" ~absolute_turn:turn) in
  let submit origin = match AQ.submit_pending ~origin ~keeper_name ~tool_name:"external-effect" ~call_summary:None ~input ~base_path () with
   | Ok x -> x.approval_id | Error e -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string e) in
  let a = submit (origin "operation-a" 1) in
  let resumed = submit (origin "operation-a" 2) in
  Alcotest.(check string) "physical retry folds" a resumed;
  let b = submit (origin "operation-b" 1) in
  Alcotest.(check bool) "another operation has separate approval" true (a <> b);
  let read_original () = match AQ.observe_waiting_request ~base_path ~id:a with
   | Ok (Some observed) -> observed.waiting_request.origin
   | Ok None -> Alcotest.fail "origin request disappeared"
   | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error) in
  Alcotest.(check string) "original witness retained" "origin#1"
   (match (read_original ()).turn_ref with Some x -> Ids.Turn_ref.to_string x | None -> Alcotest.fail "no witness");
  let asked_in id = Option.map Ids.Turn_ref.to_string (AQ.asked_in ~base_path ~id) in
  Alcotest.(check (option string)) "the turn that asked, while nothing is decided" (Some "origin#1") (asked_in a);
  Alcotest.(check (option string)) "nobody asked for an approval that is not there" None (asked_in "absent");
  (match AQ.resolve_with_policy ~base_path ~id:a ~decision:Rule_types.Decision.Approve ~source:Rule_types.Human_operator () with
   | Ok _ -> () | Error e -> Alcotest.fail (AQ.resolve_error_to_string e));
  Alcotest.(check string) "approved unconsumed effect folds" a (submit (origin "operation-a" 3));
  AQ.For_testing.reset_runtime_state ();
  ignore (install_exn ~base_path);
  Alcotest.(check string) "reopen preserves logical grant identity" a (submit (origin "operation-a" 4));
  Alcotest.(check string) "reopen retains original witness" "origin#1"
   (match (read_original ()).turn_ref with Some x -> Ids.Turn_ref.to_string x | None -> Alcotest.fail "no witness");
  Alcotest.(check (option string)) "the turn that asked, once it is approved and reopened" (Some "origin#1")
   (asked_in a))
;;

let test_pending_origin_projection_and_audit_keep_actual_witness () =
  let module Origin = Keeper_approval_origin in
  let base_path = temp_dir () in
  let keeper_name = "projected-origin" in
  AQ.For_testing.reset_runtime_state ();
  Keeper_approval.Audit.For_testing.reset_store ();
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      Keeper_approval.Audit.For_testing.reset_store ();
      cleanup_dir base_path)
    (fun () ->
      ignore (install_exn ~base_path);
      ensure_keeper_exists ~base_path ~keeper_name;
      let board : Keeper_event_queue.stimulus =
        { post_id = "board-actual-source"; urgency = Normal; arrived_at = 1.0
        ; payload = Board_signal
            { kind = Post_created; author = "author"; title = "request"
            ; content = "admitted request"; hearth = None; updated_at = None; audience = Keeper_event_queue.Audience_discoverable } }
      in
      let selections =
        Keeper_event_queue.enqueue Keeper_event_queue.empty board
        |> fun queue -> Keeper_event_queue_state.with_pending queue
            (Keeper_event_queue_state.with_revision 7L Keeper_event_queue_state.empty)
        |> Keeper_event_queue_state.pending_selections
      in
      let origin = Origin.from_admission (Origin.Admitted selections)
          ~turn_ref:(Ids.Turn_ref.make ~trace_id:"actual-origin-trace" ~absolute_turn:12)
        |> Result.get_ok
      in
      let channel = Keeper_continuation_channel.slack ~sender_team_id:None ~team_id:(Some "actual-team")
          ~channel_id:"actual-channel" ~thread_ts:(Some "123.456") ~user_id:"actual-user"
        |> Result.get_ok
      in
      let input = `Assoc [ "post_id", `String "invented-from-input" ] in
      let id = match AQ.submit_pending ~origin ~keeper_name ~tool_name:"external-effect"
          ~call_summary:None ~input ~base_path ~continuation_channel:channel
          ~request_context:(`Assoc [ "private_context", `String "must-stay-private" ]) () with
        | Ok submission -> submission.approval_id
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
      in
      let row = match AQ.list_pending_dashboard_json_for_workspace ~base_path with
        | Ok [ row ] -> row
        | Ok _ -> Alcotest.fail "expected one projected approval"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
      in
      let open Yojson.Safe.Util in
      let check_provenance row =
        Alcotest.(check yojson) "original admitted source" (Origin.to_yojson origin) (row |> member "origin");
        Alcotest.(check yojson) "actual reply route" (Keeper_continuation_channel.to_yojson channel)
          (row |> member "continuation_channel");
        Alcotest.(check yojson) "private request context excluded" `Null (row |> member "request_context")
      in
      check_provenance row;
      (match AQ.mark_summary_pending ~id with
       | Ok true -> ()
       | Ok false -> Alcotest.fail "summary transition was not saved"
       | Error _ -> Alcotest.fail "summary transition failed");
      (match AQ.resolve_with_policy ~base_path ~id ~decision:Rule_types.Decision.Approve
          ~source:Rule_types.Human_operator () with
       | Ok _ -> () | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
      let rows = match Keeper_approval.Audit.read_recent ~base_path ~n:20 () with
        | Ok rows -> rows | Error _ -> Alcotest.fail "origin audit rows unreadable"
      in
      List.iter (fun event ->
        match List.find_opt (fun row -> member "id" row = `String id
            && member "event" row = `String event) rows with
        | Some row -> check_provenance row
        | None -> Alcotest.fail ("missing origin audit event " ^ event))
        [ "pending"; "summary_updated"; "resolved" ])
;;

let test_mixed_hitl_board_origin_keeps_exact_grant_separate () =
  let module Origin = Keeper_approval_origin in
  let module Causal = Masc.Keeper_gate_causal_context in
  let base_path = temp_dir () in
  let keeper_name = "mixed-origin" in
  AQ.For_testing.reset_runtime_state ();
  Fun.protect
    ~finally:(fun () -> AQ.For_testing.reset_runtime_state (); cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       ensure_keeper_exists ~base_path ~keeper_name;
       let channel = Keeper_continuation_channel.dashboard ~thread_id:"mixed-thread" |> Result.get_ok in
       let turn n = Ids.Turn_ref.make ~trace_id:"mixed-origin" ~absolute_turn:n in
       let operation_id = Keeper_operation_id.of_string "original-operation" |> Result.get_ok in
       let original = Origin.from_admission (Origin.Direct_request operation_id) ~turn_ref:(turn 1) |> Result.get_ok in
       let input_a = `Assoc ["target", `String "effect-a"] in
       let input_b = `Assoc ["target", `String "effect-b"] in
       let id_a = match AQ.submit_pending ~origin:original ~keeper_name ~tool_name:"external-effect"
           ~call_summary:None ~base_path ~input:input_a ~continuation_channel:channel () with
         | Ok submission -> submission.approval_id
         | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error) in
       (match AQ.resolve_with_policy ~base_path ~id:id_a ~decision:Rule_types.Decision.Approve
           ~source:Rule_types.Human_operator () with
        | Ok _ -> () | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       let resolution : Keeper_event_queue.hitl_resolution =
         {approval_id=id_a; decision=Hitl_approved; channel} in
       let grant = match Gate.cycle_grant_of_resolution resolution with
         | Some grant -> grant | None -> Alcotest.fail "approval has no exact grant" in
       let board : Keeper_event_queue.stimulus =
         {post_id="board-b"; urgency=Normal; arrived_at=1.0
         ; payload=Board_signal {kind=Post_created; author="author"; title="request"; content="new request"
           ; hearth=None; updated_at=None; audience = Keeper_event_queue.Audience_discoverable}} in
       let hitl = {board with post_id="hitl-a"; payload=Hitl_resolved resolution} in
       let selections stimuli =
         List.fold_left Keeper_event_queue.enqueue Keeper_event_queue.empty stimuli
         |> fun queue -> Keeper_event_queue_state.with_pending queue
             (Keeper_event_queue_state.with_revision 7L Keeper_event_queue_state.empty)
         |> Keeper_event_queue_state.pending_selections in
       let mixed_selections = selections [hitl;board] in
       let current n = Origin.from_admission (Origin.Admitted mixed_selections) ~turn_ref:(turn n) |> Result.get_ok in
       let request origin input : Gate.request =
         let causal = Causal.create ~turn_id:(Some 200) ~origin ~initial:(`Assoc []) in
         {keeper_name; operation="external-effect"; effect_kind=Outside_text_laws.Writes_outside
         ; call_summary=None; input; base_path
         ; causal_context=Some (Causal.snapshot (Causal.fork causal)); task_id=None
         ; continuation_channel=Some channel; sandbox_profile=None} in
       let decide origin input = Gate.decide_external_service ~cycle_grant:grant
           ~keeper_always_allow:false (request origin input) in
       let deferred_id = function
         | Gate.Deferred {approval_id;_} -> approval_id
         | Gate.Allow _ -> Alcotest.fail "new effect unexpectedly allowed"
         | Gate.Refused _ -> Alcotest.fail "a tool cable stopped the call"
         | Gate.Unavailable error -> Alcotest.fail (Gate.unavailable_reason_to_string error) in
       let id_b = decide (current 2) input_b |> deferred_id in
       Alcotest.(check bool) "new nonmatching B never folds onto A" true (id_a <> id_b);
       let pending_b () = match AQ.get_pending_entry_for_workspace ~base_path ~id:id_b with
         | Ok (Some entry) -> entry
         | Ok None -> Alcotest.fail "pending B disappeared"
         | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error) in
       Alcotest.(check yojson) "B keeps actual mixed admission, not original A"
         (Origin.to_yojson (current 2)) (Origin.to_yojson (pending_b ()).origin);
       AQ.For_testing.reset_runtime_state ();
       (match decide (current 2) input_a with
        | Gate.Unavailable (Gate.Approval_grant_unavailable _) -> ()
        | Gate.Refused _ -> Alcotest.fail "a tool cable stopped the call"
        | Gate.Unavailable ((Gate.Human_review_required | Gate.Queue_storage_unavailable _
                             | Gate.Approval_grant_consumption_in_progress _) as error) ->
          Alcotest.fail (Gate.unavailable_reason_to_string error)
        | Gate.Allow _ | Gate.Deferred _ -> Alcotest.fail "store failure spent grant or submitted again");
       ignore (install_exn ~base_path);
       (match AQ.list_pending_entries_for_workspace ~base_path with
        | Ok entries -> Alcotest.(check (list string)) "failure created no second submission" [id_b]
            (List.map (fun (entry : Rule_types.pending_approval) -> entry.id) entries)
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error));
       (match decide (current 3) input_a with
        | Gate.Allow {source=Gate.One_shot_resolution id;_} -> Alcotest.(check string) "exact A consumed once" id_a id
        | Gate.Allow {source=(Gate.Exact_always_rule _ | Gate.Keeper_always_allow | Gate.Workspace_always_allow
            | Gate.Readonly_sandbox | Gate.Local_output | Gate.Observed_in_box _
            | Gate.Judged_by_cable _);_}
        | Gate.Deferred _ -> Alcotest.fail "exact A lost original grant"
        | Gate.Refused _ -> Alcotest.fail "a tool cable stopped the call"
        | Gate.Unavailable error -> Alcotest.fail (Gate.unavailable_reason_to_string error));
       (match AQ.observe_waiting_request ~base_path ~id:id_a with
        | Ok (Some observed) -> Alcotest.(check yojson) "grant retains original A origin"
            (Origin.to_yojson original) (Origin.to_yojson observed.waiting_request.origin)
        | Ok None -> Alcotest.fail "original A delivery absent"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error));
       let repeated_a = decide (current 3) input_a |> deferred_id in
       Alcotest.(check bool) "spent exact grant cannot authorize again" true (repeated_a <> id_a);
       Alcotest.(check string) "same mixed logical request survives another physical turn" id_b
         (decide (current 3) input_b |> deferred_id);
       Alcotest.(check yojson) "B retains its first physical witness"
         (Origin.to_yojson (current 2)) (Origin.to_yojson (pending_b ()).origin);
       let different = Origin.from_admission (Origin.Admitted (selections [{board with post_id="board-c"}]))
           ~turn_ref:(turn 4) |> Result.get_ok in
       let id_c = decide different input_b |> deferred_id in
       Alcotest.(check bool) "another admitted Board request cannot fold onto B" true (id_c <> id_b))
;;

(* The producer's line arrives with the submission and is written on the
   request row; every later row of the approval copies it from there. A
   producer that states nothing leaves every row without one, whatever the
   input holds: the queue never reads the input for a summary. *)
let test_call_summary_is_stated_once_and_copied () =
  let base_path = temp_dir () in
  let keeper_name = "queue-call-summary-copy" in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       ensure_keeper_exists ~base_path ~keeper_name;
       let submit_exn ~call_summary ~input =
         match
           AQ.submit_pending ~origin:Keeper_approval_origin.unavailable
             ~keeper_name
             ~tool_name:"tool_execute"
             ~input
             ~call_summary
             ~base_path
             ()
         with
         | Ok submission -> submission.Masc.Keeper_approval_queue_result.approval_id
         | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
       in
       let stated =
         submit_exn
           ~call_summary:(Some "git status")
           ~input:
             (`Assoc
               [ "input", `Assoc [ "argv", `List [ `String "git"; `String "status" ] ] ])
       in
       let unstated =
         submit_exn
           ~call_summary:None
           ~input:(`Assoc [ "command", `String "echo not-a-summary" ])
       in
       List.iter (reject_and_cleanup ~base_path) [ stated; unstated ];
       let rows_of approval_id =
         Chat_store.load_all ~base_dir:base_path ~keeper_name
         |> List.filter_map (fun (message : Chat_store.chat_message) ->
           Option.bind message.approval_lifecycle (fun lifecycle ->
             if String.equal lifecycle.Chat_store.approval_id approval_id
             then
               Some
                 ( Keeper_approval_lifecycle.approval_lifecycle_phase_to_label
                     lifecycle.Chat_store.phase
                 , lifecycle.Chat_store.call_summary )
             else None))
       in
       let requested =
         Keeper_approval_lifecycle.approval_lifecycle_phase_to_label Keeper_approval_lifecycle.Approval_requested
       in
       let rejected =
         Keeper_approval_lifecycle.approval_lifecycle_phase_to_label
           Keeper_approval_lifecycle.Approval_resolved_rejected
       in
       Alcotest.(check (list (pair string (option string))))
         "the stated line is on the request row and copied onto the resolution row"
         [ requested, Some "git status"; rejected, Some "git status" ]
         (rows_of stated);
       Alcotest.(check (list (pair string (option string))))
         "a producer that states nothing leaves every row without a line"
         [ requested, None; rejected, None ]
         (rows_of unstated))
;;

(* A review is queued under an operation of its own. Its rows name the tool of
   the call it holds; a [tool] field in any other call's input is that call's
   own argument and names nothing. Each review here holds its own tool: the
   queue takes two reviews of one input for one question. *)
let test_rows_of_a_review_name_the_held_tool () =
  let base_path = temp_dir () in
  let keeper_name = "queue-held-tool" in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       ensure_keeper_exists ~base_path ~keeper_name;
       let rows_of ~tool tool_name =
         let approval_id =
           match
             AQ.submit_pending ~origin:Keeper_approval_origin.unavailable
               ~keeper_name ~tool_name
               ~input:(`Assoc [ "tool", `String tool ])
               ~call_summary:None ~base_path ()
           with
           | Ok submission -> submission.Masc.Keeper_approval_queue_result.approval_id
           | Error error ->
             Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
         in
         (match
            AQ.ensure_resolution_chat_projection ~base_path ~keeper_name ~approval_id
              ~tool_name:(Some tool_name) ~decision:(Rule_types.Decision.Reject "test")
          with
          | Ok () -> ()
          | Error detail -> Alcotest.fail detail);
         Chat_store.load_all ~base_dir:base_path ~keeper_name
         |> List.filter_map (fun (message : Chat_store.chat_message) ->
           Option.bind message.approval_lifecycle (fun lifecycle ->
             if String.equal lifecycle.Chat_store.approval_id approval_id
             then Some lifecycle.Chat_store.held_tool
             else None))
       in
       List.iter
         (fun (review, tool) ->
            Alcotest.(check (list (option string)))
              "the request and the decision name the held tool"
              [ Some tool; Some tool ]
              (rows_of ~tool (Gate.scoped_review_operation review)))
         Gate.[ Person_only, "WebSearch"; Judge_first, "WebFetch" ];
       Alcotest.(check (list (option string)))
         "an ordinary call holds no other tool" [ None; None ]
         (rows_of ~tool:"WebSearch" "tool_execute"))
;;

let test_multiple_resolution_projections_keep_fifo_order () =
  let base_path = temp_dir () in
  let keeper_name = "queue-projection-fifo" in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let first =
         submit ~base_path ~keeper_name ~input:(`Assoc [ "target", `String "first" ])
       in
       let second =
         submit ~base_path ~keeper_name ~input:(`Assoc [ "target", `String "second" ])
       in
       List.iter (reject_and_cleanup ~base_path) [ first; second ];
       let projected_ids =
         Chat_store.load_all ~base_dir:base_path ~keeper_name
         |> List.filter_map (fun (message : Chat_store.chat_message) ->
           (* Submitting also writes a request row now, so this reads the
              resolution rows only: their order is what FIFO is about here. *)
           Option.bind message.approval_lifecycle (fun lifecycle ->
             match lifecycle.Chat_store.phase with
             | Keeper_approval_lifecycle.Approval_resolved_approved
             | Keeper_approval_lifecycle.Approval_resolved_rejected ->
               Some lifecycle.Chat_store.approval_id
             | Keeper_approval_lifecycle.Approval_requested
             | Keeper_approval_lifecycle.Approval_replay_applied
             | Keeper_approval_lifecycle.Approval_replay_applied_with_warning
             | Keeper_approval_lifecycle.Approval_replay_failed
             | Keeper_approval_lifecycle.Approval_replay_indeterminate
             | Keeper_approval_lifecycle.Approval_continuation_recorded
             | Keeper_approval_lifecycle.Approval_continuation_failed -> None))
       in
       Alcotest.(check (list string)) "chat projection preserves resolution FIFO"
         [ first; second ] projected_ids)
;;

let test_world_observation_reconciles_resolved_approval_out_of_pending () =
  let base_path = temp_dir () in
  let keeper_name = "queue-world-reconcile" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let config = Masc.Workspace.default_config base_path in
       let meta =
         match
           Masc_test_deps.meta_of_json_fixture
             (`Assoc
                [ "name", `String keeper_name
                ; "trace_id", `String ("trace-" ^ keeper_name)
                ])
         with
         | Ok meta -> meta
         | Error detail -> Alcotest.fail detail
       in
       (match Masc.Keeper_meta_store.replace_snapshot config meta with
        | Ok () -> ()
        | Error detail -> Alcotest.fail detail);
       let approval_id =
         submit_with_context
           ~task_id:"task-1037"
           ~base_path
           ~keeper_name
           ~input:(`Assoc [ "command", `String "git fetch origin main" ])
           ()
       in
       let before =
         World_observation.read_approval_authority_observation ~config ~meta
       in
       (match before.state with
        | World_observation.Approval_authority_complete -> ()
        | Approval_authority_partial _ | Approval_authority_unavailable ->
          Alcotest.fail "fresh pending store was not complete");
       Alcotest.(check (list string))
         "the exact pending id is current"
         [ approval_id ]
         (List.map
            (fun
              (row : World_observation.pending_approval_observation) ->
               row.approval_id)
            before.pending);
       reject_and_cleanup ~base_path approval_id;
       let after =
         World_observation.read_approval_authority_observation ~config ~meta
       in
       (match after.state with
        | World_observation.Approval_authority_complete -> ()
        | Approval_authority_partial _ | Approval_authority_unavailable ->
          Alcotest.fail "resolved store was not complete");
       Alcotest.(check int)
         "the resolved approval is no longer pending"
         0
         (List.length after.pending);
       Alcotest.(check bool)
         "resolution advances the same snapshot revision"
         true
         (after.revision > before.revision);
       let rendered =
         Masc.Keeper_unified_prompt.format_approval_authority_observation after
       in
       Alcotest.(check bool)
         "the next turn explicitly invalidates the historical pending claim"
         true
         (String_util.contains_substring
            rendered
            "Only listed IDs are pending; absent historical IDs are stale"))
;;

(* The measured 2026-08-16 incident, end to end: the retry lands after the
   approval resolved but before its grant was consumed. The resubmission must
   fold onto that unconsumed grant; once the grant is consumed the same call
   is a new effect and opens a fresh approval; a rejected approval never
   absorbs a retry. *)
let test_retry_folds_onto_unconsumed_grant_until_consumed () =
  let base_path = temp_dir () in
  let keeper_name = "queue-grant-fold" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let input = `Assoc [ "target", `String "same-network-read" ] in
       let first =
         submit_submission_with_context
           ~turn_id:11
           ~base_path
           ~keeper_name
           ~input
           ()
       in
       (match
          AQ.resolve_with_policy
            ~base_path
            ~id:first.approval_id
            ~decision:Rule_types.Decision.Approve
            ~source:Rule_types.Human_operator
            ()
        with
        | Ok _ -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       let retried =
         submit_submission_with_context
           ~turn_id:12
           ~base_path
           ~keeper_name
           ~input
           ()
       in
       Alcotest.(check string)
         "retry after approval reuses the approved id"
         first.approval_id
         retried.approval_id;
       (match retried.disposition with
        | Masc.Keeper_approval_queue_result.Folded_onto_unconsumed_grant -> ()
        | Masc.Keeper_approval_queue_result.Pending_created _ ->
          Alcotest.fail "retry opened a second approval over an unconsumed grant"
        | Masc.Keeper_approval_queue_result.Pending_deduplicated ->
          Alcotest.fail "resolved approval was still reported as pending");
       (match
          AQ.consume_approved_resolution
            ~base_path
            ~id:first.approval_id
            ~keeper_name
            ~tool_name:"external-effect"
            ~input
        with
        | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _) -> ()
        | Ok (Masc.Keeper_approval_queue_result.Consumption_already_committed | Masc.Keeper_approval_queue_result.Consumption_not_matching) ->
          Alcotest.fail "grant consumption did not commit"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       let after_consumption =
         submit_submission_with_context
           ~turn_id:13
           ~base_path
           ~keeper_name
           ~input
           ()
       in
       Alcotest.(check bool)
         "the same call after consumption is a new effect"
         true
         (not (String.equal first.approval_id after_consumption.approval_id));
       (match after_consumption.disposition with
        | Masc.Keeper_approval_queue_result.Pending_created _ -> ()
        | Masc.Keeper_approval_queue_result.Pending_deduplicated | Masc.Keeper_approval_queue_result.Folded_onto_unconsumed_grant ->
          Alcotest.fail "consumed grant absorbed a new effect request");
       reject_and_cleanup ~base_path after_consumption.approval_id;
       let after_rejection =
         submit_submission_with_context
           ~turn_id:14
           ~base_path
           ~keeper_name
           ~input
           ()
       in
       Alcotest.(check bool)
         "a rejected approval never absorbs a retry"
         true
         (not
            (String.equal after_consumption.approval_id after_rejection.approval_id));
       (match after_rejection.disposition with
        | Masc.Keeper_approval_queue_result.Pending_created _ -> ()
        | Masc.Keeper_approval_queue_result.Pending_deduplicated | Masc.Keeper_approval_queue_result.Folded_onto_unconsumed_grant ->
          Alcotest.fail "rejected delivery absorbed a retry");
       reject_and_cleanup ~base_path after_rejection.approval_id)
;;

(* The Gate asks this before a tool cable's judge reads a call. An approval runs
   nothing once the request that asked for it was called off, so the same call of
   another request must not wait for it. *)
let test_a_request_finds_only_its_own_approval () =
  let base_path = temp_dir () in
  let keeper_name = "queue-open-request" in
  let input = `Assoc [ "target", `String "one-post" ] in
  let tool_name = "external-effect" in
  let origin request =
    match Keeper_operation_id.of_string request with
    | Error detail -> Alcotest.fail detail
    | Ok operation_id ->
      Keeper_approval_origin.direct_operation ~operation_id
        ~turn_ref:(Ids.Turn_ref.make ~trace_id:"origin" ~absolute_turn:1)
  in
  let lookup request =
    AQ.open_request ~origin:(origin request) ~keeper_name ~tool_name ~input ~base_path ()
  in
  let ask request =
    match
      AQ.submit_pending ~origin:(origin request) ~keeper_name ~tool_name
        ~call_summary:None ~input ~base_path ()
    with
    | Ok submission -> submission.approval_id
    | Error error ->
      Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
  in
  let answer id decision =
    match aq_resolve ~base_path ~id ~decision with
    | Ok () -> ()
    | Error error -> Alcotest.fail (AQ.resolve_error_to_string error)
  in
  let check_refusal label expected =
    Alcotest.(check (option string)) label expected
      (AQ.person_refusal ~keeper_name ~tool_name ~input ~base_path)
  in
  let check_open label request expected =
    match lookup request with
    | Error error ->
      Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
    | Ok found ->
      Alcotest.(check (option string))
        label
        expected
        (Option.map
           (fun (found : Masc.Keeper_approval_queue_result.pending_submission) ->
             found.approval_id)
           found)
  in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
       (match lookup "operation-a" with
        | Error _ -> ()
        | Ok _ -> Alcotest.fail "a store that is not installed gave an answer");
       ignore (install_exn ~base_path);
       ensure_keeper_exists ~base_path ~keeper_name;
       check_open "nothing was asked" "operation-a" None;
       let asked = ask "operation-a" in
       check_open "it waits" "operation-a" (Some asked);
       check_open "another request asked for nothing" "operation-b" None;
       answer asked Rule_types.Decision.Approve;
       check_open "it is approved and not spent" "operation-a" (Some asked);
       (match
          AQ.consume_approved_resolution ~base_path ~id:asked ~keeper_name ~tool_name ~input
        with
        | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _) -> ()
        | Ok _ | Error _ -> Alcotest.fail "the approval was not spent");
       check_open "it is spent" "operation-a" None;
       check_refusal "nobody refused it" None;
       answer (ask "operation-b") (Rule_types.Decision.Reject "not like this");
       check_open "it was refused" "operation-b" None;
       check_refusal "a person refused it" (Some "not like this");
       answer (ask "operation-a") Rule_types.Decision.Approve;
       check_refusal "a person allowed it since" None)
;;

let test_resolve_waits_for_domain_two_map_publication () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       (* Submit refuses until an install has completed. This first install
          only makes the pending row below; the racing install is the one the
          installer Domain runs after the snapshot is rewritten. *)
       ignore (install_exn ~base_path);
       let id = submit ~base_path ~keeper_name:"queue-generation-race"
           ~input:(`Assoc [ "target", `String "publication" ]) in
       let snapshot =
         match AQ.For_testing.durable_snapshot_json ~base_path with
         | Ok snapshot -> snapshot
         | Error detail -> Alcotest.fail detail
       in
       let open Yojson.Safe.Util in
       let entry = snapshot |> member "pending" |> to_list |> List.hd in
       let replacement =
         match snapshot with
         | `Assoc fields ->
           `Assoc
             (("pending", `List [])
              :: ("deliveries", `List [ delivery_json ~entry ~resolution_sequence:2 ~remember_rule:false ])
              :: ("next_sequence", `Int 3)
              :: (fields |> List.remove_assoc "pending" |> List.remove_assoc "deliveries"
                  |> List.remove_assoc "next_sequence"))
         | _ -> Alcotest.fail "expected queue snapshot object"
       in
       write_pending_snapshot ~base_path replacement;
       let midpoint_published = Atomic.make false in
       let release_publication = Atomic.make false in
       let install_completed = Atomic.make None in
       let installer =
         Domain.spawn (fun () ->
           let outcome =
             try
               `Installed
                 (AQ.For_testing.install_persistence_with_after_pending_publish_hook
                    ~base_path
                    ~after_pending_publish:(fun () ->
                      Atomic.set midpoint_published true;
                      while not (Atomic.get release_publication) do
                        Domain.cpu_relax ()
                      done))
             with exn -> `Raised exn
           in
           Atomic.set install_completed (Some outcome))
       in
       Fun.protect
         ~finally:(fun () ->
           Atomic.set release_publication true;
           Domain.join installer)
         (fun () ->
            Eio_main.run @@ fun _environment ->
            Eio.Switch.run @@ fun sw ->
            let rec await_midpoint () =
              if Atomic.get midpoint_published
              then ()
              else
                match Atomic.get install_completed with
                | Some _ -> Alcotest.fail "install ended before the publication barrier"
                | None -> Eio.Fiber.yield (); await_midpoint ()
            in
            await_midpoint ();
            let attempted, signal_attempted = Eio.Promise.create () in
            let resolved, signal_resolved = Eio.Promise.create () in
            Eio.Fiber.fork ~sw (fun () ->
              Eio.Promise.resolve signal_attempted ();
              let result =
                aq_resolve ~base_path ~id
                  ~decision:(Rule_types.Decision.Reject "different decision")
              in
              Eio.Promise.resolve signal_resolved result);
            Eio.Promise.await attempted;
            (* The resolving fiber proceeds until it either reaches the queue
               lock or returns the old lockless Not_found. No clock ordering
               participates in this cross-Domain publication scenario. *)
            Eio.Fiber.yield ();
            Alcotest.(check bool)
              "resolve cannot answer from the half-published generation"
              false (Option.is_some (Eio.Promise.peek resolved));
            Atomic.set release_publication true;
            (match Eio.Promise.await resolved with
             | Error (AQ.Already_resolved actual) ->
               Alcotest.(check string) "complete delivery generation wins" id actual
             | Error error ->
               Alcotest.fail (AQ.resolve_error_to_string error)
             | Ok () -> Alcotest.fail "resolve replaced the already journaled decision"));
       (match Atomic.get install_completed with
        | Some (`Installed (Ok _)) -> ()
        | Some (`Installed (Error error)) ->
          Alcotest.fail (Masc.Keeper_approval_queue_result.install_error_to_string error)
        | Some (`Raised exn) -> raise exn
        | None -> Alcotest.fail "installer domain did not finish");
       (match AQ.approved_resolution_request ~base_path ~id with
        | Ok (Some _) -> ()
        | Ok None -> Alcotest.fail "resolve consumed the existing grant"
        | Error error ->
          Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error)))
;;

let test_install_serializes_snapshot_read_with_same_base_mutation () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       write_pending_snapshot
         ~base_path
         (`Assoc
             [ "version", `Int 14
            ; "generation", `Int 1
            ; "next_sequence", `Int 1
            ; "pending", `List []
            ; "deliveries", `List []
            ]);
       Eio_main.run @@ fun _environment ->
       let snapshot_loaded, signal_snapshot_loaded = Eio.Promise.create () in
       let mutation_attempted, signal_mutation_attempted = Eio.Promise.create () in
       let release_install, signal_release_install = Eio.Promise.create () in
       let install_done, signal_install_done = Eio.Promise.create () in
       let mutation_done, signal_mutation_done = Eio.Promise.create () in
       let mutation_completed_before_release = ref false in
       Eio.Fiber.all
         [ (fun () ->
             let result =
               AQ.For_testing.install_persistence_with_after_load_hook
                 ~base_path
                 ~after_load:(fun () ->
                   Eio.Promise.resolve signal_snapshot_loaded ();
                   Eio.Promise.await release_install)
             in
             Eio.Promise.resolve signal_install_done result)
         ; (fun () ->
             Eio.Promise.await snapshot_loaded;
             Eio.Promise.resolve signal_mutation_attempted ();
             let id =
               submit
                 ~base_path
                 ~keeper_name:"queue-install-race"
                 ~input:(`Assoc [ "target", `String "after-load" ])
             in
             Eio.Promise.resolve signal_mutation_done id)
         ; (fun () ->
             Eio.Promise.await mutation_attempted;
             mutation_completed_before_release :=
               Option.is_some (Eio.Promise.peek mutation_done);
             Eio.Promise.resolve signal_release_install ())
         ];
       Alcotest.(check bool)
         "same-base mutation waits for snapshot installation"
         false
         !mutation_completed_before_release;
       let report = Eio.Promise.await install_done in
       let mutation_id = Eio.Promise.await mutation_done in
       (match report with
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.install_error_to_string error)
        | Ok report -> Alcotest.(check int) "empty snapshot installed" 0 report.loaded_pending);
       let pending =
         AQ.list_pending_entries_for_workspace ~base_path
         |> require_ok "read installed workspace queue"
       in
       Alcotest.(check int) "mutation remains in memory" 1 (List.length pending);
       Alcotest.(check bool)
         "mutation id remains addressable"
         true
         (Option.is_some (AQ.For_testing.get_pending_entry_unchecked ~id:mutation_id));
       let open Yojson.Safe.Util in
       let persisted_ids =
         read_pending_snapshot ~base_path
         |> member "pending"
         |> to_list
         |> List.map (fun entry -> entry |> member "id" |> to_string)
       in
       Alcotest.(check bool)
         "mutation remains in the durable snapshot"
         true
         (List.mem mutation_id persisted_ids))
;;

(* [approval:pending] reaches every reader of the Keeper, so it holds no secret, not
   even one only the Keeper's own files name. The deciders' rows hold the original. *)
let test_the_pending_event_masks_the_input () =
  let base_path = temp_dir () in
  let keeper_name = "queue-masked-event" in
  let registered = "registered fixture value" in
  let env = List.fold_left Filename.concat base_path [ Common.masc_dirname; "secrets"; "base"; "env" ] in
  ensure_dir env;
  Out_channel.with_open_bin (Filename.concat env "SERVICE_PHRASE") (fun oc ->
    output_string oc registered);
  let events = ref [] in
  let subscriber_id = "approval-masked-event" in
  Fun.protect
    ~finally:(fun () ->
      Masc.Sse.unsubscribe_external subscriber_id;
      cleanup_dir base_path)
    (fun () ->
       Masc.Sse.subscribe_external ~may_read:(fun _ -> true)
         ~id:subscriber_id
         ~callback:(fun (event : Masc.Sse.external_event) ->
           events := event.Masc.Sse.ext_payload :: !events)
         ();
       ignore (install_exn ~base_path);
       let input =
         `Assoc
           [ "command", `String "deploy --password Hunter2 --yes; ./evil.sh"
           ; "note", `String ("say " ^ registered ^ " twice")
           ; "db_password", `String "fake one"
           ; "password_command", `String "tool --password Hunter2; ./run.sh"
           ]
       in
       let id = submit ~base_path ~keeper_name ~input in
       let open Yojson.Safe.Util in
       let pending =
         List.find_map
           (fun event ->
              let payload = member "payload" event in
              if member "type" event = `String "approval:pending"
                 && member "id" payload = `String id
              then Some payload
              else None)
           !events
         |> Option.get
       in
       let masked =
         `Assoc
           [ "command", `String "deploy --password [REDACTED] --yes; ./evil.sh"
           ; "note", `String "say [REDACTED] twice"
           ; "db_password", `String "[REDACTED]"
           ; "password_command", `String "tool --password [REDACTED]; ./run.sh"
           ]
       in
       Alcotest.(check yojson) "the event's input" masked (member "input" pending);
       Alcotest.(check bool) "the event says so" true (to_bool (member "input_masked" pending));
       Alcotest.(check bool) "the event has no original" false
         (List.mem_assoc "original_input" (to_assoc pending));
       Alcotest.(check string) "the event's preview" (Yojson.Safe.to_string masked)
         (to_string (member "input_preview" pending));
       let row_of = function
         | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
         | Ok rows -> List.find (fun row -> member "id" row = `String id) rows
       in
       let row_for ~decides =
         match AQ.list_pending_entries_for_workspace ~base_path with
         | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
         | Ok entries ->
           let entry =
             List.find
               (fun (entry : Rule_types.pending_approval) ->
                 String.equal entry.id id)
               entries
           in
           `Assoc
             (Masc.Keeper_approval_queue_projection.pending_entry_json_fields
                ~input:(Masked_and_original_input { decides }) entry)
       in
       let row = row_for ~decides:(Fun.const true) in
       Alcotest.(check yojson) "a decider's row is masked too" masked (member "input" row);
       Alcotest.(check yojson) "and holds the original" input (member "original_input" row);
       let row = row_for ~decides:(Fun.const false) in
       Alcotest.(check yojson) "a row of a Keeper it does not decide for is masked" masked (member "input" row);
       Alcotest.(check yojson) "and its original is null" `Null (member "original_input" row);
       let row = row_of (AQ.list_pending_dashboard_json_for_workspace ~base_path) in
       Alcotest.(check yojson) "a reader's row is masked" masked (member "input" row);
       Alcotest.(check bool) "and has no original" false
         (List.mem_assoc "original_input" (to_assoc row)))
;;

(* 0.89.0 printed the arguments of a call held over outside text without a mask over the
   secrets a command is given. Such a request can still wait after the upgrade. *)
let test_a_request_stored_before_the_command_mask_is_masked () =
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_path) (fun () ->
    ignore (install_exn ~base_path);
    let input command =
      `Assoc
        [ "tool", `String "Execute"
        ; "arguments", `String (Yojson.Safe.to_string (`Assoc [ "password_command", `String command ]))
        ]
    in
    let stored = input "tool --password Hunter2; ./run.sh" in
    let id =
      match
        AQ.submit_pending ~origin:Keeper_approval_origin.unavailable
          ~keeper_name:"queue-stored-before" ~tool_name:"outside_text" ~base_path
          ~call_summary:None ~input:stored ()
      with
      | Ok submission -> submission.approval_id
      | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
    in
    let entry =
      match AQ.list_pending_entries_for_workspace ~base_path with
      | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
      | Ok entries ->
        List.find (fun (entry : Rule_types.pending_approval) -> String.equal entry.id id) entries
    in
    let row decides =
      `Assoc
        (Masc.Keeper_approval_queue_projection.pending_entry_json_fields
           ~input:(Masked_and_original_input { decides = Fun.const decides }) entry)
    in
    let open Yojson.Safe.Util in
    let masked = input "tool --password [REDACTED]; ./run.sh" in
    Alcotest.(check yojson) "one that may not decide" masked (member "input" (row false));
    Alcotest.(check yojson) "gets no original" `Null (member "original_input" (row false));
    Alcotest.(check yojson) "one that decides" masked (member "input" (row true));
    Alcotest.(check yojson) "can open it" stored (member "original_input" (row true)))
;;

let test_submit_is_nonblocking_and_exactly_deduplicated () =
  let base_path = temp_dir () in
  let keeper_name = "queue-exact-submit" in
  let audit_appends = ref 0 in
  let sse_frames = ref [] in
  let subscriber_id = "approval-submit-exact-dedupe" in
  let pending_sse_count () =
    List.fold_left
      (fun count frame ->
         match Masc.Sse.data_payload_of_frame frame with
         | Error Masc.Sse.Missing_data_payload -> count
         | Ok payload ->
           let open Yojson.Safe.Util in
           let event = Yojson.Safe.from_string payload in
           if event |> member "type" |> to_string_option = Some "approval:pending"
           then count + 1
           else count)
      0
      !sse_frames
  in
  Fun.protect
    ~finally:(fun () ->
      Masc.Sse.unsubscribe_external subscriber_id;
      Keeper_approval.Audit.For_testing.reset_store ();
      cleanup_dir base_path)
    (fun () ->
       Masc.Sse.subscribe_external ~may_read:(fun _ -> true)
         ~id:subscriber_id
         ~callback:(fun (event : Masc.Sse.external_event) ->
           sse_frames := event.Masc.Sse.ext_frame :: !sse_frames)
         ();
       Keeper_approval.Audit.For_testing.reset_store ();
       Keeper_approval.Audit.For_testing.set_append_jsonl
         (fun _path _json -> incr audit_appends);
       ignore (install_exn ~base_path);
       let input =
         `Assoc
           [ "target", `String "document"
           ; "payload", `Assoc [ "text", `String "hello"; "nonce", `Int 1 ]
           ]
       in
       let request_context =
         `Assoc
           [ ( "initial"
             , `Assoc
                 [ "history_messages", `List [ `String "older exact turn" ]
                 ; "base_system_prompt", `String "exact base policy"
                 ; "turn_system_prompt", `String "exact turn policy"
                 ; "user_message", `String "write the exact document"
                 ] )
           ; "completed_tool_calls", `List []
           ]
       in
       let first_submission =
         submit_submission_with_context
           ~turn_id:12
           ~request_context
           ~base_path
           ~keeper_name
           ~input
           ()
       in
       let first = first_submission.approval_id in
       (match first_submission.disposition with
        | Masc.Keeper_approval_queue_result.Pending_created { write_result = Ok (); _ } -> ()
        | Masc.Keeper_approval_queue_result.Pending_created { write_result = Error _; _ } ->
          Alcotest.fail "new pending request did not persist its audit"
        | Masc.Keeper_approval_queue_result.Pending_deduplicated | Masc.Keeper_approval_queue_result.Folded_onto_unconsumed_grant ->
          Alcotest.fail "new pending request was reported as deduplicated");
       let reordered =
         `Assoc
           [ "payload", `Assoc [ "nonce", `Int 1; "text", `String "hello" ]
           ; "target", `String "document"
           ]
       in
       let same_submission =
         submit_submission_with_context
           ~turn_id:12
           ~request_context
           ~base_path
           ~keeper_name
           ~input:reordered
           ()
       in
       let same = same_submission.approval_id in
       Alcotest.(check string) "same exact request" first same;
       (match same_submission.disposition with
        | Masc.Keeper_approval_queue_result.Pending_deduplicated -> ()
        | Masc.Keeper_approval_queue_result.Folded_onto_unconsumed_grant ->
          Alcotest.fail "pending duplicate matched a delivery, not the pending entry"
        | Masc.Keeper_approval_queue_result.Pending_created _ ->
          Alcotest.fail "exact duplicate reported a second pending commit");
       Alcotest.(check int)
         "exact duplicate emits no second pending audit"
         1
         !audit_appends;
       Alcotest.(check int)
         "exact duplicate emits no second pending SSE"
         1
         (pending_sse_count ());
       let open Yojson.Safe.Util in
       let persisted_entry =
         read_pending_snapshot ~base_path
         |> member "pending"
         |> to_list
         |> List.find (fun entry -> String.equal (entry |> member "id" |> to_string) first)
       in
       Alcotest.(check int)
         "exact context wire version"
         1
         (persisted_entry |> member "request_context_version" |> to_int);
       let changed =
         submit
           ~base_path
           ~keeper_name
           ~input:
             (`Assoc
                [ "target", `String "document"
                ; "payload", `Assoc [ "text", `String "hello"; "nonce", `Int 2 ]
                ])
       in
       Alcotest.(check bool) "changed field is a different request" true
         (not (String.equal first changed));
       Alcotest.(check int) "changed request emits its own pending audit" 2 !audit_appends;
       Alcotest.(check int)
         "changed request emits its own pending SSE"
         2
         (pending_sse_count ());
       Alcotest.(check int) "first request sequence" 1 (pending_entry_exn first).sequence;
       Alcotest.(check int)
         "dedup does not consume sequence"
         2
         (pending_entry_exn changed).sequence;
       (match AQ.For_testing.get_pending_entry_unchecked ~id:first with
        | None -> Alcotest.fail "pending request missing"
        | Some entry ->
          Alcotest.(check bool) "summary is not started by queue" true
            (entry.summary_status = Rule_types.Summary_not_requested);
          Alcotest.check (Alcotest.option yojson)
            "exact outer-turn context"
            (Some request_context)
            entry.request_context);
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       (match AQ.For_testing.get_pending_entry_unchecked ~id:first with
        | Some entry ->
          Alcotest.check (Alcotest.option yojson)
            "outer-turn context survives restart"
            (Some request_context)
            entry.request_context
        | None -> Alcotest.fail "pending request was not restored");
       reject_and_cleanup ~base_path first;
       reject_and_cleanup ~base_path changed)
;;

let test_monotonic_sequence_survives_restart () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let first = submit ~base_path ~keeper_name:"sequence-owner" ~input:(`Int 1) in
       let second = submit ~base_path ~keeper_name:"sequence-owner" ~input:(`Int 2) in
       Alcotest.(check int) "first durable sequence" 1 (pending_entry_exn first).sequence;
       Alcotest.(check int) "second durable sequence" 2 (pending_entry_exn second).sequence;
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let third = submit ~base_path ~keeper_name:"sequence-owner" ~input:(`Int 3) in
       Alcotest.(check int) "restart continues sequence" 3 (pending_entry_exn third).sequence;
       let open Yojson.Safe.Util in
       Alcotest.(check int)
         "next sequence is durable"
         4
         (read_pending_snapshot ~base_path |> member "next_sequence" |> to_int))
;;

let with_hitl_concurrency n f =
  Masc_test_deps.with_saved_value
    File_setting.judge_max_concurrent.store_name
    (string_of_int n)
    f
;;

let test_same_owner_drain_uses_sequence_not_wall_clock () =
  let base_path = temp_dir () in
  let other_base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path;
      cleanup_dir other_base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       ignore (install_exn ~base_path:other_base_path);
       let first = submit ~base_path ~keeper_name:"fifo-owner" ~input:(`Int 1) in
       let second = submit ~base_path ~keeper_name:"fifo-owner" ~input:(`Int 2) in
       let other =
         submit ~base_path:other_base_path ~keeper_name:"fifo-owner" ~input:(`Int 3)
       in
       let first = { (pending_entry_exn first) with requested_at = 500.0 } in
       let second = { (pending_entry_exn second) with requested_at = 1.0 } in
       let expected_global =
         if String.compare base_path other_base_path < 0
         then [ first.id; second.id; other ]
         else [ other; first.id; second.id ]
       in
       let actual_global =
         [ base_path; other_base_path ]
         |> List.sort String.compare
         |> List.concat_map (fun base_path ->
              AQ.list_pending_entries_for_workspace ~base_path
              |> require_ok "read workspace-local FIFO")
         |> List.map (fun (entry : Rule_types.pending_approval) -> entry.id)
       in
       Alcotest.(check (list string))
         "workspace projections compose deterministic FIFO"
         expected_global
         actual_global;
       with_hitl_concurrency 2 @@ fun () ->
       let ready =
         Gate.For_testing.ready_auto_judges_for_owner
           ~base_path
           ~keeper_name:"fifo-owner"
           [ second; first ]
       in
       Alcotest.(check (list string))
         "same-owner worker slots preserve durable sequence"
         [ first.id; second.id ]
         (List.map
            (fun (entry : Rule_types.pending_approval) -> entry.id)
            ready))
;;

(* Owner selection used to read only the FIFO head, so a head that never
   becomes startable on its own froze every later approval for that Keeper.
   Two durable shapes reach that state and neither clears without an operator:
   a judgment that concluded in [Require_human], which [resolve_judgment]
   persists no transition for, and a pre-worker failure awaiting an explicit
   retry. Observed live on 2026-07-28 holding 18 approvals across two Keepers,
   the oldest for 2416s. *)
let head_of_line_owner = "head-of-line-owner"

let require_human_summary () : Rule_types.hitl_context_summary =
  { summary_version = Rule_types.current_hitl_context_summary_version
  ; generated_at = 1.0
  ; model_run_id = "model-run-head-of-line"
  ; context_summary = "head approval was handed to a human"
  ; key_questions = []
  ; judgment = Rule_types.Require_human
  ; rationale = "operator decision required"
  }
;;

let completed_exact_binding (entry : Rule_types.pending_approval) =
  Rule_types.exact_attempt_binding_with_status
    (Rule_types.make_exact_attempt_binding
       ~approval_id:entry.id
       ~input_hash:entry.input_hash
       ~sequence:entry.sequence
       ~slot_id:"slot-head-of-line"
       ~call_id:"call-head-of-line"
       ~plan_fingerprint:"plan-head-of-line"
       ~request_body_sha256:"sha256-head-of-line"
       ())
    Rule_types.Exact_completed
;;

let check_owner_selection label ~base_path ~expected entries =
  match
    Gate.For_testing.ready_auto_judges_for_owner
      ~base_path
      ~keeper_name:head_of_line_owner
      entries
  with
  | selected ->
    Alcotest.(check (list string))
      label
      expected
      (List.map
         (fun (entry : Rule_types.pending_approval) -> entry.id)
         selected)
;;

let test_terminal_head_does_not_stall_owner_queue () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let head =
         pending_entry_exn
           (submit ~base_path ~keeper_name:head_of_line_owner ~input:(`Int 1))
       in
       let follower =
         pending_entry_exn
           (submit ~base_path ~keeper_name:head_of_line_owner ~input:(`Int 2))
       in
       Alcotest.(check bool)
         "head carries the earlier durable sequence"
         true
         (head.sequence < follower.sequence);
       with_hitl_concurrency 4 @@ fun () ->
       check_owner_selection
         "startable work fills owner slots in durable order"
         ~base_path
         ~expected:[ head.id; follower.id ]
         [ follower; head ];
       let judged_head =
         { head with
           Rule_types.summary_status = Rule_types.Summary_available (require_human_summary ())
         ; Rule_types.summary_attempt_disposition = Rule_types.Summary_attempt_settled
         ; Rule_types.exact_attempt = Rule_types.Exact_bound (completed_exact_binding head)
         }
       in
       check_owner_selection
         "a Require_human head releases the owner slot to the next approval"
         ~base_path
         ~expected:[ follower.id ]
         [ judged_head; follower ];
       let blocked_head =
         { head with
           Rule_types.summary_status = Rule_types.Summary_pending
         ; Rule_types.summary_attempt_disposition =
             Rule_types.Summary_attempt_pre_worker_unavailable
               { reason_code = Rule_types.Summary_pre_worker_auto_judge_unavailable
               ; operator_detail =
                   "HITL summary: exact outer-turn request context is unavailable"
               }
         }
       in
       check_owner_selection
         "a pre-worker-blocked head releases the owner slot to the next approval"
         ~base_path
         ~expected:[ follower.id ]
         [ blocked_head; follower ])
;;

let test_workspace_drain_isolates_owner_failures () =
  let calls = ref [] in
  let drain_owner ~base_path ~keeper_name =
    calls := (base_path, keeper_name) :: !calls;
    match keeper_name with
    | "owner-a" -> Error "owner-a queue unavailable"
    | "owner-b" ->
      Ok
        ({ started_ids = [ "approval-b" ]
         ; failures = []
         ; blocker = None
         }
          : Gate.For_testing.owner_drain_outcome)
    | "owner-c" ->
      Ok
        ({ started_ids = []
         ; failures = [ "approval-c", "owner-c worker unavailable" ]
         ; blocker =
             Some
               (Gate.Drain_start_failed
                  ("approval-c", "owner-c worker unavailable"))
         }
          : Gate.For_testing.owner_drain_outcome)
    | "owner-d" ->
      (* Starts nothing and fails nothing: only the typed blocker explains
         why this owner's queue did not move (#25979). *)
      Ok
        ({ started_ids = []
         ; failures = []
         ; blocker = Some (Gate.Drain_owner_at_capacity [ "approval-d-active" ])
         }
          : Gate.For_testing.owner_drain_outcome)
    | unexpected -> Alcotest.failf "unexpected owner %s" unexpected
  in
  let owners =
    [ "/workspace", "owner-a"
    ; "/workspace", "owner-b"
    ; "/workspace", "owner-c"
    ; "/workspace", "owner-d"
    ]
  in
  let report =
    Gate.For_testing.drain_auto_judge_owners_with ~drain_owner owners
  in
  Alcotest.(check (list (pair string string)))
    "every owner is attempted after an earlier failure"
    owners
    (List.rev !calls);
  Alcotest.(check (list string))
    "healthy owner still starts"
    [ "approval-b" ]
    report.started_ids;
  (match report.failures with
   | [ workspace_failure; worker_failure ] ->
     Alcotest.(check string)
       "workspace failure owner"
       "owner-a"
       workspace_failure.keeper_name;
     Alcotest.(check (option string))
       "workspace failure has no approval identity"
       None
       workspace_failure.approval_id;
     Alcotest.(check string)
       "worker failure owner"
       "owner-c"
       worker_failure.keeper_name;
     Alcotest.(check (option string))
       "worker failure keeps approval identity"
       (Some "approval-c")
       worker_failure.approval_id
   | failures ->
     Alcotest.failf "expected two owner-local failures, got %d" (List.length failures));
  match report.blockers with
  | [ { Gate.keeper_name = "owner-c"
      ; blocker = Gate.Drain_start_failed ("approval-c", _)
      }
    ; { Gate.keeper_name = "owner-d"
      ; blocker = Gate.Drain_owner_at_capacity [ "approval-d-active" ]
      }
    ] -> ()
  | blockers ->
    Alcotest.failf
      "expected owner-c start failure and owner-d capacity blockers, got %d"
      (List.length blockers)
;;

let test_each_owner_claims_bounded_parallel_workers () =
  (* Admission bookkeeping across fibers. Barrier-controlled production sweeps,
     overlapping HTTP workers and completion-driven successor drain are covered
     in test_hitl_summary_worker. *)
  let base_path = temp_dir () in
  let suffix = string_of_int (int_of_float (Unix.gettimeofday () *. 1_000_000.0)) in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let owner_a = "owner-a-" ^ suffix in
       let owner_b = "owner-b-" ^ suffix in
       let entry_a1 =
         pending_entry_exn (submit ~base_path ~keeper_name:owner_a ~input:(`Int 1))
       in
       let entry_a2 =
         pending_entry_exn (submit ~base_path ~keeper_name:owner_a ~input:(`Int 2))
       in
       let entry_b1 =
         pending_entry_exn (submit ~base_path ~keeper_name:owner_b ~input:(`Int 1))
       in
       let entry_a3 =
         pending_entry_exn (submit ~base_path ~keeper_name:owner_a ~input:(`Int 3))
       in
       let winners_a = Atomic.make 0 in
       let winners_b = Atomic.make 0 in
       let claim entry winners =
         if Gate.For_testing.claim_auto_judge entry
         then ignore (Atomic.fetch_and_add winners 1)
       in
       with_hitl_concurrency 2 @@ fun () ->
       Eio_main.run (fun _env ->
         Eio.Switch.run (fun sw ->
           Eio.Fiber.fork ~sw (fun () -> claim entry_a1 winners_a);
           Eio.Fiber.fork ~sw (fun () -> claim entry_a2 winners_a);
           Eio.Fiber.fork ~sw (fun () -> claim entry_a3 winners_a);
           Eio.Fiber.fork ~sw (fun () -> claim entry_b1 winners_b)));
       Alcotest.(check int) "owner A fills two slots" 2 (Atomic.get winners_a);
       Alcotest.(check int) "owner B claims independently" 1 (Atomic.get winners_b);
       let active_a =
         Gate.For_testing.active_auto_judges_for_owner
           ~base_path
           ~keeper_name:owner_a
       in
       Alcotest.(check int) "owner A active count is bounded" 2 (List.length active_a);
       let entries_a = [ entry_a1; entry_a2; entry_a3 ] in
       let active_entry =
         List.find
           (fun (entry : Rule_types.pending_approval) -> List.mem entry.id active_a)
           entries_a
       in
       let waiting_entry =
         List.find
           (fun (entry : Rule_types.pending_approval) ->
              not (List.mem entry.id active_a))
           entries_a
       in
       Gate.For_testing.release_auto_judge active_entry;
       Alcotest.(check bool) "waiting same-owner work claims the released slot" true
         (Gate.For_testing.claim_auto_judge waiting_entry);
       List.iter Gate.For_testing.release_auto_judge entries_a;
       Gate.For_testing.release_auto_judge entry_b1)
;;

let test_approval_waiting_invalidation_follows_committed_state () =
  let module Sse = Masc.Sse in
  let base_path = temp_dir () in
  let keeper_name = "waiting-approval" in
  let events = ref [] in
  let subscriber = "approval-waiting-observer" in
  let collect sink (event : Sse.external_event) =
    let open Yojson.Safe.Util in
    let payload = event.ext_payload in
    let kind = member "queue_kind" payload in
    if member "type" payload = `String "keeper_waiting_inventory_changed"
       && member "keeper_name" payload = `String keeper_name
       && (kind = `String "approval_count" || kind = `String "approval_detail")
    then (
      let pending =
        match AQ.list_pending_entries_for_workspace ~base_path with
        | Ok entries -> List.length entries
        | Error error ->
          Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
      in
      sink := (to_string kind, pending) :: !sink) in
  AQ.For_testing.reset_runtime_state ();
  Fun.protect
    ~finally:(fun () ->
      Sse.unsubscribe_external subscriber;
      Sse.unsubscribe_external "approval-waiting-cancel";
      AQ.For_testing.reset_runtime_state ();
      Keeper_approval.Audit.For_testing.reset_store ();
      cleanup_dir base_path)
    (fun () ->
      ignore (install_exn ~base_path);
      Sse.subscribe_external ~may_read:(fun _ -> true) ~id:subscriber
        ~callback:(collect events) ();
      let input = `Assoc [ "target", `String "observe" ] in
      let approval_id = submit ~base_path ~keeper_name ~input in
      let duplicate = submit ~base_path ~keeper_name ~input in
      Alcotest.(check string) "identical submission is deduplicated" approval_id duplicate;
      (match AQ.mark_summary_pending ~id:approval_id with
       | Ok true -> ()
       | Ok false -> Alcotest.fail "summary did not change"
       | Error _ -> Alcotest.fail "summary transition failed");
      reject_and_cleanup ~base_path approval_id;
      Alcotest.(check (list (pair string int)))
        "each notice goes out after the pending list it announces is stored"
        [ "approval_count", 1; "approval_detail", 1; "approval_count", 0 ]
        (List.rev !events);
      Sse.subscribe_external ~may_read:(fun _ -> true) ~id:"approval-waiting-cancel"
        ~callback:(fun (event : Sse.external_event) ->
          if Yojson.Safe.Util.member "type" event.ext_payload
             = `String "keeper_waiting_inventory_changed" then (
            Sse.unsubscribe_external "approval-waiting-cancel";
            raise (Eio.Cancel.Cancelled Exit))) ();
      let next_id = submit ~base_path ~keeper_name
        ~input:(`Assoc [ "target", `String "callback-cancellation" ]) in
      Alcotest.(check bool) "callback cancellation does not hide committed approval" true
        (Option.is_some (AQ.For_testing.get_pending_entry_unchecked ~id:next_id)))
;;

let suites =
  [ ( "waiting inventory"
    , [ Alcotest.test_case "approval changes follow committed state" `Quick
            test_approval_waiting_invalidation_follows_committed_state
      ] )
  ; ( "call summary"
    , [ Alcotest.test_case
            "stated once on submission and copied onto every later row"
            `Quick
            test_call_summary_is_stated_once_and_copied
        ; Alcotest.test_case "rows of a review name the held tool" `Quick
            test_rows_of_a_review_name_the_held_tool
      ] )
  ; ( "submissions and order"
    , [ Alcotest.test_case
            "durable lock serializes Eio fibers"
            `Quick
            test_pending_store_lock_serializes_eio_fibers
      ; Alcotest.test_case "resolve waits for Domain two-map publication" `Quick
            test_resolve_waits_for_domain_two_map_publication
      ; Alcotest.test_case
            "install serializes snapshot read with mutation"
            `Quick
            test_install_serializes_snapshot_read_with_same_base_mutation
      ; Alcotest.test_case
            "submit is nonblocking and exact"
            `Quick
            test_submit_is_nonblocking_and_exactly_deduplicated
        ; Alcotest.test_case "a request finds only its own approval" `Quick
            test_a_request_finds_only_its_own_approval
      ; Alcotest.test_case
            "the pending event masks the input"
            `Quick
            test_the_pending_event_masks_the_input
      ; Alcotest.test_case "a request stored before the command mask is masked" `Quick
            test_a_request_stored_before_the_command_mask_is_masked
      ; Alcotest.test_case
            "durable sequence survives restart"
            `Quick
            test_monotonic_sequence_survives_restart
      ; Alcotest.test_case
            "same owner drains by durable sequence"
            `Quick
            test_same_owner_drain_uses_sequence_not_wall_clock
      ; Alcotest.test_case
            "multiple resolution projections keep FIFO order"
            `Quick
            test_multiple_resolution_projections_keep_fifo_order
      ; Alcotest.test_case
            "world observation reconciles resolved approval out of pending"
            `Quick
            test_world_observation_reconciles_resolved_approval_out_of_pending
      ; Alcotest.test_case
            "terminal head does not stall the owner queue"
            `Quick
            test_terminal_head_does_not_stall_owner_queue
      ; Alcotest.test_case
            "workspace drain isolates owner failures"
            `Quick
            test_workspace_drain_isolates_owner_failures
      ; Alcotest.test_case
            "each owner activates bounded parallel workers"
            `Quick
            test_each_owner_claims_bounded_parallel_workers
      ; Alcotest.test_case
            "dedup keeps distinct origins"
            `Quick
            test_dedup_never_merges_distinct_origins
      ; Alcotest.test_case "logical origin survives approval and reopen" `Quick
            test_logical_origin_survives_approval_and_reopen
      ; Alcotest.test_case "mixed HITL and Board origins preserve exact grant" `Quick
            test_mixed_hitl_board_origin_keeps_exact_grant_separate
      ; Alcotest.test_case "pending projection and audit preserve actual origin" `Quick
            test_pending_origin_projection_and_audit_keep_actual_witness
      ; Alcotest.test_case
            "retry folds onto unconsumed grant until consumed"
            `Quick
            test_retry_folds_onto_unconsumed_grant_until_consumed
      ] )
  ]

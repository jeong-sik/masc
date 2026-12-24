(* The Gate replay/resolution wording lives in managed prompt templates
   under the config/prompts/keeper.gate_replay prefix; without a loaded
   registry the
   execution path falls back to bare data and the wording assertions below
   see nothing. *)
let () =
  Masc.Prompt_defaults.init ()
;;

(* The production peek, read back as the exact pending selection. *)
let select_ready ~now ~ready state =
  Option.bind (Keeper_event_queue_state.peek_when ~now ~ready state) (fun source ->
    List.find_opt
      (fun (selection : Keeper_event_queue_state.pending_selection) ->
         Keeper_event_queue.stimulus_identity_equal selection.source source)
      (Keeper_event_queue_state.pending_selections state))
;;

(* The production loader with the production peek. *)
let select_queue_entry ~base_path ~keeper_name ~now ~ready =
  Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name
  |> Result.map (select_ready ~now ~ready)
;;

module AQ = Masc.Keeper_approval_queue

let replay_evidence ?(retained_artifacts = []) artifact_ref =
  { Masc.Keeper_approval_queue_result.artifact_ref; retained_artifacts }
;;
module Rules = Masc.Keeper_approval_queue_rules
module Rule_types = Keeper_approval_queue_rules_types

let reserve_retry_exact ~base_path (entry : Rule_types.pending_approval) =
  AQ.reserve_summary_attempt_retry
    ~base_path
    ~id:entry.id
    ~input_hash:entry.input_hash
    ~sequence:entry.sequence
    ~expected_exact_attempt:entry.exact_attempt
    ~expected_disposition:entry.summary_attempt_disposition
    ~requested_by:"operator"
;;

let check_rearm label expected = function
  | Ok actual -> Alcotest.(check bool) label expected actual
  | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
;;

module Gate = Masc.Keeper_gate
module Registry_queue = Masc.Keeper_registry_event_queue
module Event_queue_persistence = Keeper_event_queue_persistence
module Reaction_ledger = Masc.Keeper_reaction_ledger
module Chat_store = Masc.Keeper_chat_store
module World_observation = Masc.Keeper_world_observation

let dashboard_reviewer name ~keeper:_ =
  match Authz_types.User_id.of_string name with
  | Ok user -> Some user
  | Error detail -> Alcotest.fail (Authz_id.error_to_string detail)
;;

(* Test-local shim for the excised [Keeper_approval_queue.resolve] wrapper:
   reproduces its unit projection over [resolve_with_policy] so these
   assertions keep exercising the production resolution path. *)
let aq_resolve ~base_path ~id ~decision =
  match AQ.resolve_with_policy ~base_path ~id ~decision ~source:Rule_types.Human_operator () with
  | Ok _ -> Ok ()
  | Error _ as error -> error
;;

let yojson = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal

let resolved_history_exn = function
  | Ok history -> history
  | Error error -> Alcotest.fail (Keeper_approval.Audit.read_error_to_string error)
;;

let resolved_rows_for_approval ~base_path id =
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
;;

let temp_dir () =
  let dir = Filename.temp_file "test_keeper_approval_queue_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir
;;

let cleanup_dir dir =
  let rec remove path =
    if Sys.is_directory path
    then (
      Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path)
    else Sys.remove path
  in
  try remove dir with
  | Sys_error _ -> ()
;;

let rec ensure_dir path =
  if Sys.file_exists path
  then ()
  else (
    ensure_dir (Filename.dirname path);
    Unix.mkdir path 0o755)
;;

let store_replay_artifact ~base_path payload =
  let store = Tool_blob_store.create ~base_path in
  Tool_blob_store.put_durable
    store
    ~bytes:payload
    ~mime:"text/plain"
;;

let durable_resolution_opt ~base_path ~keeper_name ~approval_id =
  match Registry_queue.snapshot_result ~base_path keeper_name with
  | Error reason ->
    Alcotest.failf "registry queue snapshot failed: %s" reason
  | Ok queue ->
    queue
    |> Keeper_event_queue.to_list
    |> List.find_map (fun (stimulus : Keeper_event_queue.stimulus) ->
      match stimulus.payload with
      | Keeper_event_queue.Hitl_resolved resolution
        when String.equal resolution.approval_id approval_id ->
        Some resolution
      | _ -> None)
;;

let require_some message = function
  | Some value -> value
  | None -> Alcotest.fail message
;;

let require_ok message = function
  | Ok value -> value
  | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
;;

let pending_entry_exn id =
  AQ.For_testing.get_pending_entry_unchecked ~id |> require_some ("pending approval not found: " ^ id)
;;

let chat_holds_approval_phase ~base_dir ~keeper_name ~approval_id ~phase =
  Chat_store.load_all ~base_dir ~keeper_name
  |> List.exists (fun (message : Chat_store.chat_message) ->
    match message.approval_lifecycle with
    | Some lifecycle ->
      String.equal lifecycle.Chat_store.approval_id approval_id
      && lifecycle.Chat_store.phase = phase
    | None -> false)
;;

let drop_resolution ~base_path ~keeper_name resolution =
  let post_id = Keeper_event_queue.hitl_resolution_post_id resolution in
  let acked =
    Result.bind
      (Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name)
      (fun selections ->
         match
           List.find_opt
             (fun (selection : Keeper_event_queue_state.pending_selection) ->
                String.equal selection.source.post_id post_id)
             selections
         with
         | None -> Ok ()
         | Some selection ->
           Keeper_event_queue_persistence.ack_pending_result
             ~base_path ~keeper_name ~selection ())
  in
  match acked with
  | Ok () -> ()
  | Error reason -> Alcotest.fail reason
;;


(* Durable HITL wakes are addressed to a Keeper that must exist, so every
   submitted approval gets its recipient's metadata written first. *)
let ensure_keeper_exists ~base_path ~keeper_name =
  let json =
    `Assoc
      [ "name", `String keeper_name
      ; "trace_id", `String ("trace-" ^ keeper_name)
      ]
  in
  match Masc_test_deps.meta_of_json_fixture json with
  | Error detail -> Alcotest.fail detail
  | Ok meta ->
    (match
       Masc.Keeper_meta_store.replace_snapshot
         (Masc.Workspace.default_config base_path)
         meta
     with
     | Ok () -> ()
     | Error detail -> Alcotest.fail detail)
;;

let submit_submission_with_context
      ?turn_id
      ?request_context
      ?task_id
      ?goal_id
      ?continuation_channel
      ~base_path
      ~keeper_name
      ~input
      ()
  =
  ensure_keeper_exists ~base_path ~keeper_name;
  match
    AQ.submit_pending ~origin:Keeper_approval_origin.unavailable
      ~keeper_name
      ~tool_name:"external-effect"
      ~call_summary:None
      ~input
      ~base_path
      ?turn_id
      ?request_context
      ?task_id
      ?goal_id
      ?continuation_channel
      ()
  with
  | Ok submission -> submission
  | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
;;

let submit_with_context
      ?turn_id
      ?request_context
      ?task_id
      ?goal_id
      ?continuation_channel
      ~base_path
      ~keeper_name
      ~input
      ()
  =
  (submit_submission_with_context
     ?turn_id
     ?request_context
     ?task_id
     ?goal_id
     ?continuation_channel
     ~base_path
     ~keeper_name
     ~input
     ())
    .approval_id
;;

let submit ~base_path ~keeper_name ~input =
  submit_with_context ~base_path ~keeper_name ~input ()
;;

let reject_and_cleanup ~base_path id =
  match aq_resolve ~base_path ~id ~decision:(Rule_types.Decision.Reject "test cleanup") with
  | Ok () -> ()
  | Error error -> Alcotest.fail (AQ.resolve_error_to_string error)
;;

let install_exn ~base_path =
  match AQ.install_persistence ~base_path with
  | Ok report -> report
  | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.install_error_to_string error)
;;

let check_failed_audit_receipt ~event_type ~stage receipt =
  Alcotest.(check bool)
    "audit event is exact"
    true
    (receipt.Keeper_approval.Audit.event_type = event_type);
  match receipt.write_result with
  | Ok () -> Alcotest.fail "audit failure was reported as recorded"
  | Error failure ->
    Alcotest.(check bool) "audit failure stage is exact" true (failure.stage = stage);
    Alcotest.(check bool)
      "audit failure detail is visible"
      true
      (String.trim failure.detail <> "")
;;

let check_append_failure event_type receipt =
  check_failed_audit_receipt
    ~event_type
    ~stage:Keeper_approval.Audit.Append
    receipt
;;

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
         {keeper_name; operation="external-effect"; call_summary=None; input; base_path
         ; causal_context=Some (Causal.snapshot (Causal.fork causal)); task_id=None
         ; continuation_channel=Some channel; sandbox_profile=None} in
       let decide origin input = Gate.decide_external_service ~cycle_grant:grant
           ~keeper_always_allow:false (request origin input) in
       let deferred_id = function
         | Gate.Deferred {approval_id;_} -> approval_id
         | Gate.Allow _ -> Alcotest.fail "new effect unexpectedly allowed"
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
            | Gate.Readonly_sandbox | Gate.Local_output | Gate.Observed_in_box _);_}
        | Gate.Deferred _ -> Alcotest.fail "exact A lost original grant"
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

let check_update label expected = function
  | Ok actual -> Alcotest.(check bool) label expected actual
  | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.summary_transition_error_to_string error)
;;

type exact_identity =
  { approval_id_arg : string
  ; input_hash_arg : string
  ; sequence_arg : int
  ; slot_id_arg : string
  ; call_id_arg : string
  ; plan_fingerprint_arg : string
  ; request_body_sha256_arg : string
  }

let exact_identity
      ?(slot_id = "slot-exact")
      ?(call_id = "call-exact")
      ?(plan_fingerprint = "plan-exact")
      ?(request_body_sha256 = String.make 64 'a')
      id
  =
  let entry = pending_entry_exn id in
  { approval_id_arg = entry.id
  ; input_hash_arg = entry.input_hash
  ; sequence_arg = entry.sequence
  ; slot_id_arg = slot_id
  ; call_id_arg = call_id
  ; plan_fingerprint_arg = plan_fingerprint
  ; request_body_sha256_arg = request_body_sha256
  }
;;

let run_exact_transition transition identity =
  transition
    ~id:identity.approval_id_arg
    ~input_hash:identity.input_hash_arg
    ~sequence:identity.sequence_arg
    ~slot_id:identity.slot_id_arg
    ~call_id:identity.call_id_arg
    ~plan_fingerprint:identity.plan_fingerprint_arg
    ~request_body_sha256:identity.request_body_sha256_arg
;;

let complete_exact identity summary =
  AQ.complete_summary_exact_attempt
    ~id:identity.approval_id_arg
    ~input_hash:identity.input_hash_arg
    ~sequence:identity.sequence_arg
    ~slot_id:identity.slot_id_arg
    ~call_id:identity.call_id_arg
    ~plan_fingerprint:identity.plan_fingerprint_arg
    ~request_body_sha256:identity.request_body_sha256_arg
    ~summary
;;

let quarantine_exact identity cause =
  AQ.quarantine_summary_exact_attempt
    ~id:identity.approval_id_arg
    ~input_hash:identity.input_hash_arg
    ~sequence:identity.sequence_arg
    ~slot_id:identity.slot_id_arg
    ~call_id:identity.call_id_arg
    ~plan_fingerprint:identity.plan_fingerprint_arg
    ~request_body_sha256:identity.request_body_sha256_arg
    ~cause
;;

let check_exact_update label expected = function
  | Ok { Masc.Keeper_approval_queue_result.changed; write_outcome = Masc.Keeper_approval_queue_result.Fsync_completed } ->
    Alcotest.(check bool) label expected changed
  | Ok { write_outcome = Masc.Keeper_approval_queue_result.Visible_sync_unconfirmed detail; _ } ->
    Alcotest.failf "%s returned visible durability uncertainty: %s" label detail
  | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
;;

let run_exact_transition_with_writer transition ~writer identity =
  transition
    ~save_file_atomic_strict_staged:writer
    ~id:identity.approval_id_arg
    ~input_hash:identity.input_hash_arg
    ~sequence:identity.sequence_arg
    ~slot_id:identity.slot_id_arg
    ~call_id:identity.call_id_arg
    ~plan_fingerprint:identity.plan_fingerprint_arg
    ~request_body_sha256:identity.request_body_sha256_arg
;;

let visible_after_rename_writer_with exception_ path body =
  match Fs_compat.save_file_atomic path body with
  | Error reason -> Alcotest.failf "visible writer could not replace %s: %s" path reason
  | Ok () ->
    Error
      { Fs_compat.path
      ; stage = Fs_compat.After_rename
      ; exception_
      ; backtrace = Printexc.get_raw_backtrace ()
      }
;;

let visible_after_rename_writer =
  visible_after_rename_writer_with (Failure "injected parent sync failure")
;;

let visible_after_rename_cancellation_writer =
  visible_after_rename_writer_with
    (Eio.Cancel.Cancelled (Failure "injected cancellation after rename"))
;;

let before_rename_writer path _body =
  Error
    { Fs_compat.path
    ; stage = Fs_compat.Before_rename
    ; exception_ = Failure "injected pre-rename failure"
    ; backtrace = Printexc.get_raw_backtrace ()
    }
;;

let before_rename_cancellation_writer ~payload ~backtrace path _body =
  Error
    { Fs_compat.path
    ; stage = Fs_compat.Before_rename
    ; exception_ = Eio.Cancel.Cancelled payload
    ; backtrace
    }
;;

let check_visible_update label expected = function
  | Ok
      { Masc.Keeper_approval_queue_result.changed
      ; write_outcome = Masc.Keeper_approval_queue_result.Visible_sync_unconfirmed detail
      } ->
    Alcotest.(check bool) (label ^ " changed") expected changed;
    Alcotest.(check bool) (label ^ " detail") true (String.trim detail <> "")
  | Ok { write_outcome = Masc.Keeper_approval_queue_result.Fsync_completed; _ } ->
    Alcotest.failf "%s unexpectedly reported durable" label
  | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
;;

let exact_summary ?(context_summary = "Exact attempt summary") model_run_id :
    Rule_types.hitl_context_summary
  =
  { summary_version = 2
  ; generated_at = Unix.gettimeofday ()
  ; model_run_id
  ; context_summary
  ; key_questions = []
  ; judgment = Rule_types.Approve
  ; rationale = "The exact durable attempt supports this judgment."
  }
;;

(* The durable view: the snapshot file plus the rows appended after it.
   Mutations append rows and rewrite the snapshot only by ratio, so the file
   alone is not what a restart loads. *)
let read_pending_snapshot ~base_path =
  match AQ.For_testing.durable_snapshot_json ~base_path with
  | Ok json -> json
  | Error reason -> Alcotest.failf "durable snapshot unreadable: %s" reason
;;

(* The snapshot file itself, for the cases about a file the store must not
   touch. *)
let read_pending_snapshot_file ~base_path =
  Yojson.Safe.from_file (AQ.For_testing.pending_store_path ~base_path)
;;

let read_pending_snapshot_bytes ~base_path =
  In_channel.with_open_bin
    (AQ.For_testing.pending_store_path ~base_path)
    In_channel.input_all
;;

(* A written fixture is the whole durable state: rows a previous install
   appended describe the snapshot they extended, not this one. *)
let write_pending_snapshot ~base_path json =
  let path = AQ.For_testing.pending_store_path ~base_path in
  ensure_dir (Filename.dirname path);
  let log_path = AQ.For_testing.pending_log_path ~base_path in
  if Sys.file_exists log_path then Sys.remove log_path;
  Out_channel.with_open_text path (fun channel ->
    output_string channel (Yojson.Safe.pretty_to_string json))
;;

let delivery_json ~entry ~resolution_sequence ~remember_rule =
  `Assoc
    [ "entry", entry
    ; "resolution_sequence", `Int resolution_sequence
    ; "decision", `Assoc [ "kind", `String "approve" ]
    ; "source", `String "human_operator"
    ; "remember_rule", `Bool remember_rule
    ; "rule_expires_at", `Null
    ; "created_by", `Null
    ; "grant_consumed", `Bool false
    ; "resolved_at", `Float 1.0
    ; "ledger", `String "recorded"
    ]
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
       (match AQ.approved_resolution_state ~base_path ~id with
        | Ok Masc.Keeper_approval_queue_result.Resolution_unconsumed -> ()
        | Ok Masc.Keeper_approval_queue_result.Resolution_consumed -> Alcotest.fail "resolve consumed the existing grant"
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

let hitl_concurrency_key = "keeper.hitl.max_concurrent_per_keeper"

let with_hitl_concurrency n f =
  let restore () = ignore (Runtime_params.clear_by_key hitl_concurrency_key) in
  (match Runtime_params.set_by_key hitl_concurrency_key (`Int n) with
   | Ok () -> ()
   | Error detail -> Alcotest.failf "could not set HITL concurrency: %s" detail);
  Fun.protect ~finally:restore f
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

(* The Gate projection is cached under a key built from
   [store_revision_for_workspace], so any write that changes what the queue
   publishes has to move that number. It did not: only the availability
   transitions moved it, and the dashboard kept serving a resolved approval as
   still pending for the cache's whole life. Operators answered the same row
   again on the next poll -- one live approval carries three [resolved] audit
   rows from a single actor. Both halves are asserted, because an enqueue that
   never reaches a reader and a resolution that never leaves one are the same
   defect from opposite ends. *)
let test_queue_writes_advance_the_projection_revision () =
  let base_path = temp_dir () in
  let keeper_name = "queue-revision-cache" in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let installed = AQ.store_revision_for_workspace ~base_path in
       let approval_id =
         submit_with_context
           ~base_path
           ~keeper_name
           ~input:(`Assoc [ "target", `String "revision" ])
           ()
       in
       let after_enqueue = AQ.store_revision_for_workspace ~base_path in
       Alcotest.(check bool)
         "an enqueued ask advances the projection revision"
         true
         (after_enqueue > installed);
       (match aq_resolve ~base_path ~id:approval_id
                ~decision:Rule_types.Decision.Approve with
        | Ok () -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       Alcotest.(check bool)
         "a resolved ask advances the projection revision"
         true
         (AQ.store_revision_for_workspace ~base_path > after_enqueue))
;;

(* What the box refused is written on the row and read back
   after a restart, so the judge that runs later sees what the gate saw. *)
let test_an_observation_survives_the_row_round_trip () =
  let base_path = temp_dir () in
  let keeper_name = "queue-observation" in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       ensure_keeper_exists ~base_path ~keeper_name;
       let refusal : Rule_types.observed_refusal =
         { observed_refusal_kind = Rule_types.Setup_failed
         ; observed_status = Rule_types.Observed_exit 127
         ; observed_stderr = "masc-exec-shim: Unix.Unix_error(Unix.ENOENT, \"chdir\", \"/w\")"
         ; observed_stderr_omitted_bytes = 0
         }
       in
       let id =
         match
           AQ.submit_pending ~origin:Keeper_approval_origin.unavailable
             ~keeper_name
             ~tool_name:"external-effect"
             ~call_summary:None
             ~input:(`Assoc [ "argv", `List [ `String "touch"; `String "w" ] ])
             ~base_path
             ~observation:refusal
             ()
         with
         | Ok { approval_id; _ } -> approval_id
         | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
       in
       Alcotest.(check bool)
         "the row carries the refusal"
         true
         ((pending_entry_exn id).observation = Some refusal);
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       Alcotest.(check bool)
         "and still does after a restart reads it back"
         true
         ((pending_entry_exn id).observation = Some refusal);
       let bare =
         match submit ~base_path ~keeper_name ~input:(`Assoc [ "argv", `List [ `String "ls" ] ]) with
         | id -> id
       in
       Alcotest.(check bool)
         "a row with no box run carries none"
         true
         (Option.is_none (pending_entry_exn bare).observation))
;;

let test_delivery_wire_shape_drops_request_context () =
  let base_path = temp_dir () in
  let keeper_name = "queue-delivery-context" in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       (* Stands in for the production capture, which is the whole outer turn
          (history_messages + system prompts). Padded so a regression that
          re-inlines it into the delivery shows up in the byte assertion below,
          not only in the shape assertions. *)
       let bulky_history =
         List.init 64 (fun i ->
           `String (Printf.sprintf "outer turn message %d %s" i (String.make 256 'x')))
       in
       let request_context =
         `Assoc
           [ ( "initial"
             , `Assoc
                 [ "history_messages", `List bulky_history
                 ; "base_system_prompt", `String (String.make 512 'b')
                 ] )
           ; "completed_tool_calls", `List []
           ]
       in
       let context_bytes = String.length (Yojson.Safe.to_string request_context) in
       let id =
         submit_with_context
           ~turn_id:7
           ~request_context
           ~base_path
           ~keeper_name
           ~input:(`Assoc [ "target", `String "document" ])
           ()
       in
       (match aq_resolve ~base_path ~id ~decision:Rule_types.Decision.Approve with
        | Ok () -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       let open Yojson.Safe.Util in
       let delivery_entry =
         read_pending_snapshot ~base_path
         |> member "deliveries"
         |> to_list
         |> List.map (fun delivery -> delivery |> member "entry")
         |> List.find_opt (fun entry ->
           String.equal (entry |> member "id" |> to_string) id)
       in
       (match delivery_entry with
        | None -> Alcotest.fail "approved request did not persist a delivery"
        | Some delivery_entry ->
          Alcotest.check yojson
            "delivery drops the summary-only request context"
            `Null
            (delivery_entry |> member "request_context");
          Alcotest.check yojson
            "delivery drops the context version marker"
            `Null
            (delivery_entry |> member "request_context_version"));
       let snapshot_bytes =
         String.length (Yojson.Safe.to_string (read_pending_snapshot ~base_path))
       in
       Alcotest.(check bool)
         (Printf.sprintf
            "resolved snapshot (%d bytes) stays under the dropped context (%d bytes)"
            snapshot_bytes
            context_bytes)
         true
         (snapshot_bytes < context_bytes);
       (* The trimmed delivery shape must still load: the reader keys the
          version field off request_context presence, so absent is legal. *)
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path))
;;

let test_resolution_is_durable_and_origin_scoped () =
  let base_path = temp_dir () in
  let keeper_name = "queue-origin" in
  let unrelated_keeper = "queue-unrelated" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let input = `Assoc [ "target", `String "document"; "body", `String "hello" ] in
       let id = submit ~base_path ~keeper_name ~input in
       let result =
         AQ.resolve_with_policy
           ~base_path
           ~id
           ~decision:Rule_types.Decision.Approve
           ~source:Rule_types.Human_operator
           ~remember_rule:true
           ~created_by:"operator"
           ()
       in
       let resolution_result =
         match result with
         | Ok result -> result
         | Error error -> Alcotest.fail (AQ.resolve_error_to_string error)
       in
       Alcotest.(check bool) "exact rule persisted" true
         (Option.is_some resolution_result.remembered_rule);
       Alcotest.(check bool) "pending removed" false
         (Option.is_some (AQ.For_testing.get_pending_entry_unchecked ~id));
       (* Two rows: the request is recorded when the call is parked, the
          resolution when it is answered. *)
       (match Chat_store.load_all ~base_dir:base_path ~keeper_name with
        | [ { role = Chat_store.Role.System
            ; approval_lifecycle = Some requested
            ; _
            }
          ; { role = Chat_store.Role.System
            ; approval_lifecycle = Some lifecycle
            ; _
            } ] ->
          Alcotest.(check bool) "the parked call was recorded first" true
            (requested.phase = Keeper_approval_lifecycle.Approval_requested);
          Alcotest.(check string) "approved status carries approval id" id
            lifecycle.approval_id;
          Alcotest.(check bool) "approval is not yet effect-applied" true
            (lifecycle.phase = Keeper_approval_lifecycle.Approval_resolved_approved)
        | rows ->
          Alcotest.failf
            "expected a request row and an approval status row, got %d"
            (List.length rows));
       let resolution =
         match durable_resolution_opt ~base_path ~keeper_name ~approval_id:id with
         | None -> Alcotest.fail "origin Keeper did not receive durable resolution"
         | Some resolution -> resolution
       in
       (match resolution.decision with
        | Keeper_event_queue.Hitl_approved -> ()
        | Keeper_event_queue.Hitl_rejected _ ->
          Alcotest.fail "expected approved resolution");
       (match AQ.approved_resolution_request ~base_path ~id with
        | Ok (Some request) ->
          Alcotest.(check string) "journal keeper" keeper_name request.keeper_name;
          Alcotest.(check string) "journal operation" "external-effect" request.tool_name;
          Alcotest.(check bool) "journal complete input" true
            (Yojson.Safe.equal input request.input)
        | Ok None -> Alcotest.fail "approved journal was consumed before Gate use"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       Alcotest.(check bool) "unrelated Keeper receives no resolution" true
         (Option.is_none
            (durable_resolution_opt
               ~base_path
               ~keeper_name:unrelated_keeper
               ~approval_id:id));
       Alcotest.(check bool) "exact remembered request matches" true
         (match
            Rules.find_matching_rule
              ~base_path
              ~keeper_name
              ~tool_name:"external-effect"
              ~input
              ()
          with
          | Ok (Rule_types.Rule_match_active _) -> true
          | Ok (Rule_types.Rule_match_expired _ | Rule_types.Rule_match_absent) -> false
          | Error error -> Alcotest.fail (Rule_types.rule_store_error_to_string error));
       (match
          AQ.consume_approved_resolution
            ~base_path
            ~id
            ~keeper_name
            ~tool_name:"external-effect"
            ~input:(`Assoc [ "target", `String "other" ])
        with
        | Ok Masc.Keeper_approval_queue_result.Consumption_not_matching -> ()
        | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _ | Masc.Keeper_approval_queue_result.Consumption_already_committed) ->
          Alcotest.fail "changed input consumed the exact grant"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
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
          Alcotest.fail "exact request did not consume its grant"
       | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       let replay_output = {|{"result":"durable replay"}|} in
       let replay_output_ref =
         store_replay_artifact ~base_path replay_output
       in
       let private_output = "private MCP original, including user-only content" in
       let private_ref = store_replay_artifact ~base_path private_output in
       let retained_artifacts = [ private_ref ] in
       (match
          AQ.record_consumed_resolution_replay
            ~base_path
            ~id
            ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied
                (replay_evidence ~retained_artifacts replay_output_ref))
        with
        | Ok Masc.Keeper_approval_queue_result.Replay_recorded -> ()
        | Ok Masc.Keeper_approval_queue_result.Replay_already_recorded ->
          Alcotest.fail "first replay outcome write was already present"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       (match
          AQ.record_consumed_resolution_replay
            ~base_path
            ~id
            ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied
                (replay_evidence ~retained_artifacts replay_output_ref))
        with
        | Ok Masc.Keeper_approval_queue_result.Replay_already_recorded -> ()
        | Ok Masc.Keeper_approval_queue_result.Replay_recorded ->
          Alcotest.fail "identical replay outcome was rewritten as new"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       (match AQ.record_consumed_resolution_replay ~base_path ~id
            ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied
                (replay_evidence replay_output_ref)) with
        | Error (Masc.Keeper_approval_queue_result.Grant_replay_outcome_conflict _) -> ()
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error)
        | Ok _ -> Alcotest.fail "same model projection cannot erase private retained roots");
       let different_ref =
         store_replay_artifact ~base_path "different outcome"
       in
       (match
          AQ.record_consumed_resolution_replay
            ~base_path
            ~id
            ~outcome:(Masc.Keeper_approval_queue_result.Replay_failed (replay_evidence different_ref))
        with
        | Error (Masc.Keeper_approval_queue_result.Grant_replay_outcome_conflict actual_id) ->
          Alcotest.(check string) "conflict identifies approval" id actual_id
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error)
        | Ok _ -> Alcotest.fail "conflicting replay outcome replaced durable truth");
       let open Yojson.Safe.Util in
       let delivery_wire =
         read_pending_snapshot ~base_path
         |> member "deliveries"
         |> to_list
         |> List.find (fun delivery ->
           String.equal
             (delivery |> member "entry" |> member "id" |> to_string)
             id)
       in
       (match delivery_wire with
        | `Assoc fields ->
          Alcotest.(check bool)
            "authorization delivery has no derived replay field"
            true
            (Option.is_none (List.assoc_opt "replay_outcome" fields))
        | _ -> Alcotest.fail "delivery wire is not an object");
       let replay_results_path =
         AQ.For_testing.replay_results_store_path ~base_path
       in
       Alcotest.(check bool)
         "replay outcome is isolated in its derived projection"
         true
         (Sys.file_exists replay_results_path);
       let replay_results = Yojson.Safe.from_file replay_results_path in
       Alcotest.(check int)
         "replay sidecar v1"
         1
         (replay_results |> member "version" |> to_int);
       let replay_outcome_wire =
         replay_results
         |> member "outcomes"
         |> to_list
         |> List.hd
         |> member "outcome"
       in
       Alcotest.(check bool)
         "current sidecar uses a typed output reference"
         true
         (replay_outcome_wire |> member "output_ref" <> `Null);
       Alcotest.(check bool)
         "current sidecar carries no raw legacy output field"
         true
         (replay_outcome_wire |> member "output" = `Null);
       Alcotest.(check yojson) "private roots are separate and have no preview"
         (`List [ Tool_output.normalized_artifact_ref_to_json
                    (Tool_output.with_preview private_ref "") ])
         (replay_outcome_wire |> member "retained_artifacts");
       let fresh_replay_message =
         let input =
           Masc.Keeper_gate_replay.resolution_input
             ~resolution
             ~replay_delivery:
               (Some
                  ( id
                  , { Masc.Keeper_gate_replay.outcome = Masc.Keeper_gate_replay.Applied
                        { operation = "external-effect"
                        ; output_ref = replay_output_ref
                        ; journal = Masc.Keeper_gate_replay.Replay_journal_recorded
                        }
                    ; terminal_effect_receipt = None } ))
         in
         let input =
           match input with
           | Ok input -> input
           | Error error ->
             Alcotest.fail (Masc.Keeper_gate_replay.resolution_input_error_to_string error)
         in
         Masc.Keeper_gate_replay.compose_model_message
           ~base_path
           ~user_message:"continue"
           ~inputs:[ input ]
       in
       let fresh_replay_text =
         fresh_replay_message.Masc.Keeper_gate_replay.text
       in
       Alcotest.(check bool)
         "fresh replay replaces pre-replay one-shot authorization"
         false
         (String_util.contains_substring
            fresh_replay_text
            "The one-shot authorization belongs");
       Alcotest.(check bool)
         "fresh replay reference is model-visible"
         true
         (String_util.contains_substring
            fresh_replay_text
            "Host Gate replay completed");
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       (match AQ.approved_resolution_delivery ~base_path ~id with
        | Ok
            { state = Masc.Keeper_approval_queue_result.Resolution_consumed
            ; replay_outcome = Some (Masc.Keeper_approval_queue_result.Replay_applied
                { artifact_ref = output_ref; retained_artifacts })
            ; _
            } ->
          Alcotest.(check string)
            "replay output identity survives restart"
            replay_output_ref.sha256
            output_ref.sha256;
          Alcotest.(check (list string)) "private roots survive restart"
            [ private_ref.sha256 ]
            (List.map (fun (reference : Tool_output.artifact_ref) -> reference.sha256)
               retained_artifacts);
          Alcotest.(check (list string)) "private previews stay empty after restart"
            [ "" ]
            (List.map (fun (reference : Tool_output.artifact_ref) -> reference.preview)
               retained_artifacts)
        | Ok _ -> Alcotest.fail "restart lost the consumed replay outcome"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       (match AQ.record_consumed_resolution_replay ~base_path ~id
            ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied
                (replay_evidence ~retained_artifacts replay_output_ref)) with
        | Ok Masc.Keeper_approval_queue_result.Replay_already_recorded -> ()
        | Ok Masc.Keeper_approval_queue_result.Replay_recorded ->
          Alcotest.fail "restart rewrote identical private replay roots"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       let retry_message =
         Masc.Keeper_gate_replay.user_message_with_hitl_resolution
           ~base_path
           ~user_message:"continue"
           (Some resolution)
       in
       let retry_text = retry_message.Masc.Keeper_gate_replay.text in
       Alcotest.(check bool)
         "retry reads durable replay evidence without stale authorization"
         false
         (String_util.contains_substring
            retry_text
            "The one-shot authorization belongs");
       Alcotest.(check bool)
         "retry forbids replaying consumed operation"
         true
         (String_util.contains_substring
            retry_text
            "Do not request the approved operation again");
       let projected_blocks =
         match retry_message.replay_evidence with
         | [] | _ :: _ :: _ -> Alcotest.fail "retry requires one replay evidence projection"
         | [ evidence ] ->
           (match
              Masc.Keeper_gate_replay.project_model_input
                ~base_path
                evidence
                [ Agent_core.Types.user_msg retry_text ]
            with
            | Ok [ _canonical; projected ] ->
              projected.content
            | Ok _ ->
              Alcotest.fail "replay projection did not append exact evidence"
            | Error detail -> Alcotest.fail (Agent_core.Error.to_string detail))
       in
       let projected_text = Agent_core.Types.text_of_content projected_blocks in
       let replay_references =
         List.filter_map
           (function
             | Agent_core.Types.Text text ->
               (match Tool_output.decode_from_agent_core text with
                | Tool_output.Decoded reference -> Some reference
                | Tool_output.Not_marker -> None
                | Tool_output.Invalid_marker { detail } -> Alcotest.fail detail)
             | Agent_core.Types.Thinking _ | Agent_core.Types.ReasoningDetails _
             | Agent_core.Types.RedactedThinking _ | Agent_core.Types.ToolUse _
             | Agent_core.Types.ToolResult _ | Agent_core.Types.ToolReference _ | Agent_core.Types.Image _
             | Agent_core.Types.Document _ | Agent_core.Types.Audio _ -> None)
           projected_blocks
       in
       let replay_reference =
         match replay_references with
         | [ reference ] -> reference
         | [] | _ :: _ :: _ ->
           Alcotest.fail "provider replay must carry exactly one artifact reference"
       in
       List.iter (fun private_value ->
         Alcotest.(check bool) "private roots and bytes never reach model replay"
           false (String_util.contains_substring projected_text private_value))
         [ private_ref.sha256; private_output ];
       Alcotest.(check yojson)
         "provider-only projection preserves the exact replay artifact identity"
         (Tool_output.normalized_artifact_ref_to_json
            (Tool_output.with_preview replay_output_ref ""))
         (Tool_output.normalized_artifact_ref_to_json replay_reference);
       Alcotest.(check string)
         "provider-only replay reference carries no payload preview"
         ""
         replay_reference.preview;
       (match
          Tool_blob_store.fetch (Tool_blob_store.create ~base_path)
            ~sha256:replay_reference.sha256
        with
        | Ok (Some bytes) ->
          Alcotest.(check string)
            "provider replay reference resolves to the exact retained result"
            replay_output bytes
        | Ok None -> Alcotest.fail "provider replay reference lost its retained body"
        | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error));
       drop_resolution ~base_path ~keeper_name resolution)
;;

let test_expired_rule_reapproval_reaches_gate_and_http_readback () =
  let base_path = temp_dir () in
  let keeper_name = "queue-rule-renewal" in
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
       let config = Masc.Workspace.default_config base_path in
       (match Masc.Keeper_gate_mode.set config ~actor:"operator" Masc.Keeper_gate_mode.Manual with
        | Ok _ -> ()
        | Error reason -> Alcotest.fail reason);
       let input = `Assoc [ "target", `String "renewed-document" ] in
       let request : Gate.request =
         { keeper_name; operation = "external-effect"; call_summary = None; input; base_path
         ; sandbox_profile = None; causal_context = None; task_id = None
         ; continuation_channel = None }
       in
       let deferred () =
         match Gate.decide ~keeper_always_allow:false request with
         | Gate.Deferred { approval_id; reason = Gate.Human_requested; _ } -> approval_id
         | Gate.Deferred _ -> Alcotest.fail "Manual request used a different reason"
         | Gate.Allow _ -> Alcotest.fail "expired or absent rule authorized the request"
         | Gate.Unavailable reason -> Alcotest.fail (Gate.unavailable_reason_to_string reason)
       in
       let approve ~created_by ~id expires_at =
         match Server_dashboard_http.dashboard_gate_resolve_http_json
           ~base_path ~reviewer:(dashboard_reviewer created_by)
           ~args:(`Assoc [ "id", `String id; "decision", `String "approve"
                        ; "remember_rule", `Bool true; "rule_expires_at", `Float expires_at ]) ()
         with
         | Ok json -> json
         | Error error ->
           Alcotest.fail (Server_dashboard_http.approval_resolve_http_error_to_string error)
       in
       let first_id = deferred () in
       let expired_at = Unix.gettimeofday () -. 60.0 in
       let first = approve ~created_by:"original-author" ~id:first_id expired_at in
       let open Yojson.Safe.Util in
       let rule_id = first |> member "rule_id" |> to_string in
       Alcotest.(check (float 0.0)) "creation echoes its requested expiry" expired_at
         (first |> member "rule_expires_at" |> to_float);
       (match AQ.consume_approved_resolution ~base_path ~id:first_id ~keeper_name
                ~tool_name:"external-effect" ~input with
        | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _) -> ()
        | Ok (Masc.Keeper_approval_queue_result.Consumption_already_committed
             | Masc.Keeper_approval_queue_result.Consumption_not_matching) ->
          Alcotest.fail "first approval did not consume its exact grant"
        | Error error ->
          Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       let renewed_id = deferred () in
       Alcotest.(check bool) "expired rule produces a new approval" true
         (not (String.equal first_id renewed_id));
       (match Server_dashboard_http.dashboard_gate_resolve_http_json
          ~base_path ~reviewer:(dashboard_reviewer "renewing-operator")
          ~args:(`Assoc [ "id", `String renewed_id; "decision", `String "approve"
                       ; "remember_rule", `Bool true
                       ; "rule_expires_at", `String "tomorrow" ]) () with
        | Error (Server_dashboard_http.Bad_request _) -> ()
        | Error _ | Ok _ -> Alcotest.fail "malformed expiry must not become permanent");
       let renewed_until = Unix.gettimeofday () +. 600.0 in
       let response = approve ~created_by:"renewing-operator" ~id:renewed_id renewed_until in
       Alcotest.(check string) "HTTP keeps the rule identity" rule_id
         (response |> member "rule_id" |> to_string);
       Alcotest.(check (float 0.0)) "HTTP echoes committed expiry" renewed_until
         (response |> member "rule_expires_at" |> to_float);
       Alcotest.(check (list string)) "renewal has its own audit receipt"
         [ "rule_renewed"; "resolved" ]
         (response |> member "audit_receipts" |> to_list
          |> List.map (fun receipt -> receipt |> member "event" |> to_string));
       (match Rules.list_rules ~base_path () with
        | Ok [ rule ] ->
          Alcotest.(check (option (float 0.0))) "persisted renewed expiry"
            (Some renewed_until) rule.expires_at;
          Alcotest.(check (option string)) "creation author remains stable"
            (Some "original-author") rule.created_by
        | Ok _ -> Alcotest.fail "renewal duplicated or lost the exact rule"
        | Error error -> Alcotest.fail (Rule_types.rule_store_error_to_string error));
       let audit =
         match Keeper_approval.Audit.read_recent ~base_path ~n:30 () with
         | Ok rows -> rows
         | Error error -> Alcotest.fail (Keeper_approval.Audit.read_error_to_string error)
       in
       let renewal = List.find (fun row -> row |> member "event" = `String "rule_renewed") audit in
       Alcotest.(check string) "renewal names the current actor" "renewing-operator"
         (renewal |> member "actor" |> to_string);
       Alcotest.(check string) "renewal names the current approval" renewed_id
         (renewal |> member "source_approval_id" |> to_string);
       Alcotest.(check (float 0.0)) "renewal records the replaced expiry" expired_at
         (renewal |> member "previous_expires_at" |> to_float);
       Alcotest.(check (float 0.0)) "renewal records the committed expiry" renewed_until
         (renewal |> member "expires_at" |> to_float);
       match Gate.decide ~keeper_always_allow:false request with
       | Gate.Allow { source = Gate.Exact_always_rule applied_id; _ } ->
         Alcotest.(check string) "Gate honors the renewed exact rule" rule_id applied_id
       | Gate.Allow _ -> Alcotest.fail "Gate used a broader authorization"
       | Gate.Deferred _ -> Alcotest.fail "renewed exact rule still deferred"
       | Gate.Unavailable reason -> Alcotest.fail (Gate.unavailable_reason_to_string reason))
;;

let test_retained_rule_deliveries_are_idempotent_after_restart_and_delete () =
  let base_path = temp_dir () in
  let keeper_name = "queue-rule-replay" in
  AQ.For_testing.reset_runtime_state ();
  Keeper_approval.Audit.For_testing.reset_store ();
  Fun.protect ~finally:(fun () ->
    AQ.For_testing.reset_runtime_state ();
    Keeper_approval.Audit.For_testing.reset_store ();
    cleanup_dir base_path) (fun () ->
    ignore (install_exn ~base_path);
    let input = `Assoc [ "target", `String "retained-rule-deliveries" ] in
    let submit_task task_id = submit_with_context ~base_path ~keeper_name ~input ~task_id () in
    let a = submit_task "older-A" in
    let b = submit_task "newer-B" in
    let c = submit_task "retry-C" in
    let d = submit_task "retry-D" in
    let e = submit_task "delayed-first-E" in
    let f = submit_task "later-committed-F" in
    let until = Unix.gettimeofday () +. 600.0 in
    let resolve_result id expires_at =
      Server_dashboard_http.dashboard_gate_resolve_http_json
        ~base_path ~reviewer:(dashboard_reviewer "same-operator")
        ~args:(`Assoc [ "id", `String id; "decision", `String "approve"
                     ; "remember_rule", `Bool true; "rule_expires_at", `Float expires_at ]) ()
    in
    let resolve id expires_at = match resolve_result id expires_at with
      | Ok json -> json
      | Error error -> Alcotest.fail (Server_dashboard_http.approval_resolve_http_error_to_string error)
    in
    let readback expected json =
      Alcotest.(check (float 0.0)) "HTTP returns the current committed expiry" expected
        Yojson.Safe.Util.(json |> member "rule_expires_at" |> to_float)
    in
    readback (until +. 100.0) (resolve b (until +. 100.0));
    (* A is older in submission order but this is its first real resolution. *)
    readback until (resolve a until);
    readback (until +. 200.0) (resolve c (until +. 200.0));
    let latest = resolve d (until +. 300.0) in
    readback (until +. 300.0) latest;
    readback (until +. 300.0) (resolve c (until +. 200.0));
    let rules_path = Rules.rules_path ~base_path () in
    let saved_rules_path = rules_path ^ ".held-by-test" in
    Sys.rename rules_path saved_rules_path;
    Unix.mkdir rules_path 0o700;
    (* E's decision commits, but its first rule effect cannot reach the store. *)
    (match resolve_result e (until +. 400.0) with
     | Error (Server_dashboard_http.Unavailable (AQ.Persistence_failed _)) -> ()
     | Error error -> Alcotest.fail (Server_dashboard_http.approval_resolve_http_error_to_string error)
     | Ok _ -> Alcotest.fail "unavailable rule store unexpectedly accepted E");
    Unix.rmdir rules_path;
    Sys.rename saved_rules_path rules_path;
    readback (until +. 500.0) (resolve f (until +. 500.0));
    readback (until +. 500.0) (resolve e (until +. 400.0));
    let rule_id = Yojson.Safe.Util.(latest |> member "rule_id" |> to_string) in
    AQ.For_testing.reset_runtime_state ();
    ignore (install_exn ~base_path);
    (match Rules.list_rules ~base_path () with
     | Ok [ rule ] -> Alcotest.(check (option (float 0.0)))
         "boot delivery replay preserves latest expiry" (Some (until +. 500.0)) rule.expires_at
     | Ok _ -> Alcotest.fail "boot replay duplicated or lost the rule"
     | Error error -> Alcotest.fail (Rule_types.rule_store_error_to_string error));
    (* Exercise retained deliveries in reverse order after reopening their owner. *)
    readback (until +. 500.0) (resolve d (until +. 300.0));
    readback (until +. 500.0) (resolve c (until +. 200.0));
    (match Server_dashboard_http.dashboard_gate_rule_delete_http_json
      ~base_path ~deleted_by:"operator-deleting-rule"
      ~args:(`Assoc [ "id", `String rule_id ]) with
     | Ok _ -> ()
     | Error error -> Alcotest.fail error);
    let replay = resolve c (until +. 200.0) in
    Alcotest.(check yojson) "replayed deleted rule is not reported active" `Null
      Yojson.Safe.Util.(replay |> member "rule_id");
    Alcotest.(check yojson) "replayed deleted rule has no expiry claim" `Null
      Yojson.Safe.Util.(replay |> member "rule_expires_at");
    AQ.For_testing.reset_runtime_state ();
    ignore (install_exn ~base_path);
    match Rules.list_rules ~base_path () with
    | Ok [] -> ()
    | Ok _ -> Alcotest.fail "boot replay resurrected deleted permission"
    | Error error -> Alcotest.fail (Rule_types.rule_store_error_to_string error))
;;

let test_remembered_rule_carries_requested_expiry () =
  let base_path = temp_dir () in
  let keeper_name = "queue-expiry-origin" in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let input = `Assoc [ "target", `String "document" ] in
       let id = submit ~base_path ~keeper_name ~input in
       let expires_at = Unix.gettimeofday () +. 600.0 in
       let result =
         AQ.resolve_with_policy
           ~base_path
           ~id
           ~decision:Rule_types.Decision.Approve
           ~source:Rule_types.Human_operator
           ~remember_rule:true
           ~rule_expires_at:expires_at
           ~created_by:"operator"
           ()
       in
       (match result with
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error)
        | Ok { remembered_rule = None } ->
          Alcotest.fail "approved remember_rule resolution must persist a rule"
        | Ok { remembered_rule = Some rule } ->
          Alcotest.(check (option (float 0.0)))
            "rule carries requested expiry"
            (Some expires_at)
            rule.expires_at);
       (* A same-request replay stays idempotent only when the expiry matches. *)
       (match
          AQ.resolve_with_policy
            ~base_path
            ~id
            ~decision:Rule_types.Decision.Approve
            ~source:Rule_types.Human_operator
            ~remember_rule:true
            ~rule_expires_at:expires_at
            ~created_by:"operator"
            ()
        with
        | Ok _ -> ()
        | Error error ->
          Alcotest.fail
            ("identical expiry re-resolution must be idempotent: "
             ^ AQ.resolve_error_to_string error));
       match Rules.list_rules ~base_path () with
       | Error error -> Alcotest.fail (Rule_types.rule_store_error_to_string error)
       | Ok [ rule ] ->
         Alcotest.(check (option (float 0.0)))
           "persisted rule carries requested expiry"
           (Some expires_at)
           rule.expires_at
       | Ok rules ->
         Alcotest.failf "one remembered rule expected, got %d" (List.length rules))
;;

let test_cycle_grant_uses_exact_effect_and_is_consumed_once () =
  let base_path = temp_dir () in
  let keeper_name = "queue-one-shot-origin" in
  let input =
    `Assoc
      [ "target", `String "same-shape"
      ; "payload", `Assoc [ "value", `Int 1 ]
      ]
  in
  let continuation_channel =
    Keeper_continuation_channel.dashboard ~thread_id:"origin-thread"
    |> Result.get_ok
  in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let approval_id =
         submit_with_context
           ~turn_id:17
           ~task_id:"task-origin"
           ~continuation_channel
           ~base_path
           ~keeper_name
           ~input
           ()
       in
       (match aq_resolve ~base_path ~id:approval_id ~decision:Rule_types.Decision.Approve with
        | Ok () -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       let resolution =
         match
           durable_resolution_opt ~base_path ~keeper_name ~approval_id
         with
         | Some resolution -> resolution
         | None -> Alcotest.fail "approved resolution was not delivered"
       in
       AQ.For_testing.reset_runtime_state ();
       let report = install_exn ~base_path in
       Alcotest.(check int) "unconsumed grant restored" 1 report.replayed_deliveries;
       (match AQ.approved_resolution_state ~base_path ~id:approval_id with
        | Ok Masc.Keeper_approval_queue_result.Resolution_unconsumed -> ()
        | Ok Masc.Keeper_approval_queue_result.Resolution_consumed -> Alcotest.fail "restart lost the unconsumed grant"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       let grant =
         match Gate.cycle_grant_of_resolution resolution with
         | Some grant -> grant
         | None -> Alcotest.fail "approved resolution did not create a cycle grant"
       in
       (* The two lease-settlement assertions that used to sit here and below
          checked that a wake producing no cycle outcome requeued the lease
          instead of acknowledging it, so the grant's stimulus was not dropped.
          #25969 replaced claim/settle with peek/ack: nothing computes a
          settlement any more, and "no turn ran" is expressed by not calling
          [ack_pending] at all. That PR deleted the same class of assertion
          from test_keeper_event_queue_state_v2.ml but left these two, which is
          why this executable stopped compiling. The property now belongs to
          the peek/ack intake path rather than to this file; see #25980. *)
       let request ~input ~task_id ~goal_ids : Gate.request =
         { keeper_name
         ; operation = "external-effect"
         ; call_summary = None
         ; input
         ; base_path
         ; sandbox_profile = None
         ; causal_context =
             Some { Gate.turn_id = Some 99; origin = Keeper_approval_origin.unavailable; snapshot = `Assoc [] }
         ; task_id
         ; continuation_channel = None
         }
       in
       let source_of = function
         | Gate.Allow { source; _ } -> source
         | Gate.Deferred _ -> Alcotest.fail "keeper Always Allow unexpectedly deferred"
         | Gate.Unavailable reason ->
           Alcotest.fail (Gate.unavailable_reason_to_string reason)
       in
       (match
          Gate.decide
            ~cycle_grant:grant
            ~keeper_always_allow:true
            (request
               ~input:(`Assoc [ "target", `String "different" ])
               ~task_id:(Some "task-other")
               ~goal_ids:[ "goal-other" ])
          |> source_of
        with
        | Gate.Keeper_always_allow -> ()
        | Gate.One_shot_resolution _
        | Gate.Exact_always_rule _
        | Gate.Workspace_always_allow
        | Gate.Readonly_sandbox
        | Gate.Local_output
        | Gate.Observed_in_box _ ->
          Alcotest.fail "different exact input consumed the grant");
       (match
          Gate.decide
            ~cycle_grant:grant
            ~keeper_always_allow:true
            (request
               ~input
               ~task_id:(Some "task-other")
               ~goal_ids:[ "goal-other" ])
          |> source_of
        with
        | Gate.One_shot_resolution actual_id ->
          Alcotest.(check string) "exact approval id" approval_id actual_id
        | Gate.Exact_always_rule _
        | Gate.Keeper_always_allow
        | Gate.Workspace_always_allow
        | Gate.Readonly_sandbox
        | Gate.Local_output
        | Gate.Observed_in_box _ ->
          Alcotest.fail "exact effect did not consume its one-shot grant");
       (match
          Gate.decide
            ~cycle_grant:grant
            ~keeper_always_allow:true
            (request ~input ~task_id:None ~goal_ids:[])
          |> source_of
        with
        | Gate.Keeper_always_allow -> ()
        | Gate.One_shot_resolution _
        | Gate.Exact_always_rule _
        | Gate.Workspace_always_allow
        | Gate.Readonly_sandbox
        | Gate.Local_output
        | Gate.Observed_in_box _ ->
          Alcotest.fail "one-shot grant was consumed more than once");
       AQ.For_testing.reset_runtime_state ();
       let _ = install_exn ~base_path in
       (match AQ.approved_resolution_state ~base_path ~id:approval_id with
        | Ok Masc.Keeper_approval_queue_result.Resolution_consumed -> ()
        | Ok Masc.Keeper_approval_queue_result.Resolution_unconsumed ->
          Alcotest.fail "consumed grant reappeared after restart"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       drop_resolution ~base_path ~keeper_name resolution)
;;

(* ── A spent delivery leaves the store at the next install

   [acknowledge_wake] is how a turn's intake takes a wake: it records the
   turn start (the delivery evidence boot replay reads) and acknowledges the
   queue entry. [drop_resolution] removes the entry with no delivery
   evidence, which is what a wake that never reached a turn looks like. *)
let durable_delivery_ids ~base_path =
  match AQ.For_testing.durable_snapshot_json ~base_path with
  | Error detail -> Alcotest.fail detail
  | Ok json ->
    let open Yojson.Safe.Util in
    json
    |> member "deliveries"
    |> to_list
    |> List.map (fun delivery -> delivery |> member "entry" |> member "id" |> to_string)
;;

let resolve_with_wake ~base_path ~keeper_name ~input ~decision =
  let approval_id = submit ~base_path ~keeper_name ~input in
  (match aq_resolve ~base_path ~id:approval_id ~decision with
   | Ok () -> ()
   | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
  let resolution =
    durable_resolution_opt ~base_path ~keeper_name ~approval_id
    |> require_some "resolution wake was not queued"
  in
  approval_id, resolution
;;

let approve_with_wake ~base_path ~keeper_name ~input =
  resolve_with_wake ~base_path ~keeper_name ~input ~decision:Rule_types.Decision.Approve
;;

let acknowledge_wake ~base_path ~keeper_name =
  let selection =
    match
      select_queue_entry
        ~base_path
        ~keeper_name
        ~now:(Unix.gettimeofday ())
        ~ready:(fun _ -> true)
    with
    | Ok (Some selection) -> selection
    | Ok None -> Alcotest.fail "no wake to acknowledge"
    | Error detail -> Alcotest.fail detail
  in
  Reaction_ledger.record_event_queue_turn_started ~base_path ~keeper_name selection.source;
  match Event_queue_persistence.ack_pending_result ~base_path ~keeper_name ~selection () with
  | Ok () -> ()
  | Error detail -> Alcotest.fail detail
;;

let consume_grant_exn ~base_path ~keeper_name ~input approval_id =
  match
    AQ.consume_approved_resolution
      ~base_path
      ~id:approval_id
      ~keeper_name
      ~tool_name:"external-effect"
      ~input
  with
  | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _) -> ()
  | Ok (Masc.Keeper_approval_queue_result.Consumption_already_committed | Masc.Keeper_approval_queue_result.Consumption_not_matching) ->
    Alcotest.fail "grant consumption did not commit"
  | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error)
;;

let reinstall_exn ~base_path =
  AQ.For_testing.reset_runtime_state ();
  install_exn ~base_path
;;

let check_delivery_retired ~base_path approval_id =
  Alcotest.(check bool)
    "durable store no longer holds the delivery"
    false
    (List.mem approval_id (durable_delivery_ids ~base_path));
  match AQ.approved_resolution_state ~base_path ~id:approval_id with
  | Error (Masc.Keeper_approval_queue_result.Grant_resolution_missing actual) ->
    Alcotest.(check string) "missing names the approval" approval_id actual
  | Ok _ -> Alcotest.fail "retired delivery is still readable"
  | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error)
;;

(* After retirement the queue holds nothing for the approval, so pressing the
   same decision again is [Not_found], not the silent success a retained
   delivery gave. Every caller of [resolve_with_policy] folds [Not_found] and
   [Already_resolved] into the same answer (HTTP 410 Gone on the dashboard,
   [Judgment_skipped] for the auto judge). The press writes no ledger row: the
   decision stays on the audit ledger exactly once. *)
let check_resolve_after_retirement ~base_path ~decision approval_id =
  let rows_before = resolved_rows_for_approval ~base_path approval_id in
  Alcotest.(check int) "the retired decision stays on the ledger" 1 rows_before;
  (match aq_resolve ~base_path ~id:approval_id ~decision with
   | Error (AQ.Not_found actual) ->
     Alcotest.(check string) "not found names the approval" approval_id actual
   | Ok () -> Alcotest.fail "a retired approval was resolved again"
   | Error error ->
     Alcotest.fail ("expected Not_found, got " ^ AQ.resolve_error_to_string error));
  Alcotest.(check int)
    "the second press adds no ledger row"
    rows_before
    (resolved_rows_for_approval ~base_path approval_id)
;;

let check_delivery_kept ~base_path approval_id =
  Alcotest.(check bool)
    "durable store still holds the delivery"
    true
    (List.mem approval_id (durable_delivery_ids ~base_path))
;;

let with_spent_fixture keeper_name f =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       f ~base_path ~keeper_name)
;;

let test_consumed_delivery_with_acknowledged_wake_leaves_the_store () =
  with_spent_fixture "queue-spent-delivery-retired" (fun ~base_path ~keeper_name ->
    let input = `Assoc [ "target", `String "spent" ] in
    let approval_id, _ = approve_with_wake ~base_path ~keeper_name ~input in
    consume_grant_exn ~base_path ~keeper_name ~input approval_id;
    let output_ref = store_replay_artifact ~base_path "spent replay result" in
    (match
       AQ.record_consumed_resolution_replay
         ~base_path
         ~id:approval_id
         ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied (replay_evidence output_ref))
     with
     | Ok Masc.Keeper_approval_queue_result.Replay_recorded -> ()
     | Ok Masc.Keeper_approval_queue_result.Replay_already_recorded -> Alcotest.fail "outcome was already recorded"
     | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
    acknowledge_wake ~base_path ~keeper_name;
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "spent delivery retired" 1 report.retired_deliveries;
    Alcotest.(check bool)
      "retirement wrote the store"
      true
      (Option.is_none report.delivery_retirement_error);
    check_delivery_retired ~base_path approval_id;
    check_resolve_after_retirement
      ~base_path
      ~decision:Rule_types.Decision.Approve
      approval_id;
    (* The sidecar lost the outcome with its delivery, so the next load finds
       no outcome without a delivery. *)
    let second = reinstall_exn ~base_path in
    Alcotest.(check bool)
      "replay sidecar stays consistent"
      true
      (Option.is_none second.replay_projection_error);
    Alcotest.(check int) "nothing left to retire" 0 second.retired_deliveries)
;;

let test_replay_retirement_repairs_public_artifact_owner () =
  with_spent_fixture "queue-replay-public-owner" (fun ~base_path ~keeper_name ->
    let input = `Assoc [ "target", `String "official replay" ] in
    let approval_id, _ = approve_with_wake ~base_path ~keeper_name ~input in
    consume_grant_exn ~base_path ~keeper_name ~input approval_id;
    let store = Tool_blob_store.create ~base_path in
    let media_bytes = "%PDF-public replay bytes" in
    let media_ref = Tool_blob_store.put_durable store ~bytes:media_bytes ~mime:"application/pdf" in
    let private_ref = Tool_blob_store.put_durable store
        ~bytes:"private original MCP envelope" ~mime:"application/json" in
    let public_ref = Tool_blob_store.put_durable store
        ~mime:Tool_output.artifact_manifest_mime
        ~bytes:(Tool_output.artifact_manifest_to_json ~content:"public document result"
          ~structured_content:(Tool_output.normalized_artifact_ref_to_json media_ref)
          |> Yojson.Safe.to_string) in
    let outcome = Masc.Keeper_approval_queue_result.Replay_applied
        (replay_evidence ~retained_artifacts:[private_ref; public_ref; media_ref] public_ref) in
    (match AQ.record_consumed_resolution_replay ~base_path ~id:approval_id ~outcome with
     | Ok Masc.Keeper_approval_queue_result.Replay_recorded -> ()
     | Ok Masc.Keeper_approval_queue_result.Replay_already_recorded -> Alcotest.fail "new replay was already recorded"
     | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
    acknowledge_wake ~base_path ~keeper_name;
    let sidecar = AQ.For_testing.replay_results_store_path ~base_path in
    let sidecar_before = Fs_compat.load_file sidecar in
    let chat_path = Chat_store.chat_path ~base_dir:base_path ~keeper_name in
    let original_chat = Fs_compat.load_file chat_path in
    (* The effect and wake are already settled. An unavailable transcript
       must leave the replay result's existing owner in place. *)
    Chat_store.purge_transcript chat_path ~remove:Unix.unlink;
    Unix.mkdir chat_path 0o700;
    let failed = reinstall_exn ~base_path in
    Alcotest.(check int) "chat failure retains the sidecar owner" 0 failed.retired_deliveries;
    Alcotest.(check int) "repair never replays the consumed service" 0 failed.replayed_deliveries;
    (match failed.delivery_retirement_error with
     | Some error -> Alcotest.(check string) "retirement exposes the failed owner path" chat_path error.path
     | None -> Alcotest.fail "chat owner failure was hidden");
    check_delivery_kept ~base_path approval_id;
    Alcotest.(check string) "failed handoff preserves exact replay sidecar"
      sidecar_before (Fs_compat.load_file sidecar);
    Chat_store.purge_transcript chat_path ~remove:Unix.rmdir;
    Fs_compat.save_file chat_path original_chat;
    let repaired = reinstall_exn ~base_path in
    Alcotest.(check int) "durable chat root permits retirement" 1 repaired.retired_deliveries;
    Alcotest.(check int) "successful repair does not replay the service" 0 repaired.replayed_deliveries;
    Alcotest.(check bool) "repair clears the retirement diagnostic" true
      (Option.is_none repaired.delivery_retirement_error);
    check_delivery_retired ~base_path approval_id;
    let chat_refs = Chat_store.load_all ~base_dir:base_path ~keeper_name
      |> List.filter_map (fun message -> Option.bind message.Chat_store.approval_lifecycle
          (fun lifecycle -> lifecycle.artifact_ref)) in
    Alcotest.(check bool) "chat owns the exact public manifest" true
      (List.exists (fun (reference : Tool_output.artifact_ref) -> reference.sha256 = public_ref.sha256) chat_refs);
    Alcotest.(check bool) "chat does not expose the private original root" false
      (List.exists (fun (reference : Tool_output.artifact_ref) -> reference.sha256 = private_ref.sha256) chat_refs);
    (* Official sessions can outlive the audit window. The canonical chat
       ledger remains a root even with an mtime far before that window. *)
    Unix.utimes chat_path 0.0 0.0;
    ignore (Server_runtime_startup_maintenance.prune_shared_jsonl_stores
      ~days:1 ~masc_root:(Common.masc_dir_from_base_path ~base_path));
    Alcotest.(check bool) "audit retention does not remove canonical chat" true
      (Sys.file_exists chat_path);
    for _pass = 1 to 2 do
      match Tool_blob_maintenance.run ~base_path ~scope:Server_tool_blob_scope.scope
          ~mode:Tool_blob_maintenance.Delete_previous_candidates with
      | Ok report -> Alcotest.(check (list string)) "complete fixture GC scope" [] report.unclassified
      | Error error -> Alcotest.fail (Tool_blob_maintenance.error_to_string error)
    done;
    let retained reference expected = match Tool_blob_store.fetch store ~sha256:reference.Tool_output.sha256 with
      | Ok (Some bytes) -> Alcotest.(check string) "public bytes survive sidecar retirement" expected bytes
      | Ok None -> Alcotest.fail "retirement orphaned public replay bytes"
      | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error) in
    retained media_ref media_bytes;
    (match Tool_blob_store.fetch store ~sha256:public_ref.sha256 with
     | Ok (Some _) -> ()
     | Ok None -> Alcotest.fail "chat-owned manifest was collected"
     | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error));
    (match Tool_blob_store.fetch store ~sha256:private_ref.sha256 with
     | Ok None -> ()
     | Ok (Some _) -> Alcotest.fail "public ownership retained a private original"
     | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error)))
;;

let test_replay_retirement_confirms_visible_existing_rows () =
  List.iter (fun correction ->
    with_spent_fixture (if correction then "queue-confirm-correction" else "queue-confirm-replay")
      (fun ~base_path ~keeper_name ->
        let input = `Assoc [ "target", `String "visible unconfirmed replay" ] in
        let approval_id, _ = approve_with_wake ~base_path ~keeper_name ~input in
        consume_grant_exn ~base_path ~keeper_name ~input approval_id;
        let output_ref = store_replay_artifact ~base_path "canonical public result" in
        let outcome = Masc.Keeper_approval_queue_result.Replay_applied (replay_evidence output_ref) in
        (match AQ.record_consumed_resolution_replay ~base_path ~id:approval_id ~outcome with
         | Ok _ -> ()
         | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
        let project outcome = match AQ.ensure_replay_chat_projection ~base_path ~keeper_name
            ~approval_id ~tool_name:(Some "external-effect") ~outcome with
          | Ok () -> () | Error detail -> Alcotest.fail detail in
        if correction then project (Masc.Keeper_approval_queue_result.Replay_failed
          (replay_evidence (store_replay_artifact ~base_path "stale projection")));
        let chat_path = Chat_store.chat_path ~base_dir:base_path ~keeper_name in
        let before = Fs_compat.load_file chat_path in
        project outcome;
        let complete = Fs_compat.load_file chat_path in
        let suffix = String.sub complete (String.length before) (String.length complete - String.length before) in
        Alcotest.(check bool) "fixture produced the canonical replay row" true (suffix <> "");
        Chat_store.purge_transcript chat_path ~remove:Unix.unlink;
        Fs_compat.save_file chat_path before;
        let failed_append : Fs_compat.durable_append_io_for_testing =
          { write = Unix.write
          ; ftruncate = (fun _ _ -> raise (Unix.Unix_error (Unix.EIO, "ftruncate", "fixture rollback")))
          ; fsync = (fun _ -> raise (Unix.Unix_error (Unix.EIO, "fsync", "fixture append"))) } in
        (match Fs_compat.reconcile_private_file_durable_locked_with_append_io_for_testing
            ~append_io:failed_append chat_path
            (fun _ -> Fs_compat.Append_confirmed (suffix, ())) with
         | Fs_compat.Private_file_failed _ | Private_file_failed_with_cleanup_failure _ -> ()
         | Private_file_succeeded _ | Private_file_succeeded_with_cleanup_failure _ ->
           Alcotest.fail "fixture failed to create an unconfirmed append");
        Alcotest.(check string) "failed rollback leaves the complete row visible"
          complete (Fs_compat.load_file chat_path);
        acknowledge_wake ~base_path ~keeper_name;
        let sidecar = AQ.For_testing.replay_results_store_path ~base_path in
        let sidecar_before = Fs_compat.load_file sidecar in
        let install append_io =
          AQ.For_testing.reset_runtime_state ();
          match AQ.For_testing.install_persistence_with_replay_confirmation_io ~append_io ~base_path with
          | Ok report -> report
          | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.install_error_to_string error) in
        let confirmations = ref 0 in
        let confirmation_io : Fs_compat.durable_append_io_for_testing =
          { write = Unix.write; ftruncate = Unix.ftruncate
          ; fsync = (fun _ -> incr confirmations;
              raise (Unix.Unix_error (Unix.EIO, "fsync", "fixture confirmation"))) } in
        let failed = install confirmation_io in
        Alcotest.(check bool) "existing row requires data confirmation" true (!confirmations > 0);
        Alcotest.(check int) "unconfirmed existing row retains sidecar" 0 failed.retired_deliveries;
        Alcotest.(check bool) "confirmation failure is reported" true
          (Option.is_some failed.delivery_retirement_error);
        Alcotest.(check string) "confirmation failure leaves exact sidecar"
          sidecar_before (Fs_compat.load_file sidecar);
        check_delivery_kept ~base_path approval_id;
        confirmations := 0;
        let confirmed : Fs_compat.durable_append_io_for_testing =
          { write = Unix.write; ftruncate = Unix.ftruncate
          ; fsync = (fun fd ->
              incr confirmations;
              let visible_sidecar = In_channel.with_open_bin sidecar In_channel.input_all in
              Alcotest.(check string) "old owner remains until data sync"
                sidecar_before visible_sidecar;
              Unix.fsync fd) } in
        let repaired = install confirmed in
        Alcotest.(check bool) "retry confirms the held data descriptor" true (!confirmations > 0);
        Alcotest.(check int) "confirmed row permits retirement" 1 repaired.retired_deliveries;
        Alcotest.(check int) "confirmation retry does not replay service" 0 repaired.replayed_deliveries;
        Alcotest.(check bool) "confirmation retry clears diagnostic" true
          (Option.is_none repaired.delivery_retirement_error);
        Alcotest.(check string) "confirmation neither rewrites nor duplicates the row"
          complete (Fs_compat.load_file chat_path);
        check_delivery_retired ~base_path approval_id))
    [ false; true ]
;;

let test_consumed_delivery_with_queued_wake_survives_a_restart () =
  with_spent_fixture "queue-spent-delivery-wake-queued" (fun ~base_path ~keeper_name ->
    let input = `Assoc [ "target", `String "wake-queued" ] in
    let approval_id, resolution = approve_with_wake ~base_path ~keeper_name ~input in
    consume_grant_exn ~base_path ~keeper_name ~input approval_id;
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "queued wake keeps the delivery" 0 report.retired_deliveries;
    check_delivery_kept ~base_path approval_id;
    (match AQ.approved_resolution_state ~base_path ~id:approval_id with
     | Ok Masc.Keeper_approval_queue_result.Resolution_consumed -> ()
     | Ok Masc.Keeper_approval_queue_result.Resolution_unconsumed -> Alcotest.fail "consumed grant reappeared"
     | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
    Alcotest.(check bool)
      "wake is still queued"
      true
      (Option.is_some (durable_resolution_opt ~base_path ~keeper_name ~approval_id));
    drop_resolution ~base_path ~keeper_name resolution)
;;

let test_unconsumed_delivery_without_a_wake_survives_and_replays () =
  with_spent_fixture "queue-unconsumed-delivery-kept" (fun ~base_path ~keeper_name ->
    let input = `Assoc [ "target", `String "unconsumed" ] in
    let approval_id, resolution = approve_with_wake ~base_path ~keeper_name ~input in
    drop_resolution ~base_path ~keeper_name resolution;
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "unconsumed delivery is not retired" 0 report.retired_deliveries;
    Alcotest.(check int) "unconsumed delivery replayed" 1 report.replayed_deliveries;
    (match AQ.approved_resolution_state ~base_path ~id:approval_id with
     | Ok Masc.Keeper_approval_queue_result.Resolution_unconsumed -> ()
     | Ok Masc.Keeper_approval_queue_result.Resolution_consumed -> Alcotest.fail "restart consumed the grant"
     | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
    let replayed =
      durable_resolution_opt ~base_path ~keeper_name ~approval_id
      |> require_some "replay did not queue the wake again"
    in
    drop_resolution ~base_path ~keeper_name replayed)
;;

(* A rejection grants nothing, so it is spent once its wake was delivered and
   left the queue. One whose wake never reached a turn is still owed a
   delivery: it is kept and boot replay sends it again. *)
let test_rejection_leaves_the_store_once_its_wake_was_delivered () =
  with_spent_fixture "queue-spent-rejection" (fun ~base_path ~keeper_name ->
    let reject = Rule_types.Decision.Reject "not this one" in
    let delivered_id, _ =
      resolve_with_wake
        ~base_path
        ~keeper_name
        ~input:(`Assoc [ "target", `String "delivered" ])
        ~decision:reject
    in
    acknowledge_wake ~base_path ~keeper_name;
    let undelivered_id, undelivered =
      resolve_with_wake
        ~base_path
        ~keeper_name
        ~input:(`Assoc [ "target", `String "undelivered" ])
        ~decision:reject
    in
    drop_resolution ~base_path ~keeper_name undelivered;
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "delivered rejection retired" 1 report.retired_deliveries;
    Alcotest.(check int) "undelivered rejection replayed" 1 report.replayed_deliveries;
    check_delivery_retired ~base_path delivered_id;
    check_resolve_after_retirement ~base_path ~decision:reject delivered_id;
    check_delivery_kept ~base_path undelivered_id;
    let replayed =
      durable_resolution_opt ~base_path ~keeper_name ~approval_id:undelivered_id
      |> require_some "undelivered rejection was not sent again"
    in
    drop_resolution ~base_path ~keeper_name replayed)
;;

(* A direct operation waiting on the approval observes the delivery when it
   resumes; a missing one fails that operation and stops the Keeper's other
   Gate waits. *)
let defer_direct_gate_on ~base_path ~keeper_name ~approval_id =
  let module Execution = Keeper_semantic_execution in
  let module Operation = Keeper_chat_operation in
  let string_ok = function Ok value -> value | Error detail -> Alcotest.fail detail in
  let store_ok = function
    | Ok value -> value
    | Error error -> Alcotest.fail (Keeper_chat_operation_store.error_to_string error)
  in
  let path =
    Keeper_chat_operation_store.path_for_keeper
      ~keepers_runtime_dir:
        (Masc.Workspace.keepers_runtime_dir (Masc.Workspace.default_config base_path))
      ~keeper_name
  in
  ensure_dir (Filename.dirname path);
  let store = Keeper_chat_operation_store.open_or_create ~path |> store_ok in
  Fun.protect
    ~finally:(fun () -> Keeper_chat_operation_store.close store |> store_ok)
    (fun () ->
       let operation_id = Operation.Operation_id.of_string "gate-wait-op" |> string_ok in
       let input =
         match Operation.canonical_json (`Assoc [ "message", `String "approve first" ]) with
         | Ok input -> input
         | Error _ -> Alcotest.fail "invalid canonical input fixture"
       in
       ignore
         (Keeper_chat_operation_queue.submit
            store
            ~now:10.
            ~operation_id
            ~source:(`Assoc [ "channel", `String "dashboard" ])
            ~input
          |> store_ok);
       let operation =
         match Keeper_chat_operation_queue.claim_next store ~now:11. |> store_ok with
         | Some operation -> operation
         | None -> Alcotest.fail "gate operation was not queued"
       in
       let trace_id = Keeper_id.Trace_id.of_string "gate-wait-trace" |> string_ok in
       let checkpoint =
         match
           Keeper_checkpoint_ref.of_persisted
             ~trace_id
             ~turn_count:3
             ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes "gate-wait-checkpoint")
         with
         | Ok reference -> reference
         | Error _ -> Alcotest.fail "checkpoint fixture rejected"
       in
       let obligation =
         Execution.gate_obligation
           ~approval_id
           ~tool_name:"external-effect"
           ~input_hash:Agent_core_sha256.(digest_string "tool input" |> to_hex)
         |> string_ok
       in
       let waiting =
         Execution.gate_wait
           ~checkpoint
           ~obligations:[ obligation ]
         |> string_ok
       in
       ignore
         (Keeper_chat_gate_wait.defer_direct_gate
            store
            ~now:12.
            ~operation_id
            ~execution_digest:operation.execution_digest
            ~waiting
          |> store_ok))
;;

let test_consumed_delivery_named_by_a_gate_wait_survives () =
  with_spent_fixture "queue-spent-delivery-gate-wait" (fun ~base_path ~keeper_name ->
    let input = `Assoc [ "target", `String "gate-wait" ] in
    let approval_id, _ = approve_with_wake ~base_path ~keeper_name ~input in
    consume_grant_exn ~base_path ~keeper_name ~input approval_id;
    acknowledge_wake ~base_path ~keeper_name;
    defer_direct_gate_on ~base_path ~keeper_name ~approval_id;
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "gate wait keeps the delivery" 0 report.retired_deliveries;
    check_delivery_kept ~base_path approval_id;
    match AQ.observe_waiting_request ~base_path ~id:approval_id with
    | Ok (Some { AQ.waiting_decision = Some Rule_types.Decision.Approve; _ }) -> ()
    | Ok _ -> Alcotest.fail "the waiting operation lost its decision"
    | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error))
;;

module Exact_request = Masc.Keeper_approval_request_fingerprint
module Original_owner = Masc.Lane_addon_tool_request_owner
module Original_progress = Masc.Lane_addon_request_progress
module Original_approval = Masc.Lane_addon_request_approval
module Original_store = Masc.Lane_addon_store
module Queue_result = Masc.Keeper_approval_queue_result

let exact_request_of_entry (entry : Rule_types.pending_approval) =
  match Exact_request.exact_request ~base_path:entry.audit_base_path
      ~keeper_name:entry.keeper_name ~operation:entry.tool_name ~input:entry.input
      ~origin:entry.origin ~task_id:entry.task_id ~goal_id:entry.goal_id
      ~continuation_channel:entry.continuation_channel with
  | Ok request -> request
  | Error detail -> Alcotest.fail detail
;;

let exact_lookup ?approval_id request =
  match AQ.observe_exact_request ?approval_id request with
  | Ok result -> result
  | Error error -> Alcotest.fail (Queue_result.storage_error_to_string error)
;;

let exact_found request =
  match exact_lookup request with
  | Queue_result.Exact_found observation -> observation
  | Queue_result.Exact_absent | Queue_result.Exact_ambiguous _
  | Queue_result.Known_approval_missing _ | Queue_result.Known_approval_mismatch _ ->
    Alcotest.fail "expected one exact queue observation"
;;

let check_exact_state label expected request =
  let observed = exact_found request in
  Alcotest.(check bool) label true (observed.exact_state = expected);
  Alcotest.(check string) "original complete input hash is preserved"
    (Exact_request.input_hash request) observed.exact_request.input_hash
;;

let test_exact_lookup_preserves_all_states_and_known_identity () =
  with_spent_fixture "queue-exact-state" (fun ~base_path ~keeper_name ->
    let input = `Assoc ["target", `String "exact-state"] in
    let approval_id = submit ~base_path ~keeper_name ~input in
    let request = exact_request_of_entry (pending_entry_exn approval_id) in
    check_exact_state "pending observed" Queue_result.Exact_pending request;
    (match aq_resolve ~base_path ~id:approval_id ~decision:Rule_types.Decision.Approve with
     | Ok () -> () | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
    check_exact_state "approval is still unconsumed"
      Queue_result.Exact_approved_unconsumed request;
    consume_grant_exn ~base_path ~keeper_name ~input approval_id;
    check_exact_state "consumed without result remains unknown"
      (Queue_result.Exact_approved_consumed None) request;
    let artifact = store_replay_artifact ~base_path "exact durable replay evidence" in
    let outcome = Queue_result.Replay_indeterminate (replay_evidence artifact) in
    (match AQ.record_consumed_resolution_replay ~base_path ~id:approval_id ~outcome with
     | Ok result -> Alcotest.(check bool) "actual replay result recorded" true
         (result = Queue_result.Replay_recorded)
     | Error error -> Alcotest.fail (Queue_result.grant_error_to_string error));
    check_exact_state "complete consumed outcome preserved"
      (Queue_result.Exact_approved_consumed (Some outcome)) request;
    let rejected_id = submit ~base_path ~keeper_name
        ~input:(`Assoc ["target", `String "rejected"]) in
    let rejected_request = exact_request_of_entry (pending_entry_exn rejected_id) in
    (match aq_resolve ~base_path ~id:rejected_id ~decision:(Rule_types.Decision.Reject "declined") with
     | Ok () -> () | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
    check_exact_state "rejection stays a rejection"
      (Queue_result.Exact_rejected "declined") rejected_request;
    (* A real new submit after consumption creates another exact row. Lookup
       must retain that ambiguity rather than silently picking the pending one. *)
    let next_id = submit ~base_path ~keeper_name ~input in
    let ids = List.sort String.compare [approval_id; next_id] in
    Alcotest.(check bool) "unlinked lookup sees both exact rows" true
      (exact_lookup request = Queue_result.Exact_ambiguous ids);
    Alcotest.(check bool) "known exact ID does not hide duplicate row" true
      (exact_lookup ~approval_id request = Queue_result.Exact_ambiguous ids);
    Alcotest.(check bool) "known foreign request retains matching evidence" true
      (exact_lookup ~approval_id:rejected_id request =
        Queue_result.Known_approval_mismatch
          {approval_id = rejected_id; matching_approval_ids = ids});
    Alcotest.(check bool) "known missing ID does not choose another row" true
      (exact_lookup ~approval_id:"appr_missing_exact_fixture" request =
        Queue_result.Known_approval_missing
          {approval_id = "appr_missing_exact_fixture"; matching_approval_ids = ids});
    let before = durable_delivery_ids ~base_path in
    ignore (exact_lookup request);
    Alcotest.(check (list string)) "lookup does not replace resolved requests"
      before (durable_delivery_ids ~base_path))
;;

let test_exact_lookup_requires_healthy_installed_store () =
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> AQ.For_testing.reset_runtime_state (); cleanup_dir base_path)
    (fun () ->
      AQ.For_testing.reset_runtime_state ();
      let request = match Exact_request.exact_request ~base_path ~keeper_name:"exact-health"
          ~operation:"external-effect" ~input:(`Assoc [])
          ~origin:Keeper_approval_origin.unavailable ~task_id:None ~goal_id:None
          ~continuation_channel:(Keeper_continuation_channel.unrouted "no originating connector") with
        | Ok value -> value | Error detail -> Alcotest.fail detail in
      let unavailable label = match AQ.observe_exact_request request with
        | Error _ -> () | Ok _ -> Alcotest.fail label in
      unavailable "uninstalled store became authoritative absence";
      ignore (install_exn ~base_path);
      Alcotest.(check bool) "installed empty store establishes absence" true
        (exact_lookup request = Queue_result.Exact_absent);
      AQ.For_testing.with_unavailable_workspace ~base_path (fun () ->
        unavailable "unavailable store became absence");
      let path = AQ.For_testing.replay_results_store_path ~base_path in
      ensure_dir (Filename.dirname path);
      Out_channel.with_open_text path (fun channel -> output_string channel "{");
      let report = reinstall_exn ~base_path in
      Alcotest.(check bool) "actual replay sidecar corruption was observed" true
        (Option.is_some report.replay_projection_error);
      unavailable "unreadable replay evidence became absence")
;;

let original_store ~base_path =
  Original_store.create ~root:(Original_store.directory
    ~masc_dir:(Config_dir_resolver.masc_root ~base_path))
;;

let owner_result = function
  | Ok value -> value
  | Error error -> Alcotest.fail (Original_owner.error_to_string error)
;;

let owner_advance ~store ~expected event =
  match Original_owner.advance ~store ~expected ~event with
  | Ok (Original_owner.Stored value | Original_owner.Already_stored value) -> value
  | Ok (Original_owner.Unconfirmed detail) -> Alcotest.fail detail
  | Error error -> Alcotest.fail (Original_owner.update_error_to_string error)
;;

let retain_approval_reader ~base_path ~request_id ~request ~approval_id =
  let store = original_store ~base_path in
  let scope = "queue-approval-reference-fixture" in
  Original_owner.retain ~store ~scope ~request_id
    ~installation_id:(Original_owner.installation_id (Original_owner.Manual "queue-fixture"))
    ~package_id:"queue-fixture" ~tool:"read" ~summary:(`Assoc [])
    ~request:(`Assoc ["fixture", `String request_id]) |> owner_result;
  let retained = Original_owner.load ~store ~scope ~request_id |> owner_result
      |> require_some "retained original is absent" in
  let intent = match Original_approval.intent ~request_id
      ~request_digest:retained.request_digest ~request with
    | Ok value -> value | Error detail -> Alcotest.fail detail in
  let retained = owner_advance ~store ~expected:retained
      (Original_progress.Approval_intended intent) in
  let retained = match approval_id with
    | None -> retained
    | Some id ->
      let waiting = match Original_approval.wait intent ~approval_id:id
          ~input_hash:(Exact_request.input_hash request) with
        | Ok value -> value | Error detail -> Alcotest.fail detail in
      owner_advance ~store ~expected:retained (Original_progress.Approval_wait_retained waiting)
  in
  store, retained
;;

let test_exact_scalar_identity_survives_real_submit_and_original_store () =
  with_spent_fixture "queue-exact-scalars" (fun ~base_path ~keeper_name ->
    let input = `Assoc ["count", `Float 1.; "target", `String "exact-scalars"] in
    let integer_input = `Assoc ["count", `Int 1; "target", `String "exact-scalars"] in
    let approval_id = submit ~base_path ~keeper_name ~input in
    let entry = pending_entry_exn approval_id in
    let request = exact_request_of_entry entry in
    Alcotest.(check string) "exact capture uses the real submitted hash"
      entry.input_hash (Exact_request.input_hash request);
    let matches ~input ~input_hash =
      Exact_request.matches_entry request ~base_path:entry.audit_base_path
        ~keeper_name:entry.keeper_name ~operation:entry.tool_name ~input ~input_hash
        ~origin:entry.origin ~task_id:entry.task_id ~goal_id:entry.goal_id
        ~continuation_channel:entry.continuation_channel in
    Alcotest.(check bool) "actual queue entry matches" true
      (matches ~input:entry.input ~input_hash:entry.input_hash);
    Alcotest.(check bool) "complete input cannot borrow another scalar's hash" false
      (matches ~input:integer_input ~input_hash:entry.input_hash);
    Alcotest.(check bool) "entry hash cannot be forged" false
      (matches ~input:entry.input ~input_hash:(String.make 64 'f'));
    let integer_id = submit ~base_path ~keeper_name ~input:integer_input in
    Alcotest.(check bool) "real submission keeps float and integer requests distinct" false
      (String.equal approval_id integer_id);
    let store, retained = retain_approval_reader ~base_path
        ~request_id:"original-exact-scalars" ~request ~approval_id:(Some approval_id) in
    (* This reads the actual store record after its canonical envelope has been
       serialized. The waiting hash came from submit, not a synthetic matcher. *)
    let record = Original_owner.load_record ~store ~scope:retained.scope
        ~request_id:retained.request_id |> owner_result
        |> require_some "persisted scalar original is absent" in
    let restored_intent, waiting = match Original_progress.approval (Original_owner.Record.progress record) with
      | Some (Original_progress.Waiting_for_approval (intent, waiting)) ->
        intent, waiting
      | None | Some (Original_progress.Intent_pending _) ->
        Alcotest.fail "original store lost its exact waiting link" in
    let restored = Original_approval.request restored_intent in
    Alcotest.(check bool) "original store preserves the complete scalar identity" true
      (Exact_request.equal_exact_request request restored);
    Alcotest.(check bool) "original store preserves Float 1.0" true
      (Yojson.Safe.equal input (Exact_request.input restored));
    Alcotest.(check string) "persisted wait keeps the actual submission hash"
      entry.input_hash (Original_approval.wait_input_hash waiting);
    ignore (reinstall_exn ~base_path);
    let reloaded_entry = pending_entry_exn approval_id in
    Alcotest.(check bool) "queue reinstall preserves Float 1.0" true
      (Yojson.Safe.equal input reloaded_entry.input);
    Alcotest.(check string) "queue reinstall preserves submitted fingerprint"
      entry.input_hash reloaded_entry.input_hash;
    let actual_wait = match Original_approval.wait restored_intent ~approval_id
        ~input_hash:reloaded_entry.input_hash with
      | Ok wait -> wait | Error detail -> Alcotest.fail detail in
    Alcotest.(check bool) "real reloaded queue hash recreates the persisted wait" true
      (Original_approval.equal_wait waiting actual_wait);
    let check_found label = function
      | Queue_result.Exact_found observed ->
        Alcotest.(check string) label approval_id observed.exact_approval_id;
        Alcotest.(check bool) "lookup does not decide the request" true
          (observed.exact_state = Queue_result.Exact_pending)
      | Queue_result.Exact_absent | Queue_result.Exact_ambiguous _
      | Queue_result.Known_approval_missing _ | Queue_result.Known_approval_mismatch _ ->
        Alcotest.fail "submitted float request was not found exactly" in
    check_found "unlinked lookup finds the actual float row" (exact_lookup restored);
    check_found "known-ID lookup finds the actual float row"
      (exact_lookup ~approval_id restored);
    Alcotest.(check bool) "integer ID cannot redirect the float request" true
      (exact_lookup ~approval_id:integer_id restored =
        Queue_result.Known_approval_mismatch
          {approval_id=integer_id; matching_approval_ids=[approval_id]}))
;;

let archive_refused_original ~store retained =
  let retained = owner_advance ~store ~expected:retained
      (Original_progress.Refused {stage = Original_progress.Before_dispatch;
        evidence = `Assoc ["reason", `String "fixture settled without dispatch"]}) in
  let record = Original_owner.load_record ~store ~scope:retained.scope
      ~request_id:retained.request_id |> owner_result |> require_some "original record vanished" in
  match Original_owner.settle ~store ~date:"2026-11-17" record with
  | Ok () -> () | Error error -> Alcotest.fail (Original_owner.settle_error_to_string error)
;;

let test_unlinked_original_intent_keeps_rejected_delivery () =
  with_spent_fixture "queue-unlinked-original" (fun ~base_path ~keeper_name ->
    let input = `Assoc ["target", `String "unlinked-original"] in
    let approval_id = submit ~base_path ~keeper_name ~input in
    let request = exact_request_of_entry (pending_entry_exn approval_id) in
    let store, retained = retain_approval_reader ~base_path
        ~request_id:"unlinked-original" ~request ~approval_id:None in
    (match aq_resolve ~base_path ~id:approval_id ~decision:(Rule_types.Decision.Reject "declined") with
     | Ok () -> () | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
    acknowledge_wake ~base_path ~keeper_name;
    let kept = reinstall_exn ~base_path in
    Alcotest.(check int) "intent before wait link preserves rejection" 0 kept.retired_deliveries;
    check_delivery_kept ~base_path approval_id;
    check_exact_state "lost link recovers original rejected decision"
      (Queue_result.Exact_rejected "declined") request;
    archive_refused_original ~store retained;
    let retired = reinstall_exn ~base_path in
    Alcotest.(check int) "archiving actual original releases reader" 1 retired.retired_deliveries;
    check_delivery_retired ~base_path approval_id;
    Alcotest.(check bool) "known retired approval remains missing, not new intent" true
      (exact_lookup ~approval_id request = Queue_result.Known_approval_missing
        {approval_id; matching_approval_ids = []}))
;;

let test_linked_original_keeps_consumed_delivery_for_gone_keeper () =
  with_spent_fixture "queue-linked-original" (fun ~base_path ~keeper_name ->
    let input = `Assoc ["target", `String "linked-original"] in
    let approval_id = submit ~base_path ~keeper_name ~input in
    let request = exact_request_of_entry (pending_entry_exn approval_id) in
    let store, retained = retain_approval_reader ~base_path
        ~request_id:"linked-original" ~request ~approval_id:(Some approval_id) in
    (match aq_resolve ~base_path ~id:approval_id ~decision:Rule_types.Decision.Approve with
     | Ok () -> () | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
    consume_grant_exn ~base_path ~keeper_name ~input approval_id;
    acknowledge_wake ~base_path ~keeper_name;
    (match Masc.Keeper_meta_store.remove_snapshot (Masc.Workspace.default_config base_path)
        ~name:keeper_name with
     | Ok () -> () | Error detail -> Alcotest.fail detail);
    let kept = reinstall_exn ~base_path in
    Alcotest.(check int) "live original precedes Keeper_gone" 0 kept.retired_deliveries;
    check_delivery_kept ~base_path approval_id;
    check_exact_state "consumed without outcome is not replayable"
      (Queue_result.Exact_approved_consumed None) request;
    archive_refused_original ~store retained;
    let retired = reinstall_exn ~base_path in
    Alcotest.(check int) "gone Keeper delivery retires after original leaves" 1 retired.retired_deliveries;
    check_delivery_retired ~base_path approval_id)
;;

let test_unreadable_original_inventory_keeps_spent_deliveries () =
  with_spent_fixture "queue-original-unavailable" (fun ~base_path ~keeper_name ->
    let input = `Assoc ["target", `String "unreadable-original"] in
    let approval_id, _ = approve_with_wake ~base_path ~keeper_name ~input in
    consume_grant_exn ~base_path ~keeper_name ~input approval_id;
    acknowledge_wake ~base_path ~keeper_name;
    let store = original_store ~base_path in
    (match Original_store.save_tool_request_owner store ~scope:"unreadable-fixture"
        ~request_id:"broken-original" (`Assoc []) with
     | Ok () -> () | Error detail -> Alcotest.fail detail);
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "malformed original cannot prove no readers" 0 report.retired_deliveries;
    Alcotest.(check bool) "retirement reports original inventory failure" true
      (Option.is_some report.delivery_retirement_error);
    check_delivery_kept ~base_path approval_id)
;;

(* #38541: a delivery is the decision's only durable copy until its
   [Resolved] row is confirmed on the audit ledger. *)
let durable_delivery_ledger ~base_path approval_id =
  match AQ.For_testing.durable_snapshot_json ~base_path with
  | Error detail -> Alcotest.fail detail
  | Ok json ->
    let open Yojson.Safe.Util in
    json
    |> member "deliveries"
    |> to_list
    |> List.find_map (fun delivery ->
      if String.equal (delivery |> member "entry" |> member "id" |> to_string) approval_id
      then Some (delivery |> member "ledger" |> to_string)
      else None)
;;

(* The durable state a process leaves when it stops after the [Resolved]
   append and before the delivery was stored as recorded. *)
let forget_ledger_confirmation ~base_path approval_id =
  match AQ.For_testing.durable_snapshot_json ~base_path with
  | Error detail -> Alcotest.fail detail
  | Ok (`Assoc fields) ->
    let open Yojson.Safe.Util in
    let unconfirm delivery =
      if String.equal (delivery |> member "entry" |> member "id" |> to_string) approval_id
      then
        match delivery with
        | `Assoc delivery_fields ->
          `Assoc (("ledger", `String "append_pending") :: List.remove_assoc "ledger" delivery_fields)
        | _ -> Alcotest.fail "delivery must be an object"
      else delivery
    in
    let deliveries = List.assoc "deliveries" fields |> to_list |> List.map unconfirm in
    write_pending_snapshot
      ~base_path
      (`Assoc (("deliveries", `List deliveries) :: List.remove_assoc "deliveries" fields))
  | Ok _ -> Alcotest.fail "snapshot must be an object"
;;

let fail_audit_appends () =
  Keeper_approval.Audit.For_testing.reset_store ();
  Keeper_approval.Audit.For_testing.set_append_jsonl (fun _path _json ->
    raise (Sys_error "audit disk full"))
;;

let test_install_confirms_an_appended_resolution_without_a_second_row () =
  Keeper_approval.Audit.For_testing.reset_store ();
  with_spent_fixture "queue-ledger-crash-after-append" (fun ~base_path ~keeper_name ->
    let input = `Assoc [ "target", `String "ledger-crash" ] in
    let approval_id, _ = approve_with_wake ~base_path ~keeper_name ~input in
    Alcotest.(check (option string)) "a confirmed append is stored as recorded"
      (Some "recorded") (durable_delivery_ledger ~base_path approval_id);
    consume_grant_exn ~base_path ~keeper_name ~input approval_id;
    acknowledge_wake ~base_path ~keeper_name;
    forget_ledger_confirmation ~base_path approval_id;
    Alcotest.(check int) "the crashed attempt left one row" 1
      (resolved_rows_for_approval ~base_path approval_id);
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "retry found the row" 0 (List.length report.ledger_retry_failures);
    Alcotest.(check int) "retry did not append a second row" 1
      (resolved_rows_for_approval ~base_path approval_id);
    Alcotest.(check int) "confirmed spent delivery retired" 1 report.retired_deliveries;
    check_delivery_retired ~base_path approval_id)
;;

let test_unrecorded_resolution_is_never_retired_until_appended_once () =
  Fun.protect ~finally:Keeper_approval.Audit.For_testing.reset_store (fun () ->
    Keeper_approval.Audit.For_testing.reset_store ();
    with_spent_fixture "queue-ledger-append-failed" (fun ~base_path ~keeper_name ->
      let input = `Assoc [ "target", `String "ledger-failed" ] in
      let approval_id = submit ~base_path ~keeper_name ~input in
      fail_audit_appends ();
      (match aq_resolve ~base_path ~id:approval_id ~decision:Rule_types.Decision.Approve with
       | Ok () -> ()
       | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
      Keeper_approval.Audit.For_testing.reset_store ();
      Alcotest.(check (option string)) "a failed append stays unconfirmed"
        (Some "append_pending") (durable_delivery_ledger ~base_path approval_id);
      Alcotest.(check int) "the failed append wrote no row" 0
        (resolved_rows_for_approval ~base_path approval_id);
      consume_grant_exn ~base_path ~keeper_name ~input approval_id;
      acknowledge_wake ~base_path ~keeper_name;
      (match
         Masc.Keeper_meta_store.remove_snapshot
           (Masc.Workspace.default_config base_path)
           ~name:keeper_name
       with
       | Ok () -> ()
       | Error detail -> Alcotest.fail detail);
      (* Spent on every other count, and its Keeper is gone, but the ledger
         still lacks the decision. *)
      fail_audit_appends ();
      let failed = reinstall_exn ~base_path in
      Keeper_approval.Audit.For_testing.reset_store ();
      Alcotest.(check (list string)) "the failed retry is reported" [ approval_id ]
        (List.map
           (fun (failure : Masc.Keeper_approval_queue_result.delivery_replay_failure) ->
              failure.approval_id)
           failed.ledger_retry_failures);
      Alcotest.(check int) "an unconfirmed delivery is not retired" 0 failed.retired_deliveries;
      check_delivery_kept ~base_path approval_id;
      Alcotest.(check (option string)) "it stays unconfirmed"
        (Some "append_pending") (durable_delivery_ledger ~base_path approval_id);
      let recovered = reinstall_exn ~base_path in
      Alcotest.(check int) "the retry succeeded" 0 (List.length recovered.ledger_retry_failures);
      Alcotest.(check int) "the retry appended the row once" 1
        (resolved_rows_for_approval ~base_path approval_id);
      Alcotest.(check int) "only then is the delivery retired" 1 recovered.retired_deliveries;
      check_delivery_retired ~base_path approval_id;
      let again = reinstall_exn ~base_path in
      Alcotest.(check int) "a later install writes nothing more" 1
        (resolved_rows_for_approval ~base_path approval_id);
      Alcotest.(check int) "nothing left to retire" 0 again.retired_deliveries))
;;

(* A Keeper whose meta exists but whose queue has no durable state cannot say
   whether a wake is queued, so the row is kept. Once the meta is gone too the
   delivery has no reader, the same rule [Hitl_recipient_absent] applies. *)
let test_absent_queue_keeps_the_delivery_until_the_keeper_is_gone () =
  with_spent_fixture "queue-spent-delivery-absent-queue" (fun ~base_path ~keeper_name ->
    let input = `Assoc [ "target", `String "absent-queue" ] in
    let approval_id, _ = approve_with_wake ~base_path ~keeper_name ~input in
    consume_grant_exn ~base_path ~keeper_name ~input approval_id;
    acknowledge_wake ~base_path ~keeper_name;
    let keeper_dir =
      Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name
    in
    List.iter
      (fun name ->
         let path = Filename.concat keeper_dir name in
         if Sys.file_exists path then Sys.remove path)
      [ Event_queue_persistence.snapshot_filename
      ; Event_queue_persistence.transition_wal_filename
      ];
    (match Event_queue_persistence.durable_state_exists_result ~base_path ~keeper_name with
     | Ok false -> ()
     | Ok true -> Alcotest.fail "fixture left the queue in place"
     | Error detail -> Alcotest.fail detail);
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "absent queue keeps the delivery" 0 report.retired_deliveries;
    check_delivery_kept ~base_path approval_id;
    (match
       Masc.Keeper_meta_store.remove_snapshot
         (Masc.Workspace.default_config base_path)
         ~name:keeper_name
     with
     | Ok () -> ()
     | Error detail -> Alcotest.fail detail);
    let gone = reinstall_exn ~base_path in
    Alcotest.(check int) "delivery of a gone Keeper retired" 1 gone.retired_deliveries;
    check_delivery_retired ~base_path approval_id)
;;

(* #39025 retires two Keeper meta keys. A live meta file that still carries
   one fails the current-schema decode ("unknown fields ... runtime reset
   required") until the operator strips it. The fixture adds a key the decoder
   does not know, which puts the file in the same state. *)
let make_meta_not_current ~base_path ~keeper_name =
  let config = Masc.Workspace.default_config base_path in
  let path = Masc.Keeper_types_profile.keeper_meta_path config keeper_name in
  (match Yojson.Safe.from_file path with
   | `Assoc fields ->
     Yojson.Safe.to_file path (`Assoc (("retired_meta_key", `Bool true) :: fields))
   | other ->
     Alcotest.failf "keeper meta fixture is not an object: %s" (Yojson.Safe.to_string other));
  match Masc.Keeper_meta_store.read_meta_presence config keeper_name with
  | Ok (Masc.Keeper_meta_store.Meta_not_current _) -> ()
  | Ok (Masc.Keeper_meta_store.Meta_present _) ->
    Alcotest.fail "fixture meta still decodes as current"
  | Ok Masc.Keeper_meta_store.Meta_absent -> Alcotest.fail "fixture meta file is gone"
  | Error detail -> Alcotest.fail detail
;;

(* A meta file that does not decode as the current schema still names a
   Keeper; the boot path re-materialises it after this install. An approved
   decision whose wake is still queued keeps its delivery, so the wake finds
   its resolution when the Keeper takes it. Only a missing meta file retires
   the delivery. *)
let test_not_current_meta_keeps_the_delivery_until_the_meta_file_is_gone () =
  with_spent_fixture "queue-delivery-meta-not-current" (fun ~base_path ~keeper_name ->
    let input = `Assoc [ "target", `String "meta-not-current" ] in
    let approval_id, _ = approve_with_wake ~base_path ~keeper_name ~input in
    make_meta_not_current ~base_path ~keeper_name;
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "not-current meta keeps the delivery" 0 report.retired_deliveries;
    check_delivery_kept ~base_path approval_id;
    (match AQ.approved_resolution_state ~base_path ~id:approval_id with
     | Ok Masc.Keeper_approval_queue_result.Resolution_unconsumed -> ()
     | Ok Masc.Keeper_approval_queue_result.Resolution_consumed -> Alcotest.fail "restart consumed the grant"
     | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
    (match
       Masc.Keeper_meta_store.remove_snapshot
         (Masc.Workspace.default_config base_path)
         ~name:keeper_name
     with
     | Ok () -> ()
     | Error detail -> Alcotest.fail detail);
    let gone = reinstall_exn ~base_path in
    Alcotest.(check int) "delivery of a gone Keeper retired" 1 gone.retired_deliveries;
    check_delivery_retired ~base_path approval_id)
;;

(* Boot replay of a decision whose wake never reached the queue, owed to a
   Keeper whose meta file is present but not current: the enqueue is a
   delivery failure that keeps the delivery, not an absent recipient that
   retires it. Once the meta decodes again the next boot sends the wake. *)
let test_replay_to_a_not_current_meta_fails_and_keeps_the_delivery () =
  with_spent_fixture "queue-replay-meta-not-current" (fun ~base_path ~keeper_name ->
    let input = `Assoc [ "target", `String "replay-meta-not-current" ] in
    let approval_id, resolution = approve_with_wake ~base_path ~keeper_name ~input in
    drop_resolution ~base_path ~keeper_name resolution;
    make_meta_not_current ~base_path ~keeper_name;
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "not retired at install" 0 report.retired_deliveries;
    Alcotest.(check (list string))
      "replay to a not-current meta is a failure"
      [ approval_id ]
      (List.map (fun failure -> failure.Masc.Keeper_approval_queue_result.approval_id) report.delivery_replay_failures);
    check_delivery_kept ~base_path approval_id;
    ensure_keeper_exists ~base_path ~keeper_name;
    let recovered = reinstall_exn ~base_path in
    Alcotest.(check int) "replayed once the meta is current" 1 recovered.replayed_deliveries;
    let replayed =
      durable_resolution_opt ~base_path ~keeper_name ~approval_id
      |> require_some "replay did not queue the wake"
    in
    drop_resolution ~base_path ~keeper_name replayed)
;;

let test_pre_effect_replay_failure_retires_grant_and_unblocks_continuation () =
  let base_path = temp_dir () in
  let keeper_name = "queue-pre-effect-replay-failure" in
  let input = `Assoc [ "target", `String "unavailable-sandbox" ] in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let approval_id = submit ~base_path ~keeper_name ~input in
       (match
          aq_resolve
            ~base_path
            ~id:approval_id
            ~decision:Rule_types.Decision.Approve
        with
        | Ok () -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       let resolution =
         durable_resolution_opt ~base_path ~keeper_name ~approval_id
         |> require_some "approved resolution was not delivered"
       in
       (match
          Masc.Keeper_gate_replay.For_testing.settle_pre_effect_failure
            ~base_path
            ~approval_id
            ~operation:"external-effect"
            ~detail:"sandbox unavailable before effect"
        with
        | Ok
            { Masc.Keeper_gate_replay.outcome =
                Failed { journal = Replay_journal_recorded; _ }
            ; terminal_effect_receipt = None
            } -> ()
        | Ok execution ->
          Alcotest.failf
            "pre-effect failure did not settle durably: %s"
            (Masc.Keeper_gate_replay.outcome_to_string execution.outcome)
        | Error detail -> Alcotest.fail detail);
       (match AQ.approved_resolution_delivery ~base_path ~id:approval_id with
        | Ok
            { state = Masc.Keeper_approval_queue_result.Resolution_consumed
            ; replay_outcome = Some (Masc.Keeper_approval_queue_result.Replay_failed _)
            ; _
            } -> ()
        | Ok _ -> Alcotest.fail "pre-effect failure left an actionable grant"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       Alcotest.(check bool)
         "failed replay is visible in chat"
         true
         (chat_holds_approval_phase
            ~base_dir:base_path
            ~keeper_name
            ~approval_id
            ~phase:Keeper_approval_lifecycle.Approval_replay_failed);
       (match
          AQ.ensure_settled_continuation_chat_projection
            ~base_path
            ~keeper_name
            ~resolution
        with
        | Ok AQ.Continuation_projection_recorded -> ()
        | Ok AQ.Continuation_projection_not_ready ->
          Alcotest.fail "terminal failure did not unblock continuation"
        | Error detail -> Alcotest.fail detail);
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       (match AQ.approved_resolution_delivery ~base_path ~id:approval_id with
        | Ok
            { state = Masc.Keeper_approval_queue_result.Resolution_consumed
            ; replay_outcome = Some (Masc.Keeper_approval_queue_result.Replay_failed _)
            ; _
            } -> ()
        | Ok _ -> Alcotest.fail "restart revived the failed replay grant"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       Alcotest.(check bool)
         "continuation receipt survives restart"
         true
         (chat_holds_approval_phase
            ~base_dir:base_path
            ~keeper_name
            ~approval_id
            ~phase:Keeper_approval_lifecycle.Approval_continuation_recorded))
;;

(* #32956: a turn that received the replay and then failed after the
   provider answered settles the continuation as failed. The same readiness
   rule as the recorded receipt applies, the two share one slot, and the
   settled predicate the intake reads is true for either. *)
let test_failed_continuation_receipt_settles_once_after_the_grant_is_spent () =
  let base_path = temp_dir () in
  let keeper_name = "queue-failed-continuation" in
  let input = `Assoc [ "target", `String "failed-continuation" ] in
  let route =
    Keeper_runtime_failure_route.Rotate_now
      { rotate = Keeper_runtime_failure_route.No_progress_truncated }
  in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let approval_id = submit ~base_path ~keeper_name ~input in
       (match
          aq_resolve
            ~base_path
            ~id:approval_id
            ~decision:Rule_types.Decision.Approve
        with
        | Ok () -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       let resolution =
         durable_resolution_opt ~base_path ~keeper_name ~approval_id
         |> require_some "approved resolution was not delivered"
       in
       let ensure_failed () =
         AQ.ensure_failed_continuation_chat_projection
           ~base_path
           ~keeper_name
           ~resolution
           ~route
       in
       (* The grant is unspent: the failed turn never showed the model its
          outcome, so nothing may settle it. *)
       (match ensure_failed () with
        | Ok AQ.Continuation_projection_not_ready -> ()
        | Ok AQ.Continuation_projection_recorded ->
          Alcotest.fail "an unspent grant was settled by a failed turn"
        | Error detail -> Alcotest.fail detail);
       Alcotest.(check bool)
         "nothing is settled before the grant is spent"
         false
         (AQ.continuation_settled_chat_projection_present
            ~base_path
            ~keeper_name
            ~approval_id);
       (match
          Masc.Keeper_gate_replay.For_testing.settle_pre_effect_failure
            ~base_path
            ~approval_id
            ~operation:"external-effect"
            ~detail:"sandbox unavailable before effect"
        with
        | Ok _ -> ()
        | Error detail -> Alcotest.fail detail);
       (match ensure_failed () with
        | Ok AQ.Continuation_projection_recorded -> ()
        | Ok AQ.Continuation_projection_not_ready ->
          Alcotest.fail "a spent grant with a durable outcome was not settled"
        | Error detail -> Alcotest.fail detail);
       Alcotest.(check bool)
         "the failed receipt is visible in chat"
         true
         (chat_holds_approval_phase
            ~base_dir:base_path
            ~keeper_name
            ~approval_id
            ~phase:Keeper_approval_lifecycle.Approval_continuation_failed);
       Alcotest.(check bool)
         "the failed receipt is not a recorded receipt"
         false
         (chat_holds_approval_phase
            ~base_dir:base_path
            ~keeper_name
            ~approval_id
            ~phase:Keeper_approval_lifecycle.Approval_continuation_recorded);
       Alcotest.(check bool)
         "the intake reads the failed receipt as settled"
         true
         (AQ.continuation_settled_chat_projection_present
            ~base_path
            ~keeper_name
            ~approval_id);
       (* Written once: a second settlement of the same phase is the same row. *)
       (match ensure_failed () with
        | Ok AQ.Continuation_projection_recorded -> ()
        | Ok AQ.Continuation_projection_not_ready ->
          Alcotest.fail "the settled grant read as not ready"
        | Error detail -> Alcotest.fail detail);
       let continuation_rows =
         Chat_store.load_all ~base_dir:base_path ~keeper_name
         |> List.filter (fun (message : Chat_store.chat_message) ->
           match message.approval_lifecycle with
           | Some lifecycle ->
             (match lifecycle.Chat_store.phase with
              | Keeper_approval_lifecycle.Approval_continuation_recorded
              | Approval_continuation_failed -> true
              | _ -> false)
           | None -> false)
       in
       Alcotest.(check int) "one continuation row" 1 (List.length continuation_rows);
       (* One settlement per approval: the recorded receipt cannot follow
          the failed one at the same slot. *)
       (match
          AQ.ensure_settled_continuation_chat_projection
            ~base_path
            ~keeper_name
            ~resolution
        with
        | Error _ -> ()
        | Ok AQ.Continuation_projection_recorded ->
          Alcotest.fail "a recorded receipt overwrote the failed settlement"
        | Ok AQ.Continuation_projection_not_ready ->
          Alcotest.fail "the settled grant read as not ready");
       drop_resolution ~base_path ~keeper_name resolution)
;;

let test_exact_binding_codec_validates_entry_identity () =
  let base_path = temp_dir () in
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
           ~keeper_name:"queue-exact-codec"
           ~input:(`Assoc [ "request", `String "codec" ])
       in
       check_update "mark exact codec pending" true (AQ.mark_summary_pending ~id);
       let identity = exact_identity id in
       let invalid_hashes =
         [ "malformed", String.make 63 'a' ^ "g"
         ; "uppercase", String.make 64 'A'
         ; "non-64", String.make 63 'a'
         ]
       in
       List.iter
         (fun (label, request_body_sha256_arg) ->
            let invalid = { identity with request_body_sha256_arg } in
            match run_exact_transition AQ.bind_summary_exact_attempt invalid with
            | Error
                (Masc.Keeper_approval_queue_result.Exact_attempt_rejected
                  (Masc.Keeper_approval_queue_result.Exact_attempt_invalid_identity "request_body_sha256")) ->
              ()
            | Error error ->
              Alcotest.failf
                "%s runtime hash returned the wrong error: %s"
                label
                (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
            | Ok _ ->
              Alcotest.failf "%s runtime hash was accepted" label)
         invalid_hashes;
       check_exact_update
         "bind valid exact identity"
         true
         (run_exact_transition AQ.bind_summary_exact_attempt identity);
       let snapshot = read_pending_snapshot ~base_path in
       let open Yojson.Safe.Util in
       Alcotest.(check int) "v14 snapshot" 14 (snapshot |> member "version" |> to_int);
       let exact_json =
         snapshot
         |> member "pending"
         |> to_list
         |> List.hd
         |> member "exact_attempt"
       in
       (match Rule_types.exact_attempt_state_of_yojson_with_error exact_json with
        | Ok (Rule_types.Exact_bound binding) ->
          Alcotest.(check string)
            "codec approval identity"
            identity.approval_id_arg
            binding.approval_id;
          Alcotest.(check string)
            "codec input identity"
            identity.input_hash_arg
            binding.input_hash;
          Alcotest.(check int)
            "codec sequence identity"
            identity.sequence_arg
            binding.sequence
        | Ok _ -> Alcotest.fail "bound exact attempt decoded as another state"
        | Error reason -> Alcotest.fail reason);
       let replace_field field value = function
         | `Assoc fields ->
           `Assoc ((field, value) :: List.remove_assoc field fields)
         | _ -> Alcotest.fail "exact attempt object expected"
       in
       check_exact_update
         "quarantine exact codec fixture"
         true
         (quarantine_exact identity Rule_types.Exact_flow_execution_failed);
       let quarantined_exact_json =
         read_pending_snapshot ~base_path
         |> member "pending"
         |> to_list
         |> List.hd
         |> member "exact_attempt"
       in
       Alcotest.(check string)
         "flow execution failure is encoded"
         "flow_execution_failed"
         (quarantined_exact_json
          |> member "quarantine_cause"
          |> to_string);
       (match
          Rule_types.exact_attempt_state_of_yojson_with_error quarantined_exact_json
        with
        | Ok
            (Rule_types.Exact_bound
              { status =
                  Rule_types.Exact_quarantined
                    Rule_types.Exact_flow_execution_failed
              ; _
              }) ->
          ()
        | Ok _ ->
          Alcotest.fail
            "flow execution failure decoded as another exact state"
        | Error reason -> Alcotest.fail reason);
       List.iter
         (fun removed_cause ->
            match
              Rule_types.exact_attempt_state_of_yojson_with_error
                (replace_field
                   "quarantine_cause"
                   (`String removed_cause)
                   quarantined_exact_json)
            with
            | Error _ -> ()
            | Ok _ ->
              Alcotest.failf
                "removed quarantine cause %s was decoded"
                removed_cause)
         [ "post_dispatch_failure"
         ; "provenance_mismatch"
         ; "restart_uncertainty"
         ];
       (match
          Rule_types.exact_attempt_state_of_yojson_with_error
            (replace_field "call_id" (`String " ") exact_json)
        with
        | Error _ -> ()
        | Ok _ -> Alcotest.fail "blank exact call identity decoded");
       List.iter
         (fun (label, hash) ->
            match
              Rule_types.exact_attempt_state_of_yojson_with_error
                (replace_field
                   "request_body_sha256"
                   (`String hash)
                   exact_json)
            with
            | Error _ -> ()
            | Ok _ -> Alcotest.failf "%s codec hash was accepted" label)
         invalid_hashes;
       let mutate_snapshot field value =
         match snapshot with
         | `Assoc snapshot_fields ->
           let pending =
             match List.assoc_opt "pending" snapshot_fields with
             | Some (`List entries) ->
               `List
                 (List.map
                    (function
                      | `Assoc entry_fields ->
                        let exact_attempt =
                          List.assoc "exact_attempt" entry_fields
                          |> replace_field field value
                        in
                        `Assoc
                          (("exact_attempt", exact_attempt)
                           :: List.remove_assoc "exact_attempt" entry_fields)
                      | _ -> Alcotest.fail "pending entry object expected")
                    entries)
             | _ -> Alcotest.fail "pending list expected"
           in
           `Assoc
             (("pending", pending)
              :: List.remove_assoc "pending" snapshot_fields)
         | _ -> Alcotest.fail "snapshot object expected"
       in
       List.iter
         (fun (field, value) ->
            AQ.For_testing.reset_runtime_state ();
            write_pending_snapshot ~base_path (mutate_snapshot field value);
            match AQ.install_persistence ~base_path with
            | Error _ -> ()
            | Ok _ ->
              Alcotest.failf
                "current binding with mismatched %s installed"
                field)
         [ "approval_id", `String "different-approval"
         ; "input_hash", `String "different-input-hash"
         ; "sequence", `Int (identity.sequence_arg + 1)
         ])
;;

let test_exact_attempt_binding_release_and_conflicts () =
  let base_path = temp_dir () in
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
           ~keeper_name:"queue-exact-binding"
           ~input:(`Assoc [ "request", `String "bind" ])
       in
       check_update "mark exact binding pending" true (AQ.mark_summary_pending ~id);
       let first = exact_identity id in
       check_exact_update
         "first exact bind"
         true
         (run_exact_transition AQ.bind_summary_exact_attempt first);
       check_exact_update
         "same exact bind is idempotent"
         false
         (run_exact_transition AQ.bind_summary_exact_attempt first);
       let conflicting = { first with call_id_arg = "call-conflicting" } in
       (match run_exact_transition AQ.bind_summary_exact_attempt conflicting with
        | Error
            (Masc.Keeper_approval_queue_result.Exact_attempt_rejected
              (Masc.Keeper_approval_queue_result.Exact_attempt_identity_conflict _)) ->
          ()
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
        | Ok _ -> Alcotest.fail "conflicting active exact identity was accepted");
       check_exact_update
         "release before dispatch"
         true
         (run_exact_transition
            AQ.release_summary_exact_attempt_before_dispatch
            first);
       check_exact_update
         "same release is idempotent"
         false
         (run_exact_transition
            AQ.release_summary_exact_attempt_before_dispatch
            first);
       (match run_exact_transition AQ.bind_summary_exact_attempt first with
        | Error
            (Masc.Keeper_approval_queue_result.Exact_attempt_rejected
              (Masc.Keeper_approval_queue_result.Exact_attempt_status_conflict _)) ->
          ()
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
        | Ok _ -> Alcotest.fail "released identity rebound as a new attempt");
       let replacement =
         { first with
           slot_id_arg = "slot-replacement"
         ; call_id_arg = "call-replacement"
         ; plan_fingerprint_arg = "plan-replacement"
         ; request_body_sha256_arg = String.make 64 'b'
         }
       in
       check_exact_update
         "new identity replaces released attempt"
         true
         (run_exact_transition AQ.bind_summary_exact_attempt replacement);
       check_rearm
         "bound restart is not rearmed"
         false
         (reserve_retry_exact ~base_path (pending_entry_exn id));
       let quarantine_cause = Rule_types.Exact_domain_invalid_output in
       check_exact_update
         "quarantine replacement"
         true
         (quarantine_exact replacement quarantine_cause);
       (match pending_entry_exn id with
        | { summary_status = Rule_types.Summary_failed { reason }
          ; exact_attempt =
              Rule_types.Exact_bound
                { status =
                    Rule_types.Exact_quarantined
                      Rule_types.Exact_domain_invalid_output
                ; _
                }
          ; _
          } ->
          Alcotest.(check string)
            "quarantine summary reason"
            "Auto Judge exact attempt quarantined: domain_invalid_output"
            reason
        | _ -> Alcotest.fail "quarantine cause was not durably typed");
       check_exact_update
         "same quarantine cause is idempotent"
         false
         (quarantine_exact replacement quarantine_cause);
       (match quarantine_exact replacement Rule_types.Exact_cancellation with
        | Error
            (Masc.Keeper_approval_queue_result.Exact_attempt_rejected
              (Masc.Keeper_approval_queue_result.Exact_attempt_status_conflict _)) ->
          ()
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
        | Ok _ -> Alcotest.fail "different quarantine cause was accepted");
       (match
          run_exact_transition
            AQ.release_summary_exact_attempt_before_dispatch
            replacement
        with
        | Error
            (Masc.Keeper_approval_queue_result.Exact_attempt_rejected
              (Masc.Keeper_approval_queue_result.Exact_attempt_status_conflict _)) ->
          ()
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
        | Ok _ -> Alcotest.fail "quarantined exact attempt was released"))
;;


let test_restart_classifies_uncertain_and_released_recovery () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let prepare label =
         let id =
           submit
             ~base_path
             ~keeper_name:("queue-exact-restart-" ^ label)
             ~input:(`Assoc [ "request", `String label ])
         in
         check_update
           ("mark " ^ label ^ " pending")
           true
           (AQ.mark_summary_pending ~id);
         let identity = exact_identity id in
         check_exact_update
           ("bind " ^ label ^ " attempt")
           true
           (run_exact_transition AQ.bind_summary_exact_attempt identity);
         id, identity
       in
       let uncertain_id, uncertain_identity = prepare "uncertain" in
       let released_id, released_identity = prepare "released" in
       check_exact_update
         "release no-dispatch proof"
         true
         (run_exact_transition
            AQ.release_summary_exact_attempt_before_dispatch
            released_identity);
       check_rearm
         "live released pending work does not enter restart-only recovery"
         false
         (reserve_retry_exact ~base_path (pending_entry_exn released_id));
       (match pending_entry_exn released_id with
        | { exact_attempt =
              Rule_types.Exact_bound
                { status = Rule_types.Exact_released_before_dispatch; _ }
          ; summary_status = Rule_types.Summary_pending
          ; _
          } ->
          ()
        | _ ->
          Alcotest.fail
            "live recovery attempt changed released no-dispatch proof");
       let assert_restart_states label =
         (match pending_entry_exn uncertain_id with
          | { exact_attempt =
                Rule_types.Exact_bound
                  { status = Rule_types.Exact_restart_quarantined
                  ; slot_id
                  ; call_id
                  ; _
                  }
            ; _
            } ->
            Alcotest.(check string)
              (label ^ " uncertain slot")
              uncertain_identity.slot_id_arg
              slot_id;
            Alcotest.(check string)
              (label ^ " uncertain call")
              uncertain_identity.call_id_arg
              call_id
          | _ ->
            Alcotest.fail
              (label ^ " did not quarantine dispatch-uncertain attempt"));
         match pending_entry_exn released_id with
         | { exact_attempt =
               Rule_types.Exact_bound
                 { status = Rule_types.Exact_released_recovery_required
                 ; slot_id
                 ; call_id
                 ; _
                 }
           ; _
           } ->
           Alcotest.(check string)
             (label ^ " released slot")
             released_identity.slot_id_arg
             slot_id;
           Alcotest.(check string)
             (label ^ " released call")
             released_identity.call_id_arg
             call_id
         | _ ->
           Alcotest.fail
             (label ^ " did not latch released operator recovery")
       in
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       assert_restart_states "first install";
       let first_snapshot = read_pending_snapshot_bytes ~base_path in
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       assert_restart_states "second install";
       let second_snapshot = read_pending_snapshot_bytes ~base_path in
       Alcotest.(check string)
         "second install does not rewrite stable exact states"
         first_snapshot
         second_snapshot;
       check_rearm
         "explicit operator recovery clears restart-only released binding"
         true
         (reserve_retry_exact ~base_path (pending_entry_exn released_id));
       (match pending_entry_exn released_id with
        | { summary_status = Rule_types.Summary_pending
          ; exact_attempt = Rule_types.Exact_unbound
          ; _
          } ->
          ()
        | _ ->
          Alcotest.fail
            "operator recovery did not restore one fresh unbound flow");
       let bulk_id, bulk_identity = prepare "released-bulk" in
       check_exact_update
         "release bulk recovery fixture"
         true
         (run_exact_transition
            AQ.release_summary_exact_attempt_before_dispatch
            bulk_identity);
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       check_rearm
         "operator recovery rearms the selected restart-classified release"
         true
         (reserve_retry_exact ~base_path (pending_entry_exn bulk_id));
       match pending_entry_exn bulk_id with
       | { summary_status = Rule_types.Summary_pending
         ; exact_attempt = Rule_types.Exact_unbound
         ; _
         } ->
         ()
       | _ ->
         Alcotest.fail
           "bulk operator recovery did not restore fresh unbound work")
;;

let test_exact_attempt_completion_is_atomic () =

  let base_path = temp_dir () in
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
           ~keeper_name:"queue-exact-completion"
           ~input:(`Assoc [ "request", `String "complete" ])
       in
       check_update "mark exact completion pending" true (AQ.mark_summary_pending ~id);
       let identity = exact_identity id in
       check_exact_update
         "bind completion attempt"
         true
         (run_exact_transition AQ.bind_summary_exact_attempt identity);
       let mismatched_summary = exact_summary "different-call-id" in
       (match complete_exact identity mismatched_summary with
        | Error
            (Masc.Keeper_approval_queue_result.Exact_attempt_rejected
              (Masc.Keeper_approval_queue_result.Exact_attempt_provenance_mismatch
                { approval_id; expected_call_id; actual_model_run_id })) ->
          Alcotest.(check string) "provenance approval" id approval_id;
          Alcotest.(check string)
            "provenance expected call"
            identity.call_id_arg
            expected_call_id;
          Alcotest.(check string)
            "provenance actual model run"
            mismatched_summary.model_run_id
            actual_model_run_id
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
        | Ok _ -> Alcotest.fail "mismatched completion provenance was accepted");
       (match pending_entry_exn id with
        | { summary_status = Rule_types.Summary_pending
          ; exact_attempt =
              Rule_types.Exact_bound { status = Rule_types.Exact_dispatch_uncertain; _ }
          ; _
          } ->
          ()
        | _ -> Alcotest.fail "provenance rejection mutated the exact attempt");
       let summary = exact_summary identity.call_id_arg in
       check_exact_update
         "complete exact attempt"
         true
         (complete_exact identity summary);
       (match pending_entry_exn id with
        | { summary_status = Rule_types.Summary_available durable_summary
          ; exact_attempt =
              Rule_types.Exact_bound { status = Rule_types.Exact_completed; _ }
          ; _
          } ->
          Alcotest.(check string)
            "summary and completion share one entry"
            summary.model_run_id
            durable_summary.model_run_id
        | _ -> Alcotest.fail "exact completion did not atomically store both fields");
       let open Yojson.Safe.Util in
       let persisted_entry =
         read_pending_snapshot ~base_path
         |> member "pending"
         |> to_list
         |> List.hd
       in
       Alcotest.(check string)
         "durable exact status"
         "completed"
         (persisted_entry
          |> member "exact_attempt"
          |> member "status"
          |> to_string);
       Alcotest.(check string)
         "durable summary from the same snapshot"
         summary.model_run_id
         (persisted_entry
          |> member "summary_status"
          |> member "summary"
          |> member "model_run_id"
          |> to_string);
       check_exact_update
         "same completion is idempotent"
         false
         (complete_exact identity summary);
       let conflicting =
         { summary with context_summary = "Conflicting exact summary" }
       in
       (match complete_exact identity conflicting with
        | Error
            (Masc.Keeper_approval_queue_result.Exact_attempt_rejected
              (Masc.Keeper_approval_queue_result.Exact_attempt_content_conflict actual)) ->
          Alcotest.(check string) "content conflict identity" id actual
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
        | Ok _ -> Alcotest.fail "conflicting exact completion was accepted"))
;;

let test_exact_attempt_bind_storage_failure_is_not_success () =
  let base_path = temp_dir () in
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
           ~keeper_name:"queue-exact-bind-storage-failure"
           ~input:(`Assoc [ "request", `String "bind" ])
       in
       check_update "mark storage failure pending" true (AQ.mark_summary_pending ~id);
       let identity = exact_identity id in
       let store_path = AQ.For_testing.pending_store_path ~base_path in
       Sys.remove store_path;
       Unix.mkdir store_path 0o755;
       let log_path = AQ.For_testing.pending_log_path ~base_path in
       (if Sys.file_exists log_path then Sys.remove log_path);
       Unix.mkdir log_path 0o755;
       (match run_exact_transition AQ.bind_summary_exact_attempt identity with
        | Error (Masc.Keeper_approval_queue_result.Exact_attempt_storage_error _) -> ()
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
        | Ok _ -> Alcotest.fail "failed exact binding persistence reported success");
       match pending_entry_exn id with
       | { exact_attempt = Rule_types.Exact_unbound; _ } -> ()
       | _ -> Alcotest.fail "failed exact binding persistence mutated memory")
;;

let test_exact_attempt_staged_durability_and_idempotent_rewrite () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let prepare label =
         let id =
           submit
             ~base_path
             ~keeper_name:("queue-exact-staged-" ^ label)
             ~input:(`Assoc [ "request", `String label ])
         in
         check_update
           ("mark " ^ label ^ " pending")
           true
           (AQ.mark_summary_pending ~id);
         id, exact_identity id
       in
       let assert_status label id expected =
         match pending_entry_exn id with
         | { exact_attempt = Rule_types.Exact_bound { status; _ }; _ } ->
           Alcotest.(check string)
             label
             expected
             (Rule_types.exact_attempt_status_to_string status)
         | _ -> Alcotest.failf "%s did not retain an exact binding" label
       in
       let resolved_id =
         submit
           ~base_path
           ~keeper_name:"queue-exact-staged-resolved"
           ~input:(`Assoc [ "request", `String "resolved" ])
       in
       (match
          AQ.resolve_with_policy
            ~base_path
            ~id:resolved_id
            ~decision:Rule_types.Decision.Approve
            ~source:Rule_types.Human_operator
            ()
        with
        | Ok _ -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       let bind_id, bind_identity = prepare "bind" in
       check_visible_update
         "visible bind"
         true
         (run_exact_transition_with_writer
            AQ.For_testing.bind_summary_exact_attempt_with_writer
            ~writer:visible_after_rename_writer
            bind_identity);
       assert_status "visible bind memory" bind_id "dispatch_uncertain";
       check_exact_update
         "idempotent bind confirms durability"
         false
         (run_exact_transition AQ.bind_summary_exact_attempt bind_identity);
       let before_id, before_identity = prepare "before-rename" in
       let revision_before_failure =
         AQ.store_revision_for_workspace ~base_path
       in
       (match
          run_exact_transition_with_writer
            AQ.For_testing.bind_summary_exact_attempt_with_writer
            ~writer:before_rename_writer
            before_identity
        with
        | Error (Masc.Keeper_approval_queue_result.Exact_attempt_storage_error _) -> ()
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
        | Ok _ -> Alcotest.fail "pre-rename binding failure reported success");
         Alcotest.(check bool)
           "runtime write failure advances queue authority"
           true
           (AQ.store_revision_for_workspace ~base_path
            > revision_before_failure);
         (match AQ.list_pending_entries_for_workspace ~base_path with
          | Error _ -> ()
         | Ok _ ->
            Alcotest.fail
              "runtime write failure did not latch workspace unavailable");
         (match
            AQ.submit_pending ~origin:Keeper_approval_origin.unavailable
              ~base_path
              ~keeper_name:"queue-exact-staged-before-rename"
              ~tool_name:"fs_write"
              ~call_summary:None
              ~input:(`Assoc [ "request", `String "before-rename" ])
              ()
          with
          | Error _ -> ()
          | Ok _ ->
            Alcotest.fail
              "unavailable queue reported a duplicate submission as success");
         (match
            AQ.resolve_with_policy
              ~base_path
              ~id:resolved_id
              ~decision:Rule_types.Decision.Approve
              ~source:Rule_types.Human_operator
              ()
          with
          | Error (AQ.Persistence_failed _) -> ()
          | Error error -> Alcotest.fail (AQ.resolve_error_to_string error)
          | Ok _ ->
            Alcotest.fail
              "unavailable queue delivered a stale resolution as success");
         AQ.For_testing.reset_runtime_state ();
         ignore (install_exn ~base_path);
         (match pending_entry_exn before_id with
          | { exact_attempt = Rule_types.Exact_unbound; _ } -> ()
          | _ -> Alcotest.fail "pre-rename failure mutated exact binding memory");
         let cancel_before_id, cancel_before_identity =
           prepare "cancel-before-rename"
         in
         let cancellation_payload =
           Failure ("injected cancellation before rename: " ^ cancel_before_id)
         in
         let cancellation_backtrace = Printexc.get_callstack 32 in
         (match
            run_exact_transition_with_writer
              AQ.For_testing.bind_summary_exact_attempt_with_writer
              ~writer:
                (before_rename_cancellation_writer
                   ~payload:cancellation_payload
                   ~backtrace:cancellation_backtrace)
              cancel_before_identity
          with
          | exception Eio.Cancel.Cancelled observed_payload ->
            let observed_backtrace = Printexc.get_raw_backtrace () in
            Alcotest.(check bool)
              "pre-rename cancellation payload preserved"
              true
              (observed_payload == cancellation_payload);
            let expected_backtrace =
              Printexc.raw_backtrace_to_string cancellation_backtrace
            in
            let observed_backtrace =
              Printexc.raw_backtrace_to_string observed_backtrace
            in
            Alcotest.(check bool)
              "pre-rename cancellation backtrace preserved"
              true
              (String.starts_with
                 ~prefix:expected_backtrace
                 observed_backtrace)
          | Error error ->
            Alcotest.failf
              "pre-rename cancellation became an exact error: %s"
              (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
          | Ok _ ->
            Alcotest.fail "pre-rename cancellation reported a write outcome");
         (match pending_entry_exn cancel_before_id with
          | { exact_attempt = Rule_types.Exact_unbound; _ } -> ()
          | _ -> Alcotest.fail "pre-rename cancellation mutated exact memory");
         let cancel_after_id, cancel_after_identity =
           prepare "cancel-after-rename"
         in
         check_visible_update
           "post-rename cancellation is visible"
           true
           (run_exact_transition_with_writer
              AQ.For_testing.bind_summary_exact_attempt_with_writer
              ~writer:visible_after_rename_cancellation_writer
              cancel_after_identity);
         assert_status
           "post-rename cancellation converges memory"
           cancel_after_id
           "dispatch_uncertain";
       let release_id, release_identity = prepare "release" in
       check_exact_update
         "bind release fixture"
         true
         (run_exact_transition AQ.bind_summary_exact_attempt release_identity);
       check_visible_update
         "visible release"
         true
         (run_exact_transition_with_writer
            AQ.For_testing.release_summary_exact_attempt_before_dispatch_with_writer
            ~writer:visible_after_rename_writer
            release_identity);
       assert_status
         "visible release memory"
         release_id
         "released_before_dispatch";
       check_exact_update
         "idempotent release confirms durability"
         false
         (run_exact_transition
            AQ.release_summary_exact_attempt_before_dispatch
            release_identity);
       check_exact_update
         "typed release uncertainty terminalization"
         true
         (quarantine_exact
            release_identity
            Rule_types.Exact_terminal_persistence_failure);
       assert_status "release terminal memory" release_id "quarantined";
       let terminalize_released label cause =
         let id, identity = prepare label in
         check_exact_update
           ("bind " ^ label)
           true
           (run_exact_transition
              AQ.bind_summary_exact_attempt
              identity);
         check_exact_update
           ("release " ^ label)
           true
           (run_exact_transition
              AQ.release_summary_exact_attempt_before_dispatch
              identity);
         check_exact_update
           ("quarantine " ^ label)
           true
           (quarantine_exact identity cause);
         match pending_entry_exn id with
         | { exact_attempt =
               Rule_types.Exact_bound
                 { status = Rule_types.Exact_quarantined actual; _ }
           ; _
           } when actual = cause ->
           ()
         | _ ->
           Alcotest.failf
             "%s did not retain its exact quarantine cause"
             label
       in
       terminalize_released
         "release-cancellation"
         Rule_types.Exact_cancellation;
       terminalize_released
         "release-flow-execution-failed"
         Rule_types.Exact_flow_execution_failed;
       terminalize_released
         "release-domain-invalid-output"
         Rule_types.Exact_domain_invalid_output;
       terminalize_released
         "release-attempt-replay"
         Rule_types.Exact_attempt_replay;
       let quarantine_id, quarantine_identity = prepare "quarantine" in
       check_exact_update
         "bind quarantine fixture"
         true
         (run_exact_transition AQ.bind_summary_exact_attempt quarantine_identity);
       check_visible_update
         "visible quarantine"
         true
         (AQ.For_testing.quarantine_summary_exact_attempt_with_writer
            ~save_file_atomic_strict_staged:visible_after_rename_writer
            ~id:quarantine_identity.approval_id_arg
            ~input_hash:quarantine_identity.input_hash_arg
            ~sequence:quarantine_identity.sequence_arg
            ~slot_id:quarantine_identity.slot_id_arg
            ~call_id:quarantine_identity.call_id_arg
            ~plan_fingerprint:quarantine_identity.plan_fingerprint_arg
            ~request_body_sha256:quarantine_identity.request_body_sha256_arg
            ~cause:Rule_types.Exact_flow_execution_failed);
       assert_status
         "visible quarantine memory"
         quarantine_id
         "quarantined";
       check_exact_update
         "idempotent quarantine confirms durability"
         false
         (quarantine_exact
            quarantine_identity
            Rule_types.Exact_flow_execution_failed);
       let complete_id, complete_identity = prepare "complete" in
       check_exact_update
         "bind completion fixture"
         true
         (run_exact_transition AQ.bind_summary_exact_attempt complete_identity);
       let summary = exact_summary complete_identity.call_id_arg in
       check_visible_update
         "visible completion"
         true
         (AQ.For_testing.complete_summary_exact_attempt_with_writer
            ~save_file_atomic_strict_staged:visible_after_rename_writer
            ~id:complete_identity.approval_id_arg
            ~input_hash:complete_identity.input_hash_arg
            ~sequence:complete_identity.sequence_arg
            ~slot_id:complete_identity.slot_id_arg
            ~call_id:complete_identity.call_id_arg
            ~plan_fingerprint:complete_identity.plan_fingerprint_arg
            ~request_body_sha256:complete_identity.request_body_sha256_arg
            ~summary);
       assert_status "visible completion memory" complete_id "completed";
       check_exact_update
         "idempotent completion confirms durability"
         false
         (complete_exact complete_identity summary))
;;

let test_exact_completed_restart_requires_fsync_confirmation () =
  let base_path = temp_dir () in
  let keeper_name = "queue-exact-restart-fsync" in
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
           ~input:(`Assoc [ "request", `String "restart-fsync" ])
       in
       check_update "mark exact restart pending" true (AQ.mark_summary_pending ~id);
       let identity = exact_identity id in
       check_exact_update
         "bind exact restart identity"
         true
         (run_exact_transition AQ.bind_summary_exact_attempt identity);
       let summary = exact_summary identity.call_id_arg in
       check_exact_update
         "complete exact restart summary"
         true
         (complete_exact identity summary);
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let observed_calls = ref 0 in
       let injected_completion write_outcome
             ~id:actual_id
             ~input_hash
             ~sequence
             ~slot_id
             ~call_id
             ~plan_fingerprint
             ~request_body_sha256
             ~summary:(actual_summary : Rule_types.hitl_context_summary)
         =
         incr observed_calls;
         Alcotest.(check string) "recovery approval identity" id actual_id;
         Alcotest.(check string)
           "recovery input identity"
           identity.input_hash_arg
           input_hash;
         Alcotest.(check int)
           "recovery sequence identity"
           identity.sequence_arg
           sequence;
         Alcotest.(check string)
           "recovery slot identity"
           identity.slot_id_arg
           slot_id;
         Alcotest.(check string)
           "recovery call identity"
           identity.call_id_arg
           call_id;
         Alcotest.(check string)
           "recovery plan identity"
           identity.plan_fingerprint_arg
           plan_fingerprint;
         Alcotest.(check string)
           "recovery body identity"
           identity.request_body_sha256_arg
           request_body_sha256;
         Alcotest.(check string)
           "recovery summary identity"
           summary.model_run_id
           actual_summary.model_run_id;
         Ok { Masc.Keeper_approval_queue_result.changed = false; write_outcome }
       in
       let deterministic_report =
         Gate.For_testing.resume_persisted_auto_judges_with_exact_completion
           ~complete_summary_exact_attempt:
             (fun
               ~id:_
               ~input_hash:_
               ~sequence:_
               ~slot_id:_
               ~call_id:_
               ~plan_fingerprint:_
               ~request_body_sha256:_
               ~summary:_ ->
              Error
                (Masc.Keeper_approval_queue_result.Exact_attempt_rejected
                   (Masc.Keeper_approval_queue_result.Exact_attempt_content_conflict id)))
           ~base_path
       in
       (match deterministic_report.failures with
        | [ { Gate.code =
                Gate.Resume_completion_rejected
                  Gate.Completion_content_conflict
            ; _
            } ] ->
          ()
        | _ ->
          Alcotest.fail
            "deterministic completion rejection lost its typed recovery code");
       (match AQ.For_testing.get_pending_entry_unchecked ~id with
        | Some { summary_attempt_disposition = Rule_types.Summary_attempt_settled; _ } ->
          ()
        | _ ->
          Alcotest.fail
            "deterministic completion rejection changed durable disposition");
       let visible_report =
         Gate.For_testing.resume_persisted_auto_judges_with_exact_completion
           ~complete_summary_exact_attempt:
             (injected_completion
                (Masc.Keeper_approval_queue_result.Visible_sync_unconfirmed
                   "injected recovery parent sync failure"))
           ~base_path
       in
       Alcotest.(check int) "visible recovery candidate" 1 visible_report.requested;
       Alcotest.(check int)
         "visible recovery finalizes zero"
         0
         (List.length visible_report.finalized_ids);
       Alcotest.(check int)
         "visible recovery records failure"
         1
         (List.length visible_report.failures);
       Alcotest.(check bool) "visible recovery keeps pending" true
         (Option.is_some (AQ.For_testing.get_pending_entry_unchecked ~id));
       let error_report =
         Gate.For_testing.resume_persisted_auto_judges_with_exact_completion
           ~complete_summary_exact_attempt:
             (fun
               ~id:_
               ~input_hash:_
               ~sequence:_
               ~slot_id:_
               ~call_id:_
               ~plan_fingerprint:_
               ~request_body_sha256:_
               ~summary:_ ->
              Error
                (Masc.Keeper_approval_queue_result.Exact_attempt_storage_error
                   { path = "injected"; reason = "before rename" }))
           ~base_path
       in
       Alcotest.(check int)
         "error recovery finalizes zero"
         0
         (List.length error_report.finalized_ids);
       Alcotest.(check int)
         "error recovery records failure"
         1
         (List.length error_report.failures);
       Alcotest.(check bool) "error recovery keeps pending" true
         (Option.is_some (AQ.For_testing.get_pending_entry_unchecked ~id));
       let durable_report = Gate.resume_persisted_auto_judges ~base_path in
       Alcotest.(check (list string))
         "fsync-confirmed recovery finalizes once"
         [ id ]
         durable_report.finalized_ids;
       Alcotest.(check int)
         "fsync-confirmed recovery has no failure"
         0
         (List.length durable_report.failures);
       Alcotest.(check int)
         "injected exact identity confirmations"
         1
         !observed_calls;
       Alcotest.(check bool) "durable recovery removes pending" true
         (Option.is_none (AQ.For_testing.get_pending_entry_unchecked ~id));
       let resolution =
         durable_resolution_opt ~base_path ~keeper_name ~approval_id:id
         |> require_some "fsync-confirmed recovery did not finalize"
       in
       drop_resolution ~base_path ~keeper_name resolution)
;;

let test_current_snapshot_rejects_unbound_available_summary () =
  let base_path = temp_dir () in
  let keeper_name = "queue-recovered-exact-unbound" in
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
           ~input:(`Assoc [ "request", `String "recovered-unbound" ])
       in
       check_update
         "mark recovered-unbound summary pending"
         true
         (AQ.mark_summary_pending ~id);
       let entry = pending_entry_exn id in
       (match
          AQ.mark_summary_attempt_identity_unbound
            ~base_path
            ~id
            ~input_hash:entry.input_hash
            ~sequence:entry.sequence
        with
        | Ok changed ->
          Alcotest.(check bool)
            "persist identity-unbound disposition"
            true
            changed
        | Error error ->
          Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error));
       let summary = exact_summary "recovered-unbound-call" in
       let snapshot =
         match read_pending_snapshot ~base_path with
         | `Assoc fields ->
           let pending =
             match List.assoc_opt "pending" fields with
             | Some (`List entries) ->
               List.map
                 (function
                   | `Assoc entry_fields as entry_json ->
                     if
                       List.assoc_opt "id" entry_fields
                       = Some (`String id)
                     then
                       `Assoc
                         (("summary_status",
                            Rule_types.summary_status_to_yojson
                              (Rule_types.Summary_available summary))
                          :: List.remove_assoc "summary_status" entry_fields)
                     else entry_json
                   | entry_json -> entry_json)
                 entries
             | _ -> Alcotest.fail "pending snapshot omitted its pending rows"
           in
           `Assoc
             (("pending", `List pending) :: List.remove_assoc "pending" fields)
         | _ -> Alcotest.fail "pending snapshot root was not an object"
       in
       write_pending_snapshot ~base_path snapshot;
       let original = read_pending_snapshot_bytes ~base_path in
       AQ.For_testing.reset_runtime_state ();
       (match AQ.install_persistence ~base_path with
        | Error (Masc.Keeper_approval_queue_result.Install_storage_failed _) -> ()
        | Ok _ ->
          Alcotest.fail
            "current snapshot installed Exact_unbound with an available summary");
       Alcotest.(check string)
         "rejected current snapshot is preserved"
         original
         (read_pending_snapshot_bytes ~base_path))
;;

let test_blocked_disposition_requires_operator_rearm_before_bind () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let id =
         submit
           ~base_path
           ~keeper_name:"queue-blocked-bind"
           ~input:(`String "blocked-bind")
       in
       check_update
         "mark blocked bind pending"
         true
         (AQ.mark_summary_pending ~id);
       let entry = pending_entry_exn id in
       (match
          AQ.mark_summary_attempt_identity_unbound
            ~base_path
            ~id
            ~input_hash:entry.input_hash
            ~sequence:entry.sequence
        with
        | Ok true -> ()
        | Ok false -> Alcotest.fail "identity-unbound disposition was not stored"
        | Error error ->
          Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error));
       let identity =
         exact_identity
           ~slot_id:"slot-blocked-bind"
           ~call_id:"call-blocked-bind"
           id
       in
       (match run_exact_transition AQ.bind_summary_exact_attempt identity with
        | Error
            (Masc.Keeper_approval_queue_result.Exact_attempt_rejected
               (Masc.Keeper_approval_queue_result.Exact_attempt_disposition_conflict
                  { disposition = Rule_types.Summary_attempt_identity_unbound; _ })) ->
          ()
        | Error error ->
          Alcotest.fail
            ("blocked bind returned the wrong rejection: "
             ^ Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
        | Ok _ ->
          Alcotest.fail "blocked disposition bound without operator rearm");
       let entry = pending_entry_exn id in
       (match
          AQ.reserve_summary_attempt_retry
            ~base_path
            ~id
            ~input_hash:entry.input_hash
            ~sequence:entry.sequence
            ~expected_exact_attempt:entry.exact_attempt
            ~expected_disposition:entry.summary_attempt_disposition
            ~requested_by:"operator:test"
        with
        | Ok true -> ()
        | Ok false -> Alcotest.fail "operator rearm did not change blocked row"
        | Error error ->
          Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error));
       let reserved_entry = pending_entry_exn id in
       check_rearm
         "in-flight start reservation cannot be reserved again"
         false
         (reserve_retry_exact ~base_path reserved_entry);
       (match
          AQ.mark_summary_attempt_identity_unbound
            ~base_path
            ~id
            ~input_hash:reserved_entry.input_hash
            ~sequence:reserved_entry.sequence
        with
        | Ok true -> ()
        | Ok false ->
          Alcotest.fail
            "pre-bind start reservation did not settle identity-unbound"
        | Error error ->
          Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error));
       let retryable_entry = pending_entry_exn id in
       check_rearm
         "pre-bind terminal failure restores explicit retryability"
         true
         (reserve_retry_exact ~base_path retryable_entry);
       (match AQ.For_testing.get_pending_entry_unchecked ~id with
        | Some
            { summary_status = Rule_types.Summary_pending
            ; exact_attempt = Rule_types.Exact_unbound
            ; summary_attempt_disposition =
                Rule_types.Summary_attempt_pre_worker_unavailable
                  { reason_code = Rule_types.Summary_pre_worker_start_reserved
                  ; operator_detail
                  }
            ; _
            }
          when
            String.equal
              operator_detail
              Masc.Keeper_approval_queue_result.summary_attempt_start_reserved_operator_detail ->
          ()
        | Some _ ->
          Alcotest.fail
            "operator retry persisted an intermediate ready disposition"
        | None -> Alcotest.fail "operator retry removed the pending row");
       check_exact_update
         "rearmed disposition permits one exact bind"
         true
         (run_exact_transition AQ.bind_summary_exact_attempt identity);
       reject_and_cleanup ~base_path id)
;;

let test_orphaned_start_reservation_reclaims_to_ready () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let id =
         submit
           ~base_path
           ~keeper_name:"queue-orphan-start"
           ~input:(`String "orphan-start")
       in
       check_update
         "mark orphan-start pending"
         true
         (AQ.mark_summary_pending ~id);
       let entry = pending_entry_exn id in
       (* Reserve the worker start exactly as [reserve_pre_worker_start] does, then
          treat a hard restart as leaving the durable row stranded: the in-memory
          settle to identity-unbound never ran. *)
       (match
          AQ.mark_summary_attempt_pre_worker_unavailable
            ~base_path
            ~id
            ~input_hash:entry.input_hash
            ~sequence:entry.sequence
            ~reason_code:Rule_types.Summary_pre_worker_start_reserved
            ~operator_detail:Masc.Keeper_approval_queue_result.summary_attempt_start_reserved_operator_detail
        with
        | Ok true -> ()
        | Ok false -> Alcotest.fail "start reservation was not stored"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error));
       let reserved = pending_entry_exn id in
       (match
          AQ.release_orphaned_start_reservation
            ~base_path
            ~id
            ~input_hash:reserved.input_hash
            ~sequence:reserved.sequence
        with
        | Ok true -> ()
        | Ok false ->
          Alcotest.fail "orphaned start reservation was not reclaimed"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error));
       (match AQ.For_testing.get_pending_entry_unchecked ~id with
        | Some
            { summary_status = Rule_types.Summary_pending
            ; exact_attempt = Rule_types.Exact_unbound
            ; summary_attempt_disposition = Rule_types.Summary_attempt_ready
            ; _
            } ->
          ()
        | Some _ ->
          Alcotest.fail "reclaim did not restore the ready disposition"
        | None -> Alcotest.fail "reclaim removed the pending row");
       (* A ready row is not a start reservation: a second reclaim is a no-op and
          never disturbs a row it should not own. *)
       let ready = pending_entry_exn id in
       (match
          AQ.release_orphaned_start_reservation
            ~base_path
            ~id
            ~input_hash:ready.input_hash
            ~sequence:ready.sequence
        with
        | Ok false -> ()
        | Ok true ->
          Alcotest.fail "reclaim touched a row that was not a start reservation"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error));
       reject_and_cleanup ~base_path id)
;;

let test_operator_recovery_skips_terminal_exact_failure () =
  let base_path = temp_dir () in
  let keeper_name = "queue-summary-operator-recovery" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let quarantined_id =
         submit ~base_path ~keeper_name ~input:(`String "quarantined")
       in
       check_update
         "mark exact failure pending"
         true
         (AQ.mark_summary_pending ~id:quarantined_id);
       let quarantined_identity =
         exact_identity
           ~slot_id:"slot-quarantined"
           ~call_id:"call-quarantined"
           quarantined_id
       in
       check_exact_update
         "bind terminal exact failure"
         true
         (run_exact_transition
            AQ.bind_summary_exact_attempt
            quarantined_identity);
       check_exact_update
         "quarantine terminal exact failure"
         true
         (quarantine_exact
            quarantined_identity
            Rule_types.Exact_flow_execution_failed);
       check_rearm
         "explicit operator action cannot reopen exact quarantine"
         false
         (reserve_retry_exact ~base_path (pending_entry_exn quarantined_id));
       (match AQ.For_testing.get_pending_entry_unchecked ~id:quarantined_id with
        | Some
            { summary_status = Rule_types.Summary_failed _
            ; exact_attempt =
                Rule_types.Exact_bound
                  { status =
                      Rule_types.Exact_quarantined Rule_types.Exact_flow_execution_failed
                  ; _
                  }
            ; _
            } ->
          ()
        | Some _ | None ->
          Alcotest.fail "bulk recovery changed a terminal exact quarantine");
       reject_and_cleanup ~base_path quarantined_id)
;;

let test_summary_owner_retirement_is_atomic_and_owner_scoped () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let pending keeper_name value =
         let id =
           submit
             ~base_path
             ~keeper_name
             ~input:(`String value)
         in
         check_update
           "mark pending"
           true
           (AQ.mark_summary_pending ~id);
         id
       in
       let owner = "retirement-blocked" in
       let bound = pending owner "bound" in
       let sibling = pending owner "sibling" in
       let retirable = pending "retirement-unbound" "retire" in
       check_exact_update
         "bind blocker"
         true
         (run_exact_transition
            AQ.bind_summary_exact_attempt
            (exact_identity ~slot_id:"slot" ~call_id:"call" bound));
       (match
          AQ.retire_summary_owner
            ~base_path
            ~keeper_name:owner
            ~reason:"retired"
        with
        | Error
            (Masc.Keeper_approval_queue_result.Summary_owner_retirement_exact_attempt_unsettled _) ->
          ()
        | Error error ->
          Alcotest.fail
            (Masc.Keeper_approval_queue_result.summary_owner_retirement_error_to_string error)
        | Ok _ -> Alcotest.fail "bound owner retirement succeeded");
       (match AQ.For_testing.get_pending_entry_unchecked ~id:bound with
        | Some
            { summary_status = Rule_types.Summary_pending
            ; exact_attempt = Rule_types.Exact_bound binding
            ; _
            } ->
          Alcotest.(check string)
            "bound call unchanged"
            "call"
            binding.call_id
        | Some _ | None ->
          Alcotest.fail "bound entry changed on failed retirement");
       (match AQ.For_testing.get_pending_entry_unchecked ~id:sibling with
        | Some { summary_status = Rule_types.Summary_pending; _ } -> ()
        | Some _ | None ->
          Alcotest.fail "blocked retirement partially mutated");
       (match
          AQ.retire_summary_owner
            ~base_path
            ~keeper_name:"retirement-unbound"
            ~reason:"retired"
        with
        | Error error ->
          Alcotest.fail
            (Masc.Keeper_approval_queue_result.summary_owner_retirement_error_to_string error)
        | Ok ids ->
          Alcotest.(check (list string))
            "retired ids"
            [ retirable ]
            ids);
       match AQ.For_testing.get_pending_entry_unchecked ~id:retirable with
       | Some
           { summary_status = Rule_types.Summary_failed { reason = "retired" }
           ; _
           } ->
         ()
       | Some _ | None ->
         Alcotest.fail "pending summary was not terminalized")
;;

let test_dashboard_resolve_rejects_cross_workspace_approval () =
  let base_a = temp_dir () in
  let base_b = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_a;
      cleanup_dir base_b)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path:base_a);
       let approval_id =
         submit
           ~base_path:base_a
           ~keeper_name:"queue-resolve-base-a"
           ~input:(`Assoc [ "request", `String "base-a" ])
       in
       ignore (install_exn ~base_path:base_b);
       let resolve ~decision ~remember_rule =
         Server_dashboard_http.dashboard_gate_resolve_http_json
           ~base_path:base_b
           ~reviewer:(dashboard_reviewer "operator-b")
           ~args:
             (`Assoc
                 [ "id", `String approval_id
                 ; "decision", `String decision
                 ; "reason", `String "cross-workspace probe"
                 ; "remember_rule", `Bool remember_rule
                 ]) ()
       in
       List.iter
         (fun (decision, remember_rule) ->
            match resolve ~decision ~remember_rule with
            | Error
                (Server_dashboard_http.Gone
                   (AQ.Not_found missing_id)) ->
              Alcotest.(check string)
                "cross-workspace id is indistinguishable from missing"
                approval_id
                missing_id
            | Error error ->
              Alcotest.fail
                (Server_dashboard_http.approval_resolve_http_error_to_string error)
            | Ok _ -> Alcotest.fail "workspace B resolved workspace A approval")
         [ "approve", true; "reject", false ];
       Alcotest.(check bool)
         "source approval remains pending"
         true
         (Option.is_some (AQ.For_testing.get_pending_entry_unchecked ~id:approval_id));
       List.iter
         (fun base_path ->
            Alcotest.(check bool)
              "cross-workspace resolve did not persist a rule"
              false
              (Sys.file_exists
                 (AQ.For_testing.always_allowed_store_path ~base_path)))
         [ base_a; base_b ];
       ignore (install_exn ~base_path:base_a);
       reject_and_cleanup ~base_path:base_a approval_id)
;;

let test_malformed_snapshot_fails_install_and_is_observed () =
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
            ; "pending", `String "malformed-pending-array"
            ; "deliveries", `List []
            ]);
       let before =
         Masc.Otel_metric_store.metric_value_or_zero
           Masc.Otel_metric_store.metric_persistence_read_drops
           ~labels:[ "surface", "keeper_gate_pending"; "reason", "invalid_payload" ]
           ()
       in
       (match AQ.install_persistence ~base_path with
        | Ok _ -> Alcotest.fail "malformed snapshot must not install"
       | Error (Masc.Keeper_approval_queue_result.Install_storage_failed _) -> ()
        );
       Alcotest.(check bool)
         "failed install leaves workspace unavailable"
         true
         (Result.is_error
            (AQ.list_pending_entries_for_workspace ~base_path));
       (match
          AQ.submit_pending ~origin:Keeper_approval_origin.unavailable
            ~keeper_name:"queue-invalid-store"
            ~tool_name:"external-effect"
            ~call_summary:None
            ~input:(`Assoc [ "target", `String "must-not-overwrite" ])
            ~base_path
            ()
        with
        | Error _ -> ()
        | Ok _ -> Alcotest.fail "an invalid installed store must remain unavailable");
       let persisted = read_pending_snapshot_file ~base_path in
       Alcotest.(check bool) "invalid store is not overwritten" true
         (Yojson.Safe.equal
            persisted
            (`Assoc
               [ "version", `Int 14
               ; "generation", `Int 1
               ; "next_sequence", `Int 1
               ; "pending", `String "malformed-pending-array"
               ; "deliveries", `List []
               ]));
       let after =
         Masc.Otel_metric_store.metric_value_or_zero
           Masc.Otel_metric_store.metric_persistence_read_drops
           ~labels:[ "surface", "keeper_gate_pending"; "reason", "invalid_payload" ]
           ()
       in
       Alcotest.(check bool) "malformed snapshot observed" true (after -. before >= 1.0))
;;

let test_partial_pending_snapshot_preserves_readable_entries () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let approval_id =
         submit
           ~base_path
           ~keeper_name:"queue-partial-read"
           ~input:(`Assoc [ "request", `String "readable" ])
       in
       check_update
         "mark readable entry pending"
         true
         (AQ.mark_summary_pending ~id:approval_id);
       check_exact_update
         "bind readable entry before restart"
         true
         (run_exact_transition AQ.bind_summary_exact_attempt (exact_identity approval_id));
       let snapshot =
         match read_pending_snapshot ~base_path with
         | `Assoc fields ->
           (match List.assoc_opt "pending" fields with
            | Some (`List entries) ->
              `Assoc
                ( ("pending", `List (entries @ [ `String "malformed-entry" ]))
                  :: List.remove_assoc "pending" fields )
            | _ -> Alcotest.fail "pending snapshot array expected")
         | _ -> Alcotest.fail "pending snapshot object expected"
       in
       write_pending_snapshot ~base_path snapshot;
       let original = read_pending_snapshot_bytes ~base_path in
       AQ.For_testing.reset_runtime_state ();
       let before =
         Masc.Otel_metric_store.metric_value_or_zero
           Masc.Otel_metric_store.metric_persistence_read_drops
           ~labels:[ "surface", "keeper_gate_pending"; "reason", "invalid_payload" ]
           ()
       in
       let report = install_exn ~base_path in
       Alcotest.(check int) "one valid pending entry installed" 1 report.loaded_pending;
       let entries, read_errors =
         require_ok
           "partial pending list"
           (AQ.list_pending_entries_with_read_errors_for_workspace ~base_path)
       in
       (match entries with
        | [ entry ] ->
          Alcotest.(check string) "valid entry remains visible" approval_id entry.id;
          (match entry.exact_attempt with
           | Rule_types.Exact_bound
               { status = Rule_types.Exact_restart_quarantined; _ } -> ()
           | Rule_types.Exact_unbound
           | Rule_types.Exact_bound
               { status =
                   (Rule_types.Exact_dispatch_uncertain
                   | Rule_types.Exact_released_before_dispatch
                   | Rule_types.Exact_released_recovery_required
                   | Rule_types.Exact_quarantined _
                   | Rule_types.Exact_completed)
               ; _
               } ->
             Alcotest.fail "readable entry was not classified on restart")
        | _ -> Alcotest.fail "expected exactly one readable pending entry");
       Alcotest.(check int)
         "one pending entry read error is exposed"
         1
         (List.length read_errors);
       (match
          AQ.submit_pending ~origin:Keeper_approval_origin.unavailable
            ~keeper_name:"queue-partial-read"
            ~tool_name:"external-effect"
            ~call_summary:None
            ~input:(`Assoc [ "target", `String "must-not-overwrite" ])
            ~base_path
            ()
        with
        | Error _ -> ()
        | Ok _ -> Alcotest.fail "partially readable store must remain unavailable");
       Alcotest.(check string)
         "read errors veto rewriting even when restart classification changed"
         original
         (read_pending_snapshot_bytes ~base_path);
       let after =
         Masc.Otel_metric_store.metric_value_or_zero
           Masc.Otel_metric_store.metric_persistence_read_drops
           ~labels:[ "surface", "keeper_gate_pending"; "reason", "invalid_payload" ]
           ()
       in
       Alcotest.(check bool) "partial entry error observed" true (after -. before >= 1.0))
;;

(* A pending snapshot written under any other [version] is refused with the
   operator reset message, which names the stored version and the current one
   ([Keeper_approval_queue_codec.pending_store_version], 14). The file is left
   byte-for-byte for the operator. *)
let check_pending_version_refused ~version =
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
            [ "version", `Int version
            ; "pending", `List []
            ; "deliveries", `List []
            ]);
       let original = read_pending_snapshot_bytes ~base_path in
       (match AQ.install_persistence ~base_path with
        | Ok _ -> Alcotest.fail "unsupported version must fail install"
        | Error
            (Masc.Keeper_approval_queue_result.Install_storage_failed { reason; _ }) ->
          Alcotest.(check string)
            "the refusal names the stored version and the current one"
            (Printf.sprintf
               "gate_pending.version %d is unsupported (current 14); reset \
                runtime state before restarting MASC"
               version)
            reason);
       let store_path = AQ.For_testing.pending_store_path ~base_path in
       Alcotest.(check bool) "original remains for operator reset" true
         (Sys.file_exists store_path);
       let preserved = read_pending_snapshot_bytes ~base_path in
       Alcotest.(check string) "content preserved byte-for-byte" original preserved)
;;

let test_unsupported_version_snapshot_requires_runtime_reset () =
  check_pending_version_refused ~version:8
;;

(* The previous format, 13, is refused the same way. *)
let test_previous_version_snapshot_requires_runtime_reset () =
  check_pending_version_refused ~version:13
;;

(* The durable snapshot of a store holding one pending entry with an
   observation, as the current code writes it, and that entry's JSON. A v10
   store is this shape with [version] 10 and no [refusal_kind]. *)
let snapshot_with_one_observed_entry ~base_path =
  ignore (install_exn ~base_path);
  ensure_keeper_exists ~base_path ~keeper_name:"queue-v10";
  let refusal : Rule_types.observed_refusal =
    { observed_refusal_kind = Rule_types.Setup_failed
    ; observed_status = Rule_types.Observed_exit 127
    ; observed_stderr = ""
    ; observed_stderr_omitted_bytes = 0
    }
  in
  (match
     AQ.submit_pending ~origin:Keeper_approval_origin.unavailable
       ~keeper_name:"queue-v10"
       ~tool_name:"external-effect"
       ~call_summary:None
       ~input:(`Assoc [ "argv", `List [ `String "touch"; `String "w" ] ])
       ~base_path
       ~observation:refusal
       ()
   with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error));
  let snapshot = read_pending_snapshot ~base_path in
  let entry =
    match Yojson.Safe.Util.member "pending" snapshot with
    | `List [ entry ] -> entry
    | _ -> Alcotest.fail "expected exactly one pending entry"
  in
  AQ.For_testing.reset_runtime_state ();
  snapshot, entry
;;

let map_fields f = function
  | `Assoc fields -> `Assoc (f fields)
  | json -> Alcotest.failf "expected an object, got %s" (Yojson.Safe.to_string json)
;;

(* The entry as a store written before [refusal_kind] existed holds it. *)
let without_refusal_kind entry =
  map_fields
    (List.map (fun (key, value) ->
       if String.equal key "observation"
       then key, map_fields (List.remove_assoc "refusal_kind") value
       else key, value))
    entry
;;

let write_log_row ~base_path row =
  Out_channel.with_open_text (AQ.For_testing.pending_log_path ~base_path) (fun channel ->
    output_string channel (Yojson.Safe.to_string row ^ "\n"))
;;

(* A v10 store is refused by its version before any row is decoded. Its
   observations carry no refusal_kind, and its log rows would otherwise be
   decoded one by one and fail the whole load on the first such row; the
   version check names the reset instead. *)
let test_v10_store_requires_runtime_reset_before_rows_are_read () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       let snapshot, entry = snapshot_with_one_observed_entry ~base_path in
       let v10_entry = without_refusal_kind entry in
       let generation = Yojson.Safe.Util.(member "generation" snapshot |> to_int) in
       let next_sequence = Yojson.Safe.Util.(member "next_sequence" snapshot |> to_int) in
       write_pending_snapshot
         ~base_path
         (map_fields
            (List.map (fun (key, value) ->
               match key with
               | "version" -> key, `Int 10
               | "pending" -> key, `List [ v10_entry ]
               | _ -> key, value))
            snapshot);
       write_log_row
         ~base_path
         (`Assoc
            [ "kind", `String "pending_upsert"
            ; "generation", `Int generation
            ; "next_sequence", `Int next_sequence
            ; "entry", v10_entry
            ]);
       match AQ.install_persistence ~base_path with
       | Ok _ -> Alcotest.fail "a v10 store must fail install"
       | Error
           (Masc.Keeper_approval_queue_result.Install_storage_failed
             { reason =
                 "gate_pending.version 10 is unsupported (current 14); reset \
                  runtime state before restarting MASC"
             ; _
             }) ->
         Alcotest.(check bool) "the log is left for the operator reset" true
           (Sys.file_exists (AQ.For_testing.pending_log_path ~base_path))
       | Error error ->
         Alcotest.failf
           "a v10 store returned the wrong error: %s"
           (Masc.Keeper_approval_queue_result.install_error_to_string error))
;;

(* At the current version, an observation without refusal_kind is refused
   rather than read with a guessed kind: the snapshot validation names the
   field, and a log row carrying it fails the load. *)
let test_a_current_row_without_refusal_kind_is_refused () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       let snapshot, entry = snapshot_with_one_observed_entry ~base_path in
       let stripped = without_refusal_kind entry in
       let with_stripped_entry =
         map_fields
           (List.map (fun (key, value) ->
              match key with
              | "pending" -> key, `List [ stripped ]
              | _ -> key, value))
           snapshot
       in
       (match Masc.Keeper_approval_queue_codec.validate_pending_snapshot ~base_path with_stripped_entry with
        | Ok () -> Alcotest.fail "a current entry without refusal_kind was accepted"
        | Error reason ->
          Alcotest.(check bool) "the refusal names the field" true
            (String_util.contains_substring reason "refusal_kind"));
       (match Masc.Keeper_approval_queue_codec.validate_pending_snapshot ~base_path snapshot with
        | Ok () -> ()
        | Error reason -> Alcotest.failf "the untouched snapshot was refused: %s" reason);
       let generation = Yojson.Safe.Util.(member "generation" snapshot |> to_int) in
       let next_sequence = Yojson.Safe.Util.(member "next_sequence" snapshot |> to_int) in
       write_pending_snapshot
         ~base_path
         (map_fields
            (List.map (fun (key, value) ->
               match key with
               | "pending" -> key, `List []
               | _ -> key, value))
            snapshot);
       write_log_row
         ~base_path
         (`Assoc
            [ "kind", `String "pending_upsert"
            ; "generation", `Int generation
            ; "next_sequence", `Int next_sequence
            ; "entry", stripped
            ]);
       match AQ.install_persistence ~base_path with
       | Ok _ -> Alcotest.fail "a log row without refusal_kind was installed"
       | Error _ -> ())
;;

let test_unreadable_snapshot_fails_closed_and_is_preserved () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       let store_path = AQ.For_testing.pending_store_path ~base_path in
       ensure_dir (Filename.dirname store_path);
       Out_channel.with_open_text store_path (fun channel ->
         output_string channel "{not-json");
       (match AQ.install_persistence ~base_path with
        | Ok _ -> Alcotest.fail "unreadable snapshot must not install"
        | Error _ -> ());
       Alcotest.(check bool) "file left in place" true
         (Sys.file_exists store_path))
;;

let test_malformed_replay_sidecar_is_scoped_and_preserved () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       ignore
         (submit
            ~base_path
            ~keeper_name:"queue-malformed-replay-sidecar"
            ~input:(`Assoc [ "target", `String "pending" ]));
       let sidecar_path =
         AQ.For_testing.replay_results_store_path ~base_path
       in
       Out_channel.with_open_text sidecar_path (fun channel ->
         output_string channel "{not-json");
       AQ.For_testing.reset_runtime_state ();
       (match AQ.install_persistence ~base_path with
        | Ok
            { loaded_pending = 1
            ; replay_projection_error = Some { path; _ }
            ; _
            } ->
          Alcotest.(check string)
            "malformed sidecar owns only the projection error path"
            sidecar_path
            path
        | Ok _ ->
          Alcotest.fail "malformed replay sidecar was not reported"
        | Error error ->
          Alcotest.fail
            ("malformed replay sidecar blocked the authorization store: "
             ^ Masc.Keeper_approval_queue_result.install_error_to_string error));
       Alcotest.(check bool)
         "malformed sidecar remains for operator repair"
         true
         (Sys.file_exists sidecar_path);
       Alcotest.(check string)
         "malformed sidecar is preserved byte-for-byte"
         "{not-json"
         (In_channel.with_open_bin sidecar_path In_channel.input_all))
;;

let test_replay_sidecar_private_roots_codec () =
  let module Codec = Masc.Keeper_approval_queue_codec in
  let module Result = Masc.Keeper_approval_queue_result in
  let reference digest preview =
    match Tool_output.make_artifact_ref ~sha256:(String.make 64 digest)
        ~bytes:3 ~preview ~mime:"application/json" with
    | Ok reference -> reference
    | Error _ -> Alcotest.fail "invalid test artifact reference"
  in
  let output_ref = reference 'a' "" in
  let private_ref = reference 'b' "private preview" in
  let sidecar outcome = `Assoc
      [ "version", `Int 1
      ; "outcomes", `List [ `Assoc
          [ "approval_id", `String "private-roots"; "outcome", outcome ] ] ] in
  let decode outcome = Codec.replay_results_of_yojson (sidecar outcome) in
  let check_evidence expected outcome =
    match decode outcome with
    | Error detail -> Alcotest.fail detail
    | Ok outcomes ->
      let evidence = match Set_util.StringMap.find "private-roots" outcomes with
        | Result.Replay_applied evidence
        | Result.Replay_applied_with_warning evidence
        | Result.Replay_failed evidence
        | Result.Replay_indeterminate evidence -> evidence in
      Alcotest.(check (list string)) "decoded private root identities" expected
        (List.map (fun (reference : Tool_output.artifact_ref) -> reference.sha256)
           evidence.retained_artifacts);
      List.iter (fun (reference : Tool_output.artifact_ref) ->
        Alcotest.(check string) "private root has no preview" "" reference.preview)
        evidence.retained_artifacts
  in
  let evidence = replay_evidence ~retained_artifacts:[ private_ref ] output_ref in
  List.iter (fun outcome ->
    let wire = Codec.resolution_replay_outcome_to_yojson outcome in
    check_evidence [ private_ref.sha256 ] wire;
    Alcotest.(check bool) "private preview is not persisted" false
      (String_util.contains_substring (Yojson.Safe.to_string wire) "private preview"))
    [ Result.Replay_applied evidence; Result.Replay_applied_with_warning evidence
    ; Result.Replay_failed evidence; Result.Replay_indeterminate evidence ];
  let old_fields =
    [ "kind", `String "applied"
    ; "output_ref", Tool_output.normalized_artifact_ref_to_json output_ref ] in
  check_evidence [] (`Assoc old_fields);
  check_evidence [] (`Assoc (old_fields @ [ "retained_artifacts", `List [] ]));
  let malformed =
    [ `Null; `String "not a reference list"; `List [ `Null ]
    ; `List [ `Assoc [ "_blob", `Assoc
          [ "sha256", `String "invalid"; "bytes", `Int 3
          ; "mime", `String "application/json"; "preview", `String "" ] ] ] ] in
  List.iter (fun retained ->
    match decode (`Assoc (old_fields @ [ "retained_artifacts", retained ])) with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail "malformed private root was silently accepted") malformed;
  match decode (`Assoc (old_fields @
      [ "retained_artifacts", `List []; "retained_artifacts", `List [] ])) with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "duplicate private roots field was accepted"
;;

let test_replay_sidecar_rejects_raw_output_wire () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let sidecar_path =
         AQ.For_testing.replay_results_store_path ~base_path
       in
       ensure_dir (Filename.dirname sidecar_path);
       Yojson.Safe.to_file
         sidecar_path
         (`Assoc
            [ "version", `Int 1
            ; ( "outcomes"
              , `List
                  [ `Assoc
                      [ "approval_id", `String "approval-raw-output"
                      ; ( "outcome"
                        , `Assoc
                            [ "kind", `String "applied"
                            ; "output", `String "legacy raw output"
                            ] )
                      ]
                  ] )
            ]);
       AQ.For_testing.reset_runtime_state ();
       (match AQ.install_persistence ~base_path with
        | Ok
            { replay_projection_error = Some { path; _ }; _ } ->
          Alcotest.(check string)
            "raw output wire owns only the projection error"
            sidecar_path
            path
        | Ok _ ->
          Alcotest.fail "raw replay output wire was not rejected"
        | Error error ->
          Alcotest.fail
            ("raw replay output wire blocked the authorization store: "
             ^ Masc.Keeper_approval_queue_result.install_error_to_string error));
       let keeper_name = "queue-ready-despite-raw-replay-wire" in
       let input = `Assoc [ "target", `String "current" ] in
       let approval_id = submit ~base_path ~keeper_name ~input in
       (match
          aq_resolve
            ~base_path
            ~id:approval_id
            ~decision:Rule_types.Decision.Approve
        with
        | Ok () -> ()
        | Error error ->
          Alcotest.fail
            ("projection error blocked Gate resolution: "
             ^ AQ.resolve_error_to_string error));
       (match
          AQ.consume_approved_resolution
            ~base_path
            ~id:approval_id
            ~keeper_name
            ~tool_name:"external-effect"
            ~input
        with
        | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _) -> ()
        | Ok _ ->
          Alcotest.fail "projection error blocked exact grant consumption"
        | Error error ->
          Alcotest.fail
            ("projection error blocked the authorization store: "
             ^ Masc.Keeper_approval_queue_result.grant_error_to_string error));
       let output_ref =
         store_replay_artifact ~base_path "current replay result"
       in
       (match
          AQ.record_consumed_resolution_replay
            ~base_path
            ~id:approval_id
            ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied (replay_evidence output_ref))
        with
        | Error (Masc.Keeper_approval_queue_result.Grant_replay_projection_unavailable { path; _ }) ->
          Alcotest.(check string)
            "only replay-result publication remains unavailable"
            sidecar_path
            path
        | Error error ->
          Alcotest.fail
            ("wrong scoped replay projection error: "
             ^ Masc.Keeper_approval_queue_result.grant_error_to_string error)
        | Ok _ ->
          Alcotest.fail "invalid projection was overwritten automatically");
       let persisted = Yojson.Safe.from_file sidecar_path in
       Alcotest.(check string)
         "rejected raw output remains untouched"
         "legacy raw output"
         Yojson.Safe.Util.(
           persisted
           |> member "outcomes"
           |> index 0
           |> member "outcome"
           |> member "output"
           |> to_string))
;;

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
       (match AQ.approved_resolution_state ~base_path ~id with
        | Ok Masc.Keeper_approval_queue_result.Resolution_unconsumed -> ()
        | Ok Masc.Keeper_approval_queue_result.Resolution_consumed ->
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
       match AQ.approved_resolution_state ~base_path ~id with
       | Ok Masc.Keeper_approval_queue_result.Resolution_unconsumed -> ()
       | Ok Masc.Keeper_approval_queue_result.Resolution_consumed ->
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

let test_submit_surfaces_storage_failure () =
  let base_path = Filename.temp_file "queue-storage-error" "" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      try Sys.remove base_path with
      | Sys_error _ -> ())
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       match
         AQ.submit_pending ~origin:Keeper_approval_origin.unavailable
           ~keeper_name:"queue-storage-error"
           ~tool_name:"external-effect"
           ~call_summary:None
           ~input:(`Assoc [ "target", `String "x" ])
           ~base_path
           ()
       with
       | Ok _ -> Alcotest.fail "submission must not succeed without durable storage"
       | Error _ ->
         (match AQ.list_pending_entries_for_workspace ~base_path with
          | Ok entries ->
            Alcotest.(check int) "memory not mutated" 0 (List.length entries)
          | Error error ->
            Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)))
;;

let test_default_auto_judge_defers_without_blocking () =
  let base_path = temp_dir () in
  let keeper_name = "queue-default-auto-judge" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let request : Gate.request =
         { keeper_name
         ; operation = "external-effect"
         ; call_summary = None
         ; input = `Assoc [ "target", `String "auto-judge" ]
         ; base_path
         ; sandbox_profile = None
         ; causal_context =
             Some { Gate.turn_id = Some 9; origin = Keeper_approval_origin.unavailable; snapshot = `Assoc [] }
         ; task_id = Some "task-auto-judge"
         ; continuation_channel = None
         }
       in
       match Gate.decide ~keeper_always_allow:false request with
       | Gate.Deferred
           { approval_id; reason = Gate.Auto_judge_unavailable detail; _ } ->
         Alcotest.(check bool) "unavailable reason is explicit" true
           (String.length detail > 0);
         (match AQ.For_testing.get_pending_entry_unchecked ~id:approval_id with
          | Some
              { summary_status = Rule_types.Summary_pending
              ; exact_attempt = Rule_types.Exact_unbound
              ; summary_attempt_disposition =
                  Rule_types.Summary_attempt_pre_worker_unavailable
                    { reason_code =
                        Rule_types.Summary_pre_worker_auto_judge_unavailable
                    ; operator_detail
                    }
              ; _
              } when String.equal operator_detail detail ->
            let blocked =
              match AQ.For_testing.get_pending_entry_unchecked ~id:approval_id with
              | Some entry -> entry
              | None -> Alcotest.fail "durable blocked row disappeared"
            in
            check_rearm
              "explicit operator retry reserves pre-worker start"
              true
              (reserve_retry_exact ~base_path blocked)
          | Some _ ->
            Alcotest.fail "Auto Judge pre-worker failure lost its durable reason"
          | None -> Alcotest.fail "Auto Judge request was not durably queued");
         reject_and_cleanup ~base_path approval_id
       | Gate.Deferred { reason = Gate.Judge_requested; _ } ->
         Alcotest.fail "test unexpectedly has a running server Auto Judge context"
       | Gate.Deferred { reason = (Gate.Human_requested | Gate.Mode_state_invalid _); _ } ->
         Alcotest.fail "default Gate mode did not select Auto Judge"
       | Gate.Allow _ -> Alcotest.fail "default Auto Judge allowed without a verdict"
       | Gate.Unavailable reason ->
         Alcotest.fail (Gate.unavailable_reason_to_string reason))
;;

let test_unavailable_cycle_grant_never_falls_through () =
  let base_path = temp_dir () in
  let keeper_name = "queue-stale-grant" in
  let input = `Assoc [ "target", `String "exact" ] in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let approval_id = submit ~base_path ~keeper_name ~input in
       (match aq_resolve ~base_path ~id:approval_id ~decision:Rule_types.Decision.Approve with
        | Ok () -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       let resolution =
         durable_resolution_opt ~base_path ~keeper_name ~approval_id
         |> require_some "approved resolution was not delivered"
       in
       let grant =
         Gate.cycle_grant_of_resolution resolution
         |> require_some "approved resolution lacked grant"
       in
       let request : Gate.request =
         { keeper_name
         ; operation = "external-effect"
         ; call_summary = None
         ; input
         ; base_path
         ; sandbox_profile = None
         ; causal_context = None
         ; task_id = None
         ; continuation_channel = None
         }
       in
       AQ.For_testing.reset_runtime_state ();
       (match Gate.decide ~cycle_grant:grant ~keeper_always_allow:true request with
        | Gate.Unavailable (Gate.Approval_grant_unavailable _) -> ()
        | Gate.Allow _ ->
          Alcotest.fail "unconsumed grant failure fell through to Always Allow"
        | Gate.Deferred _ ->
          Alcotest.fail "unconsumed grant failure created a second approval"
        | Gate.Unavailable _ ->
          Alcotest.fail "unexpected unavailable reason for unreadable grant");
       ignore (install_exn ~base_path);
       (match Gate.decide ~cycle_grant:grant ~keeper_always_allow:false request with
        | Gate.Allow { source = Gate.One_shot_resolution actual; _ } ->
          Alcotest.(check string) "grant remains unconsumed" approval_id actual
        | Gate.Allow _ -> Alcotest.fail "restored exact grant used the wrong source"
        | Gate.Deferred _ -> Alcotest.fail "restored exact grant did not authorize"
        | Gate.Unavailable reason ->
          Alcotest.fail (Gate.unavailable_reason_to_string reason));
       drop_resolution ~base_path ~keeper_name resolution)
;;

let test_nonapproved_resolution_payload_is_delivered () =
  let base_path = temp_dir () in
  let keeper_name = "queue-resolution-payload" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let reject_id =
         submit
           ~base_path
           ~keeper_name
           ~input:(`Assoc [ "target", `String "reject" ])
       in
       let rationale = "Use the project-scoped target." in
       (match
          aq_resolve
            ~base_path
            ~id:reject_id
            ~decision:(Rule_types.Decision.Reject rationale)
        with
        | Ok () -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       let rejected =
         durable_resolution_opt
           ~base_path
           ~keeper_name
           ~approval_id:reject_id
         |> require_some "rejection resolution was not delivered"
       in
       (match rejected.decision with
        | Keeper_event_queue.Hitl_rejected actual ->
          Alcotest.(check string) "rejection rationale" rationale actual
        | _ -> Alcotest.fail "rejection resolution lost its typed decision");
       Alcotest.(check bool)
         "rejection is not a grant"
         true
         (Option.is_none (Gate.cycle_grant_of_resolution rejected));
       (match Chat_store.load_all ~base_dir:base_path ~keeper_name with
        | [ { role = Chat_store.Role.System
            ; approval_lifecycle = Some requested
            ; _
            }
          ; { role = Chat_store.Role.System
            ; approval_lifecycle = Some lifecycle
            ; _
            } ] ->
          Alcotest.(check bool) "the parked call was recorded first" true
            (requested.phase = Keeper_approval_lifecycle.Approval_requested);
          Alcotest.(check bool) "rejection status is durable" true
            (lifecycle.phase = Keeper_approval_lifecycle.Approval_resolved_rejected)
        | rows ->
          Alcotest.failf
            "expected a request row and a rejection status row, got %d"
            (List.length rows));
       drop_resolution ~base_path ~keeper_name rejected)
;;

let test_canonical_replay_repairs_stale_chat_receipt_once () =
  let base_path = temp_dir () in
  let keeper_name = "queue-replay-chat-correction" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let input = `Assoc [ "target", `String "replay-correction" ] in
       let approval_id = submit ~base_path ~keeper_name ~input in
       (match
          aq_resolve
            ~base_path
            ~id:approval_id
            ~decision:Rule_types.Decision.Approve
        with
        | Ok () -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       (match
          AQ.consume_approved_resolution
            ~base_path
            ~id:approval_id
            ~keeper_name
            ~tool_name:"external-effect"
            ~input
        with
        | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _) -> ()
        | Ok (Masc.Keeper_approval_queue_result.Consumption_already_committed | Masc.Keeper_approval_queue_result.Consumption_not_matching) ->
          Alcotest.fail "fixture approval grant was not consumed"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       let stale_ref = store_replay_artifact ~base_path "stale failed replay" in
       let canonical_ref = store_replay_artifact ~base_path "canonical applied replay" in
       let stale_lifecycle : Chat_store.approval_lifecycle =
         { approval_id
         ; tool_name = Some "external-effect"
         ; phase = Keeper_approval_lifecycle.Approval_replay_failed
         ; artifact_ref = Some stale_ref
         ; call_summary = None
         }
       in
       (match
          Chat_store.append_approval_lifecycle_once
            ~base_dir:base_path
            ~keeper_name
            ~lifecycle:stale_lifecycle
        with
        | Ok (Chat_store.Appended _) -> ()
        | Ok (Chat_store.Already_present _) | Error _ ->
          Alcotest.fail "stale replay chat fixture was not appended");
       (match
          AQ.record_consumed_resolution_replay
            ~base_path
            ~id:approval_id
            ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied (replay_evidence canonical_ref))
        with
        | Ok Masc.Keeper_approval_queue_result.Replay_recorded -> ()
        | Ok Masc.Keeper_approval_queue_result.Replay_already_recorded | Error _ ->
          Alcotest.fail "canonical replay outcome was not recorded");
       let canonical_outcome =
         match AQ.approved_resolution_delivery ~base_path ~id:approval_id with
         | Ok { replay_outcome = Some outcome; _ } -> outcome
         | Ok _ -> Alcotest.fail "canonical replay outcome is absent"
         | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error)
       in
       (match
          AQ.ensure_replay_chat_projection
            ~base_path
            ~keeper_name
            ~approval_id
            ~tool_name:(Some "external-effect")
            ~outcome:canonical_outcome
        with
        | Ok () -> ()
        | Error detail -> Alcotest.fail detail);
       (match
          AQ.ensure_replay_chat_projection
            ~base_path
            ~keeper_name
            ~approval_id
            ~tool_name:(Some "external-effect")
            ~outcome:canonical_outcome
        with
        | Ok () -> ()
        | Error detail -> Alcotest.fail detail);
       (match
          AQ.ensure_replay_chat_projection
            ~base_path
            ~keeper_name
            ~approval_id
            ~tool_name:(Some "external-effect")
            ~outcome:(Masc.Keeper_approval_queue_result.Replay_failed (replay_evidence stale_ref))
        with
        | Error _ -> ()
        | Ok () -> Alcotest.fail "stale replay displaced the correction");
       let lifecycle_rows =
         Chat_store.load_all ~base_dir:base_path ~keeper_name
         |> List.filter (fun (message : Chat_store.chat_message) ->
           match message.approval_lifecycle with
           | Some lifecycle -> String.equal lifecycle.approval_id approval_id
           | None -> false)
       in
       Alcotest.(check int) "request, resolution, stale replay, correction" 4
         (List.length lifecycle_rows);
       let phases =
         List.filter_map
           (fun (message : Chat_store.chat_message) ->
              Option.map
                (fun lifecycle -> lifecycle.Chat_store.phase)
                message.approval_lifecycle)
           lifecycle_rows
       in
       match phases with
       | [ Keeper_approval_lifecycle.Approval_requested
         ; Keeper_approval_lifecycle.Approval_resolved_approved
         ; Keeper_approval_lifecycle.Approval_replay_failed
         ; Keeper_approval_lifecycle.Approval_replay_applied
         ] -> ()
       | _ -> Alcotest.fail "canonical correction history is incomplete")
;;

let test_audit_store_failure_keeps_defer_committed_and_visible () =
  let base_path = temp_dir () in
  let keeper_name = "queue-audit-store-failure" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_approval.Audit.For_testing.reset_store ();
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       Keeper_approval.Audit.For_testing.reset_store ();
       ignore (install_exn ~base_path);
       Keeper_approval.Audit.For_testing.set_store_create_probe
         (fun ~base_path:_ ->
           failwith
             "deterministic audit store failure /private/operator/.ssh/id_ed25519");
       let request : Gate.request =
         { keeper_name
         ; operation = "external-effect"
         ; call_summary = None
         ; input = `Assoc [ "target", `String "store-create" ]
         ; base_path
         ; sandbox_profile = None
         ; causal_context = None
         ; task_id = None
         ; continuation_channel = None
         }
       in
       match Gate.decide ~keeper_always_allow:false request with
       | Gate.Deferred { approval_id; audit_receipts = [ receipt ]; _ } ->
         check_failed_audit_receipt
           ~event_type:Keeper_approval.Audit.Pending
           ~stage:Keeper_approval.Audit.Store_create
           receipt;
         (match receipt.write_result with
          | Ok () -> Alcotest.fail "audit failure was reported as recorded"
          | Error failure ->
            Alcotest.(check bool)
              "audit receipt omits exception paths"
              false
              (String.contains failure.detail '/'));
         (match AQ.For_testing.get_pending_entry_unchecked ~id:approval_id with
          | Some _ -> ()
          | None ->
            Alcotest.fail
              "audit store failure rolled back the durable pending mutation")
       | Gate.Deferred _ -> Alcotest.fail "defer returned a non-canonical audit receipt set"
       | Gate.Allow _ -> Alcotest.fail "unapproved request bypassed Gate"
       | Gate.Unavailable reason ->
         Alcotest.fail (Gate.unavailable_reason_to_string reason))
;;

let test_audit_cleanup_failure_preserves_recorded_receipt () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Keeper_approval.Audit.For_testing.reset_store ();
      cleanup_dir base_path)
    (fun () ->
       Keeper_approval.Audit.For_testing.reset_store ();
       Keeper_approval.Audit.For_testing.set_append_jsonl_cleanup_failure
         "deterministic descriptor close failure";
       let receipt =
         Keeper_approval.Audit.record
           ~base_path
           ~event_type:Keeper_approval.Audit.Pending
           ~id:"cleanup-settlement"
           ~keeper_name:"queue-audit-cleanup-failure"
           ~tool_name:"external-effect"
           ()
       in
       (match receipt.write_result with
        | Ok () -> ()
        | Error _ ->
          Alcotest.fail
            "durably recorded append was collapsed into a failed receipt");
       (match receipt.cleanup_failure with
        | None -> Alcotest.fail "descriptor cleanup failure was hidden"
        | Some failure ->
          Alcotest.(check bool)
            "cleanup stage is exact"
            true
            (failure.stage = Keeper_approval.Audit.Append_cleanup));
       let open Yojson.Safe.Util in
       let wire = Keeper_approval.Audit.receipt_to_yojson receipt in
       Alcotest.(check bool)
         "wire keeps durable append recorded"
         true
         (wire |> member "recorded" |> to_bool);
       Alcotest.(check string)
         "cleanup warning stays typed"
         "append_cleanup"
         (wire |> member "cleanup_failure" |> member "stage" |> to_string))
;;

let test_audit_append_failure_keeps_resolution_rule_and_grant_committed () =
  let base_path = temp_dir () in
  let keeper_name = "queue-audit-append-failure" in
  let input = `Assoc [ "target", `String "append" ] in
  Fun.protect
    ~finally:(fun () ->
      Keeper_approval.Audit.For_testing.reset_store ();
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       Keeper_approval.Audit.For_testing.reset_store ();
       ignore (install_exn ~base_path);
       let approval_id = submit ~base_path ~keeper_name ~input in
       let open Yojson.Safe.Util in
       Keeper_approval.Audit.For_testing.set_append_jsonl
         (fun _path _json ->
            failwith "deterministic approval audit append failure");
       let resolution =
         match
           AQ.resolve_with_policy
             ~base_path
             ~id:approval_id
             ~decision:Rule_types.Decision.Approve
             ~source:Rule_types.Human_operator
             ~remember_rule:true
             ~created_by:"test-operator"
             ()
         with
         | Ok result -> result
         | Error error -> Alcotest.fail (AQ.resolve_error_to_string error)
       in
       (match resolution.audit_receipts with
        | [ rule_receipt; resolved_receipt ] ->
          check_append_failure Keeper_approval.Audit.Rule_created rule_receipt;
          check_append_failure Keeper_approval.Audit.Resolved resolved_receipt
        | _ -> Alcotest.fail "resolution did not return both mutation receipts");
       (match
          Rules.find_matching_rule
            ~base_path
            ~keeper_name
            ~tool_name:"external-effect"
            ~input
            ()
        with
        | Ok (Rule_types.Rule_match_active _) -> ()
        | Ok (Rule_types.Rule_match_expired _ | Rule_types.Rule_match_absent) ->
          Alcotest.fail "audit append failure rolled back the remembered rule"
        | Error error -> Alcotest.fail (Rule_types.rule_store_error_to_string error));
       Alcotest.(check int)
         "resolved request left pending queue"
         0
         (match AQ.list_pending_entries_for_workspace ~base_path with
          | Ok entries -> List.length entries
          | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error));
       let rows =
         Keeper_approval.Audit.read_recent ~base_path ~keeper_name ~n:128 ()
         |> function
         | Ok rows -> rows
         | Error error -> Alcotest.fail (Keeper_approval.Audit.read_error_to_string error)
       in
       Alcotest.(check bool) "historical pending audit remains after append failure"
         true
         (List.exists (fun row ->
              (row |> member "id") = `String approval_id
              && (row |> member "event") = `String "pending") rows);
       let durable_resolution =
         durable_resolution_opt ~base_path ~keeper_name ~approval_id
         |> require_some "approved resolution was not delivered"
       in
       let cycle_grant =
         Gate.cycle_grant_of_resolution durable_resolution
         |> require_some "approved resolution lacked its one-shot grant"
       in
       let request : Gate.request =
         { keeper_name
         ; operation = "external-effect"
         ; call_summary = None
         ; input
         ; base_path
         ; sandbox_profile = None
         ; causal_context = None
         ; task_id = None
         ; continuation_channel = None
         }
       in
       let audit_frames = ref [] in
       let subscriber_id = "approval-audit-append-failure" in
       Masc.Sse.subscribe_external ~may_read:(fun _ -> true)
         ~id:subscriber_id
         ~callback:(fun (event : Masc.Sse.external_event) ->
           audit_frames := event.Masc.Sse.ext_frame :: !audit_frames)
         ();
       Fun.protect
         ~finally:(fun () -> Masc.Sse.unsubscribe_external subscriber_id)
         (fun () ->
            (match Gate.decide ~cycle_grant ~keeper_always_allow:false request with
             | Gate.Allow
                 { source = Gate.One_shot_resolution actual
                 ; audit_receipts = [ consumed_receipt; allowed_receipt ]
                 } ->
               Alcotest.(check string) "exact grant id" approval_id actual;
               check_append_failure
                 Keeper_approval.Audit.Grant_consumed
                 consumed_receipt;
               check_append_failure
                 Keeper_approval.Audit.Gate_allowed
                 allowed_receipt
             | Gate.Allow _ ->
               Alcotest.fail "one-shot authorization receipts were incomplete"
             | Gate.Deferred _ -> Alcotest.fail "committed grant did not authorize"
             | Gate.Unavailable reason ->
               Alcotest.fail (Gate.unavailable_reason_to_string reason));
            let audit_events =
              !audit_frames
              |> List.rev
              |> List.filter_map (fun frame ->
                match Masc.Sse.data_payload_of_frame frame with
                | Error Masc.Sse.Missing_data_payload -> None
                | Ok payload ->
                  let json = Yojson.Safe.from_string payload in
                  let open Yojson.Safe.Util in
                  if json |> member "type" |> to_string_option = Some "approval:audit"
                  then Some json
                  else None)
            in
            Alcotest.(check int)
              "failed authorization audits are projected"
              2
              (List.length audit_events);
            let open Yojson.Safe.Util in
            Alcotest.(check (list string))
              "authorization audit event order"
              [ "grant_consumed"; "gate_allowed" ]
              (List.map
                 (fun event -> event |> member "payload" |> member "audit" |> member "event" |> to_string)
                 audit_events);
            List.iter
              (fun event ->
                 let payload = event |> member "payload" in
                 Alcotest.(check string)
                   "authorization audit subject"
                   approval_id
                   (payload |> member "id" |> to_string);
                 Alcotest.(check bool)
                   "authorization audit reports append failure"
                   false
                   (payload |> member "audit" |> member "recorded" |> to_bool))
              audit_events);
       (match
          AQ.consume_approved_resolution
            ~base_path
            ~id:approval_id
            ~keeper_name
            ~tool_name:"external-effect"
            ~input
        with
        | Ok Masc.Keeper_approval_queue_result.Consumption_already_committed -> ()
        | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _ | Masc.Keeper_approval_queue_result.Consumption_not_matching) ->
          Alcotest.fail "consumed grant became authorizable again"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       drop_resolution ~base_path ~keeper_name durable_resolution)
;;

let test_cancelled_audit_observation_preserves_committed_allow () =
  let base_path = temp_dir () in
  let keeper_name = "queue-audit-cancelled-observer" in
  let subscriber_id = "approval-audit-cancelled-observer" in
  Fun.protect
    ~finally:(fun () ->
      Masc.Sse.unsubscribe_external subscriber_id;
      Keeper_approval.Audit.For_testing.reset_store ();
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       Keeper_approval.Audit.For_testing.reset_store ();
       ignore (install_exn ~base_path);
       Keeper_approval.Audit.For_testing.set_append_jsonl
         (fun _path _json -> failwith "deterministic audit append failure");
       Masc.Sse.subscribe_external ~may_read:(fun _ -> true)
         ~id:subscriber_id
         ~callback:(fun _ ->
           raise
             (Eio.Cancel.Cancelled
                (Failure "cancelled approval audit observation")))
         ();
       let request : Gate.request =
         { keeper_name
         ; operation = "external-effect"
         ; call_summary = None
         ; input = `Assoc [ "target", `String "cancelled-observer" ]
         ; base_path
         ; sandbox_profile = None
         ; causal_context = None
         ; task_id = None
         ; continuation_channel = None
         }
       in
       let authorization =
         match Gate.decide ~keeper_always_allow:true request with
         | Gate.Allow authorization -> authorization
         | Gate.Deferred _ -> Alcotest.fail "Always Allow unexpectedly deferred"
         | Gate.Unavailable reason ->
           Alcotest.fail (Gate.unavailable_reason_to_string reason)
       in
       (match authorization.audit_receipts with
        | [ receipt ] -> check_append_failure Keeper_approval.Audit.Gate_allowed receipt
        | _ -> Alcotest.fail "Always Allow did not retain its exact audit receipt");
       (* A completed effect carries the committed decision and its receipt;
          a failed one keeps them out of the metadata that becomes the model's
          failure text. *)
       let completed =
         Masc.Keeper_tool_execution.success "effect applied"
         |> Masc.Keeper_tool_execution.with_gate_authorization authorization
       in
       let metadata =
         completed.metadata
         |> require_some "completed tool execution discarded Gate authorization metadata"
       in
       let open Yojson.Safe.Util in
       Alcotest.(check string)
         "completed tool result keeps the committed Gate decision"
         "allow"
         (metadata |> member "gate" |> member "decision" |> to_string);
       Alcotest.(check int)
         "completed tool result keeps the audit receipt"
         1
         (metadata |> member "gate" |> member "audit_receipts" |> to_list |> List.length);
       let failed =
         Masc.Keeper_tool_execution.failure
           ~class_:Tool_result.Runtime_failure
           "effect failed after authorization"
         |> Masc.Keeper_tool_execution.with_gate_authorization authorization
       in
       Alcotest.(check bool)
         "failed tool result carries no Gate audit into model-visible metadata"
         true
         (Option.is_none failed.metadata))
;;

let test_audit_lock_wait_cancellation_remains_cancellation () =
  let base_path = temp_dir () in
  let owner_entered = Atomic.make false in
  let release_owner = Atomic.make false in
  let holder =
    Domain.spawn (fun () ->
      Keeper_approval.Audit.For_testing.with_audit_io_lock (fun () ->
        Atomic.set owner_entered true;
        while not (Atomic.get release_owner) do
          Domain.cpu_relax ()
        done))
  in
  Fun.protect
    ~finally:(fun () ->
      Atomic.set release_owner true;
      Domain.join holder;
      Keeper_approval.Audit.For_testing.reset_store ();
      cleanup_dir base_path)
    (fun () ->
       while not (Atomic.get owner_entered) do
         Domain.cpu_relax ()
       done;
       Eio_main.run @@ fun _environment ->
       Eio.Switch.run @@ fun sw ->
       let cancel_context, resolve_cancel_context = Eio.Promise.create () in
       let result, resolve_result = Eio.Promise.create () in
       Eio.Fiber.fork ~sw (fun () ->
         let outcome =
           try
             Eio.Cancel.sub (fun cancellation ->
               Eio.Promise.resolve resolve_cancel_context cancellation;
               `Receipt
                 (Keeper_approval.Audit.record
                    ~base_path
                    ~event_type:Keeper_approval.Audit.Gate_allowed
                    ~id:"audit-lock-cancellation"
                    ~keeper_name:"queue-audit-lock-cancellation"
                    ~tool_name:"external-effect"
                    ()))
           with
           | Eio.Cancel.Cancelled _ -> `Cancellation_escaped
         in
         Eio.Promise.resolve resolve_result outcome);
       let cancellation = Eio.Promise.await cancel_context in
       Eio.Cancel.cancel cancellation (Failure "cancel audit lock waiter");
       match Eio.Promise.await result with
       | `Receipt _ ->
         Alcotest.fail "audit lock cancellation was relabelled as a write failure"
       | `Cancellation_escaped -> ())
;;

let test_http_success_exposes_failed_resolution_and_rule_delete_audit () =
  let base_path = temp_dir () in
  let keeper_name = "queue-audit-http-failure" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_approval.Audit.For_testing.reset_store ();
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       Keeper_approval.Audit.For_testing.reset_store ();
       ignore (install_exn ~base_path);
       let approval_id =
         submit
           ~base_path
           ~keeper_name
           ~input:(`Assoc [ "target", `String "http" ])
       in
       Keeper_approval.Audit.For_testing.set_append_jsonl
         (fun _path _json -> failwith "deterministic HTTP audit append failure");
       let response =
         match
           Server_dashboard_http.dashboard_gate_resolve_http_json
             ~base_path
             ~reviewer:(dashboard_reviewer "http-test-operator")
             ~args:
               (`Assoc
                  [ "id", `String approval_id
                  ; "decision", `String "approve"
                  ; "remember_rule", `Bool true
                  ]) ()
         with
         | Ok json -> json
         | Error error ->
           Alcotest.fail
             (Server_dashboard_http.approval_resolve_http_error_to_string error)
       in
       let open Yojson.Safe.Util in
       Alcotest.(check bool) "HTTP mutation stayed successful" true
         (response |> member "ok" |> to_bool);
       let rule_id = response |> member "rule_id" |> to_string in
       let receipts = response |> member "audit_receipts" |> to_list in
       Alcotest.(check int) "HTTP exposes rule and resolution receipts" 2
         (List.length receipts);
       List.iter
         (fun receipt ->
            Alcotest.(check bool) "HTTP receipt reports missing audit" false
              (receipt |> member "recorded" |> to_bool);
            Alcotest.(check string) "HTTP receipt carries exact append stage" "append"
              (receipt |> member "stage" |> to_string))
         receipts;
       let delete_response =
         match
           Server_dashboard_http.dashboard_gate_rule_delete_http_json
             ~base_path
             ~deleted_by:"http-test-operator"
             ~args:(`Assoc [ "id", `String rule_id ])
         with
         | Ok json -> json
         | Error error -> Alcotest.fail error
       in
       Alcotest.(check bool) "HTTP rule delete stayed successful" true
         (delete_response |> member "ok" |> to_bool);
       let delete_receipt = delete_response |> member "audit" in
       Alcotest.(check yojson) "delete receipt event"
         (`String "rule_deleted")
         (delete_receipt |> member "event");
       Alcotest.(check bool) "delete receipt reports missing audit" false
         (delete_receipt |> member "recorded" |> to_bool);
       Alcotest.(check string) "delete receipt carries exact append stage" "append"
         (delete_receipt |> member "stage" |> to_string))
;;

(* #38060: a rule's audit rows name who made it and who removed it. The
   creator is the principal whose remembered approval produced the rule; the
   deleter is the principal the delete route authenticated, a different
   person than the rule's author. *)
let test_rule_audit_rows_name_creator_and_deleter () =
  let base_path = temp_dir () in
  let keeper_name = "queue-rule-audit-actor" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_approval.Audit.For_testing.reset_store ();
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       Keeper_approval.Audit.For_testing.reset_store ();
       ignore (install_exn ~base_path);
       let approval_id =
         submit
           ~base_path
           ~keeper_name
           ~input:(`Assoc [ "target", `String "rule-actor" ])
       in
       let open Yojson.Safe.Util in
       let rule_id =
         match
           Server_dashboard_http.dashboard_gate_resolve_http_json
             ~base_path
             ~reviewer:(dashboard_reviewer "rule-author")
             ~args:
               (`Assoc
                  [ "id", `String approval_id
                  ; "decision", `String "approve"
                  ; "remember_rule", `Bool true
                  ]) ()
         with
         | Ok json -> json |> member "rule_id" |> to_string
         | Error error ->
           Alcotest.fail
             (Server_dashboard_http.approval_resolve_http_error_to_string error)
       in
       (match
          Server_dashboard_http.dashboard_gate_rule_delete_http_json
            ~base_path
            ~deleted_by:"rule-remover"
            ~args:(`Assoc [ "id", `String rule_id ])
        with
        | Ok json ->
          Alcotest.(check bool) "rule delete succeeded" true
            (json |> member "ok" |> to_bool)
        | Error error -> Alcotest.fail error);
       let rows =
         match Keeper_approval.Audit.read_recent ~base_path ~n:50 () with
         | Ok rows -> rows
         | Error _ -> Alcotest.fail "audit rows unreadable"
       in
       let actor_of event =
         match
           List.find_opt
             (fun row ->
                String.equal (row |> member "event" |> to_string) event
                && String.equal (row |> member "id" |> to_string) rule_id)
             rows
         with
         | Some row -> row |> member "actor"
         | None -> Alcotest.fail ("no audit row for " ^ event)
       in
       Alcotest.(check yojson) "rule_created names the rule author"
         (`String "rule-author")
         (actor_of "rule_created");
       Alcotest.(check yojson) "rule_deleted names the authenticated deleter"
         (`String "rule-remover")
         (actor_of "rule_deleted"))
;;

(* #26126: resolution writes the judge evidence the entry carried onto the
   resolved audit event, so the decision remains explainable after the entry
   leaves the pending queue. *)
let test_resolved_audit_event_carries_judge_evidence () =
  let base_path = temp_dir () in
  let keeper_name = "queue-judge-evidence" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_approval.Audit.For_testing.reset_store ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let id =
         submit ~base_path ~keeper_name ~input:(`Assoc [ "target", `String "doc" ])
       in
       (match aq_resolve ~base_path ~id ~decision:Rule_types.Decision.Approve with
        | Ok () -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       let history =
         Keeper_approval.Audit.list_recent_resolved
           ~base_path
           ~now_ts:(Unix.gettimeofday ())
           ~window_minutes:60
           ()
         |> resolved_history_exn
       in
       let open Yojson.Safe.Util in
       let row =
         List.find_opt
           (fun row -> String.equal (row |> member "id" |> to_string) id)
           history.resolved_rows
       in
       match row with
       | None -> Alcotest.fail "resolved decision missing from history"
       | Some row ->
         Alcotest.check yojson
           "summary_status recorded at resolution"
           (`String "not_requested")
           (row |> member "summary_status");
         Alcotest.check yojson
           "exact_attempt recorded at resolution"
           (Rule_types.exact_attempt_state_to_yojson Rule_types.Exact_unbound)
           (row |> member "exact_attempt"))
;;

let test_resolution_log_carries_decision_source () =
  let base_path = temp_dir () in
  let keeper_name = "queue-decision-source" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       List.iter
         (fun (source, expected) ->
            let input = `Assoc [ "target", `String expected ] in
            let id = submit ~base_path ~keeper_name ~input in
            (match
               AQ.resolve_with_policy
                 ~base_path
                 ~id
                 ~decision:Rule_types.Decision.Approve
                 ~source
                 ~created_by:"resolver"
                 ()
             with
             | Ok _ -> ()
             | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
            let prefix = Printf.sprintf "HITL_APPROVAL_RESOLVED: id=%s " id in
            let matches (entry : Log.Ring.entry) =
              String.starts_with ~prefix entry.message
            in
            match List.find_opt matches (Log.Ring.recent ~module_filter:"Keeper" ()) with
            | None -> Alcotest.failf "resolution log missing for %s" expected
            | Some entry ->
              Alcotest.(check bool) expected true
                (String_util.contains_substring entry.message
                   (" decision_source=" ^ expected ^ " ")))
         [ Rule_types.Human_operator, "human_operator"; Rule_types.Auto_judge, "auto_judge" ])
;;

(* RFC main-domain-scheduler-latency §8.5 P4e: a mutation appends the rows
   it changed instead of rewriting the snapshot. The snapshot file lags, the
   log carries the difference, and a restart loads both. *)
let log_row_count ~base_path =
  let path = AQ.For_testing.pending_log_path ~base_path in
  if not (Sys.file_exists path)
  then 0
  else
    In_channel.with_open_bin path In_channel.input_all
    |> String.split_on_char '\n'
    |> List.filter (fun line -> not (String.equal (String.trim line) ""))
    |> List.length
;;

let snapshot_file_ids ~base_path member_name =
  let open Yojson.Safe.Util in
  read_pending_snapshot_file ~base_path
  |> member member_name
  |> to_list
  |> List.map (fun json ->
    let entry = if String.equal member_name "deliveries" then json |> member "entry" else json in
    entry |> member "id" |> to_string)
;;

let test_mutations_append_rows_and_a_restart_replays_them () =
  let base_path = temp_dir () in
  let keeper_name = "queue-append-log" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let first = submit ~base_path ~keeper_name ~input:(`Assoc [ "n", `Int 1 ]) in
       (* The first write of a fresh store rewrites the snapshot; the log is empty. *)
       Alcotest.(check int) "fresh store: no rows" 0 (log_row_count ~base_path);
       let second = submit ~base_path ~keeper_name ~input:(`Assoc [ "n", `Int 2 ]) in
       Alcotest.(check int) "second submit appended one row" 1 (log_row_count ~base_path);
       Alcotest.(check (list string))
         "snapshot file still holds only the first entry"
         [ first ]
         (snapshot_file_ids ~base_path "pending");
       let open Yojson.Safe.Util in
       let durable_ids =
         read_pending_snapshot ~base_path
         |> member "pending"
         |> to_list
         |> List.map (fun entry -> entry |> member "id" |> to_string)
         |> List.sort String.compare
       in
       Alcotest.(check (list string))
         "durable view holds both"
         (List.sort String.compare [ first; second ])
         durable_ids;
       AQ.For_testing.reset_runtime_state ();
       let report = install_exn ~base_path in
       Alcotest.(check int) "restart replays the appended entry" 2 report.loaded_pending;
       Alcotest.(check bool)
         "both entries are pending after the restart"
         true
         (Option.is_some (AQ.For_testing.get_pending_entry_unchecked ~id:first)
          && Option.is_some (AQ.For_testing.get_pending_entry_unchecked ~id:second)))
;;

(* Rows are bounded by the entries they describe: once they outnumber twice
   the entries, the write rewrites the snapshot and empties the log. A
   resolution is three rows for its one entry: the pending entry removed, the
   delivery journaled before the ledger append, and the same delivery once the
   ledger holds its Resolved row (#52946). *)
let test_rows_past_the_ratio_rewrite_the_snapshot () =
  let base_path = temp_dir () in
  let keeper_name = "queue-append-compaction" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let input = `Assoc [ "target", `String "compaction" ] in
       let id = submit ~base_path ~keeper_name ~input in
       Alcotest.(check int) "fresh store: no rows" 0 (log_row_count ~base_path);
       (match aq_resolve ~base_path ~id ~decision:Rule_types.Decision.Approve with
        | Ok () -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       (* Three rows for one entry cross the ratio: the resolution rewrote the
          snapshot with the delivery and emptied the log. *)
       Alcotest.(check int) "resolution crossed the ratio and emptied the log" 0
         (log_row_count ~base_path);
       Alcotest.(check (list string))
         "rewritten snapshot lists no pending entry"
         []
         (snapshot_file_ids ~base_path "pending");
       Alcotest.(check (list string))
         "rewritten snapshot carries the delivery"
         [ id ]
         (snapshot_file_ids ~base_path "deliveries");
       let open Yojson.Safe.Util in
       Alcotest.(check int)
         "the resolution's rewrite is generation 2"
         2
         (read_pending_snapshot_file ~base_path |> member "generation" |> to_int);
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
          Alcotest.fail "grant consumption did not commit"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       (* The consumption is one row for one entry, under the ratio: it is
          appended, the snapshot file keeps the unconsumed delivery, and the
          durable view applies the row. *)
       Alcotest.(check int) "consumption appended one row" 1 (log_row_count ~base_path);
       let consumed json =
         json |> member "deliveries" |> to_list |> List.hd |> member "grant_consumed" |> to_bool
       in
       Alcotest.(check bool) "the snapshot file's delivery is not consumed yet" false
         (consumed (read_pending_snapshot_file ~base_path));
       Alcotest.(check bool) "the durable view shows the consumption" true
         (consumed (read_pending_snapshot ~base_path)))
;;

(* A row whose durable append did not finish leaves a final line without its
   newline. The install drops that line, rewrites the snapshot, and empties
   the log; the entries before it survive. *)
let test_partial_log_tail_is_dropped_and_the_snapshot_rewritten () =
  let base_path = temp_dir () in
  let keeper_name = "queue-append-partial" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let first = submit ~base_path ~keeper_name ~input:(`Assoc [ "n", `Int 1 ]) in
       let second = submit ~base_path ~keeper_name ~input:(`Assoc [ "n", `Int 2 ]) in
       let log_path = AQ.For_testing.pending_log_path ~base_path in
       Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600 log_path (fun channel ->
         output_string channel "{\"kind\":\"pending_upsert\",\"generation\":1");
       let open Yojson.Safe.Util in
       let generation_before =
         read_pending_snapshot_file ~base_path |> member "generation" |> to_int
       in
       AQ.For_testing.reset_runtime_state ();
       let report = install_exn ~base_path in
       Alcotest.(check int) "both complete rows survive" 2 report.loaded_pending;
       Alcotest.(check int) "install emptied the log" 0 (log_row_count ~base_path);
       Alcotest.(check int)
         "install rewrote the snapshot at the next generation"
         (generation_before + 1)
         (read_pending_snapshot_file ~base_path |> member "generation" |> to_int);
       Alcotest.(check (list string))
         "rewritten snapshot holds both entries"
         (List.sort String.compare [ first; second ])
         (List.sort String.compare (snapshot_file_ids ~base_path "pending")))
;;

let test_replay_outcome_preserves_durable_delivery_identity_for_log_deltas () =
  with_spent_fixture "queue-replay-durable-identity" (fun ~base_path ~keeper_name ->
    let input = `Assoc [ "target", `String "replay-identity" ] in
    let approval_id, _ = approve_with_wake ~base_path ~keeper_name ~input in
    consume_grant_exn ~base_path ~keeper_name ~input approval_id;
    (* The rows the lifecycle left so far; the checks below count what each
       later write adds. *)
    let rows_before = log_row_count ~base_path in
    let output_ref = store_replay_artifact ~base_path "replay identity result" in
    (match
       AQ.record_consumed_resolution_replay
         ~base_path
         ~id:approval_id
         ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied (replay_evidence output_ref))
     with
     | Ok Masc.Keeper_approval_queue_result.Replay_recorded -> ()
     | Ok Masc.Keeper_approval_queue_result.Replay_already_recorded ->
       Alcotest.fail "outcome was already recorded"
     | Error error ->
       Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
    (* Submit an unrelated pending entry: only 1 pending_upsert row should be
       appended, not a redundant delivery_upsert for the replay-outcome record. *)
    let second_id = submit ~base_path ~keeper_name ~input:(`Assoc [ "target", `String "second" ]) in
    Alcotest.(check int)
      "post-replay submit appends only the new pending entry row"
      (rows_before + 1)
      (log_row_count ~base_path);
    (* Restart with the queued wake still unacknowledged so the consumed
       delivery with its replay outcome is loaded and retained via
       attach_replay_results. *)
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "retained delivery is not retired while wake is queued" 0 report.retired_deliveries;
    let rows_before_third = log_row_count ~base_path in
    let third_id = submit ~base_path ~keeper_name ~input:(`Assoc [ "target", `String "third" ]) in
    ignore (second_id, third_id);
    Alcotest.(check int)
      "post-restart submit after attach_replay_results appends only one row"
      (rows_before_third + 1)
      (log_row_count ~base_path))
;;

(* The queue reads recover a torn log tail for exactly the errors this
   predicate accepts. [expected] has no wildcard, so a new transaction error
   constructor fails to compile here until its recovery status is decided. *)
let test_incomplete_tail_predicate_matches_the_recovered_errors () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
       let path = Filename.concat base_path "cursor-source.jsonl" in
       Out_channel.with_open_bin path (fun channel -> output_string channel "{\"row\":1}\n");
       let cursor =
         match Fs_compat.read_private_jsonl_durable_locked_result path ~after:None with
         | Ok snapshot -> snapshot.Fs_compat.cursor
         | Error error ->
           Alcotest.fail (Fs_compat.private_jsonl_transaction_error_to_string error)
       in
       let failure =
         { Fs_compat.operation = Fs_compat.Close_stable_lock
         ; exception_ = Failure "close"
         ; backtrace = Printexc.get_callstack 0
         }
       in
       let bare : (string * Fs_compat.private_jsonl_transaction_error) list =
         [ "Stable_lock_contended", Fs_compat.Stable_lock_contended { lock_path = "lock" }
         ; ( "Unexpected_stable_lock_permissions"
           , Fs_compat.Unexpected_stable_lock_permissions { path = "lock"; actual = 0o644 } )
         ; ( "Invalid_stable_lock_state"
           , Fs_compat.Invalid_stable_lock_state { path = "lock"; observed_length = 3 } )
         ; ( "Cursor_mismatch"
           , Fs_compat.Cursor_mismatch { expected = cursor; actual = cursor } )
         ; ( "Unexpected_transaction_file_kind"
           , Fs_compat.Unexpected_transaction_file_kind Unix.S_DIR )
         ; ( "Ambiguous_transaction_file_identity"
           , Fs_compat.Ambiguous_transaction_file_identity { path = "p"; link_count = 2 } )
         ; ( "Transaction_path_binding_changed"
           , Fs_compat.Transaction_path_binding_changed { path = "p" } )
         ; ( "Transaction_content_changed"
           , Fs_compat.Transaction_content_changed { path = "p" } )
         ; "Incomplete_transaction_tail", Fs_compat.Incomplete_transaction_tail { end_offset = 7 }
         ; "Invalid_transaction_suffix", Fs_compat.Invalid_transaction_suffix
         ; ( "Private_jsonl_operation_failed"
           , Fs_compat.Private_jsonl_operation_failed failure )
         ; ( "Rewrite_stage_failed"
           , Fs_compat.Rewrite_stage_failed { failure; cleanup_failures = [ failure ] } )
         ; ( "Rewrite_published_durability_unknown"
           , Fs_compat.Rewrite_published_durability_unknown
               { cursor = Some cursor; failure } )
         ; ( "Transaction_settlement_failed (succeeded)"
           , Fs_compat.Transaction_settlement_failed
               { primary =
                   Fs_compat.Transaction_succeeded (Fs_compat.Cursor_succeeded cursor)
               ; cleanup_failures = [ failure ]
               } )
         ; ( "Transaction_append_failed"
           , Fs_compat.Transaction_append_failed
               { append_failure = Fs_compat.No_write_progress; rollback_failures = [] } )
         ]
       in
       Alcotest.(check int) "every bare constructor is listed" 15 (List.length bare);
       let expected : Fs_compat.private_jsonl_transaction_error -> bool = function
         | Fs_compat.Incomplete_transaction_tail _ -> true
         | Fs_compat.Stable_lock_contended _
         | Fs_compat.Unexpected_stable_lock_permissions _
         | Fs_compat.Invalid_stable_lock_state _
         | Fs_compat.Cursor_mismatch _
         | Fs_compat.Unexpected_transaction_file_kind _
         | Fs_compat.Ambiguous_transaction_file_identity _
         | Fs_compat.Transaction_path_binding_changed _
         | Fs_compat.Transaction_content_changed _
         | Fs_compat.Invalid_transaction_suffix
         | Fs_compat.Private_jsonl_operation_failed _
         | Fs_compat.Rewrite_stage_failed _
         | Fs_compat.Rewrite_published_durability_unknown _
         | Fs_compat.Transaction_settlement_failed _
         | Fs_compat.Transaction_append_failed _ -> false
       in
       let settle error =
         Fs_compat.Transaction_settlement_failed
           { primary = Fs_compat.Transaction_failed error
           ; cleanup_failures = [ failure ]
           }
       in
       List.iter
         (fun (name, error) ->
            let check label error expected_value =
              Alcotest.(check bool)
                (name ^ " " ^ label)
                expected_value
                (Fs_compat.private_jsonl_transaction_error_is_incomplete_tail error)
            in
            check "bare" error (expected error);
            (* A tail error with one failed descriptor settlement is still a
               tail error; every other error stays what it was. *)
            check "settled once" (settle error) (expected error);
            (* Two settlement layers are not followed. *)
            check "settled twice" (settle (settle error)) false)
         bare;
       Alcotest.(check int)
         "exactly one bare constructor is recovered"
         1
         (List.length (List.filter (fun (_, error) -> expected error) bare)))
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


let () =
  Alcotest.run
    "Keeper_approval_queue"
    [ ( "waiting inventory"
      , [ Alcotest.test_case "approval changes follow committed state" `Quick
            test_approval_waiting_invalidation_follows_committed_state ] )
    ; ( "call summary"
      , [ Alcotest.test_case
            "stated once on submission and copied onto every later row"
            `Quick
            test_call_summary_is_stated_once_and_copied
        ] )
    ; ( "nonhierarchical queue"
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
        ; Alcotest.test_case
            "resolution wakes only origin"
            `Quick
            test_resolution_is_durable_and_origin_scoped
        ; Alcotest.test_case
            "resolved audit event carries judge evidence"
            `Quick
            test_resolved_audit_event_carries_judge_evidence
        ; Alcotest.test_case
            "resolution log carries the decision source"
            `Quick
            test_resolution_log_carries_decision_source
        ; Alcotest.test_case
            "expired rule reapproval reaches Gate and HTTP readback"
            `Quick
            test_expired_rule_reapproval_reaches_gate_and_http_readback
        ; Alcotest.test_case
            "retained rule delivery retries survive restart and deletion"
            `Quick
            test_retained_rule_deliveries_are_idempotent_after_restart_and_delete
        ; Alcotest.test_case
            "remembered rule carries requested expiry"
            `Quick
            test_remembered_rule_carries_requested_expiry
        ; Alcotest.test_case
            "cycle grant binds origin and is consumed once"
            `Quick
            test_cycle_grant_uses_exact_effect_and_is_consumed_once
        ; Alcotest.test_case
            "consumed delivery with acknowledged wake leaves the store"
            `Quick
            test_consumed_delivery_with_acknowledged_wake_leaves_the_store
        ; Alcotest.test_case
            "replay retirement repairs the public chat artifact owner"
            `Quick
            test_replay_retirement_repairs_public_artifact_owner
        ; Alcotest.test_case
            "replay retirement confirms visible ordinary and correction rows"
            `Quick
            test_replay_retirement_confirms_visible_existing_rows
        ; Alcotest.test_case
            "consumed delivery with queued wake survives a restart"
            `Quick
            test_consumed_delivery_with_queued_wake_survives_a_restart
        ; Alcotest.test_case
            "unconsumed delivery without a wake survives and replays"
            `Quick
            test_unconsumed_delivery_without_a_wake_survives_and_replays
        ; Alcotest.test_case
            "rejection leaves the store once its wake was delivered"
            `Quick
            test_rejection_leaves_the_store_once_its_wake_was_delivered
        ; Alcotest.test_case
            "consumed delivery named by a Gate wait survives"
            `Quick
            test_consumed_delivery_named_by_a_gate_wait_survives
        ; Alcotest.test_case "exact lookup preserves all states and known identity" `Quick
            test_exact_lookup_preserves_all_states_and_known_identity
        ; Alcotest.test_case "exact scalar identity survives submit and original store" `Quick
            test_exact_scalar_identity_survives_real_submit_and_original_store
        ; Alcotest.test_case "exact lookup requires healthy installed store" `Quick
            test_exact_lookup_requires_healthy_installed_store
        ; Alcotest.test_case "unlinked original intent keeps rejected delivery" `Quick
            test_unlinked_original_intent_keeps_rejected_delivery
        ; Alcotest.test_case "linked original precedes gone Keeper retirement" `Quick
            test_linked_original_keeps_consumed_delivery_for_gone_keeper
        ; Alcotest.test_case "unreadable original inventory keeps spent deliveries" `Quick
            test_unreadable_original_inventory_keeps_spent_deliveries
        ; Alcotest.test_case
            "install confirms an appended resolution without a second row"
            `Quick
            test_install_confirms_an_appended_resolution_without_a_second_row
        ; Alcotest.test_case
            "unrecorded resolution is never retired until appended once"
            `Quick
            test_unrecorded_resolution_is_never_retired_until_appended_once
        ; Alcotest.test_case
            "absent queue keeps the delivery until the Keeper is gone"
            `Quick
            test_absent_queue_keeps_the_delivery_until_the_keeper_is_gone
        ; Alcotest.test_case
            "not-current meta keeps the delivery until the meta file is gone"
            `Quick
            test_not_current_meta_keeps_the_delivery_until_the_meta_file_is_gone
        ; Alcotest.test_case
            "replay to a not-current meta fails and keeps the delivery"
            `Quick
            test_replay_to_a_not_current_meta_fails_and_keeps_the_delivery
        ; Alcotest.test_case
            "pre-effect replay failure retires grant and continues"
            `Quick
            test_pre_effect_replay_failure_retires_grant_and_unblocks_continuation
        ; Alcotest.test_case
            "failed continuation receipt settles once after the grant is spent"
            `Quick
            test_failed_continuation_receipt_settles_once_after_the_grant_is_spent
        ; Alcotest.test_case
            "canonical replay repairs stale chat receipt once"
            `Quick
            test_canonical_replay_repairs_stale_chat_receipt_once
        ; Alcotest.test_case
            "exact binding codec validates identity and current causes"
            `Quick
            test_exact_binding_codec_validates_entry_identity
        ; Alcotest.test_case
            "exact binding release and conflicts"
            `Quick
            test_exact_attempt_binding_release_and_conflicts
        ; Alcotest.test_case
            "restart classifies uncertain and released states stably"
            `Quick
            test_restart_classifies_uncertain_and_released_recovery
        ; Alcotest.test_case
            "exact completion is atomic"
            `Quick
            test_exact_attempt_completion_is_atomic
          ; Alcotest.test_case
              "exact bind storage failure is not success"
              `Quick
              test_exact_attempt_bind_storage_failure_is_not_success
          ; Alcotest.test_case
              "exact staged durability converges and rewrites"
              `Quick
              test_exact_attempt_staged_durability_and_idempotent_rewrite
        ; Alcotest.test_case
            "dashboard resolve rejects cross-workspace approval"
            `Quick
            test_dashboard_resolve_rejects_cross_workspace_approval
        ; Alcotest.test_case
            "operator recovery skips terminal exact failures"
            `Quick
            test_operator_recovery_skips_terminal_exact_failure
        ; Alcotest.test_case
            "summary owner retirement is atomic and owner scoped"
            `Quick
            test_summary_owner_retirement_is_atomic_and_owner_scoped
        ; Alcotest.test_case
              "exact restart finalization requires fsync"
              `Quick
              test_exact_completed_restart_requires_fsync_confirmation
        ; Alcotest.test_case
            "current snapshot rejects unbound available summary"
            `Quick
            test_current_snapshot_rejects_unbound_available_summary
        ; Alcotest.test_case
            "blocked disposition requires operator rearm before bind"
            `Quick
            test_blocked_disposition_requires_operator_rearm_before_bind
        ; Alcotest.test_case
            "orphaned start reservation reclaims to ready"
            `Quick
            test_orphaned_start_reservation_reclaims_to_ready
        ; Alcotest.test_case
            "malformed snapshot is explicit"
            `Quick
            test_malformed_snapshot_fails_install_and_is_observed
        ; Alcotest.test_case
            "partial pending snapshot preserves readable entries"
            `Quick
            test_partial_pending_snapshot_preserves_readable_entries
        ; Alcotest.test_case
            "unsupported version requires runtime reset"
            `Quick
            test_unsupported_version_snapshot_requires_runtime_reset
        ; Alcotest.test_case
            "previous version requires runtime reset"
            `Quick
            test_previous_version_snapshot_requires_runtime_reset
        ; Alcotest.test_case
            "v10 store requires runtime reset before rows are read"
            `Quick
            test_v10_store_requires_runtime_reset_before_rows_are_read
        ; Alcotest.test_case
            "a current row without refusal_kind is refused"
            `Quick
            test_a_current_row_without_refusal_kind_is_refused
        ; Alcotest.test_case
            "unreadable current snapshot is preserved"
            `Quick
            test_unreadable_snapshot_fails_closed_and_is_preserved
        ; Alcotest.test_case
            "malformed replay sidecar is preserved"
            `Quick
            test_malformed_replay_sidecar_is_scoped_and_preserved
        ; Alcotest.test_case
            "private replay roots are strict and separate from model evidence"
            `Quick
            test_replay_sidecar_private_roots_codec
        ; Alcotest.test_case
            "raw replay output wire is rejected"
            `Quick
            test_replay_sidecar_rejects_raw_output_wire
        ; Alcotest.test_case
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
        ; Alcotest.test_case
            "storage failure is returned"
            `Quick
            test_submit_surfaces_storage_failure
        ; Alcotest.test_case
            "default Auto Judge defers without blocking"
            `Quick
            test_default_auto_judge_defers_without_blocking
        ; Alcotest.test_case
            "unavailable grant never falls through"
            `Quick
            test_unavailable_cycle_grant_never_falls_through
        ; Alcotest.test_case
            "non-approved resolution payload is delivered"
            `Quick
            test_nonapproved_resolution_payload_is_delivered
        ; Alcotest.test_case
            "audit store failure keeps defer committed and visible"
            `Quick
            test_audit_store_failure_keeps_defer_committed_and_visible
        ; Alcotest.test_case
            "audit cleanup failure preserves recorded receipt"
            `Quick
            test_audit_cleanup_failure_preserves_recorded_receipt
        ; Alcotest.test_case
            "audit append failure keeps authority mutations committed"
            `Quick
            test_audit_append_failure_keeps_resolution_rule_and_grant_committed
        ; Alcotest.test_case
            "cancelled audit observation preserves committed Allow"
            `Quick
            test_cancelled_audit_observation_preserves_committed_allow
        ; Alcotest.test_case
            "audit lock wait cancellation remains cancellation"
            `Quick
            test_audit_lock_wait_cancellation_remains_cancellation
        ; Alcotest.test_case
            "HTTP success exposes failed resolution and rule audit"
            `Quick
            test_http_success_exposes_failed_resolution_and_rule_delete_audit
        ; Alcotest.test_case
            "rule audit rows name creator and deleter"
            `Quick
            test_rule_audit_rows_name_creator_and_deleter
        ; Alcotest.test_case
            "delivery wire shape drops the request context"
            `Quick
            test_delivery_wire_shape_drops_request_context
        ; Alcotest.test_case
            "queue writes advance the projection revision"
            `Quick
            test_queue_writes_advance_the_projection_revision
        ; Alcotest.test_case
            "mutations append rows and a restart replays them"
            `Quick
            test_mutations_append_rows_and_a_restart_replays_them
        ; Alcotest.test_case
            "rows past the ratio rewrite the snapshot"
            `Quick
            test_rows_past_the_ratio_rewrite_the_snapshot
        ; Alcotest.test_case
            "partial log tail is dropped and the snapshot rewritten"
            `Quick
            test_partial_log_tail_is_dropped_and_the_snapshot_rewritten
        ; Alcotest.test_case
            "replay outcome preserves durable delivery identity for log deltas"
            `Quick
            test_replay_outcome_preserves_durable_delivery_identity_for_log_deltas
        ; Alcotest.test_case
            "an observation survives the row round trip"
            `Quick
            test_an_observation_survives_the_row_round_trip
        ; Alcotest.test_case
            "incomplete tail predicate matches the recovered errors"
            `Quick
            test_incomplete_tail_predicate_matches_the_recovered_errors
        ] )
    ]
;;

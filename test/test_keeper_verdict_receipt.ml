(** Verdict replay through the real owner, snapshot and transition outbox. *)
module Q = Keeper_event_queue
module P = Keeper_event_queue_persistence
module S = Keeper_event_queue_state

let keeper_name = "verdict-recipient"

let ok = function
  | Ok x -> x
  | Error detail -> Alcotest.fail detail

let with_workspace f =
  let workspace = Filename.temp_dir "queue-verdict-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree workspace)
    (fun () -> f workspace)

let authority = Masc_domain.Human_operator {operator_id = "judge"}

let approved task_id : Q.stimulus =
  let verdict : Q.task_outcome =
    { to_task_id = task_id; to_verification_id = "first";
      to_producer = keeper_name; to_authority = authority } in
  { post_id = Q.task_outcome_post_id verdict; urgency = Low;
    arrived_at = 1.; payload = Task_outcome verdict }

let rejected reason : Q.stimulus =
  let verdict : Q.completion_authority_rejection =
    { car_task_id = "task-2"; car_verification_id = "second";
      car_reason = reason; car_authority = authority } in
  { post_id = Q.completion_authority_rejection_post_id verdict; urgency = Immediate;
    arrived_at = 2.; payload = Completion_authority_rejected verdict }

let load base_path = ok (P.load_state_result ~base_path ~keeper_name)

let pending base_path = S.pending_selections (load base_path)

let send base_path source =
  P.enqueue_verdict_result ~base_path ~keeper_name source

let check (expected : P.verdict_admission) result =
  Alcotest.(check bool) "verdict admission" true (ok result = expected)

let complete base_path =
  let selection = match pending base_path with
    | [selection] -> selection
    | _ -> Alcotest.fail "expected exactly one source" in
  match ok (P.terminalize_pending_turn_completed_result
              ~base_path ~keeper_name ~applied_at:3. ~selection ()) with
  | Turn_terminal_committed (Transition_applied _) -> ()
  | _ -> Alcotest.fail "first source transition was not committed"

let project base_path =
  P.project_transition_outbox_result ~base_path ~keeper_name
    ~append_before_retire:(fun _ _ -> Ok ()) ~retain_previous:(fun _ -> false)

let receipt_path base_path (source : Q.stimulus) =
  let owner = P.resolve_owner_identity ~base_path ~keeper_name
    |> Result.map_error P.owner_identity_error_to_string |> ok in
  P.For_testing.verdict_receipt_path owner ~post_id:source.post_id

let test_delivery_stages () =
  with_workspace (fun base_path ->
    let original = {(approved "task-1") with urgency = Immediate} in
    let retry = {(approved "task-1") with arrived_at = 100.} in
    let changed = match retry.payload with
      | Task_outcome row -> {retry with payload = Task_outcome {row with to_verification_id = "changed"}}
      | _ -> Alcotest.fail "expected approval" in
    let rejects_conflict () =
      let before = load base_path in
      Alcotest.(check bool) "conflicting source withheld" true
        (Result.is_error (send base_path changed));
      Alcotest.(check bool) "queue unchanged" true (before = load base_path)
    in
    check Verdict_pending (send base_path original);
    let before = pending base_path in
    check Verdict_pending (send base_path retry);
    Alcotest.(check bool) "no change to the prior ACK identity" true (before = pending base_path);
    rejects_conflict ();
    complete base_path;
    check Verdict_settled (send base_path retry);
    rejects_conflict ();
    ok (project base_path);
    check Verdict_settled (send base_path retry);
    let next = rejected "incomplete" in
    check Verdict_pending (send base_path next);
    complete base_path;
    ok (project base_path);
    let state = load base_path in
    Alcotest.(check bool) "previous receipt displaced" true
      (match S.projected_dispositions state with
       | [Current_receipt r] -> S.transition_source r.transition = next
       | _ -> false);
    P.For_testing.reset_snapshot_cache_for_testing ();
    check Verdict_settled (send base_path retry);
    rejects_conflict ();
    Alcotest.(check bool) "another rejection reason is not a replay" true
      (Result.is_error (send base_path (rejected "changed")));
    Alcotest.(check bool) "a settled post is never pending again" true (pending base_path = []))

let test_receipt_failure_preserves_outbox () =
  with_workspace (fun base_path ->
    let source = rejected "review both rows" in
    check Verdict_pending (send base_path source);
    complete base_path;
    ok (project base_path);
    (* The new source displaces the previous full receipt. The older
       snapshot has no separate digest, as on upgrade. *)
    check Verdict_pending (send base_path (approved "task-5"));
    complete base_path;
    let path = receipt_path base_path source in
    Unix.mkdir path 0o700;
    let outbox = S.transition_outbox (load base_path) in
    Alcotest.(check int) "next transition still pending" 1 (List.length outbox);
    Alcotest.(check bool) "receipt failure blocks projection" true (Result.is_error (project base_path));
    Alcotest.(check bool) "outbox unchanged" true (outbox = S.transition_outbox (load base_path));
    Alcotest.(check bool) "unreadable receipt blocks replay" true
      (Result.is_error (send base_path source));
    Unix.rmdir path;
    ok (project base_path);
    check Verdict_settled (send base_path source);
    Out_channel.with_open_bin path (fun out -> output_string out "damaged");
    Alcotest.(check bool) "damaged receipt blocks replay" true
      (Result.is_error (send base_path source));
    Alcotest.(check bool) "no source created" true (pending base_path = []))

let test_operator_resolution transfer () =
  with_workspace (fun base_path ->
    let source = approved "task-6" in
    check Verdict_pending (send base_path source);
    let selection = List.hd (pending base_path) in
    let source_incarnation = selection.admitted_revision in
    let operator_operation_id = "operator-task-verdict" in
    let result =
      if transfer then
        let target_trace_id = ok (Keeper_id.Trace_id.of_string "next-trace") in
        P.transfer_pending_accepted_result ~base_path ~keeper_name ~applied_at:2.
          ~transfer:{source; source_incarnation; operator_operation_id;
            from_keeper = keeper_name; to_keeper = "another"; target_trace_id} ()
      else
        P.cancel_pending_accepted_result ~base_path ~keeper_name ~applied_at:2.
          ~cancellation:{source; source_incarnation; operator_operation_id; reason = "operator"} ()
    in
    (match ok result with
     | Transition_applied _ -> ()
     | _ -> Alcotest.fail "operator action was not recorded");
    check Verdict_settled (send base_path source);
    ok (project base_path);
    check Verdict_settled (send base_path source);
    Alcotest.(check bool) "original owner cannot replay a withdrawn verdict" true
      (pending base_path = []))

let test_reject_wrong_source () =
  with_workspace (fun base_path ->
    let source = approved "task-7" in
    List.iter (fun invalid ->
      Alcotest.(check bool) "noncanonical source refused" true
        (Result.is_error (send base_path invalid)))
      [ {source with payload = Bootstrap}; {source with post_id = (approved "task-8").post_id} ];
    Alcotest.(check bool) "no pending source" true (pending base_path = []))

let test_unconfirmed_visible_write () =
  with_workspace (fun base_path ->
    let source = approved "task-3" in
    let confirmations = ref 0 in
    let confirm_snapshot path state =
      incr confirmations;
      Fs_compat.mkdir_p (Filename.dirname path);
      match Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
        ~sync_file:(fun _ -> ())
        ~sync_parent:(fun _ -> raise (Unix.Unix_error (Unix.EIO, "fsync", "parent")))
        path (Keeper_event_queue_snapshot_codec.encode_state state) with
      | Error ({stage = Fs_compat.After_rename; _} as error) ->
        Error (Fs_compat.atomic_replace_failure_to_string error)
      | Error _ | Ok () -> Alcotest.fail "expected an unconfirmed visible rename"
    in
    let attempt () =
      P.For_testing.enqueue_verdict_with_confirmation ~confirm_snapshot ~base_path ~keeper_name source
    in
    Alcotest.(check bool) "initial uncertainty" true (Result.is_error (attempt ()));
    let visible = pending base_path in
    Alcotest.(check int) "written before failed sync" 1 (List.length visible);
    Alcotest.(check bool) "visible does not prove durable" true (Result.is_error (attempt ()));
    Alcotest.(check int) "second sync attempted" 2 !confirmations;
    check Verdict_pending (send base_path source);
    Alcotest.(check bool) "same selection after confirmation" true (pending base_path = visible))

let () =
  Alcotest.run "Task verdict receipts"
    [ "replay",
      [ Alcotest.test_case "pending, terminal and displaced" `Quick test_delivery_stages
      ; Alcotest.test_case "failed receipt keeps the transition" `Quick test_receipt_failure_preserves_outbox
      ; Alcotest.test_case "respect operator cancellation" `Quick (test_operator_resolution false)
      ; Alcotest.test_case "respect transfer away" `Quick (test_operator_resolution true)
      ; Alcotest.test_case "reject unrelated and inconsistent posts" `Quick test_reject_wrong_source
      ; Alcotest.test_case "uncertain rename must cross the barrier" `Quick test_unconfirmed_visible_write
      ] ]

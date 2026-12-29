(** Older source-bearing verdicts must stay answerable after the queue
    drops its projected witness. These tests use the real ledger writer. *)
module P = Keeper_event_queue_persistence
module Q = Keeper_event_queue
module Ledger = Masc.Keeper_reaction_ledger
module Fresh = Masc_test_deps.Fresh_process

let keeper_name = "history-owner"
let ok = function Ok value -> value | Error detail -> Alcotest.fail detail

let source task_id : Q.stimulus =
  let outcome : Q.task_outcome =
    { to_task_id = task_id; to_verification_id = "verification-1";
      to_producer = keeper_name;
      to_authority = Masc_domain.Human_operator { operator_id = "judge" } } in
  { post_id = Q.task_outcome_post_id outcome;
    payload = Task_outcome outcome; urgency = Low; arrived_at = 1. }

let with_root f =
  let base_path = Filename.temp_dir "verdict-history-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () -> f base_path)

let retained ~base_path = Ledger.retained_verdict_result ~base_path ~keeper_name
let lookup ~base_path verdict =
  retained ~base_path verdict |> Result.map (function
    | P.No_record -> false | Forwarded_only | Incomplete_transfers | Delivered -> true)

let with_transfer f =
  with_root (fun base_path ->
    let verdict = source "task-1" in
    let sent = P.enqueue_verdict_result ~base_path ~keeper_name
        ~retained_verdict:(retained ~base_path) verdict |> ok in
    Alcotest.(check bool) "new Keeper has no earlier receipts" true (sent = P.Verdict_pending);
    let selection = List.hd (ok (P.pending_selections_result ~base_path ~keeper_name)) in
    let transfer : P.accepted_transfer =
      { source = verdict; source_incarnation = selection.admitted_revision;
        from_keeper = keeper_name; to_keeper = "second";
        target_trace_id = ok (Keeper_id.Trace_id.of_string "second-trace");
        operator_operation_id = "move-verdict" } in
    let receipt = match ok (P.transfer_pending_accepted_result ~base_path ~keeper_name
        ~applied_at:2. ~transfer ()) with
      | Transition_applied receipt -> receipt
      | _ -> Alcotest.fail "expected transfer" in
    (match ok (P.project_accepted_transfer_guarded_result ~base_path
       ~history:(Ledger.transfer_history ~base_path ~keeper_name:transfer.to_keeper)
       ~keeper_name:transfer.to_keeper ~transfer ~after_commit:ignore
       ~authorize_first_projection:(fun () -> Ok ())) with
     | Transfer_projection_result Transfer_projected -> ()
     | _ -> Alcotest.fail "first target projection failed");
    ok (Ledger.project_event_queue_transition_outbox_result
      ~base_path ~keeper_name ~expected_transition_id:receipt.transition_id);
    let store = Dated_jsonl.open_store (Ledger.location ~base_path ~keeper_name) in
    let entries = ref [] in
    Dated_jsonl.iter_all_entries_with_path_result store (fun ~path _ -> entries := path :: !entries)
      |> Result.map_error Dated_jsonl.read_error_to_string |> ok;
    let path = match !entries with
      | [path] -> path
      | _ -> Alcotest.fail "expected a single source-bearing transfer" in
    Alcotest.(check bool) "complete transfer-only history is distinct" true
      (ok (retained ~base_path verdict) = P.Forwarded_only);
    f ~base_path ~verdict ~path)

let layout_corruption ~month () =
  with_transfer (fun ~base_path ~verdict ~path ->
    let original = if month then Filename.dirname path else path in
    let corrupt = Filename.concat (Filename.dirname original)
        (if month then "2026-13" else "32.jsonl") in
    Unix.rename original corrupt;
    Alcotest.(check bool) "unknown layout must not establish absence" true
      (Result.is_error (lookup ~base_path verdict));
    Unix.rename corrupt original;
    Alcotest.(check bool) "replacement inventory can recover" true
      (ok (lookup ~base_path verdict)))

let damaged_row ~torn () =
  with_transfer (fun ~base_path ~verdict ~path ->
    let original = In_channel.with_open_bin path In_channel.input_all in
    let rec change_owner = function
      | `Assoc fields ->
        `Assoc (List.map (function
          | "from_keeper", _ -> "from_keeper", `String "different"
          | field, value -> field, change_owner value) fields)
      | value -> value in
    let corrupted =
      if torn then String.trim original
      else Yojson.Safe.from_string original |> change_owner |> Yojson.Safe.to_string
           |> fun row -> row ^ "\n" in
    Alcotest.(check bool) "changed a real receipt" true (not (String.equal original corrupted));
    ok (Fs_compat.save_file_atomic path corrupted);
    Alcotest.(check bool) "cannot confirm a torn row or a transfer from someone else" true
      (Result.is_error (lookup ~base_path verdict));
    ok (Fs_compat.save_file_atomic path original);
    Alcotest.(check bool) "atomic repair restores proof" true (ok (lookup ~base_path verdict)))

let wrong_post () =
  with_transfer (fun ~base_path ~verdict ~path ->
    let replacement = { verdict with post_id = (source "task-3").post_id } in
    let rec change = function
      | `Assoc fields ->
        `Assoc (List.map (function
          | "post_id", _ -> "post_id", `String replacement.post_id
          | "stimulus_id", _ -> "stimulus_id", `String (Ledger.stimulus_id_of_event_queue replacement)
          | field, value -> field, change value) fields)
      | value -> value in
    let row = Yojson.Safe.from_file path |> change |> Yojson.Safe.to_string in
    ok (Fs_compat.save_file_atomic path (row ^ "\n"));
    Alcotest.(check bool) "post id must be derived from the typed verdict" true
      (Result.is_error (lookup ~base_path verdict)))

let duplicate_identity () =
  with_transfer (fun ~base_path ~verdict ~path ->
    let copy = Filename.concat (Filename.dirname path)
        (if String.equal (Filename.basename path) "01.jsonl" then "02.jsonl" else "01.jsonl") in
    Unix.link path copy;
    Alcotest.(check bool) "one file cannot stand for two dates" true
      (Result.is_error (lookup ~base_path verdict));
    Unix.unlink copy;
    ok (Fs_compat.save_file_atomic copy (In_channel.with_open_bin path In_channel.input_all));
    Alcotest.(check bool) "two identical receipts can establish the same verdict" true
      (ok (lookup ~base_path verdict));
    Unix.unlink path;
    Alcotest.(check bool) "retention keeps remaining source" true (ok (lookup ~base_path verdict));
    Unix.unlink copy;
    Alcotest.(check bool) "retired files do not stay cached as evidence" false
      (ok (lookup ~base_path verdict)))

let nonfinite_source () =
  with_transfer (fun ~base_path ~verdict ~path ->
    let original = In_channel.with_open_bin path In_channel.input_all in
    let rec nonfinite = function
      | `Assoc fields ->
        `Assoc (List.map (function
          | "arrived_at_unix", _ -> "arrived_at_unix", `Float infinity
          | field, value -> field, nonfinite value) fields)
      | value -> value in
    let damaged = Yojson.Safe.from_string original |> nonfinite
        |> Yojson.Safe.pretty_to_string |> String.split_on_char '\n' |> String.concat "" in
    let damaged = damaged ^ "\n" in
    ok (Fs_compat.save_file_atomic path damaged);
    Alcotest.(check bool) "invalid nested time withholds settlement" true
      (Result.is_error (lookup ~base_path verdict));
    List.iter (fun rows ->
      ok (Fs_compat.save_file_atomic path rows);
      Alcotest.(check bool) "valid receipt survives a malformed neighbor" true
        (ok (lookup ~base_path verdict));
      Alcotest.(check bool) "damaged history cannot authorize a return" true
        (ok (retained ~base_path verdict) = P.Incomplete_transfers);
      Alcotest.(check bool) "unknown delivery cannot prove absence" true
        (Result.is_error (lookup ~base_path (source "task-never-sent"))))
      [damaged ^ original; original ^ damaged])

let nonfinite_board_clock () =
  with_transfer (fun ~base_path ~verdict ~path ->
    let board : Q.stimulus =
      { post_id = "board-post"; urgency = Normal; arrived_at = 2.;
        payload = Board_attention
          { candidate_id = "legacy-candidate"; admission = Judged_relevant;
            signal = { kind = Post_created; author = "writer"; title = "title";
                       content = "text"; hearth = None; updated_at = Some 1.;
                       audience = Audience_discoverable } } } in
    ok (P.update_result ~base_path ~keeper_name (fun q -> Q.enqueue q board));
    let entry = List.hd (ok (P.pending_selections_result ~base_path ~keeper_name)) in
    let cancellation : P.accepted_cancellation =
      { source = board; source_incarnation = entry.admitted_revision;
        operator_operation_id = "cancel-board"; reason = "cancel" } in
    let receipt = match ok (P.cancel_pending_accepted_result ~base_path ~keeper_name
        ~applied_at:3. ~cancellation ()) with
      | Transition_applied receipt -> receipt
      | _ -> Alcotest.fail "expected Board cancellation" in
    ok (Ledger.project_event_queue_transition_outbox_result ~base_path ~keeper_name
          ~expected_transition_id:receipt.transition_id);
    let rec invalidate = function
      | `Assoc fields -> `Assoc (List.map (function
          | "updated_at_unix", _ -> "updated_at_unix", `Float nan
          | key, value -> key, invalidate value) fields)
      | value -> value in
    let rows = In_channel.with_open_bin path In_channel.input_lines in
    Alcotest.(check int) "shared day" 2 (List.length rows);
    let damaged = List.map (fun line -> Yojson.Safe.from_string line |> invalidate
        |> Yojson.Safe.pretty_to_string |> String.split_on_char '\n' |> String.concat "") rows in
    ok (Fs_compat.save_file_atomic_strict path (String.concat "\n" damaged ^ "\n"));
    Alcotest.(check bool) "Task receipt still readable" true (ok (lookup ~base_path verdict));
    Alcotest.(check bool) "invalid Board data cannot prove absence" true
      (ok (Ledger.retained_board_result ~base_path ~keeper_name board)
       = Keeper_event_queue_transition_laws.Retained.Incomplete))

let repaired_transfer_history () =
  with_transfer (fun ~base_path ~verdict ~path ->
    let module S = Keeper_event_queue_state in
    let owner = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    let snapshot = Filename.concat owner P.snapshot_filename in
    (* The older queue dropped the projected disposition without a digest. *)
    let revision = S.revision (ok (P.load_state_result ~base_path ~keeper_name)) in
    ok (Fs_compat.save_file_atomic_strict snapshot
      (Keeper_event_queue_snapshot_codec.encode_state (S.with_revision revision S.empty)));
    P.For_testing.reset_snapshot_cache_for_testing ();
    let read () = In_channel.with_open_bin path In_channel.input_all in
    let original = read () in
    ok (Fs_compat.save_file_atomic path (original ^ "{}\n"));
    let history = Ledger.transfer_history ~base_path ~keeper_name in
    let returning : P.accepted_transfer =
      { source = verdict; source_incarnation = 1L; from_keeper = "second"; to_keeper = keeper_name
      ; operator_operation_id = "return-repaired"; target_trace_id = ok (Keeper_id.Trace_id.of_string "back") } in
    let check_target () = P.check_fresh_transfer_result ~history ~base_path ~keeper_name
        ~transfer:returning in
    Alcotest.(check bool) "delivery confirmed despite missing negative evidence" true
      (ok (P.enqueue_verdict_result ~base_path ~keeper_name
         ~retained_verdict:(retained ~base_path) verdict) = P.Verdict_settled);
    Alcotest.(check bool) "incomplete evidence blocks return" true (Result.is_error (check_target ()));
    ok (Fs_compat.save_file_atomic path original);
    ok (check_target ());
    ignore (ok (P.project_accepted_transfer_guarded_result ~base_path ~keeper_name
      ~history ~transfer:returning ~after_commit:ignore ~authorize_first_projection:(fun () -> Ok ())));
    let selection = List.hd (ok (P.pending_selections_result ~base_path ~keeper_name)) in
    let receipt = match ok (P.terminalize_pending_turn_completed_result
          ~base_path ~keeper_name ~selection ~applied_at:4. ()) with
      | Turn_terminal_committed (Transition_applied receipt) -> receipt
      | _ -> Alcotest.fail "expected the new completion" in
    ok (Ledger.project_event_queue_transition_outbox_result
          ~base_path ~keeper_name ~expected_transition_id:receipt.transition_id);
    let both = read () in
    let reversed = String.split_on_char '\n' both |> List.filter (fun s -> s <> "")
      |> List.rev |> String.concat "\n" in
    List.iter (fun rows ->
      ok (Fs_compat.save_file_atomic path rows);
      Alcotest.(check bool) "transfer order cannot erase a completed turn" true
        (ok (retained ~base_path verdict) = P.Delivered))
      [both; reversed ^ "\n"])

let scheduled occurrence_id : Q.stimulus =
  { post_id = occurrence_id; urgency = Normal; arrived_at = 1.;
    payload = Schedule_due { occurrence_id; schedule_instance_id = "instance";
      schedule_id = "schedule"; due_at = 1.; title = None; message = "wake";
      payload_digest = "digest"; result_delivery = None } }

let moves ?attached ~base_path ~order one =
    let module S = Keeper_event_queue_state in
    let receive ~replay (transfer : P.accepted_transfer) =
      let keeper_name = transfer.to_keeper in
      let history = Ledger.transfer_history ~base_path ~keeper_name in
      let authorize_first_projection () =
        if replay then Alcotest.fail "an old projection tried to reauthorize" else Ok () in
      let attach = attached = Some transfer.operator_operation_id in
      match ok (P.project_accepted_transfer_guarded_result
                  ~history ~base_path ~keeper_name ~transfer ~after_commit:ignore
                  ~authorize_first_projection) with
      | Transfer_projection_result Transfer_projected when not (replay || attach) -> ()
      | Transfer_projection_result Transfer_already_projected when replay || attach -> ()
      | _ -> Alcotest.fail "unexpected binding status"
    in
    let move from_keeper to_keeper operator_operation_id =
      let entry : S.pending_selection = one from_keeper in
      let transfer : P.accepted_transfer =
        { from_keeper; to_keeper; operator_operation_id; source = entry.source
        ; source_incarnation = entry.admitted_revision
        ; target_trace_id = ok (Keeper_id.Trace_id.of_string ("trace-" ^ to_keeper)) } in
      ok (P.check_fresh_transfer_result ~base_path ~keeper_name:to_keeper ~transfer
            ~history:(Ledger.transfer_history ~base_path ~keeper_name:to_keeper));
      let receipt = match ok (P.transfer_pending_accepted_result ~base_path ~keeper_name:from_keeper
                               ~transfer ~applied_at:2. ()) with
        | Transition_applied receipt -> receipt
        | _ -> Alcotest.fail "repeated move id" in
      receive ~replay:false transfer;
      transfer, receipt
    in
    let project ((t : P.accepted_transfer), (r : S.transition_receipt)) =
      ok (Ledger.project_event_queue_transition_outbox_result ~base_path ~keeper_name:t.from_keeper
            ~expected_transition_id:r.transition_id) in
    let move from_keeper to_keeper id =
      let sent = move from_keeper to_keeper id in
      if order = `Immediate then project sent;
      sent
    in
    receive, project, move

let without_receiving_projections state =
  let module S = Keeper_event_queue_state in
  let fields = S.to_yojson state |> Yojson.Safe.Util.to_assoc in
  let key = "accepted_transfer_projections" in
  ok (S.of_yojson (`Assoc ((key, `List []) :: List.remove_assoc key fields)))

let lost_projection ~attach () =
  let module S = Keeper_event_queue_state in
  with_root (fun base_path ->
    let wake = scheduled "lost-projection" in
    let load keeper_name = ok (P.load_state_result ~base_path ~keeper_name) in
    let one owner = match S.pending_selections (load owner) with
      | [row] -> row | _ -> Alcotest.fail "expected one admission" in
    let attached = if attach then Some "in" else None in
    let _, _, move = moves ?attached ~base_path ~order:`Immediate one in
    if attach then ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name wake));
    ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name:"origin" wake));
    let transfer, _ = move "origin" keeper_name "in" in
    ignore (move keeper_name "other" "out");
    let live = one "other" in
    let snapshot = Filename.concat
      (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name)
      P.snapshot_filename in
    let lost = without_receiving_projections (load keeper_name) in
    ok (Fs_compat.save_file_atomic_strict snapshot (Keeper_event_queue_snapshot_codec.encode_state lost));
    P.For_testing.reset_snapshot_cache_for_testing ();
    let history = Ledger.transfer_history ~base_path ~keeper_name in
    let retry = P.project_accepted_transfer_guarded_result ~base_path ~keeper_name ~transfer
        ~history ~after_commit:ignore ~authorize_first_projection:(fun () -> Ok ()) in
    Alcotest.(check bool) "old receipt cannot be reissued past a later departure" true
      (Result.is_error retry);
    Alcotest.(check bool) "only the real recipient can run" true
      (load keeper_name = lost && one "other" = live))

let finished_events () =
  let module S = Keeper_event_queue_state in
  with_root (fun base_path ->
    let pending owner = S.pending_selections (ok (P.load_state_result ~base_path ~keeper_name:owner)) in
    let one owner = match pending owner with
      | [row] -> row | _ -> Alcotest.fail "expected one admission" in
    let arrive wake =
      ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name wake)) in
    let finish () =
      match ok (P.terminalize_pending_turn_completed_result ~base_path ~keeper_name
                  ~selection:(one keeper_name) ~applied_at:3. ()) with
      | Turn_terminal_committed (Transition_applied receipt) ->
        ok (Ledger.project_event_queue_transition_outbox_result ~base_path ~keeper_name
              ~expected_transition_id:receipt.transition_id)
      | _ -> Alcotest.fail "the event must finish" in
    let finished wake =
      (Ledger.transfer_history ~base_path ~keeper_name).source_finished wake in
    let first = scheduled "first" and second = scheduled "second" in
    arrive first;
    Alcotest.(check bool) "a waiting event is not finished" false (ok (finished first));
    finish ();
    Alcotest.(check bool) "a finished event is" true (ok (finished first));
    arrive second;
    Alcotest.(check bool) "another event does not count for it" false (ok (finished second));
    finish ();
    Alcotest.(check bool) "a finish written after the last question counts" true
      (ok (finished second));
    let handed_over = scheduled "handed-over" in
    arrive handed_over;
    let _, _, move = moves ~base_path ~order:`Immediate one in
    ignore (move keeper_name "other" "out");
    Alcotest.(check bool) "a handover finishes nothing" false (ok (finished handed_over));
    let store = Dated_jsonl.open_store (Ledger.location ~base_path ~keeper_name) in
    let last = ref None in
    Dated_jsonl.iter_all_entries_with_path_result store (fun ~path _ -> last := Some path)
      |> Result.map_error Dated_jsonl.read_error_to_string |> ok;
    Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600 (Option.get !last)
      (fun channel -> output_string channel "not a row\n");
    Alcotest.(check bool) "an unreadable row leaves an unknown event open to doubt" true
      (Result.is_error (finished (scheduled "never-seen")));
    Alcotest.(check bool) "and takes nothing from a proven finish" true (ok (finished first)))

let stale_receiver repeated () =
  let module S = Keeper_event_queue_state in
  with_root (fun base_path ->
    let schedule = scheduled "stale-receiver" in
    let load keeper_name = ok (P.load_state_result ~base_path ~keeper_name) in
    let one owner = match S.pending_selections (load owner) with
      | [row] -> row | _ -> Alcotest.fail "expected one admission" in
    let receive, _, move = moves ~base_path ~order:`Immediate one in
    let origin = "origin" and other = "other" in
    ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name:origin schedule));
    let first, _ = move origin keeper_name "in" in
    ignore (move keeper_name other "out");
    let older =
      if repeated then (
        let back, _ = move other keeper_name "back" in
        ignore (move keeper_name other "out-again");
        back)
      else first
    in
    (* A raw restore added the very same bytes to the old owner. No one
       transferred the occurrence back to that owner this time. *)
    ok (P.For_testing.checkpoint_with_sync ~base_path ~keeper_name
          ~sync:Fs_compat.sync_file_and_parent_strict (`Add schedule));
    let stray = one keeper_name and live = one other in
    let view keeper_name = ok (P.delivery_view_result ~base_path ~keeper_name ~order:`Intake) in
    let finish keeper_name selection =
      P.terminalize_pending_turn_completed_result ~base_path ~keeper_name
        ~selection ~applied_at:5. () in
    P.For_testing.reset_snapshot_cache_for_testing ();
    receive ~replay:true older;
    let held = view keeper_name in
    Alcotest.(check bool) "only the previous owner's copy is in dispute" true
      (held.deliverable = [] && List.map fst held.held = [stray]
       && (view other).deliverable = [live]);
    Alcotest.(check bool) "a past operation cannot authorize the restored entry" true
      (Result.is_error (finish keeper_name stray));
    Alcotest.(check bool) "the refused completion preserved the queue" true
      (one keeper_name = stray);
    (match ok (finish other live) with
     | Turn_terminal_committed (Transition_applied _) -> ()
     | _ -> Alcotest.fail "the new owner lost its live admission"))

let uncommitted_receiving_stamp () =
  let module S = Keeper_event_queue_state in
  with_root (fun base_path ->
    let wake = scheduled "interrupted" in
    let transfer : P.accepted_transfer =
      { from_keeper="sender"; to_keeper=keeper_name; operator_operation_id="in"
      ; target_trace_id=ok (Keeper_id.Trace_id.of_string "trace-owner")
      ; source=wake; source_incarnation=1L } in
    let history = Ledger.transfer_history ~base_path ~keeper_name in
    let send () = P.project_accepted_transfer_guarded_result ~base_path ~keeper_name
      ~transfer ~history ~authorize_first_projection:(fun () -> Ok ()) ~after_commit:ignore in
    let owner = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    let restore state =
      ok (Fs_compat.save_file_atomic_strict (Filename.concat owner P.snapshot_filename)
        (Keeper_event_queue_snapshot_codec.encode_state state));
      P.For_testing.reset_snapshot_cache_for_testing ()
    in
    ignore (ok (send ()));
    (* Restore the queue from before its commit while leaving the
       receiving stamp in place. A separate ordinary admission would
       take the same arrival number. *)
    restore (S.with_pending (Q.enqueue Q.empty wake) S.empty);
    let snapshot () = ok (P.load_state_result ~base_path ~keeper_name) in
    let before = snapshot () in
    Alcotest.(check bool) "attachment cannot turn a stray stamp into evidence" true
      (Result.is_error (send ()));
    Alcotest.(check bool) "refusal preserves the ordinary admission" true
      (snapshot () = before && S.accepted_transfer_projections before = []);
    restore S.empty;
    Alcotest.(check bool) "recovery may still perform a new insertion" true
      (ok (send ()) = P.Transfer_projection_result P.Transfer_projected);
    Alcotest.(check bool) "the receiving projection is durable" true
      (S.accepted_transfer_projections (snapshot ()) = [transfer]))

let receiving_receipts () =
  let module S = Keeper_event_queue_state in
  with_root (fun base_path ->
    let wake = scheduled "receiving" in
    let origin = "origin" in
    let one keeper_name = match ok (P.pending_selections_result ~base_path ~keeper_name) with
      | [entry] -> entry | _ -> Alcotest.fail "expected one pending admission" in
    let stamps () =
      let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
      if not (Sys.file_exists dir) then []
      else Sys.readdir dir |> Array.to_list
        |> List.filter (String.starts_with ~prefix:"schedule-receive-")
        |> List.map (Filename.concat dir) in
    let bytes path = In_channel.with_open_bin path In_channel.input_all in
    let receive, _, move = moves ~base_path ~order:`Immediate one in
    ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name:origin wake));
    let first, _ = move origin keeper_name "in" in
    let first_stamp = List.hd (stamps ()) in
    ignore (move keeper_name origin "out");
    let returning : P.accepted_transfer =
      {first with operator_operation_id="second"; source_incarnation=(one origin).admitted_revision} in
    let history = Ledger.transfer_history ~base_path ~keeper_name in
    let preflight () = ok (P.check_fresh_transfer_result ~base_path ~keeper_name ~transfer:returning
        ~history) in
    preflight ();
    let refused = ok (P.project_accepted_transfer_guarded_result ~base_path ~keeper_name
      ~transfer:returning ~history ~authorize_first_projection:(fun () -> Error ()) ~after_commit:ignore) in
    Alcotest.(check bool) "neither preflight nor refusal installed a stamp" true
      (refused = P.First_projection_rejected () && stamps () = [first_stamp]);
    let second, _ = move origin keeper_name "second" in
    let last = one keeper_name in
    let path = List.find (fun path -> path <> first_stamp) (stamps ()) in
    let saved = bytes path in
    let view () =
      P.For_testing.reset_snapshot_cache_for_testing ();
      ok (P.delivery_view_result ~base_path ~keeper_name ~order:`Intake) in
    let audit () =
      let module D = Masc.Keeper_durable_store in
      let check = Option.get (D.preflight_scan D.Id.Keeper_reaction_ledger) in
      (ok (D.run check ~base_path)).refused in
    let blocked () =
      Alcotest.(check bool) "preflight detects an unprovable return" true (audit () > 0);
      let rows = view () in
      Alcotest.(check bool) "the return cannot be verified" true
        (rows.deliverable = [] && List.map fst rows.held = [last]);
      Alcotest.(check bool) "no new terminal may be written" true
        (Result.is_error (P.terminalize_pending_turn_completed_result ~base_path ~keeper_name
          ~selection:last ~applied_at:3. ()));
      Alcotest.(check bool) "return stays inspectable" true
        (S.pending_selections rows.state = [last] && one keeper_name = last)
    in
    Alcotest.(check int) "preflight accepts the chain" 0 (audit ());
    let snapshot = Filename.concat (Filename.dirname path) P.snapshot_filename in
    let before = bytes snapshot in
    let unbound = without_receiving_projections (view ()).state in
    ok (Fs_compat.save_file_atomic_strict snapshot
        (Keeper_event_queue_snapshot_codec.encode_state unbound));
    blocked ();
    ok (Fs_compat.save_file_atomic_strict snapshot before);
    P.For_testing.reset_snapshot_cache_for_testing ();
    Sys.remove path;
    receive ~replay:true second;
    Alcotest.(check bool) "replaying the old request did not invent evidence" false (Sys.file_exists path);
    blocked ();
    ok (Fs_compat.save_file_atomic path (bytes first_stamp));
    blocked ();
    ok (Fs_compat.save_file_atomic path (saved ^ "0"));
    blocked ();
    ok (Fs_compat.save_file_atomic path saved);
    Alcotest.(check int) "preflight accepts the repaired chain" 0 (audit ());
    Alcotest.(check bool) "the matching stamp restores the same selection" true
      ((view ()).deliverable = [last]))

let two_returns kind order () =
  let module S = Keeper_event_queue_state in
  with_root (fun base_path ->
    let other = "receiver" in
    let original = match kind with
      | `Approval -> source "twice"
      | `Schedule -> scheduled "wake-twice"
      | `Rejection ->
        let verdict : Q.completion_authority_rejection =
          { car_task_id = "twice"; car_verification_id = "verdict"
          ; car_reason = "needs work"
          ; car_authority = Masc_domain.Human_operator { operator_id = "judge" } } in
        { Q.post_id = Q.completion_authority_rejection_post_id verdict
        ; payload = Completion_authority_rejected verdict; urgency = Immediate; arrived_at = 1. }
    in
    let load keeper_name = ok (P.load_state_result ~base_path ~keeper_name) in
    let one owner = match S.pending_selections (load owner) with
      | [row] -> row | _ -> Alcotest.fail "expected one admission" in
    let retry expected =
      match kind with
      | `Approval | `Rejection ->
        let actual = ok (P.enqueue_verdict_result ~base_path ~keeper_name
            ~retained_verdict:(retained ~base_path) original) in
        Alcotest.(check bool) "published state agrees with last admission" true (expected = actual)
      | `Schedule ->
        let resolve owner =
          ok (Masc.Schedule_wake_evidence.resolve ~base_path ~keeper_name:owner
                ~stimulus_id:original.post_id) in
        List.iter (fun owner ->
          match resolve owner, expected with
          | Pending_at row, P.Verdict_pending when row.owner = keeper_name -> ()
          | Terminal_completed_at (name, _, Terminal_evidence_recorded), Verdict_settled
            when name = keeper_name -> ()
          | _ -> Alcotest.fail "the occurrence must follow its last local admission")
          [keeper_name; other]
    in
    (match kind with
     | `Approval | `Rejection -> retry P.Verdict_pending
     | `Schedule -> ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name original)));
    let receive, project, move = moves ~base_path ~order one in
    let out1 = move keeper_name other "there" in
    if kind = `Schedule && order = `Immediate then
      Alcotest.(check bool) "ordinary input cannot impersonate a return" true
        (Result.is_error (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name original));
    let back1 = move other keeper_name "back" in
    let first = one keeper_name in
    let urgency = if first.source.urgency = Q.Low then Q.Immediate else Q.Low in
    ignore (ok (P.reprioritize_pending_result ~base_path ~keeper_name ~selection:first ~urgency ()));
    let out2 = move keeper_name other "there-again" in
    let back2 = move other keeper_name "back-again" in
    let last = one keeper_name in
    Alcotest.(check bool) "new arrival and priority" true
      (last.arrival > first.arrival && last.source.urgency = urgency);
    let moves = [out1; back1; out2; back2] in
    let replay_all () =
      P.For_testing.reset_snapshot_cache_for_testing ();
      let before = load keeper_name, load other in
      List.iter (fun (t, _) -> receive ~replay:true t) (List.rev moves);
      Alcotest.(check bool) "late retries change neither owner" true
        (before = (load keeper_name, load other))
    in
    replay_all ();
    (match order with
     | `Immediate -> ()
     | `Forward -> List.iter project moves
     | `Reverse -> List.iter project (List.rev moves));
    replay_all ();
    retry P.Verdict_pending;
    Alcotest.(check bool) "newest selection survives" true
      (S.pending_selections (load keeper_name) = [last] && S.pending_selections (load other) = []);
    let receipt = match ok (P.terminalize_pending_turn_completed_result
        ~base_path ~keeper_name ~selection:last ~applied_at:3. ()) with
      | Turn_terminal_committed (Transition_applied receipt) -> receipt
      | _ -> Alcotest.fail "last admission must complete" in
    ok (Ledger.project_event_queue_transition_outbox_result ~base_path ~keeper_name
          ~expected_transition_id:receipt.transition_id);
    replay_all ();
    retry P.Verdict_settled;
    Alcotest.(check bool) "no redelivery on either side" true
      (List.for_all (fun owner -> S.pending_selections (load owner) = []) [keeper_name; other]))

let schedule_round_trip newest_first () =
  let module S = Keeper_event_queue_state in
  with_root (fun base_path ->
    let occurrence_id = "round-trip" in
    let schedule = scheduled occurrence_id in
    let other = "receiver" in
    let load keeper_name = ok (P.load_state_result ~base_path ~keeper_name) in
    let one name =
      match S.pending_selections (load name) with
      | [entry] -> entry | _ -> Alcotest.fail "expected one pending occurrence" in
    let project keeper_name (receipt : S.transition_receipt) =
      Ledger.project_event_queue_transition_outbox_result
        ~base_path ~keeper_name ~expected_transition_id:receipt.transition_id in
    let transfer from_keeper to_keeper operator_operation_id =
      let selected = one from_keeper in
      let transfer : P.accepted_transfer =
        { from_keeper; to_keeper; operator_operation_id; source = selected.source
        ; source_incarnation = selected.admitted_revision
        ; target_trace_id = ok (Keeper_id.Trace_id.of_string ("trace-" ^ to_keeper)) } in
      let receipt = match ok (P.transfer_pending_accepted_result ~base_path ~keeper_name:from_keeper
                                ~applied_at:2. ~transfer ()) with
        | Transition_applied receipt -> receipt
        | _ -> Alcotest.fail "expected a fresh move" in
      (match ok (P.project_accepted_transfer_guarded_result
                   ~history:(Ledger.transfer_history ~base_path ~keeper_name:to_keeper)
                   ~base_path ~keeper_name:to_keeper ~transfer ~after_commit:ignore
                   ~authorize_first_projection:(fun () -> Ok ())) with
       | Transfer_projection_result Transfer_projected -> ()
       | _ -> Alcotest.fail "expected a new target entry");
      receipt in
    let complete () =
      match ok (P.terminalize_pending_turn_completed_result ~base_path ~keeper_name
                  ~selection:(one keeper_name) ~applied_at:3. ()) with
      | Turn_terminal_committed (Transition_applied receipt) -> receipt
      | _ -> Alcotest.fail "expected a fresh completion" in
    let enqueue source =
      ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name source)) in
    let resolve () = Masc.Schedule_wake_evidence.resolve
        ~base_path ~keeper_name ~stimulus_id:occurrence_id in
    let finished () =
      P.For_testing.reset_snapshot_cache_for_testing ();
      match ok (resolve ()) with
      | Terminal_completed_at (owner, _, Terminal_evidence_recorded) ->
        Alcotest.(check string) "returned occurrence completed here" keeper_name owner
      | _ -> Alcotest.fail "newer completion hidden by an earlier transfer"
    in
    enqueue schedule;
    let initial = load keeper_name and initial_selection = one keeper_name in
    let away = transfer keeper_name other "away" in
    let outgoing = load keeper_name in
    let projected = ok (S.mark_transition_projected ~transition_id:away.transition_id
        ~retain_previous:(fun _ -> false) outgoing) in
    ignore (ok (P.reprioritize_pending_result ~base_path ~keeper_name:other
        ~selection:(one other) ~urgency:Immediate ()));
    let back = transfer other keeper_name "back" in
    ok (project other back);
    (match ok (resolve ()) with
     | Pending_at selection -> Alcotest.(check string) "returned owner" keeper_name selection.owner
     | _ -> Alcotest.fail "expected pending after return");
    let before_completion = load keeper_name in
    let batch first_owner initial requests =
      let reads = ref 0 in
      let read_state ~base_path:_ owner =
        if not (String.equal first_owner owner) then Ok (load owner)
        else (incr reads; Ok (if !reads = 1 then initial else load owner)) in
      let results = Masc.Schedule_wake_evidence.resolve_with ~read_state ~base_path requests in
      !reads, List.map (fun (_, _, result) -> ok result) results in
    let check_pending label = function
      | Masc.Schedule_wake_evidence.Pending_at item when String.equal item.owner keeper_name -> ()
      | _ -> Alcotest.fail label in
    let reads, results = batch keeper_name outgoing
        [keeper_name, "elsewhere"; other, occurrence_id; other, occurrence_id] in
    List.iter (check_pending "fresh target follows the return") (List.tl results);
    Alcotest.(check int) "newer target shared across both hops" 2 reads;
    let _, results = batch keeper_name projected [keeper_name, occurrence_id] in
    check_pending "a stale first hop is not a real transfer cycle" (List.hd results);
    let read_cycle ~base_path:_ owner =
      Ok (if String.equal owner keeper_name then projected else load owner) in
    (match Masc.Schedule_wake_evidence.resolve_with ~base_path ~read_state:read_cycle
             [keeper_name, occurrence_id] with
     | [_, _, Error _] -> ()
     | _ -> Alcotest.fail "a stable transfer cycle must remain an error");
    let selected = one keeper_name in
    let completed = complete () in
    let first, second = if newest_first then completed, away else away, completed in
    ok (project keeper_name first);
    ok (project keeper_name second);
    finished ();
    let path = Ledger.For_testing.schedule_occurrence_receipt_path
        ~base_path ~keeper_name ~occurrence_id in
    let read () = In_channel.with_open_bin path In_channel.input_all in
    let original = read () in
    (* A later admission is valid only after a transfer. A legitimate
       receiving binding cannot supersede a terminal first generation. *)
    let witness receipt =
      match S.durable_of_projected_receipt receipt with
      | S.Projected_witness w -> w
      | S.Current_receipt _ -> Alcotest.fail "expected a witness" in
    let early_cancel : S.accepted_cancellation =
      { source = schedule; source_incarnation = initial_selection.admitted_revision
      ; reason = "withdrawn"; operator_operation_id = "earlier-cancel" } in
    let earlier =
      [ S.cancel_pending_accepted ~cancellation:early_cancel ~applied_at:2. initial
      ; S.terminalize_pending_turn_completed ~applied_at:2. ~selection:initial_selection initial ] in
    List.iter (fun result ->
      let old = match ok result with
        | _, S.Transition_applied r -> witness r
        | _, Transition_already_applied _ -> Alcotest.fail "expected earlier terminal" in
      let latest = witness completed and state = load keeper_name in
      let module G = Keeper_schedule_generation in
      List.iter (fun (previous, incoming) ->
        Alcotest.(check bool) "two terminal generations conflict in both orders" true
          (G.retain ~base_path ~keeper_name ~state ~previous ~incoming = Ok G.Conflict);
        let row = Option.get (S.schedule_occurrence_of_witness incoming) in
        Alcotest.(check bool) "conflict even with only one queue row and one archive" true
          (Result.is_error (G.resolve ~base_path ~keeper_name ~state [row] (Some previous))))
        [old, latest; latest, old];
      let bytes = S.durable_disposition_to_yojson (S.Projected_witness old) |> Yojson.Safe.to_string in
      ok (Fs_compat.save_file_atomic path bytes);
      Alcotest.(check bool) "the live consumer cannot infer a later success" true
        (Result.is_error (resolve ()));
      Alcotest.(check string) "the consumer does not rewrite evidence" bytes (read ());
      ok (Fs_compat.save_file_atomic path original)) earlier;
    let conflict : S.accepted_cancellation =
      { source = selected.source; source_incarnation = selected.admitted_revision
      ; reason = "alternate disposition"; operator_operation_id = "different-outcome" } in
    let conflicting = match ok (S.cancel_pending_accepted
        ~cancellation:conflict ~applied_at:3. before_completion) with
      | _, Transition_applied r -> S.durable_of_projected_receipt r
      | _ -> Alcotest.fail "expected alternate receipt" in
    let contradictory = S.durable_disposition_to_yojson conflicting |> Yojson.Safe.to_string in
    enqueue {Q.post_id = "next"; urgency = Normal; arrived_at = 4.; payload = Bootstrap};
    let later = complete () in
    if not newest_first then (
      ok (Fs_compat.save_file_atomic path contradictory);
      ignore (ok (Ledger.schedule_occurrence_receipt_result ~base_path ~keeper_name ~occurrence_id));
      Alcotest.(check bool) "same generation cannot both cancel and complete" true
        (Result.is_error (resolve ()));
      Alcotest.(check bool) "conflict retains the unrelated transition" true
        (Result.is_error (project keeper_name later));
      Alcotest.(check string) "preserve conflicting receipt" contradictory (read ());
      ok (Fs_compat.save_file_atomic path original));
    ok (project keeper_name later);
    Alcotest.(check int) "later transition drains" 0
      (List.length (S.transition_outbox (load keeper_name)));
    finished ();
    let _, results = batch keeper_name before_completion
        [keeper_name, "unrelated"; keeper_name, occurrence_id] in
    (match results with
     | [_; Terminal_completed_at (owner, _, Terminal_evidence_recorded)] when owner = keeper_name -> ()
     | _ -> Alcotest.fail "stale pending and a new retired receipt require a fresh read");
    let archived = ok (Ledger.schedule_occurrence_receipt_result
      ~base_path ~keeper_name ~occurrence_id) in
    Alcotest.(check bool) "newest local generation persisted" true
      (Option.map (fun w -> S.Projected_witness w) archived
       = Some (S.durable_of_projected_receipt completed)))

let schedule_receipt_retry () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_root (fun base_path ->
    let occurrence_id = "occurrence-signed" in
    let schedule : Q.stimulus =
      { post_id = occurrence_id; urgency = Normal; arrived_at = 1.;
        payload = Schedule_due { occurrence_id; schedule_instance_id = "instance";
          schedule_id = "schedule"; due_at = 1.; title = None; message = "wake";
          payload_digest = "digest"; result_delivery = None } } in
    let finish row =
      ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name row));
      let selection = List.hd (ok (P.pending_selections_result ~base_path ~keeper_name)) in
      match ok (P.terminalize_pending_turn_completed_result ~base_path ~keeper_name
                  ~selection ~applied_at:3. ()) with
      | Turn_terminal_committed (Transition_applied receipt) -> receipt.transition_id
      | _ -> Alcotest.fail "expected a new completion"
    in
    let project expected_transition_id =
      Ledger.project_event_queue_transition_outbox_result ~base_path ~keeper_name ~expected_transition_id in
    let first = finish schedule in
    ok (project first);
    let store = Dated_jsonl.open_store (Ledger.location ~base_path ~keeper_name) in
    let check_rows expected =
      let rows = Dated_jsonl.read_recent_result store 3
          |> Result.map_error Dated_jsonl.read_error_to_string |> ok in
      let ids = List.map (function
        | Dated_jsonl.Malformed_json _ -> Alcotest.fail "malformed transition"
        | Dated_jsonl.Parsed row ->
          Yojson.Safe.Util.(row |> member "reaction" |> member "transition_id" |> to_string))
        rows in
      Alcotest.(check (list string)) "one physical ledger row per projected transition" expected ids in
    let later = finish {Q.post_id = "next"; urgency = Normal; arrived_at = 2.; payload = Bootstrap} in
    let current () = ok (P.validate_existing_state_read_only_result ~base_path ~keeper_name) in
    let before = current () in
    let path = Ledger.For_testing.schedule_occurrence_receipt_path
        ~base_path ~keeper_name ~occurrence_id in
    let dir = Filename.dirname path in
    Fs_compat.mkdir_p dir;
    let mode = (Unix.stat dir).st_perm in
    Unix.chmod dir 0o300;
    Fun.protect ~finally:(fun () -> Unix.chmod dir mode) (fun () ->
      (* Rename is allowed but the strict directory open cannot succeed.
         Filesystems that ignore mode bits cannot exercise this boundary. *)
      (match Unix.openfile dir [Unix.O_RDONLY] 0 with
       | fd -> Unix.close fd; Alcotest.skip ()
       | exception Unix.Unix_error (Unix.EACCES, _, _) -> ());
      Alcotest.(check bool) "first sync failed" true (Result.is_error (project later));
      check_rows [first];
      let receipt = ok (Ledger.schedule_occurrence_receipt_result
          ~base_path ~keeper_name ~occurrence_id) in
      Alcotest.(check bool) "the receipt was renamed" true (Option.is_some receipt);
      Alcotest.(check bool) "reading it cannot authorize retirement" true (Result.is_error (project later));
      check_rows [first];
      Alcotest.(check bool) "original completion and next outbox both survive" true (before = current ()));
    ok (project later);
    check_rows [first; later];
    Alcotest.(check int) "retry finished the pending transition" 0
      (List.length (Keeper_event_queue_state.transition_outbox (current ()))))

(* [change] runs once, after the newest ledger file was read and before the
   ledger is listed again: the read opens the older file in between. *)
let while_reading ~path change lookup =
  let older = Filename.(concat (concat (dirname (dirname path)) "2020-01") "01.jsonl") in
  Unix.mkdir (Filename.dirname older) 0o755;
  Out_channel.with_open_bin older (fun oc -> output_char oc '\n');
  let once = lazy (change ()) in
  let result =
    Dated_jsonl.For_testing.with_before_file_open ~path:older
      ~before_open:(fun () -> Lazy.force once) lookup in
  Alcotest.(check bool) "the ledger changed during the read" true (Lazy.is_val once);
  result

(* A write gives a file its new times before its new length. The writer here
   stops between the two, holding the append mutex, until the reader is about
   to wait for that mutex or has given up. *)
let append_while_reading () =
  with_transfer (fun ~base_path ~verdict ~path ->
    let times_changed = Semaphore.Binary.make false in
    let finish = Semaphore.Binary.make false in
    let append () =
      Storage_lock_path.(Append.with_canonical (canonical path)) (fun () ->
        let before = Unix.stat path in
        Unix.utimes path before.st_atime (before.st_mtime +. 1.);
        Semaphore.Binary.release times_changed;
        Semaphore.Binary.acquire finish;
        Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600 path (fun oc ->
          output_char oc '\n')) in
    let writer = ref None in
    let start () =
      writer := Some (Thread.create append ());
      Semaphore.Binary.acquire times_changed in
    let release () = if Option.is_some !writer then Semaphore.Binary.release finish in
    let result =
      Fun.protect ~finally:(fun () -> release (); Option.iter Thread.join !writer) (fun () ->
        Fs_compat.Lstat_between_appends_for_testing.with_before_lock (fun _ -> release ())
          (fun () -> while_reading ~path start (fun () -> lookup ~base_path verdict))) in
    Alcotest.(check bool) "an append does not refuse the read" true (ok result))

let new_day_while_reading () =
  with_transfer (fun ~base_path ~verdict ~path ->
    let newer = Filename.(concat (concat (dirname (dirname path)) "2999-01") "01.jsonl") in
    let start_day () =
      Unix.mkdir (Filename.dirname newer) 0o755;
      Out_channel.with_open_bin newer (fun oc -> output_char oc '\n') in
    Alcotest.(check bool) "a new day file does not refuse the read" true
      (ok (while_reading ~path start_day (fun () -> lookup ~base_path verdict))))

let edit_while_reading edit () =
  with_transfer (fun ~base_path ~verdict ~path ->
    Alcotest.(check bool) "the changed ledger is refused" true
      (Result.is_error (while_reading ~path (fun () -> edit path) (fun () ->
         lookup ~base_path verdict))))

let rewrite_same_length path =
  let before = Unix.stat path in
  let text = In_channel.with_open_bin path In_channel.input_all in
  Out_channel.with_open_gen [ Open_wronly; Open_binary ] 0o600 path (fun oc ->
    output_string oc (String.map (function '1' -> '2' | c -> c) text));
  Unix.utimes path before.st_atime (before.st_mtime +. 1.)

let cut_short path = Unix.truncate path 0

let replace path =
  let text = In_channel.with_open_bin path In_channel.input_all in
  let staged = Filename.temp_file "verdict-history-" ".replacement" in
  Out_channel.with_open_bin staged (fun oc -> output_string oc (text ^ text));
  Unix.rename staged path

(* Older than every file the read lists, so no append can have made it. *)
let start_older_day path =
  let older = Filename.(concat (concat (dirname (dirname path)) "2019-12") "31.jsonl") in
  Unix.mkdir (Filename.dirname older) 0o755;
  Out_channel.with_open_bin older (fun oc -> output_char oc '\n')

let owner_progress () =
  Sys.set_signal Sys.sigalrm Sys.Signal_default;
  ignore (Unix.alarm 20 : int);
  with_root (fun base_path ->
    Eio_main.run @@ fun env ->
    Eio.Switch.run @@ fun sw ->
    let mgr = Eio.Stdenv.domain_mgr env in
    let pool = Domain_pool.create ~sw ~domain_count:1 mgr in
    Keeper_event_queue_snapshot_codec.install ~sw mgr;
    Domain_pool_ref.set pool;
    Fun.protect ~finally:Domain_pool_ref.clear_for_tests (fun () ->
      Executor_pool_ref.For_testing.with_pool (Domain_pool.executor_pool pool) @@ fun () ->
      let locked, signal_locked = Eio.Promise.create () in
      let occupied, signal_occupied = Eio.Promise.create () in
      let caller = Domain.self () in
      let verdict = source "task-2" in
      Eio.Fiber.both
        (fun () ->
          let retained_verdict stimulus =
            Eio.Promise.resolve signal_locked ();
            Eio.Promise.await occupied;
            retained ~base_path stimulus in
          let result = ok (P.enqueue_verdict_result ~retained_verdict ~base_path ~keeper_name verdict) in
          Alcotest.(check bool) "durable writer completed" true (result = P.Verdict_pending))
        (fun () ->
          Eio.Promise.await locked;
          let worker, pending = Domain_pool.submit_cpu ~name:__FUNCTION__ pool (fun () ->
            Eio.Promise.resolve signal_occupied ();
            Domain.self (), P.load_result ~base_path ~keeper_name) in
          Alcotest.(check bool) "shared worker occupied by the reader" true (worker <> caller);
          Alcotest.(check bool) "the waiting reader saw one source" true
            (Q.to_list (ok pending) = [verdict]))))

let cases =
  { Fresh.all = [()]; name = (fun () -> "owner-progress"); run = owner_progress }

let () =
  Fresh.run_requested_case cases;
  Alcotest.run "Verdict history"
    [ "authority",
      [ Alcotest.test_case "invalid day" `Quick (layout_corruption ~month:false)
      ; Alcotest.test_case "invalid month" `Quick (layout_corruption ~month:true)
      ; Alcotest.test_case "incomplete final row" `Quick (damaged_row ~torn:true)
      ; Alcotest.test_case "transfer from another owner" `Quick (damaged_row ~torn:false)
      ; Alcotest.test_case "post and typed payload disagree" `Quick wrong_post
      ; Alcotest.test_case "aliased, repeated and expired receipts" `Quick duplicate_identity
      ; Alcotest.test_case "nonfinite nested arrival" `Quick nonfinite_source
      ; Alcotest.test_case "invalid Board clock does not poison Task evidence" `Quick nonfinite_board_clock
      ; Alcotest.test_case "repaired retained transfer and later completion" `Quick repaired_transfer_history
      ; Alcotest.test_case "events finished on any retained day" `Quick finished_events
      ; Alcotest.test_case "approval returns twice, oldest first" `Quick
          (two_returns `Approval `Forward)
      ; Alcotest.test_case "approval returns twice, newest first" `Quick
          (two_returns `Approval `Reverse)
      ; Alcotest.test_case "approval returns twice, project each hop" `Quick
          (two_returns `Approval `Immediate)
      ; Alcotest.test_case "rejection returns twice, oldest first" `Quick
          (two_returns `Rejection `Forward)
      ; Alcotest.test_case "rejection returns twice, newest first" `Quick
          (two_returns `Rejection `Reverse)
      ; Alcotest.test_case "rejection returns twice, project each hop" `Quick
          (two_returns `Rejection `Immediate)
      ; Alcotest.test_case "uncommitted stamp cannot authorize an attachment" `Quick
          uncommitted_receiving_stamp
      ; Alcotest.test_case "return needs its own receiving stamp" `Quick receiving_receipts
      ; Alcotest.test_case "lost projection with a surviving receiving stamp" `Quick
          (lost_projection ~attach:false)
      ; Alcotest.test_case "lost attachment cannot turn into an insertion" `Quick
          (lost_projection ~attach:true)
      ; Alcotest.test_case "a prior receipt at an intermediate owner" `Quick (stale_receiver false)
      ; Alcotest.test_case "a prior return to the same owner" `Quick (stale_receiver true)
      ; Alcotest.test_case "schedule returns twice, oldest first" `Quick
          (two_returns `Schedule `Forward)
      ; Alcotest.test_case "schedule returns twice, newest first" `Quick
          (two_returns `Schedule `Reverse)
      ; Alcotest.test_case "schedule returns twice, project each hop" `Quick
          (two_returns `Schedule `Immediate)
      ; Alcotest.test_case "return then project old transfer last" `Quick (schedule_round_trip true)
      ; Alcotest.test_case "return then project completion last" `Quick (schedule_round_trip false)
      ; Alcotest.test_case "confirm a visible schedule receipt before retirement" `Quick schedule_receipt_retry
      ; Alcotest.test_case "an append during the read" `Quick append_while_reading
      ; Alcotest.test_case "a new day file during the read" `Quick new_day_while_reading
      ; Alcotest.test_case "a same-length edit during the read" `Quick
          (edit_while_reading rewrite_same_length)
      ; Alcotest.test_case "a cut during the read" `Quick (edit_while_reading cut_short)
      ; Alcotest.test_case "a replacement during the read" `Quick (edit_while_reading replace)
      ; Alcotest.test_case "an older day file during the read" `Quick
          (edit_while_reading start_older_day)
      ; Alcotest.test_case "single shared worker waiting on queue owner" `Quick
          (fun () -> Fresh.check cases () ~within_s:30.
             ~contract:"a retained verdict lookup must progress under the queue lock")
      ] ]

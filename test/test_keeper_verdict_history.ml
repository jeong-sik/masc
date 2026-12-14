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

let lookup ~base_path = Ledger.retained_verdict_result ~base_path ~keeper_name

let with_transfer f =
  with_root (fun base_path ->
    let verdict = source "task-1" in
    let sent = P.enqueue_verdict_result ~base_path ~keeper_name
        ~previously_settled:(lookup ~base_path) verdict |> ok in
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
    Alcotest.(check bool) "exact transfer is evidence" true (ok (lookup ~base_path verdict));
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
      Alcotest.(check bool) "unknown delivery cannot prove absence" true
        (Result.is_error (lookup ~base_path (source "task-never-sent"))))
      [damaged ^ original; original ^ damaged])

let schedule_receipt_retry () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_root (fun base_path ->
    let occurrence_id = "occurrence-signed" in
    let schedule : Q.stimulus =
      { post_id = occurrence_id; urgency = Normal; arrived_at = 1.;
        payload = Schedule_due { occurrence_id; schedule_instance_id = "instance";
          schedule_id = "schedule"; due_at = 1.; title = None; message = "wake";
          payload_digest = "digest"; result_delivery = None; patchbay = None } } in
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
          let previously_settled stimulus =
            Eio.Promise.resolve signal_locked ();
            Eio.Promise.await occupied;
            lookup ~base_path stimulus in
          let result = ok (P.enqueue_verdict_result ~previously_settled ~base_path ~keeper_name verdict) in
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
      ; Alcotest.test_case "confirm a visible schedule receipt before retirement" `Quick schedule_receipt_retry
      ; Alcotest.test_case "single shared worker waiting on queue owner" `Quick
          (fun () -> Fresh.check cases () ~within_s:30.
             ~contract:"a retained verdict lookup must progress under the queue lock")
      ] ]

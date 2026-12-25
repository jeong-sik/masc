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
  P.enqueue_verdict_result ~retained_verdict:(fun _ -> Ok P.No_record) ~base_path ~keeper_name source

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

let test_visible_import_requires_confirmation () =
  with_workspace (fun base_path ->
    check Verdict_pending (send base_path (approved "task-unrelated"));
    let before = load base_path in
    let source = approved "task-older" in
    let expected = receipt_path base_path source in
    let writes = ref 0 and checks = ref 0 in
    let save_receipt path bytes =
      incr writes;
      Alcotest.(check string) "write the expected digest" expected path;
      match Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
        ~sync_file:(fun _ -> ())
        ~sync_parent:(fun _ -> raise (Unix.Unix_error (Unix.EIO, "fsync", "parent")))
        path bytes with
      | Error ({stage = Fs_compat.After_rename; _} as error) ->
        Error (Fs_compat.atomic_replace_failure_to_string error)
      | Error _ | Ok () -> Alcotest.fail "fault must follow the receipt rename"
    in
    let attempt succeed =
      let sync_receipt path =
        incr checks;
        Alcotest.(check string) "sync the receipt, not the queue" expected path;
        if succeed then Fs_compat.sync_file_and_parent_strict path
        else Error "unconfirmed receipt directory" in
      P.For_testing.recover_retained_verdict_with ~save_receipt ~sync_receipt
        ~base_path ~keeper_name source in
    Alcotest.(check bool) "visible import is not yet durable" true (Result.is_error (attempt false));
    Alcotest.(check bool) "receipt was renamed" true (Sys.file_exists expected);
    Alcotest.(check bool) "cached queue cannot confirm receipt" true (Result.is_error (attempt false));
    check Verdict_settled (attempt true);
    Alcotest.(check int) "one import" 1 !writes;
    Alcotest.(check int) "both retries checked the digest" 2 !checks;
    Alcotest.(check bool) "unrelated queue generation unchanged" true (load base_path = before))

let directory base_path =
  Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name

let wal base_path =
  In_channel.with_open_bin (Filename.concat (directory base_path) P.transition_wal_filename)
    In_channel.input_all

let fail_sync base_path target operation =
  let observed = ref 0 and attempted = ref false in
  let sync path =
    if String.equal path target then (attempted := true; Error "injected fsync failure")
    else Fs_compat.sync_file_and_parent_strict path
  in
  P.install_state_change_observer (fun ~base_path:_ ~keeper_name:_ -> incr observed);
  Fun.protect
    ~finally:(fun () -> P.install_state_change_observer (fun ~base_path:_ ~keeper_name:_ -> ()))
    (fun () ->
      let result = P.For_testing.checkpoint_with_sync ~sync ~base_path ~keeper_name operation in
      Alcotest.(check bool) "attempted the requested sync" true !attempted;
      Alcotest.(check bool) "sync failure returned" true (Result.is_error result);
      Alcotest.(check int) "no premature notification" 0 !observed)

let test_first_directory_sync () =
  with_workspace (fun base_path ->
    let source = approved "task-10" in
    fail_sync base_path (directory base_path) (`Strict source);
    let visible = pending base_path in
    Alcotest.(check int) "new file present" 1 (List.length visible);
    let publication = ref false in
    check Verdict_pending
      (P.enqueue_verdict_result ~retained_verdict:(fun _ -> Ok P.No_record) ~base_path ~keeper_name ~after_commit:(fun _ -> publication := true) source);
    Alcotest.(check bool) "reconfirmed before publication" true !publication;
    Alcotest.(check bool) "first admission preserved" true (visible = pending base_path))

let test_reconfirm_pending () =
  with_workspace (fun base_path ->
    let source = approved "task-confirm" in
    let target = directory base_path in
    fail_sync base_path target (`Strict source);
    let selection = List.hd (pending base_path) in
    let source_incarnation = selection.admitted_revision in
    let commits = ref [] and refreshes = ref [] in
    let after_commit queue = commits := Q.to_list queue :: !commits in
    let refresh queue = refreshes := Q.to_list queue :: !refreshes in
    let sync path =
      if String.equal path target then Error "still unconfirmed"
      else Fs_compat.sync_file_and_parent_strict path in
    let attempt () = P.For_testing.checkpoint_with_sync
        ~after_commit ~sync ~base_path ~keeper_name (`Confirm selection) in
    let retry source = P.confirm_pending_result
        ~after_commit ~refresh ~base_path ~keeper_name ~source_incarnation source in
    Alcotest.(check bool) "another failed sync withholds publication" true
      (Result.is_error (attempt ()));
    Alcotest.(check bool) "changed arrival is rejected" true
      (Result.is_error (retry {source with arrived_at = source.arrived_at +. 1.}));
    Alcotest.(check bool) "no speculative callbacks" true (!commits = [] && !refreshes = []);
    ok (retry source);
    Alcotest.(check bool) "reconfirmed entry published" true (!commits = [[source]]);
    ok (retry source);
    Alcotest.(check bool) "same generation refreshes without another commit" true
      (!commits = [[source]] && !refreshes = [[source]]);
    Alcotest.(check bool) "original selection unchanged" true (pending base_path = [selection]);
    ok (P.ack_pending_result ~base_path ~keeper_name ~selection ());
    Alcotest.(check bool) "withdrawn entry cannot be revived" true
      (Result.is_error (retry source) && pending base_path = []);
    check Verdict_pending (send base_path source);
    let later = pending base_path in
    Alcotest.(check bool) "new admission of identical bytes is a different entry" true
      (later <> [selection] && Result.is_error (retry source));
    Alcotest.(check bool) "no publication of a replacement" true
      (later = pending base_path && !commits = [[source]] && !refreshes = [[source]]))

let unrelated : Q.stimulus =
  {post_id = "other"; payload = Q.Bootstrap; urgency = Normal; arrived_at = 2.}

let test_competing_write () =
  with_workspace (fun base_path ->
    let source = approved "task-11" in
    check Verdict_pending (send base_path source);
    complete base_path;
    let before = wal base_path in
    Alcotest.(check bool) "transition recorded" true (before <> "");
    fail_sync base_path (Filename.concat (directory base_path) P.snapshot_filename) (`Add unrelated);
    Alcotest.(check string) "unrelated write cannot discard WAL" before (wal base_path);
    let published = ref [] in
    let retry = P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name
      ~after_commit:(fun queue -> published := Q.to_list queue) unrelated in
    Alcotest.(check bool) "retry finds its original source" true (ok retry = Already_present);
    Alcotest.(check bool) "unconfirmed projection reaches the live queue" true (!published = [unrelated]);
    Alcotest.(check string) "covered row is safely retired" "" (wal base_path);
    Alcotest.(check int) "transition still awaits its ledger" 1
      (List.length (S.transition_outbox (load base_path)));
    ok (project base_path);
    Alcotest.(check string) "recovered checkpoint retires WAL" "" (wal base_path);
    check Verdict_settled (send base_path source);
    Alcotest.(check bool) "unrelated item remains pending" true
      (List.map (fun (item : S.pending_selection) -> item.source) (pending base_path) = [unrelated]))

let test_out_of_order_projection () =
  with_workspace (fun base_path ->
    let source = approved "task-12" in
    check Verdict_pending (send base_path source);
    ok (P.update_result ~base_path ~keeper_name (fun q -> Q.enqueue q unrelated));
    let complete_selection selection =
      match ok (P.terminalize_pending_turn_completed_result ~base_path ~keeper_name
        ~applied_at:4. ~selection ()) with
      | Turn_terminal_committed (Transition_applied receipt) -> receipt.transition_id
      | _ -> Alcotest.fail "expected transition"
    in
    let select row = List.find (fun (s : S.pending_selection) -> s.source = row) (pending base_path) in
    ignore (complete_selection (select source));
    let later = complete_selection (select unrelated) in
    let before = wal base_path in
    Alcotest.(check int) "both transitions committed" 2
      (List.length (S.transition_outbox (load base_path)));
    fail_sync base_path (Filename.concat (directory base_path) P.snapshot_filename) (`Project later);
    Alcotest.(check string) "projecting the later source preserves both records" before (wal base_path);
    let observed = ok (P.validate_existing_state_read_only_result ~base_path ~keeper_name) in
    Alcotest.(check int) "earlier source still awaits projection" 1 (List.length (S.transition_outbox observed));
    Alcotest.(check string) "read-only observation never retires the log" before (wal base_path);
    let file = Filename.concat (directory base_path) P.snapshot_filename in
    fail_sync base_path file `Read;
    fail_sync base_path file (`Add {unrelated with post_id = "cannot-admit"});
    Alcotest.(check string) "repeated failure cannot grow the WAL" before (wal base_path);
    let recovered = load base_path in
    Alcotest.(check bool) "covered snapshot preserves the waiting transition" true (observed = recovered);
    Alcotest.(check string) "read clears only the absorbed journal" "" (wal base_path);
    ok (project base_path);
    Alcotest.(check string) "all records covered" "" (wal base_path);
    check Verdict_settled (send base_path source))

let test_read_time_retirement () =
  with_workspace (fun base_path ->
    let source = rejected "verify all" in
    check Verdict_pending (send base_path source);
    complete base_path;
    let entry = List.hd (S.transition_outbox (load base_path)) in
    let before = wal base_path in
    let workspace = Filename.dirname (Filename.dirname (directory base_path)) in
    fail_sync base_path workspace (`Project entry.receipt.transition_id);
    Alcotest.(check string) "visible projection keeps recovery source" before (wal base_path);
    fail_sync base_path (Filename.concat (directory base_path) P.snapshot_filename) `Read;
    Alcotest.(check string) "mere visibility cannot retire a WAL" before (wal base_path);
    ignore (load base_path);
    Alcotest.(check string) "confirmed projection permits retirement" "" (wal base_path);
    check Verdict_settled (send base_path source))

let test_compact_witness () =
  with_workspace (fun base_path ->
    let old = {(approved "task-13") with urgency = Immediate} in
    check Verdict_pending (send base_path old);
    complete base_path;
    ok (project base_path);
    check Verdict_pending (send base_path (approved "task-14"));
    complete base_path;
    ok (P.project_transition_outbox_result ~base_path ~keeper_name
      ~append_before_retire:(fun _ _ -> Ok ()) ~retain_previous:(fun _ -> true));
    (* Model an older projection with a compact witness but no digest. *)
    Unix.unlink (receipt_path base_path old);
    P.For_testing.reset_snapshot_cache_for_testing ();
    let retry = {(approved "task-13") with arrived_at = 10.} in
    check Verdict_settled (send base_path retry);
    match retry.payload with
    | Task_outcome row ->
      let changed = {retry with payload = Task_outcome {row with to_producer = "other"}} in
      Alcotest.(check bool) "witness binds the producer" true (Result.is_error (send base_path changed))
    | _ -> Alcotest.fail "expected approval")

let test_turn_compact_replay () =
  with_workspace (fun base_path ->
    check Verdict_pending (send base_path (approved "old"));
    let selection = List.hd (pending base_path) in
    complete base_path;
    ok (project base_path);
    let receipt = Option.get (S.last_transition (load base_path)) in
    check Verdict_pending (send base_path (approved "recent"));
    complete base_path;
    ok (P.project_transition_outbox_result ~base_path ~keeper_name
      ~append_before_retire:(fun _ _ -> Ok ()) ~retain_previous:(fun _ -> true));
    let state = load base_path in
    let replay = S.terminalize_pending_turn_completed ~applied_at:8. ~selection in
    (match ok (replay state) with
     | same, Transition_already_applied prior ->
       Alcotest.(check bool) "original receipt and timestamp" true
         (same = state && prior = receipt && S.transition_receipt_is_projected receipt state)
     | _ -> Alcotest.fail "old turn was applied again");
    let rec damage = function
      | `Assoc fields when List.mem_assoc "transition_ref" fields ->
        `Assoc (List.map (function "source_arrived_at", _ -> "source_arrived_at", `Float 8.
                                 | field -> field) fields)
      | `Assoc fields -> `Assoc (List.map (fun (k, v) -> k, damage v) fields)
      | `List items -> `List (List.map damage items)
      | value -> value in
    let altered = ok (S.of_yojson (damage (S.to_yojson state))) in
    Alcotest.(check bool) "changed arrival cannot retire the original WAL" false
      (S.transition_receipt_is_projected receipt altered);
    Alcotest.(check bool) "changed arrival cannot confirm the turn" true
      (Result.is_error (replay altered)))

let prepare_transfer base_path =
  let source = approved "task-outgoing" in
  check Verdict_pending (send base_path source);
  let selection = List.hd (pending base_path) in
  let transfer : P.accepted_transfer =
    { source; source_incarnation = selection.admitted_revision
    ; operator_operation_id = "handoff"; from_keeper = keeper_name; to_keeper = "target"
    ; target_trace_id = ok (Keeper_id.Trace_id.of_string "target-trace") } in
  transfer

let empty_history : P.transfer_history =
  { retained_verdict = (fun _ -> Ok P.No_record); schedule_receipt = (fun ~occurrence_id:_ -> Ok None)
  ; source_finished = (fun _ -> Ok false) }

let place ?(history = empty_history) base_path (transfer : P.accepted_transfer) =
  P.project_accepted_transfer_guarded_result ~history
    ~base_path ~keeper_name:transfer.to_keeper ~transfer
    ~after_commit:ignore ~authorize_first_projection:(fun () -> Ok ())

let test_damaged_sibling_replay () =
  List.iter (fun arrived_at ->
    with_workspace (fun base_path ->
      let damaged = {(approved "task-bad-clock") with arrived_at} in
      let live = approved "task-live-clock" in
      ok (P.update_result ~base_path ~keeper_name (fun q -> Q.enqueue q damaged));
      let initial = List.hd (pending base_path) in
      check Verdict_pending (send base_path live);
      Alcotest.(check bool) "a stored NaN is a stable observation" true
        (Result.is_ok (P.observe_state_result ~base_path ~keeper_name));
      let selection = List.find (fun (row : S.pending_selection) -> row.source=live)
          (pending base_path) in
      let file = Filename.concat (directory base_path) P.snapshot_filename in
      let original = In_channel.with_open_bin file In_channel.input_all in
      (match ok (P.terminalize_pending_turn_completed_result
                   ~base_path ~keeper_name ~applied_at:4. ~selection ()) with
       | Turn_terminal_committed (Transition_applied _) -> ()
       | _ -> Alcotest.fail "the valid sibling could not finish");
      let journal = wal base_path in
      Alcotest.(check int) "one physical WAL row" 1
        (List.length (String.split_on_char '\n' journal) - 1);
      (* The rename may not have survived. Only the pre-state and WAL remain. *)
      let rec change = function
        | `List entries -> `List (List.map change entries)
        | `Assoc fields ->
          `Assoc (List.map (function
            | ("arrived_at_unix" as key), `Float t when Float.equal t 0. ->
              key, `Float (-.t)
            | ("arrived_at_unix" as key), `Float t when not (Float.is_finite t) ->
              key, `Float 0.
            | k,v -> k,change v) fields)
        | value -> value in
      let altered = change (Yojson.Safe.from_string original) |> Yojson.Safe.to_string in
      ok (Fs_compat.save_file_atomic file altered);
      P.For_testing.reset_snapshot_cache_for_testing ();
      Alcotest.(check bool) "a different sibling still prevents WAL replay" true
        (Result.is_error (P.validate_existing_state_read_only_result ~base_path ~keeper_name));
      ok (Fs_compat.save_file_atomic file original);
      P.For_testing.reset_snapshot_cache_for_testing ();
      let state = load base_path in
      Alcotest.(check int) "one transition to project" 1 (List.length (S.transition_outbox state));
      ok (project base_path);
      check Verdict_settled (send base_path live);
      match pending base_path with
      | [row] ->
        Alcotest.(check bool) "only the exact sibling survives" true
          (Stdlib.compare initial row = 0
           && Keeper_event_queue_time.same_clock row.source.arrived_at arrived_at)
      | _ -> Alcotest.fail "the sibling was lost or the completed source returned"))
    [0.; -0.; Float.infinity; Float.neg_infinity; Float.nan]

let damage_recorded_arrival base_path =
  let file = Filename.concat (directory base_path) P.snapshot_filename in
  let state = load base_path in
  let row = match S.last_transition state with
    | Some row -> row
    | None -> Alcotest.fail "missing projected receipt" in
  let change (source : Q.stimulus) = {source with arrived_at = infinity} in
  let write receipt =
    let fields = S.to_yojson state |> Yojson.Safe.Util.to_assoc in
    let json = `Assoc (("last_transition", S.transition_receipt_to_yojson receipt)
                       :: List.remove_assoc "last_transition" fields) in
    ok (Fs_compat.save_file_atomic file (Yojson.Safe.pretty_to_string json));
    P.For_testing.reset_snapshot_cache_for_testing () in
  let damaged = match row.transition with
    | Cancel_accepted c ->
      {row with transition = Cancel_accepted {c with source = change c.source}}
    | Ack_source_terminal ({source_receipt = Turn_completed; _} as a) ->
      let source = change a.source in
      (* Exercise both independent checks. The original turn id cannot
         authenticate a changed source, even before the time check. *)
      write {row with transition = Ack_source_terminal {a with source}};
      Alcotest.(check bool) "changed arrival no longer matches the turn id" true
        (Result.is_error (P.validate_existing_state_read_only_result ~base_path ~keeper_name));
      let operator_operation_id =
        Keeper_event_queue_operation_id.turn ~admitted_revision:a.source_incarnation
          ~source_ref:(Agent_core_sha256.to_hex (S.source_snapshot_ref source)) in
      let transition_id = "pending-source-terminal-ack:" ^ operator_operation_id in
      { row with transition_id; event_id = "keeper-event-queue-transition:" ^ transition_id
      ; transition = Ack_source_terminal {a with source; operator_operation_id} }
    | Ack_source_terminal _ | Transfer_accepted _ ->
      Alcotest.fail "unexpected fixture transition" in
  write damaged

let test_invalid_schedule_times () =
  let occurrence_id = "bad-clock" in
  let schedule due_at : Q.stimulus =
    { post_id=occurrence_id; urgency=Normal; arrived_at=1.
    ; payload=Schedule_due { occurrence_id; schedule_instance_id="instance"
        ; schedule_id="schedule"; due_at; title=None; message="wake"
        ; payload_digest="digest"; result_delivery=None } } in
  let set base_path time =
    ok (P.update_result ~base_path ~keeper_name (fun _ -> Q.enqueue Q.empty (schedule time))) in
  with_workspace (fun base_path ->
    set base_path Float.infinity;
    let selection = List.hd (pending base_path) in
    Alcotest.(check bool) "the ledger also needs a finite due time" true
      (Result.is_error (P.terminalize_pending_turn_completed_result
         ~base_path ~keeper_name ~applied_at:3. ~selection ()));
    Alcotest.(check bool) "no invalid WAL" true (pending base_path = [selection]);
    Alcotest.(check bool) "a fresh enqueue cannot overwrite the stored clock" true
      (Result.is_error (P.update_result ~base_path ~keeper_name
        (fun _ -> Q.enqueue Q.empty (schedule 1.)))));
  with_workspace (fun base_path ->
    set base_path 1.;
    complete base_path;
    ok (project base_path);
    damage_recorded_arrival base_path;
    check Verdict_pending (send base_path (approved "task-next"));
    complete base_path;
    Alcotest.(check bool) "cannot evict an unrecordable schedule" true
      (Result.is_error (project base_path));
    P.For_testing.reset_snapshot_cache_for_testing ();
    Alcotest.(check int) "new source remains available for repair" 1
      (List.length (S.transition_outbox (load base_path))))

let test_old_cancel_before_replacement () =
  with_workspace (fun base_path ->
    let source = approved "task-before-clock-check" in
    check Verdict_pending (send base_path source);
    let source_incarnation = (List.hd (pending base_path)).admitted_revision in
    ignore (ok (P.cancel_pending_accepted_result ~base_path ~keeper_name ~applied_at:3.
      ~cancellation:{source; source_incarnation; operator_operation_id="legacy-cancel";
                     reason="withdraw"} ()));
    ok (project base_path);
    damage_recorded_arrival base_path;
    check Verdict_pending (send base_path (approved "task-after-clock-check"));
    complete base_path;
    let appended = ref false in
    let result = P.project_transition_outbox_result ~base_path ~keeper_name
        ~append_before_retire:(fun _ _ -> appended := true; Ok ())
        ~retain_previous:(fun _ -> true) in
    Alcotest.(check bool) "no unreadable compact witness" true (Result.is_error result);
    Alcotest.(check bool) "refuse before appending" false !appended;
    P.For_testing.reset_snapshot_cache_for_testing ();
    let restored = load base_path in
    Alcotest.(check int) "later outbox remains" 1 (List.length (S.transition_outbox restored));
    match S.last_transition restored with
    | Some { transition=Cancel_accepted old; _ } ->
      Alcotest.(check bool) "full source remains" true (Float.is_infinite old.source.arrived_at)
    | _ -> Alcotest.fail "invalid full cancellation was lost")

let test_legacy_arrival_conflict () =
  List.iter (fun (source : Q.stimulus) ->
    with_workspace (fun base_path ->
      let damaged = {source with arrived_at=Float.infinity} in
      ok (P.update_result ~base_path ~keeper_name (fun q -> Q.enqueue q damaged));
      P.For_testing.reset_snapshot_cache_for_testing ();
      let before = pending base_path in
      Alcotest.(check bool) "legacy infinite arrival survives loading" true
        (List.map (fun (s : S.pending_selection) -> s.source) before = [damaged]);
      Alcotest.(check bool) "invalid pending row cannot confirm a valid retry" true
        (Result.is_error (send base_path source));
      Alcotest.(check bool) "the damaged source remains pending" true (pending base_path = before);
      (* A pre-upgrade consumer may have completed the source. Replacing
         the last full receipt must not turn it into a successful replay. *)
      let refused stage =
        P.For_testing.reset_snapshot_cache_for_testing ();
        Alcotest.(check bool) stage true (Result.is_error (send base_path source)) in
      let selection = List.hd before in
      let source_incarnation = selection.admitted_revision in
      let cancel = P.cancel_pending_accepted_result ~base_path ~keeper_name ~applied_at:3.
          ~cancellation:{source=damaged;source_incarnation;operator_operation_id="invalid";
                         reason="withdraw"} () in
      Alcotest.(check bool) "invalid cancellation cannot commit" true (Result.is_error cancel);
      Alcotest.(check bool) "invalid completion cannot commit" true
        (Result.is_error (P.terminalize_pending_turn_completed_result
           ~base_path ~keeper_name ~applied_at:3. ~selection ()));
      Alcotest.(check bool) "no unusable WAL commitment" true
        (pending base_path = before && S.transition_outbox (load base_path) = []);
      ok (P.update_result ~base_path ~keeper_name (fun _ -> Q.enqueue Q.empty source));
      complete base_path;
      ok (project base_path);
      damage_recorded_arrival base_path;
      refused "old full completion";
      let other = approved "task-independent" in
      check Verdict_pending (send base_path other);
      complete base_path;
      ok (project base_path);
      check Verdict_settled (send base_path other);
      refused "invalid time cannot become a valid digest";
      Alcotest.(check bool) "no replayed work" true (pending base_path = [])))
    [approved "task-bad-time"; rejected "invalid clock"]

let test_invalid_verdict_input () =
  let approval = approved "task-alias" and rejection = rejected "needs work" in
  let edit f = match approval.payload with
    | Q.Task_outcome row -> {approval with payload=Q.Task_outcome (f row)}
    | _ -> Alcotest.fail "expected approval" in
  let inputs =
    [ edit (fun row -> {row with to_producer = " " ^ keeper_name})
    ; edit (fun row -> {row with to_producer = ""})
    ; edit (fun row -> {row with to_verification_id = ""})
    ; edit (fun row -> {row with to_authority = Masc_domain.Human_operator {operator_id=" "}}) ]
    @ List.concat_map (fun arrived_at ->
         [{approval with arrived_at}; {rejection with arrived_at}])
        [Float.nan; Float.infinity; Float.neg_infinity]
  in
  List.iter (fun source ->
    with_workspace (fun base_path ->
      let original = prepare_transfer base_path in
      let before = pending base_path in
      let transfer = {original with source} in
      let target = transfer.to_keeper in
      Alcotest.(check bool) "direct verdict refused" true (Result.is_error (send base_path source));
      Alcotest.(check bool) "original pending source unchanged" true (before = pending base_path);
      Alcotest.(check bool) "transfer preflight refused" true
        (Result.is_error (P.check_fresh_transfer_result ~history:empty_history ~base_path
                            ~keeper_name:target ~transfer));
      Alcotest.(check bool) "target commit refused" true (Result.is_error (place base_path transfer));
      Alcotest.(check bool) "no target state installed" false
        (ok (P.durable_state_exists_result ~base_path ~keeper_name:target));
      ignore (ok (place base_path original));
      Alcotest.(check bool) "a different recipient can accept a valid approval" true
        (List.map (fun (s : S.pending_selection) -> s.source)
           (S.pending_selections (ok (P.load_state_result ~base_path ~keeper_name:target)))
         = [original.source]))) inputs

let test_reverse_before_ledger_repair verdict () =
  with_workspace (fun base_path ->
    let load keeper_name = ok (P.load_state_result ~base_path ~keeper_name) in
    let outstanding keeper_name = S.transition_outbox (load keeper_name) in
    let move from_keeper to_keeper operator_operation_id =
      let selection = match S.pending_selections (load from_keeper) with
        | [entry] -> entry | _ -> Alcotest.fail "expected one pending entry" in
      let transfer : P.accepted_transfer =
        { source = selection.source; source_incarnation = selection.admitted_revision
        ; operator_operation_id; from_keeper; to_keeper
        ; target_trace_id = ok (Keeper_id.Trace_id.of_string ("trace-" ^ to_keeper)) } in
      ignore (ok (P.transfer_pending_accepted_result ~base_path ~keeper_name:from_keeper
                    ~applied_at:4. ~transfer ()));
      transfer
    in
    let retire keeper_name =
      ok (P.project_transition_outbox_result ~base_path ~keeper_name
            ~append_before_retire:(fun _ _ -> Ok ()) ~retain_previous:(fun _ -> false))
    in
    let original = match verdict with
      | `Other -> unrelated
      | `Approval -> approved "task-returned"
      | `Rejection -> rejected "needs work" in
    let retry () = match verdict with
      | `Other -> ()
      | `Approval | `Rejection -> check Verdict_pending (send base_path original) in
    (match verdict with
     | `Other ->
       ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name original))
     | `Approval | `Rejection -> retry ());
    let selection = List.hd (pending base_path) in
    let urgency = if original.urgency = Q.Low then Q.Immediate else Q.Low in
    ignore (ok (P.reprioritize_pending_result ~base_path ~keeper_name ~selection ~urgency ()));
    let source = {original with urgency} in
    let there = move keeper_name "receiver" "there" in
    ignore (ok (place base_path there));
    let back = move "receiver" keeper_name "back" in
    Alcotest.(check int) "first source still awaits its ledger" 1
      (List.length (outstanding keeper_name));
    ignore (ok (place base_path back));
    let returned = List.hd (pending base_path) in
    (match verdict with
     | `Other ->
       let stale = S.resolve_pending_selection ~source_ref:(S.source_snapshot_ref source)
           ~source_incarnation:there.source_incarnation (load keeper_name) in
       Alcotest.(check bool) "old screen cannot withdraw the returned event" true
         (Int64.compare returned.admitted_revision there.source_incarnation > 0
          && Result.is_error stale)
     | `Approval | `Rejection -> retry ());
    retire "receiver";
    P.For_testing.reset_snapshot_cache_for_testing ();
    ignore (ok (place base_path there));
    retire keeper_name;
    retry ();
    let other = { unrelated with post_id = "displace-outgoing" } in
    ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name other));
    let other_entry = List.find (fun (e : S.pending_selection) -> e.source = other) (pending base_path) in
    ignore (ok (P.terminalize_pending_turn_completed_result
      ~base_path ~keeper_name ~applied_at:5. ~selection:other_entry ()));
    retire keeper_name;
    P.For_testing.reset_snapshot_cache_for_testing ();
    (match verdict with
     | `Other -> ()
     | `Approval | `Rejection ->
       let attempted = ref false in
       let result = P.For_testing.recover_retained_verdict_with
         ~save_receipt:(fun _ _ -> Alcotest.fail "digest already installed")
         ~sync_receipt:(fun _ -> attempted := true; Error "unconfirmed prior transfer")
         ~base_path ~keeper_name original in
       Alcotest.(check bool) "returned verdict still requires its digest" true
         (!attempted && Result.is_error result));
    retry ();
    Alcotest.(check bool) "the return keeps its exact selection" true (pending base_path = [returned]);
    ignore (ok (place base_path back));
    Alcotest.(check bool) "both transitions projected" true
      (outstanding keeper_name = [] && outstanding "receiver" = []);
    Alcotest.(check bool) "only the returned post is pending" true
      (Q.to_list (S.pending (load keeper_name)) = [source]
       && S.pending_selections (load "receiver") = []);
    match verdict with
    | `Other -> ()
    | `Approval | `Rejection ->
      ignore (ok (P.reprioritize_pending_result ~base_path ~keeper_name
        ~selection:returned ~urgency:Normal ()));
      retry ();
      let current = List.hd (pending base_path) in
      ignore (move keeper_name "elsewhere" "onward");
      retire keeper_name;
      ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name current.source));
      Alcotest.(check bool) "a former binding cannot prove a new arrival" true
        (Result.is_error (send base_path original)))

let test_return_before_snapshot () =
  with_workspace (fun base_path ->
    let outgoing = prepare_transfer base_path in
    ignore (ok (P.transfer_pending_accepted_result ~base_path ~keeper_name
      ~applied_at:3. ~transfer:outgoing ()));
    ok (project base_path);
    let snapshot = Filename.concat (directory base_path) P.snapshot_filename in
    let saved = In_channel.with_open_bin snapshot In_channel.input_all in
    let returning = { outgoing with operator_operation_id = "return"
                      ; from_keeper = outgoing.to_keeper; to_keeper = keeper_name } in
    ignore (ok (place base_path returning));
    (* Keep the return marker, but expose the state just before the
       snapshot rename. The ordinary insertion can reuse its arrival. *)
    ok (Fs_compat.save_file_atomic_strict snapshot saved);
    P.For_testing.reset_snapshot_cache_for_testing ();
    ignore (ok (P.enqueue_stimulus_if_absent_result
        ~base_path ~keeper_name outgoing.source));
    let before = load base_path in
    Alcotest.(check bool) "uninstalled return cannot attach to another admission" true
      (Result.is_error (place base_path returning));
    Alcotest.(check bool) "the unbound entry remains unchanged" true (before = load base_path);
    Alcotest.(check bool) "marker and unbound entry do not authorize a retry" true
      (Result.is_error (send base_path outgoing.source)))

let test_unbound_return () =
  with_workspace (fun base_path ->
    let source = approved "task-no-return" in
    check Verdict_pending (send base_path source);
    let forged : P.accepted_transfer =
      { from_keeper = "elsewhere"; to_keeper = keeper_name
      ; operator_operation_id = "move-another-priority"; source_incarnation = 1L
      ; target_trace_id = ok (Keeper_id.Trace_id.of_string "target-trace")
      ; source = {source with urgency = Immediate} } in
    Alcotest.(check bool) "no second pending row under another priority" true
      (Result.is_error (place base_path forged));
    complete base_path;
    ok (project base_path);
    let reject_new label =
      let before = load base_path in
      Alcotest.(check bool) label true (Result.is_error (place base_path {forged with source}));
      Alcotest.(check bool) "no new admission or binding" true (before = load base_path) in
    reject_new "a finished Task cannot return";
    ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name source));
    Alcotest.(check bool) "reinserted without an incoming transfer" true
      (Result.is_error (send base_path source));
    reject_new "no new binding on top of a completed turn";
    Alcotest.(check bool) "a binding cannot override a completed turn" true
      (Result.is_error (send base_path source));
    ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name unrelated));
    let selection = List.find (fun (s : S.pending_selection) ->
      s.source = unrelated) (pending base_path) in
    ignore (ok (P.terminalize_pending_turn_completed_result
      ~base_path ~keeper_name ~selection ~applied_at:6. ()));
    ok (project base_path);
    P.For_testing.reset_snapshot_cache_for_testing ();
    Alcotest.(check bool) "archiving a completed turn preserves refusal" true
      (Result.is_error (send base_path source));
    ok (P.ack_pending_result ~base_path ~keeper_name ~selection:(List.hd (pending base_path)) ());
    reject_new "a displaced completion keeps the queue empty")

let test_preflight_and_legacy_transfer () =
  with_workspace (fun base_path ->
    let transfer = prepare_transfer base_path in
    let keeper_name = transfer.to_keeper in
    let history retained =
      {empty_history with retained_verdict = fun _ -> Ok retained} in
    let check_new retained = P.check_fresh_transfer_result ~history:(history retained)
      ~base_path ~keeper_name ~transfer in
    Alcotest.(check bool) "terminal history blocks a new receiving owner" true
      (Result.is_error (check_new Delivered));
    ok (check_new Forwarded_only);
    Alcotest.(check bool) "read-only check did not install a queue" false
      (ok (P.durable_state_exists_result ~base_path ~keeper_name));
    Alcotest.(check bool) "fresh owner is checked again at install" true
      (Result.is_error (place ~history:(history Delivered) base_path transfer));
    Alcotest.(check bool) "no unconfirmed arrival" false
      (ok (P.durable_state_exists_result ~base_path ~keeper_name));
    ignore (ok (place ~history:(history Forwarded_only) base_path transfer));
    Alcotest.(check bool) "source-less replay cannot start a new transfer" true
      (Result.is_error (check_new No_record));
    let unavailable _ = Alcotest.fail "a retained binding needs no new history scan" in
    let retry () =
      P.enqueue_verdict_result ~retained_verdict:unavailable ~base_path ~keeper_name
        transfer.source in
    check Verdict_pending (retry ());
    let selection = List.hd (ok (P.pending_selections_result ~base_path ~keeper_name)) in
    ok (P.ack_pending_result ~base_path ~keeper_name ~selection ());
    ignore (ok (place ~history:{empty_history with retained_verdict = unavailable}
                   base_path transfer));
    check Verdict_settled (retry ());
    Alcotest.(check bool) "legacy return stays consumed" true
      (ok (P.pending_selections_result ~base_path ~keeper_name) = []))

let test_archived_completion () =
  with_workspace (fun base_path ->
    let outgoing = prepare_transfer base_path in
    let returning = { outgoing with operator_operation_id = "after-transfer"
                      ; from_keeper = outgoing.to_keeper; to_keeper = keeper_name } in
    let check_history () =
      let before = load base_path in
      List.iter (fun evidence ->
        let history = {empty_history with retained_verdict = fun _ -> evidence} in
        Alcotest.(check bool) "preflight cannot displace the old terminal" true
          (Result.is_error (P.check_fresh_transfer_result ~base_path ~keeper_name
            ~history ~transfer:returning));
        Alcotest.(check bool) "a previous transfer cannot hide a ledger completion" true
          (Result.is_error (place ~history base_path returning)))
        [Ok P.Delivered; Ok P.Incomplete_transfers; Error "unavailable"];
      Alcotest.(check bool) "no new queue binding" true (before = load base_path) in
    ignore (ok (P.transfer_pending_accepted_result ~base_path ~keeper_name
      ~applied_at:3. ~transfer:outgoing ()));
    check_history ();
    ok (project base_path);
    check_history ();
    ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name unrelated));
    complete base_path;
    ok (P.project_transition_outbox_result ~base_path ~keeper_name
      ~append_before_retire:(fun _ _ -> Ok ()) ~retain_previous:(fun _ -> true));
    check_history ();
    Unix.unlink (receipt_path base_path outgoing.source);
    check_history ();
    ignore (ok (place ~history:{empty_history with retained_verdict = fun _ -> Ok P.Forwarded_only}
                  base_path returning));
    check Verdict_pending (send base_path outgoing.source))

let test_operation_owner () =
  with_workspace (fun base_path ->
    let first = prepare_transfer base_path in
    let second = {first with from_keeper = "another-sender"; source = unrelated} in
    let load () = ok (P.load_state_result ~base_path ~keeper_name:first.to_keeper) in
    let install transfer = ignore (ok (place base_path transfer)) in
    install first;
    install second;
    P.For_testing.reset_snapshot_cache_for_testing ();
    let state = load () in
    Alcotest.(check bool) "same local id from two owners survives restart" true
      (S.accepted_transfer_projections state = [first; second]);
    install first;
    install second;
    Alcotest.(check bool) "same owner's conflicting binding fails" true
      (Result.is_error (place base_path {first with source = unrelated}));
    Alcotest.(check bool) "no duplicate publications" true (state = load ());
    match S.to_yojson state with
    | `Assoc fields ->
      let key = "accepted_transfer_projections" in
      let row = List.hd (Yojson.Safe.Util.to_list (List.assoc key fields)) in
      let repeated = `Assoc ((key, `List [row; row]) :: List.remove_assoc key fields) in
      Alcotest.(check bool) "same owner and operation twice is invalid" true
        (Result.is_error (S.of_yojson repeated))
    | _ -> Alcotest.fail "expected state object")

let test_refuse_wrong_owner () =
  with_workspace (fun base_path ->
    let transfer = { (prepare_transfer base_path) with from_keeper = "different" } in
    let state = load base_path in
    let changed = ref false in
    let journal = Filename.concat (directory base_path) P.transition_wal_filename in
    let bytes () = if Sys.file_exists journal then wal base_path else "" in
    let before = bytes () in
    let result = P.transfer_pending_accepted_result ~base_path ~keeper_name ~applied_at:3.
        ~after_commit:(fun _ -> changed := true) ~transfer () in
    Alcotest.(check bool) "another Keeper cannot remove this post" true (Result.is_error result);
    Alcotest.(check bool) "no cell publication" false !changed;
    Alcotest.(check string) "no new journal entry" before (bytes ());
    Alcotest.(check bool) "same pending selection" true (load base_path = state))

let test_target_checks_authority () =
  with_workspace (fun base_path ->
    let transfer = prepare_transfer base_path in
    let keeper_name = transfer.to_keeper in
    let published = ref 0 and checks = ref 0 in
    let project transfer =
      P.project_accepted_transfer_guarded_result ~history:empty_history ~base_path ~keeper_name ~transfer
        ~after_commit:(fun _ -> incr published)
        ~authorize_first_projection:(fun () -> incr checks; Error "unavailable") in
    let reject () =
      match ok (project transfer) with
      | First_projection_rejected "unavailable" -> ()
      | _ -> Alcotest.fail "expected typed authority rejection" in
    reject ();
    Alcotest.(check bool) "rejection never creates the target" false
      (ok (P.durable_state_exists_result ~base_path ~keeper_name));
    ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name transfer.source));
    let before = ok (P.load_state_result ~base_path ~keeper_name) in
    reject ();
    Alcotest.(check bool) "an existing post cannot authorize a new transfer" true
      (before = ok (P.load_state_result ~base_path ~keeper_name));
    Alcotest.(check int) "the two new bindings require authority" 2 !checks;
    Alcotest.(check int) "no phantom publication" 0 !published);
  with_workspace (fun base_path ->
    let transfer = { (prepare_transfer base_path) with
                     from_keeper = "sender"; to_keeper = keeper_name } in
    complete base_path;
    let snapshot = Filename.concat (directory base_path) P.snapshot_filename in
    fail_sync base_path snapshot (`Add unrelated);
    let durable () = In_channel.with_open_bin snapshot In_channel.input_all, wal base_path in
    let before = durable () in
    Alcotest.(check bool) "a covered row awaits compaction" true (snd before <> "");
    P.For_testing.reset_snapshot_cache_for_testing ();
    let result = P.project_accepted_transfer_guarded_result ~history:empty_history ~base_path ~keeper_name
        ~transfer ~after_commit:(fun _ -> Alcotest.fail "rejected publication")
        ~authorize_first_projection:(fun () -> Error "unavailable") in
    Alcotest.(check bool) "authority rejects before maintenance" true
      (ok result = First_projection_rejected "unavailable");
    Alcotest.(check bool) "no opportunistic checkpoint or compaction" true
      (before = durable ()))

let test_bad_transfer_sender () =
  with_workspace (fun base_path ->
    let transfer = { (prepare_transfer base_path) with from_keeper = "" } in
    let keeper_name = transfer.to_keeper in
    let result = P.project_accepted_transfer_guarded_result ~history:empty_history ~base_path ~keeper_name ~transfer
        ~after_commit:ignore ~authorize_first_projection:(fun () -> Ok ()) in
    Alcotest.(check bool) "no unreadable acceptance can be persisted" true (Result.is_error result);
    Alcotest.(check bool) "target not created" false
      (ok (P.durable_state_exists_result ~base_path ~keeper_name)))

let test_transfer_directory_barrier () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_workspace (fun base_path ->
    let transfer = prepare_transfer base_path in
    let keeper_name = transfer.to_keeper in
    let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    Fs_compat.mkdir_p dir;
    let mode = (Unix.stat dir).st_perm in
    let published = ref [] and checks = ref 0 in
    let project () =
      P.project_accepted_transfer_guarded_result ~history:empty_history ~base_path ~keeper_name ~transfer
        ~after_commit:(fun queue -> published := Q.to_list queue :: !published)
        ~authorize_first_projection:(fun () -> incr checks; Ok ()) in
    let durable () = ok (P.validate_existing_state_read_only_result ~base_path ~keeper_name) in
    Unix.chmod dir 0o300;
    let visible =
      Fun.protect ~finally:(fun () -> Unix.chmod dir mode) (fun () ->
        (match Unix.openfile dir [Unix.O_RDONLY] 0 with
         | fd -> Unix.close fd; Alcotest.skip ()
         | exception Unix.Unix_error (Unix.EACCES, _, _) -> ());
        Alcotest.(check bool) "target sync failure blocks source retirement" true
          (Result.is_error (project ()));
        let visible = durable () in
        Alcotest.(check bool) "the accepted binding was renamed" true
          (S.accepted_transfer_projections visible = [transfer]);
        Alcotest.(check bool) "visible target still requires confirmation" true
          (Result.is_error (project ()));
        Alcotest.(check int) "no premature publication" 0 (List.length !published);
        visible) in
    let retry () = match ok (project ()) with
      | Transfer_projection_result Transfer_already_projected -> ()
      | _ -> Alcotest.fail "expected durable replay" in
    retry ();
    Alcotest.(check bool) "same durable admission" true (visible = durable ());
    Alcotest.(check bool) "publish once after recovery" true (!published = [[transfer.source]]);
    let selection = List.hd (S.pending_selections visible) in
    ok (P.ack_pending_result ~base_path ~keeper_name ~selection ());
    retry ();
    Alcotest.(check int) "do not request authority twice" 1 !checks;
    Alcotest.(check bool) "replay after consumption publishes no old item" true
      (!published = [[]; [transfer.source]] && S.pending_selections (durable ()) = []))

type transfer_file = Outbox | Current | Compact | Fingerprint | Row | Pre_state | Target

let test_damaged_transfer surface () =
  with_workspace (fun base_path ->
    let transfer = prepare_transfer base_path in
    let source = transfer.source in
    (match ok (P.transfer_pending_accepted_result ~base_path ~keeper_name ~applied_at:3.
                 ~transfer ()) with
     | Transition_applied _ -> ()
     | _ -> Alcotest.fail "expected transfer");
    let original_snapshot = Filename.concat (directory base_path) P.snapshot_filename in
    let journal = Filename.concat (directory base_path) P.transition_wal_filename in
    let owner, path, field, replacement =
      match surface with
      | Target ->
        let owner = transfer.to_keeper in
        (match ok (P.project_accepted_transfer_guarded_result ~history:empty_history ~base_path ~keeper_name:owner
                    ~authorize_first_projection:(fun () -> Ok ()) ~after_commit:ignore ~transfer) with
         | Transfer_projection_result Transfer_projected -> ()
         | _ -> Alcotest.fail "expected target publication");
        let target = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) owner in
        ignore (ok (P.validate_existing_state_read_only_result ~base_path ~keeper_name:owner));
        owner, Filename.concat target P.snapshot_filename, "to_keeper", "different"
      | Outbox ->
        (* A first transfer can live only in the WAL. Commit a sibling
           to materialize an exact outbox copy before changing that copy. *)
        ignore (ok (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name unrelated));
        keeper_name, original_snapshot, "from_keeper", "different"
      | Current ->
        ok (project base_path);
        keeper_name, original_snapshot, "from_keeper", "different"
      | Row ->
        Unix.unlink original_snapshot;
        keeper_name, journal, "from_keeper", "different"
      | Pre_state | Compact | Fingerprint ->
        ok (project base_path);
        check Verdict_pending (send base_path (approved "task-another"));
        complete base_path;
        if surface = Pre_state then (
          Unix.unlink original_snapshot;
          keeper_name, journal, "from_keeper", "different")
        else (
          ok (P.project_transition_outbox_result ~base_path ~keeper_name
              ~append_before_retire:(fun _ _ -> Ok ()) ~retain_previous:(fun _ -> true));
          Unix.unlink (receipt_path base_path source);
          if surface = Compact then keeper_name, original_snapshot, "from_keeper", "different"
          else keeper_name, original_snapshot, "transition_ref", String.make 64 '0')
    in
    let rec corrupt = function
      | `Assoc fields -> `Assoc (List.map (fun (name, value) ->
          name, if String.equal name field then `String replacement else corrupt value) fields)
      | `List items -> `List (List.map corrupt items)
      | value -> value in
    let read () = In_channel.with_open_bin path In_channel.input_all in
    let original = read () in
    ignore (ok (P.validate_existing_state_read_only_result ~base_path ~keeper_name:owner));
    let encoded = Yojson.Safe.from_string original in
    let changed = corrupt encoded in
    Alcotest.(check bool) "fixture changed a typed transfer" false (Yojson.Safe.equal changed encoded);
    let bytes = Yojson.Safe.to_string changed ^ "\n" in
    ok (Fs_compat.save_file_atomic path bytes);
    Alcotest.(check bool) "read-only observation rejects contradictory transfer" true
      (Result.is_error (P.validate_existing_state_read_only_result ~base_path ~keeper_name:owner));
    Alcotest.(check bool) "recovery rejects contradictory transfer" true
      (Result.is_error (P.load_state_result ~base_path ~keeper_name:owner));
    if surface <> Target then (
      Alcotest.(check bool) "not a receipt for this Keeper" true (Result.is_error (send base_path source));
      Alcotest.(check bool) "cannot project another owner's transfer" true
        (Result.is_error (project base_path));
      Alcotest.(check bool) "no permanent digest of a damaged transfer" false
        (Sys.file_exists (receipt_path base_path source)));
    Alcotest.(check string) "original evidence retained" bytes (read ());
    ok (Fs_compat.save_file_atomic path original);
    ignore (ok (P.validate_existing_state_read_only_result ~base_path ~keeper_name:owner)))

let () =
  Alcotest.run "Task verdict receipts"
    [ "destination",
      [ Alcotest.test_case "return while source ledger is blocked" `Quick
          (test_reverse_before_ledger_repair `Other)
      ; Alcotest.test_case "approval retry after return" `Quick
          (test_reverse_before_ledger_repair `Approval)
      ; Alcotest.test_case "rejection retry after return" `Quick
          (test_reverse_before_ledger_repair `Rejection)
      ; Alcotest.test_case "marker installed before snapshot" `Quick test_return_before_snapshot
      ; Alcotest.test_case "unbound reinsert and duplicate priority" `Quick test_unbound_return
      ; Alcotest.test_case "read-only check and legacy return" `Quick test_preflight_and_legacy_transfer
      ; Alcotest.test_case "ledger completion takes precedence over all outgoing evidence" `Quick
          test_archived_completion
      ; Alcotest.test_case "operation ids belong to the sending keeper" `Quick test_operation_owner
      ; Alcotest.test_case "authorization failure is read-only" `Quick test_target_checks_authority
      ; Alcotest.test_case "invalid schedule times cannot create unreadable evidence"
          `Quick test_invalid_schedule_times
      ; Alcotest.test_case "invalid retained cancellation never becomes unreadable history"
          `Quick test_old_cancel_before_replacement
      ; Alcotest.test_case "a damaged sibling survives a valid turn and WAL replay"
          `Quick test_damaged_sibling_replay
      ; Alcotest.test_case "an invalid pending arrival cannot confirm a finite retry"
          `Quick test_legacy_arrival_conflict
      ; Alcotest.test_case "unusable verdict cannot authorize publication or transfer"
          `Quick test_invalid_verdict_input
      ; Alcotest.test_case "invalid outgoing identity" `Quick test_bad_transfer_sender
      ; Alcotest.test_case "target rename needs independent confirmation" `Quick test_transfer_directory_barrier ]
    ; "owner",
      [ Alcotest.test_case "reject before journal append" `Quick test_refuse_wrong_owner
      ; Alcotest.test_case "transfer outbox" `Quick (test_damaged_transfer Outbox)
      ; Alcotest.test_case "current receipt" `Quick (test_damaged_transfer Current)
      ; Alcotest.test_case "compact receipt" `Quick (test_damaged_transfer Compact)
      ; Alcotest.test_case "transfer fingerprint" `Quick (test_damaged_transfer Fingerprint)
      ; Alcotest.test_case "journal entry" `Quick (test_damaged_transfer Row)
      ; Alcotest.test_case "journal pre-state" `Quick (test_damaged_transfer Pre_state)
      ; Alcotest.test_case "target projection" `Quick (test_damaged_transfer Target) ]
    ; "replay",
      [ Alcotest.test_case "a visible digest needs its own confirmation" `Quick
          test_visible_import_requires_confirmation
      ; Alcotest.test_case "confirm only the pending incarnation" `Quick test_reconfirm_pending
      ; Alcotest.test_case "first owner directory creation" `Quick test_first_directory_sync
      ; Alcotest.test_case "unrelated write cannot discard transition WAL" `Quick test_competing_write
      ; Alcotest.test_case "out-of-order projection requires complete checkpoint" `Quick test_out_of_order_projection
      ; Alcotest.test_case "read-time WAL retirement requires sync" `Quick test_read_time_retirement
      ; Alcotest.test_case "turn and WAL require the entire witness" `Quick test_turn_compact_replay
      ; Alcotest.test_case "retained compact witness" `Quick test_compact_witness
      ; Alcotest.test_case "pending, terminal and displaced" `Quick test_delivery_stages
      ; Alcotest.test_case "failed receipt keeps the transition" `Quick test_receipt_failure_preserves_outbox
      ; Alcotest.test_case "respect operator cancellation" `Quick (test_operator_resolution false)
      ; Alcotest.test_case "respect transfer away" `Quick (test_operator_resolution true)
      ; Alcotest.test_case "reject unrelated and inconsistent posts" `Quick test_reject_wrong_source
      ; Alcotest.test_case "uncertain rename must cross the barrier" `Quick test_unconfirmed_visible_write
      ] ]

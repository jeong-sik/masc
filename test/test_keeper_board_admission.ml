module Q = Keeper_event_queue
module P = Keeper_event_queue_persistence
module State = Keeper_event_queue_state

let with_owner f =
  let base_path = Filename.temp_dir "board-admission" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () -> f ~base_path ~keeper_name:"reader")

let ok = function Ok x -> x | Error detail -> Alcotest.fail detail

let event ?(content = "post") ?(kind = Q.Post_created)
      ?(admission = Q.Judged_relevant) candidate_id : Q.stimulus =
  { post_id = "shared"; urgency = Normal; arrived_at = 10.;
    payload = Board_attention
      { candidate_id; admission;
        signal = { kind; author = "author"; title = "title"; content; hearth = None;
                   updated_at = None; audience = Audience_discoverable } } }

let enqueue ~base_path ~keeper_name event_id source =
  P.enqueue_board_result ~retained_board:(fun _ -> Ok Keeper_event_queue_transition_laws.Retained.Missing)
    ~base_path ~keeper_name ~event_id ~after_commit:ignore ~refresh:ignore source
  |> ok

let one ~base_path ~keeper_name =
  match P.pending_selections_result ~base_path ~keeper_name |> ok with
  | [ entry ] -> entry
  | _ -> Alcotest.fail "expected one pending selection"

let ack ~base_path ~keeper_name =
  let selection = one ~base_path ~keeper_name in
  P.ack_pending_result ~base_path ~keeper_name ~selection () |> ok

let check =
  let pp fmt result = Format.pp_print_string fmt (match result with
    | P.Board_enqueued -> "enqueued" | P.Board_present -> "present"
    | P.Board_retired -> "retired" | P.Board_conflict -> "conflict"
    | P.Board_receipt_unavailable reason -> "unavailable " ^ reason) in
  Alcotest.check (Alcotest.testable pp ( = ))

let interrupted_ack () =
  with_owner @@ fun ~base_path ~keeper_name ->
  let source = event "a" in
  let submit = enqueue ~base_path ~keeper_name "a" in
  check "initial" Board_enqueued (submit source);
  let selection = one ~base_path ~keeper_name in
  let reached = ref false in
  (match P.For_testing.ack_pending_with_before_write ~base_path ~keeper_name ~selection
           ~before_write:(fun () -> reached := true; failwith "snapshot interrupted") () with
   | Ok () -> Alcotest.fail "interrupted ACK succeeded"
   | Error _ -> Alcotest.(check bool) "snapshot write reached" true !reached);
  P.For_testing.reset_snapshot_cache_for_testing ();
  check "unspent row wins" Board_present (submit source);
  Alcotest.(check bool) "same arrival" true
    (State.same_entry selection (one ~base_path ~keeper_name));
  P.ack_pending_result ~base_path ~keeper_name ~selection () |> ok;
  P.For_testing.reset_snapshot_cache_for_testing ();
  check "completed ACK" Board_retired (submit source);
  check "different admission" Board_conflict (submit (event ~admission:Judgment_failed "a"));
  check "other post" Board_conflict (submit { source with post_id = "elsewhere" });
  check "different owner" Board_enqueued (enqueue ~base_path ~keeper_name:"other" "a" source)

let incomplete_snapshot_sync () =
  with_owner @@ fun ~base_path ~keeper_name ->
  let submit () = enqueue ~base_path ~keeper_name "a" (event "a") in
  check "initial" Board_enqueued (submit ());
  let selection = one ~base_path ~keeper_name in
  let published = ref false and attempted = ref false in
  (match P.For_testing.checkpoint_with_sync ~base_path ~keeper_name
           ~after_commit:(fun _ -> published := true)
           ~sync:(fun _ -> attempted := true; Error "directory unavailable") (`Ack selection) with
   | Error _ -> ()
   | Ok () -> Alcotest.fail "incomplete directory sync acknowledged");
  Alcotest.(check bool) "strict confirmation requested" true !attempted;
  Alcotest.(check bool) "unconfirmed state not published" false !published;
  P.For_testing.reset_snapshot_cache_for_testing ();
  check "retry sees completed rename" Board_retired (submit ())

let legacy_decisions () =
  with_owner @@ fun ~base_path ~keeper_name ->
  let open Keeper_event_queue_transition_laws.Retained in
  let calls = ref 0 in
  let submit result =
    P.enqueue_board_result ~base_path ~keeper_name ~event_id:"a" ~after_commit:ignore ~refresh:ignore
      ~retained_board:(fun _ -> incr calls; Ok result) (event "a") in
  Alcotest.(check bool) "incomplete shared history" true (Result.is_error (submit Incomplete));
  check "different judgment" Board_conflict (ok (submit Disagrees));
  check "exact transition" Board_retired (ok (submit Import));
  check "import survives retention" Board_retired (ok (submit Missing));
  Alcotest.(check int) "import avoids a new history read" 3 !calls

let after_cancellation () =
  with_owner @@ fun ~base_path ~keeper_name ->
  let submit id = enqueue ~base_path ~keeper_name id (event id) in
  let cancel id =
    let selection = one ~base_path ~keeper_name in
    let cancellation : State.accepted_cancellation =
      { source = selection.source; source_incarnation = selection.admitted_revision;
        operator_operation_id = "cancel-" ^ id; reason = "withdrawn" } in
    match P.cancel_pending_accepted_result ~base_path ~keeper_name ~applied_at:20. ~cancellation () |> ok with
    | Transition_applied _ -> ()
    | Transition_already_applied _ | Transition_committed_followup_failed _ ->
      Alcotest.fail "cancellation did not commit cleanly" in
  let project () =
    P.project_transition_outbox_result ~base_path ~keeper_name
      ~append_before_retire:(fun _ _ -> Ok ()) ~retain_previous:(fun _ -> false) |> ok in
  check "initial" Board_enqueued (submit "a");
  cancel "a";
  check "in outbox" Board_retired (submit "a");
  check "same post, other candidate" Board_enqueued (submit "b");
  cancel "b";
  project ();
  check "projected" Board_retired (submit "a");
  check "still in outbox" Board_retired (submit "b");
  project ();
  P.For_testing.reset_snapshot_cache_for_testing ();
  check "after displacement" Board_retired (submit "a");
  check "current" Board_retired (submit "b");
  check "changed after displacement" Board_conflict
    (enqueue ~base_path ~keeper_name "a" (event ~content:"different" "a"));
  Alcotest.(check int) "no recreation" 0
    (P.load_result ~base_path ~keeper_name |> ok |> Q.length)

let scan_all () =
  with_owner @@ fun ~base_path ~keeper_name ->
  let a = event "a" in
  let other = event ~content:"other" "a" in
  let submit = enqueue ~base_path ~keeper_name in
  check "wrong id" Board_conflict (submit "other" a);
  check "empty id" Board_conflict (submit "" (event ""));
  check "wrong kind" Board_conflict (submit "a" {a with payload = Bootstrap});
  check "non-finite arrival" Board_conflict (submit "a" {a with arrived_at = nan});
  check "non-finite edit" Board_conflict
    (submit "a" (event ~kind:(Post_updated { content_updated_at = infinity }) "a"));
  check "initial" Board_enqueued (submit "a" a);
  P.update_result ~base_path ~keeper_name (fun q -> Q.enqueue q other) |> ok;
  check "first row matches" Board_conflict (submit "a" a);
  check "last row matches" Board_conflict (submit "a" other);
  Alcotest.(check int) "both rows retained" 2
    (P.load_result ~base_path ~keeper_name |> ok |> Q.length)

let reprioritized () =
  with_owner @@ fun ~base_path ~keeper_name ->
  let source = event ~admission:Judgment_failed "a" in
  let submit = enqueue ~base_path ~keeper_name "a" in
  check "initial" Board_enqueued (submit source);
  let selection = one ~base_path ~keeper_name in
  let (_ : int64) = P.reprioritize_pending_result ~base_path ~keeper_name ~selection ~urgency:Low () |> ok in
  check "replay" Board_present (submit source);
  let changed = one ~base_path ~keeper_name in
  Alcotest.(check bool) "retained row and urgency" true
    (State.same_entry selection changed && changed.source.urgency = Low);
  ack ~base_path ~keeper_name;
  check "delayed producer" Board_retired (submit { source with arrived_at = 23. })

let stable_identity () =
  with_owner @@ fun ~base_path ~keeper_name ->
  let kinds =
    [ Q.Comment_added { comment_id = "comment"; parent_id = None },
      Q.Comment_added { comment_id = "another"; parent_id = None }
    ; Q.Post_updated { content_updated_at = 15. }, Q.Post_updated { content_updated_at = 16. } ] in
  List.iteri (fun i (kind, changed) ->
    let id = string_of_int i in
    let submit = enqueue ~base_path ~keeper_name id in
    check "initial" Board_enqueued (submit (event ~kind id));
    let reworded = event ~kind ~content:"new display" id in
    check "same live occurrence" Board_present (submit reworded);
    ack ~base_path ~keeper_name;
    check "same retained occurrence" Board_retired (submit reworded);
    check "other occurrence" Board_conflict (submit (event ~kind:changed id))) kinds

let () =
  Alcotest.run "Board admission"
    [ "replay", List.map (fun (name, run) -> Alcotest.test_case name `Quick run)
        [ "interrupted ack", interrupted_ack
        ; "strict directory confirmation", incomplete_snapshot_sync
        ; "import from retained transitions", legacy_decisions
        ; "outbox and displaced cancellation", after_cancellation
        ; "all candidate rows", scan_all
        ; "operator priority", reprioritized
        ; "comment and edit identity", stable_identity ] ]

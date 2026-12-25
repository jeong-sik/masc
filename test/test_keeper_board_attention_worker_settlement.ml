open Test_keeper_board_attention_worker_fixture

module A = Masc.Keeper_board_attention_candidate

module Event_queue = Keeper_event_queue

module J = Masc.Keeper_board_attention_judgment
module P = Masc.Keeper_board_attention_partition
module W = Masc.Keeper_board_attention_worker

(* task-1666: a [Not_relevant] verdict carries nothing across the owner lane
   (nothing is enqueued for the owner to consume --
   keeper_board_attention_candidate.mli: "Relevant judgments cross the owner
   lane only when the owner durably applies and consumes the exact candidate
   judgment"), so the worker settles it the moment it is judged instead of
   waiting for the owner's own heartbeat to run [settle_completed_snapshot]
   -- which never runs at all while that owner is not currently ticking.
   No call to [settle_completed_snapshot] appears anywhere in this test: the
   owner never turns, and the candidate still reaches Consumed. *)
let test_a_not_relevant_judgment_settles_without_an_owner_turn () =
  with_temp_base "board-attention-worker-not-relevant-direct-settle" @@ fun base_path ->
  let discarded = record ~base_path (candidate ~id:"candidate-not-relevant" ()) in
  let execute ~before_visit ~on_advance:_ prepared =
    let attempt = provenance ("attempt-" ^ A.(prepared.candidate_id)) in
    walk_recorded "bind" (before_visit (P.Http_visit attempt));
    Ok (judgment attempt J.Not_relevant)
  in
  (match
     ok
       "judge the discard"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
   with
   | W.Judgment_completed { candidate_id; _ }
     when String.equal candidate_id discarded.candidate_id -> ()
   | W.Judgment_completed _
   | W.Idle
   | W.Contended _
   | W.Rescan_later _
   | W.Candidate_already_consumed _
   | W.Judgment_deferred _
   | W.Partition_blocked _
   | W.Partition_failed _
   | W.Registry_fenced ->
     Alcotest.fail "fixture did not complete the discard's judgment");
  (match (load_one_candidate ~base_path).status, (load_one_partition ~base_path).state with
   | A.Consumed { resolution = A.Judged_and_delivered { delivery = A.Not_relevant; _ }; _ }, P.Settled _ -> ()
   | A.Consumed { resolution = A.Judged_and_delivered { delivery = A.Not_relevant; _ }; _ }, (P.Ready | P.Running _ | P.Completed _ | P.Blocked _) ->
     Alcotest.fail "candidate consumed but its partition never settled"
   | (A.Pending _ | A.Judged _ | A.Consumed _ | A.Judgment_failed _), _ ->
     Alcotest.fail "a Not_relevant verdict waited for an owner turn it never got");
  Alcotest.(check int)
    "nothing was enqueued for the owner"
    0
    (relevant_delivery_count ~base_path ~candidate_id:discarded.candidate_id)
;;

(* Non-relevant judgments settle without queue delivery. *)
let test_discards_do_not_hold_the_owner_delivery_slot () =
  with_temp_base "board-attention-worker-discard-drain" @@ fun base_path ->
  let discarded =
    record ~base_path (candidate ~id:"candidate-discarded" ~recorded_at:1.0 ())
  in
  let admitted =
    record ~base_path (candidate ~id:"candidate-admitted" ~recorded_at:2.0 ())
  in
  let judge_next decision =
    let execute ~before_visit ~on_advance:_ prepared =
      let attempt = provenance ("attempt-" ^ A.(prepared.candidate_id)) in
      walk_recorded "bind" (before_visit (P.Http_visit attempt));
      Ok (judgment attempt decision)
    in
    match
      ok
        "judge next pending"
        (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
    with
    | W.Judgment_completed { candidate_id; _ } -> candidate_id
    | W.Idle
    | W.Contended _
    | W.Rescan_later _
    | W.Candidate_already_consumed _
    | W.Judgment_deferred _
    | W.Partition_blocked _
    | W.Partition_failed _
    | W.Registry_fenced -> Alcotest.fail "fixture did not complete a judgment"
  in
  let first = judge_next J.Not_relevant in
  let second = judge_next J.Relevant in
  Alcotest.(check string)
    "the discard is judged first"
    discarded.candidate_id
    first;
  Alcotest.(check string)
    "the admission is judged second"
    admitted.candidate_id
    second;
  (match
     ok "owner settlement" (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ())
   with
   | W.Partition_settled { candidate_id; _ } ->
     Alcotest.(check string)
       "one call reaches the relevant verdict behind the discard"
       admitted.candidate_id
       candidate_id
   | W.No_completed_partition -> Alcotest.fail "no completion was settled"
   | W.Completed_partitions_held _ ->
     Alcotest.fail "the completed judgment was held behind another judgment");
  Alcotest.(check int)
    "the relevant verdict reached the Keeper queue"
    1
    (relevant_delivery_count ~base_path ~candidate_id:admitted.candidate_id);
  List.iter
    (fun (candidate : A.candidate) ->
       match
         List.find_opt
           (fun (c : A.candidate) ->
              String.equal c.candidate_id candidate.candidate_id)
           (ok "load" (A.load_candidates ~base_path ~keeper_name:"alpha"))
       with
       | Some { status = A.Consumed _; _ } -> ()
       | Some _ | None ->
         Alcotest.failf "candidate %s was left unsettled" candidate.candidate_id)
    [ discarded; admitted ]
;;

let complete_next ~base_path decision =
  let selected = ref None in
  let execute ~before_visit ~on_advance:_ prepared =
    let attempt = provenance ("snapshot-" ^ A.(prepared.candidate_id)) in
    let result = judgment attempt decision in
    walk_recorded "bind snapshot judgment" (before_visit (P.Http_visit attempt));
    selected := Some (prepared, result);
    Ok result
  in
  ignore
    (ok "complete snapshot member"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute));
  match !selected with
  | Some selected -> selected
  | None -> Alcotest.fail "fixture did not execute a judgment"
;;

let delivered_ids ~base_path =
  Event_queue_persistence.load ~base_path ~keeper_name:"alpha"
  |> Event_queue.to_list
  |> List.filter_map (fun (source : Event_queue.stimulus) ->
    match source.payload with
    | Event_queue.Board_attention attention -> Some attention.candidate_id
    | _ -> None)
;;

let test_completed_snapshot_delivers_all_relevant_in_order () =
  with_temp_base "board-completed-snapshot" @@ fun base_path ->
  let decisions =
    J.Relevant :: List.init 12 (fun _ -> J.Not_relevant) @ [ J.Relevant; J.Relevant ]
  in
  let candidates =
    List.mapi
      (fun index _ ->
        record ~base_path
          (candidate ~id:(Printf.sprintf "snapshot-%02d" index)
             ~recorded_at:(float_of_int (index + 1)) ()))
      decisions
  in
  List.iter (fun decision -> ignore (complete_next ~base_path decision)) decisions;
  ignore (ok "settle all ready judgments"
    (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ()));
  let expected =
    List.filter_map
      (fun ((candidate : A.candidate), decision) ->
        if decision = J.Relevant then Some candidate.candidate_id else None)
      (List.combine candidates decisions)
  in
  Alcotest.(check (list string)) "every relevant judgment delivered FIFO"
    expected (delivered_ids ~base_path);
  List.iter
    (fun (partition : P.t) ->
      match partition.state with
      | P.Settled _ -> ()
      | _ -> Alcotest.fail "snapshot member not settled")
    (ok "reload partitions" (P.load ~base_path ~keeper_name:"alpha"));
  (match ok "repeat settlement"
     (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ()) with
   | W.No_completed_partition -> ()
   | _ -> Alcotest.fail "settled snapshot was offered again");
  Alcotest.(check (list string)) "repeat does not duplicate delivery"
    expected (delivered_ids ~base_path)
;;

let test_completed_snapshot_receipt_retry fault () =
  with_temp_base "board-completed-failure" @@ fun base_path ->
  let make index =
    record ~base_path
      (candidate ~id:(Printf.sprintf "failure-%d" index)
         ~recorded_at:(float_of_int index) ())
  in
  let first = make 1 and failing = make 2 and last = make 3 in
  let _, first_judgment = complete_next ~base_path J.Relevant in
  ignore (complete_next ~base_path J.Relevant);
  ignore (complete_next ~base_path J.Relevant);
  (* Recreate a crash after durable delivery but before partition settlement. *)
  ignore (delivered "first delivered before crash"
    (A.apply_judgment_and_deliver ~base_path ~keeper_name:"alpha"
       ~candidate_id:first.candidate_id ~judgment:first_judgment));
  let owner =
    Event_queue_persistence.resolve_owner_identity ~base_path ~keeper_name:"alpha"
    |> Result.map_error Event_queue_persistence.owner_identity_error_to_string
    |> ok "resolve queue owner" in
  let marker = Event_queue_persistence.For_testing.board_receipt_path owner
      ~candidate_id:failing.candidate_id in
  let restore =
    match fault with
    | `Conflict ->
      ok "install conflicting admission receipt"
        (Fs_compat.save_file_atomic_strict marker (String.make 64 'a' ^ "\n"));
      (fun () -> Unix.unlink marker)
    | `Unreadable ->
      Unix.mkdir marker 0o700;
      (fun () -> Unix.rmdir marker)
    | `Ledger ->
      (* This sibling already has positive queue evidence. Even it
         must wait if the shared negative lookup for the head fails. *)
      let signal =
        Masc.Keeper_world_observation_board_signal.board_stimulus_of_signal_with_audience
          ~signal:last.signal ~audience:last.audience in
      let row : Event_queue.stimulus =
        { post_id = last.signal.post_id; urgency = Normal; arrived_at = last.recorded_at;
          payload = Board_attention { candidate_id = last.candidate_id; signal;
                                      admission = Judged_relevant } } in
      ok "install the next candidate's pending selection"
        (Event_queue_persistence.update_result ~base_path ~keeper_name:"alpha"
          (fun queue -> Event_queue.enqueue queue row));
      let dir = Masc.Keeper_reaction_ledger.store_dir ~base_path ~keeper_name:"alpha" in
      let month = Filename.concat dir "1970-01" in
      Fs_compat.mkdir_p month;
      let path = Filename.concat month "01.jsonl" in
      ok "damage a shared day" (Fs_compat.save_file_atomic_strict path "not-json\n");
      (fun () -> Unix.unlink path)
    | `Queue ->
      let path = Filename.concat (Filename.dirname marker)
          Event_queue_persistence.snapshot_filename in
      let backup = path ^ ".fixture" in
      Unix.rename path backup;
      Unix.mkdir path 0o700;
      (fun () -> Unix.rmdir path; Unix.rename backup path)
  in
  let walk () = W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" () in
  (match fault, walk () with
   | (`Queue | `Ledger), Error _ -> ()
   | (`Conflict | `Unreadable),
     Ok (W.Partition_settled { candidate_id; continuation_wake = None }) ->
     Alcotest.(check string) "last receipt" last.candidate_id candidate_id
   | _, Error detail -> Alcotest.fail ("candidate blocked a sibling: " ^ detail)
   | _, Ok _ -> Alcotest.fail "wrong snapshot result or a repeated wake");
  let candidates = ok "reload failed candidates"
    (A.load_candidates ~base_path ~keeper_name:"alpha") in
  let status id =
    (List.find (fun (c : A.candidate) -> String.equal c.candidate_id id) candidates).status
  in
  (match fault, status first.candidate_id, status failing.candidate_id, status last.candidate_id with
   | (`Queue | `Ledger), A.Consumed _, A.Judged { last_delivery_failure = Some _; _ }, A.Pending _
   | (`Conflict | `Unreadable), A.Consumed _,
     A.Judged { last_delivery_failure = Some _; _ }, A.Consumed _ -> ()
   | _ -> Alcotest.fail "failure did not preserve its evidence or blocked the wrong member");
  List.iter
    (fun (partition : P.t) ->
      let stays_pending =
        String.equal partition.candidate_id failing.candidate_id
        || ((fault = `Queue || fault = `Ledger) && String.equal partition.candidate_id last.candidate_id) in
      match stays_pending, partition.state with
      | true, P.Completed _ | false, P.Settled _ -> ()
      | _ -> Alcotest.fail "partial snapshot committed the wrong partitions")
    (ok "reload partial settlement" (P.load ~base_path ~keeper_name:"alpha"));
  let expected = match fault with
    | `Queue -> [first.candidate_id; failing.candidate_id; last.candidate_id]
    | `Ledger -> [first.candidate_id; last.candidate_id; failing.candidate_id]
    | `Conflict | `Unreadable ->
      (match ok "revisit held receipt" (walk ()) with
       | W.Completed_partitions_held { held = 1; continuation_wake = None } -> ()
       | _ -> Alcotest.fail "marker retry falsely settled or woke the owner");
      [first.candidate_id; last.candidate_id; failing.candidate_id] in
  restore ();
  ignore (ok "resume preserved remainder" (walk ()));
  ignore (ok "one more replay" (walk ()));
  Alcotest.(check (list string)) "exactly one delivery per accepted candidate" expected
    (delivered_ids ~base_path)
;;

(* The head completion's candidate already records another judgment, the way
   a second judge of one Board event leaves it. That member cannot be
   delivered and no transition moves it, so a walk that stops there keeps
   every later completion of the Keeper from its queue on every heartbeat. *)
let test_completed_snapshot_walks_past_a_refused_judgment () =
  with_temp_base "board-completed-refused" @@ fun base_path ->
  let make index =
    record ~base_path
      (candidate ~id:(Printf.sprintf "refused-%d" index)
         ~recorded_at:(float_of_int index) ())
  in
  let refused = make 1 in
  let second = make 2 in
  let third = make 3 in
  ignore (complete_next ~base_path J.Relevant);
  ignore (complete_next ~base_path J.Relevant);
  ignore (complete_next ~base_path J.Relevant);
  ignore
    (delivered
       "another judge consumes the head candidate"
       (A.apply_judgment_and_deliver
          ~base_path
          ~keeper_name:"alpha"
          ~candidate_id:refused.candidate_id
          ~judgment:(judgment (provenance "another-judge") J.Not_relevant))
      : A.candidate);
  (match
     ok
       "walk the snapshot"
       (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ())
   with
   | W.Partition_settled { candidate_id; continuation_wake = None } ->
     Alcotest.(check string)
       "the walk reaches the last member"
       third.candidate_id
       candidate_id
   | W.Partition_settled { continuation_wake = Some _; _ } ->
     Alcotest.fail "the held member asked for a continuation wake"
   | W.Completed_partitions_held _ ->
     Alcotest.fail "the members behind the refused judgment were not settled"
   | W.No_completed_partition -> Alcotest.fail "the snapshot was empty");
  Alcotest.(check (list string))
    "the members behind the refused judgment reach the Keeper queue"
    [ second.candidate_id; third.candidate_id ]
    (delivered_ids ~base_path);
  List.iter
    (fun (partition : P.t) ->
       match
         String.equal partition.candidate_id refused.candidate_id, partition.state
       with
       | true, P.Completed _ | false, P.Settled _ -> ()
       | _ -> Alcotest.fail "the walk settled the wrong partitions")
    (ok "reload partitions" (P.load ~base_path ~keeper_name:"alpha"));
  (match
     ok
       "walk the held member again"
       (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ())
   with
   | W.Completed_partitions_held { held = 1; continuation_wake = None } -> ()
   | W.Completed_partitions_held _ ->
     Alcotest.fail "the held member was miscounted or asked for a continuation wake"
   | W.Partition_settled _ -> Alcotest.fail "the refused judgment was settled"
   | W.No_completed_partition ->
     Alcotest.fail "the held member left the completed set");
  Alcotest.(check (list string))
    "a second walk delivers nothing more"
    [ second.candidate_id; third.candidate_id ]
    (delivered_ids ~base_path)
;;

(* The head completion's candidate sits behind a row the decoder refuses.
   The ledger cannot say that candidate is gone, so its judgment is not
   settled undelivered: the member stays [Completed], the walk settles the
   members behind it, and a repaired ledger delivers it (#38068). *)
let test_completed_snapshot_holds_a_member_behind_an_unreadable_row () =
  with_temp_base "board-completed-unreadable" @@ fun base_path ->
  let make index =
    record ~base_path
      (candidate ~id:(Printf.sprintf "unreadable-%d" index)
         ~recorded_at:(float_of_int index) ())
  in
  let hidden = make 1 in
  let second = make 2 in
  let third = make 3 in
  ignore (complete_next ~base_path J.Relevant);
  ignore (complete_next ~base_path J.Relevant);
  ignore (complete_next ~base_path J.Relevant);
  let path = A.ledger_path ~base_path ~keeper_name:"alpha" in
  let unreadable = "{not-json}" in
  let replace_lines map =
    let lines =
      In_channel.with_open_bin path In_channel.input_all
      |> String.split_on_char '\n'
      |> List.filter (fun line -> not (String.equal line ""))
    in
    let staged = path ^ ".replace" in
    Out_channel.with_open_bin staged (fun channel ->
      List.iter (fun line -> output_string channel (map line ^ "\n")) lines);
    Sys.rename staged path
  in
  (* Every row of the hidden candidate becomes a row the decoder refuses. *)
  let hidden_rows = Queue.create () in
  replace_lines (fun line ->
    match Yojson.Safe.from_string line with
    | `Assoc fields
      when List.assoc_opt "candidate_id" fields
           = Some (`String hidden.candidate_id) ->
      Queue.push line hidden_rows;
      unreadable
    | (_ : Yojson.Safe.t) -> line);
  Alcotest.(check bool) "the fixture hid the head candidate" false
    (Queue.is_empty hidden_rows);
  (match
     ok
       "walk the snapshot"
       (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ())
   with
   | W.Partition_settled { candidate_id; continuation_wake = None } ->
     Alcotest.(check string)
       "the walk reaches the last member"
       third.candidate_id
       candidate_id
   | W.Partition_settled { continuation_wake = Some _; _ } ->
     Alcotest.fail "the held member asked for a continuation wake"
   | W.Completed_partitions_held _ ->
     Alcotest.fail "the members behind the unreadable candidate were not settled"
   | W.No_completed_partition -> Alcotest.fail "the snapshot was empty");
  Alcotest.(check (list string))
    "only the readable members reach the Keeper queue"
    [ second.candidate_id; third.candidate_id ]
    (delivered_ids ~base_path);
  List.iter
    (fun (partition : P.t) ->
       match
         String.equal partition.candidate_id hidden.candidate_id, partition.state
       with
       | true, P.Completed _ | false, P.Settled _ -> ()
       | _ -> Alcotest.fail "the walk settled the wrong partitions")
    (ok "reload partitions" (P.load ~base_path ~keeper_name:"alpha"));
  (match
     ok
       "walk the held member again"
       (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ())
   with
   | W.Completed_partitions_held { held = 1; continuation_wake = None } -> ()
   | W.Completed_partitions_held _ ->
     Alcotest.fail "the held member was miscounted or asked for a continuation wake"
   | W.Partition_settled _ ->
     Alcotest.fail "the unreadable member was settled without delivery"
   | W.No_completed_partition ->
     Alcotest.fail "the held member left the completed set");
  (* Repair: the refused rows read again, in their original order. *)
  replace_lines (fun line ->
    if String.equal line unreadable then Queue.pop hidden_rows else line);
  (match
     ok
       "walk after repair"
       (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ())
   with
   | W.Partition_settled { candidate_id; continuation_wake = None } ->
     Alcotest.(check string)
       "the repaired member is settled"
       hidden.candidate_id
       candidate_id
   | W.Partition_settled { continuation_wake = Some _; _ }
   | W.Completed_partitions_held _ | W.No_completed_partition ->
     Alcotest.fail "the repaired member was not delivered");
  Alcotest.(check (list string))
    "the repaired member reaches the Keeper queue"
    [ second.candidate_id; third.candidate_id; hidden.candidate_id ]
    (delivered_ids ~base_path)
;;

let test_completed_snapshot_captures_settle_and_continues_waking () =
  Eio_main.run @@ fun _ ->
  with_temp_base "board-completed-growing" @@ fun base_path ->
  let first = record ~base_path (candidate ~id:"captured-first" ~recorded_at:1.0 ()) in
  let second = record ~base_path (candidate ~id:"captured-second" ~recorded_at:2.0 ()) in
  ignore (complete_next ~base_path J.Relevant);
  ignore (complete_next ~base_path J.Relevant);
  let added, resolve_added = Eio.Promise.create () in
  (* The captured snapshot settles only what it captured: the on_captured hook
     lands a new completion in the capture boundary, so the walk below cannot
     see it in [completed] and must come back with a continuation wake. This
     pins the comment above [settle_completed_snapshot] — completions that
     arrive after the capture belong to the next admission snapshot. The
     settle walk's inter-member yield is pinned separately by
     test_settle_walk_yields_between_captured_members (task-2234); this test
     passes with it removed. *)
  let on_captured
        ~base_path
        ~keeper_name:_
        ~completed:_
    =
    let new_candidate =
      record ~base_path (candidate ~id:"completed-during-drain" ~recorded_at:3.0 ())
    in
    ignore (complete_next ~base_path J.Relevant);
    Eio.Promise.resolve resolve_added new_candidate
  in
  (match ok "drain captured snapshot"
     (W.settle_completed_snapshot
        ~base_path
        ~keeper_name:"alpha"
        ~on_captured
        ()) with
   | W.Partition_settled { continuation_wake = Some _; _ } -> ()
   | _ -> Alcotest.fail "new completion did not retain a continuation wake");
  let new_candidate = Eio.Promise.await added in
  Alcotest.(check (list string)) "new completion is outside captured snapshot"
    [ first.candidate_id; second.candidate_id ] (delivered_ids ~base_path);
  ignore (ok "drain next snapshot"
    (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ()));
  Alcotest.(check (list string)) "next owner boundary delivers new completion"
    [ first.candidate_id; second.candidate_id; new_candidate.candidate_id ]
    (delivered_ids ~base_path)
;;

let test_settle_walk_yields_between_captured_members () =
  Eio_main.run @@ fun _ ->
  with_temp_base "board-completed-yield" @@ fun base_path ->
  let first = record ~base_path (candidate ~id:"yield-first" ~recorded_at:1.0 ()) in
  let _second = record ~base_path (candidate ~id:"yield-second" ~recorded_at:2.0 ()) in
  ignore (complete_next ~base_path J.Relevant);
  ignore (complete_next ~base_path J.Relevant);
  (* Why not an external fiber: measured, Eio file I/O is itself a resumption
     point, so an outside fiber runs inside member settlements even when the
     between-members yield is removed — its ledger view cannot separate the
     two orders. The yield seam is injected instead (same pattern as
     drain_available's ~yield): the walk must call it exactly once for a
     two-member snapshot, exactly between the members, and never before the
     first settlement starts. *)
  let yield_calls = ref 0 in
  let mid_delivery = ref None in
  let counting_yield () =
    incr yield_calls;
    mid_delivery := Some (delivered_ids ~base_path)
  in
  (match
     ok "settle captured snapshot"
       (W.settle_completed_snapshot
          ~base_path
          ~keeper_name:"alpha"
          ~yield:counting_yield
          ())
   with
   | W.Partition_settled { continuation_wake = None; _ } -> ()
   | _ -> Alcotest.fail "unexpected settlement shape");
  Alcotest.(check int) "one between-members yield for two members" 1
    !yield_calls;
  Alcotest.(check (option (list string)))
    "the yield sits between the members, after the first settlement"
    (Some [ first.candidate_id ]) !mid_delivery
;;

(* #41422: the drain entry prunes consumed candidate rows the replay gate
   cannot re-mint, before roots are ensured. A prune failure must never stop
   judgment work, so an injected failure would only be logged and the wake
   would proceed; this fixture exercises the successful prune. *)
let test_drain_prunes_consumed_rows_behind_the_board_cursor () =
  with_temp_base "board-attention-worker-prune-on-drain" @@ fun base_path ->
  let consumed_status =
    A.Consumed
      { resolution = A.Judged_and_delivered { judgment = judgment (provenance "prune") J.Not_relevant; delivery = A.Not_relevant }
      ; consumed_at = 11.0
      }
  in
  let consumed_row =
    let row = candidate ~id:"candidate-prune" ~recorded_at:1.0 () in
    { row with
      signal = { row.signal with updated_at = Some 10.0 }
    ; status = consumed_status
    }
  in
  let prepare candidate = Ok candidate in
  let execute ~before_visit:_ ~on_advance:_ _candidate =
    Alcotest.fail "a ledger with only consumed rows dispatched a judgment"
  in
  (* Without a cursor the replay gate could re-mint the signal at any time,
     so the drain keeps the row and runs out of work without dispatching. *)
  ignore (record ~base_path consumed_row : A.candidate);
  (match
     ok
       "drain without a cursor keeps the consumed row"
       (process ~base_path ~prepare ~execute)
   with
   | W.Idle -> ()
   | W.Contended _ | W.Rescan_later _
   | W.Judgment_completed _ | W.Candidate_already_consumed _
   | W.Judgment_deferred _ | W.Partition_blocked _ | W.Partition_failed _
   | W.Registry_fenced ->
     Alcotest.fail "a consumed-only ledger produced partition work");
  let kept =
    ok "load without cursor" (A.load_candidates ~base_path ~keeper_name:"alpha")
  in
  Alcotest.(check bool) "no cursor keeps every row" true (kept = [ consumed_row ]);
  (* The keeper's board cursor has passed the signal coordinate, so the
     replay gate can never re-mint it: the same drain now removes the row. *)
  Masc.Keeper_registry.set_board_cursor ~base_path "alpha" 50.0 (Some "cursor-post");
  (match
     ok
       "drain behind the cursor prunes"
       (process ~base_path ~prepare ~execute)
   with
   | W.Idle -> ()
   | W.Contended _ | W.Rescan_later _
   | W.Judgment_completed _ | W.Candidate_already_consumed _
   | W.Judgment_deferred _ | W.Partition_blocked _ | W.Partition_failed _
   | W.Registry_fenced ->
     Alcotest.fail "a pruned ledger produced partition work");
  let remaining =
    ok "load after pruned drain" (A.load_candidates ~base_path ~keeper_name:"alpha")
  in
  Alcotest.(check int) "the consumed row behind the cursor was pruned" 0 (List.length remaining)
;;

(* A Keeper that stays up must not keep one settled receipt per judgment until
   its next restart. The wake after a Not_relevant judgment settled drops the
   receipt of the now-Consumed candidate. *)
let test_drain_drops_the_settled_receipt_of_a_consumed_candidate () =
  with_temp_base "board-attention-worker-settled-prune-on-drain" @@ fun base_path ->
  let discarded = record ~base_path (candidate ~id:"candidate-settled-prune" ()) in
  let judged = ref 0 in
  let execute ~before_visit ~on_advance:_ prepared =
    incr judged;
    let attempt = provenance ("attempt-" ^ A.(prepared.candidate_id)) in
    walk_recorded "bind" (before_visit (P.Http_visit attempt));
    Ok (judgment attempt J.Not_relevant)
  in
  let prepare candidate = Ok candidate in
  (match ok "judge the discard" (process ~base_path ~prepare ~execute) with
   | W.Judgment_completed { candidate_id; _ }
     when String.equal candidate_id discarded.candidate_id -> ()
   | W.Judgment_completed _ | W.Idle | W.Contended _ | W.Rescan_later _
   | W.Candidate_already_consumed _ | W.Judgment_deferred _ | W.Partition_blocked _ | W.Partition_failed _
   | W.Registry_fenced ->
     Alcotest.fail "fixture did not complete the discard's judgment");
  (match (load_one_candidate ~base_path).status, (load_one_partition ~base_path).state with
   | A.Consumed _, P.Settled _ -> ()
   | (A.Pending _ | A.Judged _ | A.Consumed _ | A.Judgment_failed _), _ ->
     Alcotest.fail "fixture did not settle the consumed candidate");
  (match ok "next wake" (process ~base_path ~prepare ~execute) with
   | W.Idle -> ()
   | W.Contended _ | W.Rescan_later _ | W.Judgment_completed _
   | W.Candidate_already_consumed _ | W.Judgment_deferred _ | W.Partition_blocked _ | W.Partition_failed _
   | W.Registry_fenced ->
     Alcotest.fail "a settled-only ledger produced partition work");
  Alcotest.(check int) "the candidate was judged once" 1 !judged;
  Alcotest.(check int)
    "the consumed candidate's settled receipt is gone"
    0
    (List.length (ok "load partitions" (P.load ~base_path ~keeper_name:"alpha")))
;;

(* Helpers for the two overlap tests below. The first reads the ledger
   pair the way the wake does after its two prunes; the second re-runs the
   wake's two prunes plus the candidate read as one seam. *)

let read_candidate_and_roots ~base_path =
  (* Read both ledgers back-to-back, exactly the way
     [process_next_with_claim_ready_exact_current] does after its two
     prunes, so the assertions below read the same pair that root
     minting saw. *)
  let candidates =
    ok "load candidates for roots" (A.load_candidates ~base_path ~keeper_name:"alpha")
  in
  let partitions = ok "load partitions for roots" (P.load ~base_path ~keeper_name:"alpha") in
  (candidates, partitions)
;;

(* Both prunes plus the post-prune ledger read, with no work to do: the
   exact seam of a wake that drains the ledgers the way the worker does.
   Runs the two prunes even when the ledger is empty, so the helper
   exercises the same path the overlap tests need. *)
let drain ~base_path =
  ignore
    (ok "drain with nothing to do"
       (W.For_testing.process_next_with_claim_ready_exact
          ~claim_ready_exact:(fun ~now:_ ~worker_epoch:_ ~base_path:_ ~keeper_name:_
                                ~partition_id:_ ~generation:_ ->
            Ok None)
          ~now:(fun () -> 3.0)
          ~worker_epoch:(P.Worker_epoch.generate ())
          ~base_path
          ~keeper_name:"alpha"
          ~prepare:(fun candidate -> Ok candidate)
          ~execute:(fun ~before_visit:_ ~on_advance:_ _candidate ->
            Alcotest.fail "an empty ledger dispatched a judgment")))
;;

(* The wake's ordering property after a full consume/drain/settle overlap:
   the consumed row survives until the wake after the settlement, the read
   after that wake's prunes sees an empty candidate ledger, and root minting
   over either read appends nothing. This pins the
   shipped order's outcome directly (the #41506 tripwire lives in the next
   test, which drives the settlement through the seam's hook). *)
let test_drain_then_settle_does_not_mint_a_ready_root () =
  with_temp_base "board-attention-worker-drain-then-settle" @@ fun base_path ->
  let kept = record ~base_path (candidate ~id:"candidate-overlap-judged" ()) in
  let (selected : A.candidate), completed_judgment = complete_next ~base_path J.Relevant in
  Alcotest.(check string) "the judged candidate is ours" kept.candidate_id
    selected.candidate_id;
  ignore
    (delivered
       "deliver the judged candidate's Relevant verdict"
       (A.apply_judgment_and_deliver
          ~base_path
          ~keeper_name:"alpha"
          ~candidate_id:kept.candidate_id
          ~judgment:completed_judgment)
      : A.candidate);
  Masc.Keeper_registry.set_board_cursor ~base_path "alpha" 50.0 (Some "cursor-post");
  drain ~base_path;
  ignore
    (ok "settle the completed snapshot"
       (W.For_testing.deliver_and_settle_completed
          ~base_path
          ~keeper_name:"alpha"
          (load_one_partition ~base_path)));
  let only_settled label =
    List.iter
      (fun (partition : P.t) ->
         match partition.state with
         | P.Settled _ -> ()
         | _ -> Alcotest.failf "%s: the settlement minted a fresh Ready partition" label)
      (ok "load partitions after minting" (P.load ~base_path ~keeper_name:"alpha"))
  in
  (* The drain above ran while the partition was still Completed, and a prune
     keeps a Consumed row whose partition has not settled. The row therefore
     outlives the settlement by one wake; minting over it must add nothing. *)
  let candidates, _ = read_candidate_and_roots ~base_path in
  ignore
    (ok "mint roots after settlement"
       (P.ensure_roots ~base_path ~keeper_name:"alpha" candidates));
  (match candidates with
   | [ { A.status = A.Consumed _; candidate_id; _ } ] ->
     Alcotest.(check string) "the row kept for one wake is the consumed candidate"
       kept.candidate_id candidate_id
   | _ -> Alcotest.fail "expected exactly the consumed row before the next wake");
  only_settled "before the next wake";
  drain ~base_path;
  let candidates, _ = read_candidate_and_roots ~base_path in
  ignore
    (ok "mint roots after the next wake"
       (P.ensure_roots ~base_path ~keeper_name:"alpha" candidates));
  Alcotest.(check int) "the consumed row was pruned" 0 (List.length candidates);
  only_settled "after the next wake"
;;

(* The owner settlement, which runs without the worker lock, is landed in
   the gap the seam's hook defines: immediately before the wake's first
   prune. Under the shipped order — read after both prunes — the seam's
   returned list is post-prune, it no longer names X, and minting over it
   appends nothing. Moving the candidate read in front of the prunes (the
   pre-#41506 order) does not change when the prunes run, so X's row and its
   settled receipt are dropped just the same; what changes is the list
   minted over. That stale list still names X as Judged, and [ensure_roots]
   over a candidate whose partition just settled re-creates the Ready root
   the settled receipt no longer authorizes — the wedge #41506 closed. This
   test is the tripwire for that revert. *)
let test_owner_settlement_before_the_prunes_does_not_mint_a_ready_root () =
  with_temp_base "board-attention-worker-settle-between-read-and-roots" @@ fun base_path ->
  let kept = record ~base_path (candidate ~id:"candidate-overlap-race" ()) in
  let (selected : A.candidate), completed_judgment = complete_next ~base_path J.Relevant in
  Alcotest.(check string) "the judged candidate is ours" kept.candidate_id
    selected.candidate_id;
  (* X's signal token is (42.0, "candidate-overlap-race") and the cursor
     (50.0, "cursor-post") sorts after it, so X's consumed row is removable
     behind the cursor as soon as the settlement consumes it. *)
  Masc.Keeper_registry.set_board_cursor ~base_path "alpha" 50.0 (Some "cursor-post");
  (* The seam's hook fires immediately before the first prune. The owner
     settlement in the hook consumes X (the wake recorded the judgment on
     the partition's Completed item, not the candidate ledger, so the row
     is still Pending until the settlement consumes it) and settles X's
     partition. *)
  let hook_fired = ref 0 in
  (* The wake body: the seam's returned list feeds [ensure_roots] exactly as
     [process_next_with_claim_ready_exact_current] does. The stale list (read
     before the prunes) is the whole difference between the two orders: the
     hook fires immediately before the first prune, so under the shipped
     order the read that follows the prunes cannot name X, while under the
     pre-#41506 order the read sits before them and the list still does. *)
  let candidates =
    ok "drain with the settlement before the candidate prune"
      (W.For_testing.prunes_and_read
         ~base_path
         ~keeper_name:"alpha"
         ~hook:(fun () ->
           incr hook_fired;
           (* The delivery replays the exact judgment the wake recorded. The
              worker records the judgment on the partition's Completed item,
              not the candidate ledger, so the candidate row is still Pending
              here: consume it first (what the owner's delivery does), then
              settle the partition over it. *)
           ignore
             (delivered
                "owner settlement consumes X"
                (A.apply_judgment_and_deliver
                   ~base_path
                   ~keeper_name:"alpha"
                   ~candidate_id:kept.candidate_id
                   ~judgment:completed_judgment)
              : A.candidate);
           ignore
             (ok "settle X's partition without the worker lock"
                (W.For_testing.deliver_and_settle_completed
                   ~base_path
                   ~keeper_name:"alpha"
                   (load_one_partition ~base_path))))
         ())
  in
  Alcotest.(check int) "the hook fired once" 1 !hook_fired;
  (* The seam's returned list is the wake's ensure_roots input, so assert it
     directly: with the settlement in the hook, the list must not name X in
     any status. Every variant that puts the candidate read in front of the
     candidate prune hands this list a stale row (Pending or Consumed,
     depending on whether the hook's delivery ran before the read) and fails
     here. A read that sits after the candidate prune is a post-prune list
     by construction and cannot fail here — that is the point: the shipped
     order's list is exactly the post-prune one. A read between the two
     prunes is OUT of this tripwire's scope; covering it is tracked in
     task-2233. *)
  Alcotest.(check bool) "the list the wake read is post-prune" false
    (List.exists
       (fun (c : A.candidate) -> String.equal c.candidate_id kept.candidate_id)
       candidates);
  ignore
    (ok "mint roots over the list the wake read"
       (P.ensure_roots ~base_path ~keeper_name:"alpha" candidates));
  (* The ledger read, after the seam: X's row and settled receipt are gone
     from the store, because the settlement in the hook consumed X behind a
     cursor the wake had already passed and both prunes then ran. A revert
     that moved the read before the candidate prune keeps the ledger
     unchanged at this point — the hook consumed X behind the passed cursor,
     so the candidate prune (now after the read) still finds and removes the
     row, which is what the residue check below catches. *)
  let candidates, partitions = read_candidate_and_roots ~base_path in
  (* The prunes (which ran after the hook's settlement) dropped X's consumed
     row and its settled receipt: the ledger keeps no row naming X, and root
     minting over the settled partition appends nothing. *)
  let residue =
    List.filter
      (fun (c : A.candidate) -> String.equal c.candidate_id kept.candidate_id)
      candidates
  in
  (match residue with
   | [] -> ()
   | [ candidate ] ->
     let label =
       match candidate.status with
       | A.Pending _ -> "Pending"
       | A.Judged _ -> "Judged"
       | A.Consumed _ -> "Consumed"
       | A.Judgment_failed _ -> "Judgment_failed"
     in
     Alcotest.failf "the pruned candidate's row survived the wake: status=%s" label
   | _ -> Alcotest.fail "unexpected duplicate rows");
  List.iter
    (fun (partition : P.t) ->
       match partition.state with
       | P.Settled _ -> ()
       | _ ->
         Alcotest.failf
           "the wake minted a fresh Ready root over the settled partition: %s"
           partition.partition_id)
    partitions
;;

(* A candidate read that sits between the two prunes is post-prune by
   construction, so the #41506 tripwire above cannot catch a settlement
   that lands in the OTHER gap: between that read and the settled-receipt
   prune. This test pins exactly that seam. The [before_receipt_prune] hook
   lands the owner settlement there: the between-prunes read has already
   returned the stale list (naming X as Judged), the settlement consumes X
   and settles X's partition, and minting roots over that stale list raises
   a fresh Ready root over the settled partition — the same wedge #41506
   closed, one gap later. *)
let test_owner_settlement_between_the_prunes_does_not_mint_a_ready_root () =
  with_temp_base "board-attention-worker-settle-between-prunes" @@ fun base_path ->
  let kept = record ~base_path (candidate ~id:"candidate-overlap-race-2" ()) in
  let (selected : A.candidate), completed_judgment = complete_next ~base_path J.Relevant in
  Alcotest.(check string) "the judged candidate is ours" kept.candidate_id
    selected.candidate_id;
  Masc.Keeper_registry.set_board_cursor ~base_path "alpha" 50.0 (Some "cursor-post");
  let hook_fired = ref 0 in
  let candidates =
    ok "drain with the settlement before the receipt prune"
      (W.For_testing.prunes_and_read
         ~base_path
         ~keeper_name:"alpha"
         ~before_receipt_prune:(fun () ->
           incr hook_fired;
           (* Same owner settlement as the first overlap test: consume X,
              then settle X's partition. The between-prunes read has already
              returned its list, so the settlement lands after the read and
              before the receipt prune. *)
           ignore
             (delivered
                "owner settlement consumes X"
                (A.apply_judgment_and_deliver
                   ~base_path
                   ~keeper_name:"alpha"
                   ~candidate_id:kept.candidate_id
                   ~judgment:completed_judgment)
              : A.candidate);
           ignore
             (ok "settle X's partition without the worker lock"
                (W.For_testing.deliver_and_settle_completed
                   ~base_path
                   ~keeper_name:"alpha"
                   (load_one_partition ~base_path))))
         ())
  in
  Alcotest.(check int) "the hook fired once" 1 !hook_fired;
  ignore
    (ok "mint roots over the list the wake read"
       (P.ensure_roots ~base_path ~keeper_name:"alpha" candidates));
  let candidates, partitions = read_candidate_and_roots ~base_path in
  let residue =
    List.filter
      (fun (c : A.candidate) -> String.equal c.candidate_id kept.candidate_id)
      candidates
  in
  (match residue with
   | [] -> ()
   (* A settle later in the same wake may drop the consumed row too; the
      invariant is the one the partition check below asserts, not the row.
      Only a stale non-consumed row matters: with the between-prunes read
      in front of the prunes, the minted-over list still names X as Judged,
      and the settlement's own delivery re-creates that Judged row after
      the prunes — a survive-the-wake failure the partition check alone
      would not witness. *)
   | [ candidate ] ->
     (match candidate.status with
      | A.Judged _ | A.Pending _ ->
        let label =
          match candidate.status with
          | A.Pending _ -> "Pending"
          | A.Judged _ -> "Judged"
          | A.Consumed _ -> "Consumed"
          | A.Judgment_failed _ -> "Judgment_failed"
        in
        Alcotest.failf
          "the settled candidate's stale row survived the wake: status=%s"
          label
      | A.Consumed _ | A.Judgment_failed _ -> ())
   | _ -> Alcotest.fail "unexpected duplicate rows");
  List.iter
    (fun (partition : P.t) ->
       match partition.state with
       | P.Settled _ -> ()
       | _ ->
         Alcotest.failf
           "the wake minted a fresh Ready root over the settled partition: %s"
           partition.partition_id)
    partitions
;;

(* A crash after the failure was consumed and before its root settled leaves
   the candidate [Consumed] and the root [Failed]. The next drain settles the
   root and puts no second event in the queue. *)
let test_a_drain_settles_the_root_a_crash_left_after_consumption () =
  with_temp_base "board-attention-worker-consumed-before-settle" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let failed = fail_a_root ~base_path persisted in
  let failure : A.judgment_failure =
    match failed.state with
    | P.Failed { last_visit; failed_at } ->
      { last_visit
      ; partition_id = failed.partition_id
      ; partition_generation = failed.generation
      ; failed_at
      }
    | P.Ready | P.Running _ | P.Completed _ | P.Settled _ | P.Blocked _ ->
      Alcotest.fail "the fixture root did not fail"
  in
  let recorded =
    ok "record the failure" (A.record_judgment_failure ~base_path ~candidate:persisted failure)
  in
  let failed_state =
    match recorded.status with
    | A.Judgment_failed failed_state -> failed_state
    | A.Pending _ | A.Judged _ | A.Consumed _ ->
      Alcotest.fail "the candidate did not record the failure"
  in
  let consumed =
    match ok "consume the failure" (A.consume_failed ~base_path recorded failed_state) with
    | A.Failure_consumed { candidate; wake = _ } -> candidate
    | A.Failure_delivery_failed _ | A.Failure_parent_unreadable _ ->
      Alcotest.fail "the queue did not take the failure"
  in
  (* The crash: nothing settled the root. *)
  (match load_one_partition ~base_path with
   | partition when partition = failed -> ()
   | _ -> Alcotest.fail "consuming the failure moved its root");
  deliver_failed_roots ~base_path "drain after the crash";
  (match (load_one_partition ~base_path).state with
   | P.Settled _ -> ()
   | P.Ready | P.Running _ | P.Completed _ | P.Failed _ | P.Blocked _ ->
     Alcotest.fail "the drain did not settle the consumed failure's root");
  Alcotest.(check bool)
    "the candidate stays as it was consumed"
    true
    (load_one_candidate ~base_path = consumed);
  Alcotest.(check int)
    "one failure fact"
    1
    (List.length (attention_events ~base_path ~keeper_name:"alpha"))
;;

(* #48785: the drain claimed a Ready root whose candidate the ledger did not
   hold and returned that as an [Error]. The worker ended with
   [Durable_drain], and that Keeper's Board judgment stayed stopped until its
   lane restarted (three hours on 2026-11-10). The drain blocks such a root
   and goes on to the candidate behind it. *)
let test_drain_blocks_a_root_whose_candidate_is_gone_and_judges_the_next () =
  with_temp_base "board-attention-worker-drain-absent-candidate" @@ fun base_path ->
  (* A root over a candidate list the ledger does not back: what a list read
     before the candidate was consumed and pruned leaves behind. *)
  let unbacked = candidate ~id:"candidate-unbacked" () in
  ignore
    (ok
       "mint a root no candidate row backs"
       (P.ensure_roots ~base_path ~keeper_name:"alpha" [ unbacked ]));
  let live =
    record ~base_path (candidate ~id:"candidate-live" ~recorded_at:2.0 ())
  in
  let exact = provenance "after-unbacked-root" in
  let reached_the_lane = ref [] in
  let outcome =
    ok
      "the drain survives the unbacked root"
      (W.For_testing.drain_available
         ~yield:(fun () -> ())
         ~now:(fun () -> 3.0)
         ~worker_epoch:(P.Worker_epoch.generate ())
         ~base_path
         ~keeper_name:"alpha"
         ~prepare:(fun candidate -> Ok candidate)
         ~execute:(fun ~before_visit ~on_advance:_ (prepared : A.candidate) ->
           reached_the_lane := prepared.candidate_id :: !reached_the_lane;
           walk_recorded "bind the live candidate's attempt" (before_visit (P.Http_visit exact));
           Ok (judgment exact J.Not_relevant)))
  in
  (match outcome with
   | W.Drained { judgments = 1; steps = 2 } -> ()
   | W.Drained _ | W.Retry_later _ | W.Lane_deferred _
   | W.Awaiting_registry_fence _
   | W.Failure_delivery_waiting _ ->
     Alcotest.fail "the drain did not block one root and judge the other");
  Alcotest.(check (list string))
    "only the live candidate reached the lane"
    [ live.candidate_id ]
    !reached_the_lane;
  (* The step that finds nothing left to judge drops the settled receipt of
     the judged candidate, so the blocked root is the one partition left. *)
  (match load_one_partition ~base_path with
   | { candidate_id; state = P.Blocked { reason = P.Candidate_membership_conflict _; _ }; _ } ->
     Alcotest.(check string)
       "the root left is the one without a candidate"
       unbacked.candidate_id
       candidate_id
   | { state = P.Ready | P.Running _ | P.Completed _ | P.Failed _ | P.Settled _ | P.Blocked _
     ; _
     } -> Alcotest.fail "the root without a candidate was not blocked on its membership");
  match (load_one_candidate ~base_path).status with
  | A.Consumed { resolution = A.Judged_and_delivered { delivery = A.Not_relevant; _ }; _ } -> ()
  | A.Pending _ | A.Judged _ | A.Consumed _ | A.Judgment_failed _ ->
    Alcotest.fail "the candidate behind the blocked root was not judged"
;;

(* A row the decoder refused may be the candidate a root names, with a
   judgment or a judgment failure this build cannot read. The root stays
   Blocked and the drain goes on to the candidate behind it. *)
let test_drain_keeps_a_root_blocked_when_the_ledger_holds_an_unreadable_row () =
  with_temp_base "board-attention-worker-drain-unreadable-row" @@ fun base_path ->
  let unbacked = candidate ~id:"candidate-unbacked" () in
  ignore
    (ok
       "mint a root no readable candidate row backs"
       (P.ensure_roots ~base_path ~keeper_name:"alpha" [ unbacked ]));
  let live =
    record ~base_path (candidate ~id:"candidate-live" ~recorded_at:2.0 ())
  in
  let ledger =
    open_out_gen [ Open_append ] 0o600 (A.ledger_path ~base_path ~keeper_name:"alpha")
  in
  output_string ledger "not a candidate row\n";
  close_out ledger;
  let exact = provenance "after-unreadable-row" in
  let reached_the_lane = ref [] in
  let outcome =
    ok
      "the drain survives the root behind an unreadable row"
      (W.For_testing.drain_available
         ~yield:(fun () -> ())
         ~now:(fun () -> 3.0)
         ~worker_epoch:(P.Worker_epoch.generate ())
         ~base_path
         ~keeper_name:"alpha"
         ~prepare:(fun candidate -> Ok candidate)
         ~execute:(fun ~before_visit ~on_advance:_ (prepared : A.candidate) ->
           reached_the_lane := prepared.candidate_id :: !reached_the_lane;
           walk_recorded "bind the live candidate's attempt" (before_visit (P.Http_visit exact));
           Ok (judgment exact J.Not_relevant)))
  in
  (match outcome with
   | W.Drained { judgments = 1; steps = 2 } -> ()
   | W.Drained _ | W.Retry_later _ | W.Lane_deferred _
   | W.Awaiting_registry_fence _
   | W.Failure_delivery_waiting _ ->
     Alcotest.fail "the drain did not block one root and judge the other");
  Alcotest.(check (list string))
    "only the live candidate reached the lane"
    [ live.candidate_id ]
    !reached_the_lane;
  match
    List.find_opt
      (fun (partition : P.t) ->
         String.equal partition.candidate_id unbacked.candidate_id)
      (ok "load partitions" (P.load ~base_path ~keeper_name:"alpha"))
  with
  | Some { state = P.Blocked _; _ } -> ()
  | Some
      { state = P.Ready | P.Running _ | P.Completed _ | P.Settled _ | P.Failed _
      ; _
      } ->
    Alcotest.fail
      "the root was not left Blocked although the ledger could not say its candidate was gone"
  | None -> Alcotest.fail "the root behind the unreadable row is missing"
;;

let test_settle_completed_snapshot_terminalizes_a_partition_whose_candidate_was_retired
  ()
  =
  with_temp_base "board-attention-worker-candidate-retired" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  ignore
    (ok
       "create Ready root"
       (P.ensure_roots ~base_path ~keeper_name:"alpha" [ persisted ])
      : int);
  let attempt = provenance "candidate-retired" in
  let execute ~before_visit ~on_advance:_ _prepared =
    walk_recorded "bind" (before_visit (P.Http_visit attempt));
    (* A missing relevant candidate still has no deliverable obligation. *)
    Ok (judgment attempt J.Relevant)
  in
  (match
     ok
       "judge to Completed"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
   with
   | W.Judgment_completed { candidate_id; _ }
     when String.equal candidate_id persisted.candidate_id -> ()
   | _ -> Alcotest.fail "fixture did not reach Completed");
  (match (load_one_partition ~base_path).state with
   | P.Completed _ -> ()
   | _ -> Alcotest.fail "fixture partition is not Completed before the retire simulation");
  (* Simulate the retire exactly as the preflight script instructs an
     operator to run it: move the whole per-keeper candidate ledger aside.
     The partition ledger is a separate append-only journal that a retire
     never touches, so it still names this candidate_id afterward. *)
  let ledger_path =
    Filename.concat
      (Filename.concat
         (Common.masc_dir_from_base_path ~base_path)
         "board_attention_candidates")
      "alpha.jsonl"
  in
  Sys.remove ledger_path;
  Alcotest.(check int)
    "candidate ledger is empty after the simulated retire"
    0
    (ok
       "load after retire"
       (A.load_candidates ~base_path ~keeper_name:"alpha")
     |> List.length);
  (match
     ok
       "first settlement attempt"
       (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ())
   with
   | W.Partition_settled { candidate_id; _ }
     when String.equal candidate_id persisted.candidate_id -> ()
   | W.Partition_settled _ -> Alcotest.fail "a different candidate was settled"
   | W.No_completed_partition ->
     Alcotest.fail
       "the Completed partition with the retired candidate was not settled"
   | W.Completed_partitions_held _ ->
     Alcotest.fail "the completed judgment was held behind another judgment");
  (match (load_one_partition ~base_path).state with
   | P.Settled _ -> ()
   | _ -> Alcotest.fail "partition with a retired candidate did not reach Settled");
  match
    ok
      "second settlement attempt"
      (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ())
  with
  | W.No_completed_partition -> ()
  | W.Partition_settled _ | W.Completed_partitions_held _ ->
    Alcotest.fail
      "the terminalized partition was offered for settlement again (infinite retry)"
;;

(* CORE-P1-07 recovery: when a Pending candidate was re-recorded behind a
   lingering Settled receipt for the same (keeper_name, context_key,
   candidate_id), the worker drain seam releases the Settled receipt while
   preserving the Pending candidate so it is judged and cleaned instead of
   staying mutually pinned forever. *)
let test_mutual_pin_re_recorded_pending_behind_settled_recovers_on_drain () =
  with_temp_base "board-attention-worker-mutual-pin-recovery" @@ fun base_path ->
  let original = record ~base_path (candidate ~id:"candidate-mutual-pin" ~recorded_at:1.0 ()) in
  let _selected, _completed_judgment = complete_next ~base_path J.Not_relevant in
  (match (load_one_candidate ~base_path).status, (load_one_partition ~base_path).state with
   | A.Consumed _, P.Settled _ -> ()
   | (A.Pending _ | A.Judged _ | A.Consumed _ | A.Judgment_failed _), _ ->
     Alcotest.fail "fixture did not reach Consumed + Settled");
  (* Simulate the pre-fix state: the Consumed candidate row was removed while
     the Settled receipt stayed on disk, then the event was re-recorded as
     Pending with a later recorded_at. *)
  Sys.remove (A.ledger_path ~base_path ~keeper_name:"alpha");
  let re_recorded = { original with recorded_at = 99.0 } in
  (match A.record ~base_path re_recorded with
   | A.Recorded _ -> ()
   | A.Duplicate _ -> Alcotest.fail "expected re-recorded Pending row after removal"
   | A.Record_error detail -> Alcotest.fail detail);
  (match (load_one_candidate ~base_path).status, (load_one_partition ~base_path).state with
   | A.Pending _, P.Settled _ -> ()
   | (A.Pending _ | A.Judged _ | A.Consumed _ | A.Judgment_failed _), _ ->
     Alcotest.fail "fixture did not enter the Pending + Settled mutual pin");
  let candidates =
    ok
      "drain seam releases the pinned Settled receipt"
      (W.For_testing.prunes_and_read ~base_path ~keeper_name:"alpha" ())
  in
  (match candidates with
   | [ { A.candidate_id; status = A.Pending _; _ } ]
     when String.equal candidate_id original.candidate_id -> ()
   | _ -> Alcotest.fail "Pending candidate did not survive mutual-pin recovery");
  Alcotest.(check int)
    "the pinned Settled receipt was released"
    0
    (List.length (ok "load partitions after recovery" (P.load ~base_path ~keeper_name:"alpha")));
  let judged = ref 0 in
  let execute ~before_visit ~on_advance:_ prepared =
    incr judged;
    let attempt = provenance ("recovery-" ^ A.(prepared.candidate_id)) in
    walk_recorded "bind recovery attempt" (before_visit (P.Http_visit attempt));
    Ok (judgment attempt J.Not_relevant)
  in
  (match ok "judge recovered candidate" (process ~base_path ~prepare:(fun c -> Ok c) ~execute) with
   | W.Judgment_completed { candidate_id; _ }
     when String.equal candidate_id original.candidate_id -> ()
   | W.Judgment_completed _ | W.Idle | W.Contended _ | W.Rescan_later _
   | W.Candidate_already_consumed _ | W.Judgment_deferred _ | W.Partition_blocked _
   | W.Partition_failed _ | W.Registry_fenced ->
     Alcotest.fail "recovered candidate was not judged");
  Alcotest.(check int) "recovered candidate was judged once" 1 !judged;
  Masc.Keeper_registry.set_board_cursor ~base_path "alpha" 50.0 (Some "cursor-post");
  drain ~base_path;
  let remaining_candidates, remaining_partitions = read_candidate_and_roots ~base_path in
  Alcotest.(check int) "Consumed candidate pruned after Settled receipt dropped" 0
    (List.length remaining_candidates);
  Alcotest.(check int) "Settled receipt pruned first" 0
    (List.length remaining_partitions)
;;

(* CORE-P1-07 prevention: when the partition receipt prune fails, the combined
   prune must not drop a Consumed candidate row behind the cursor, because its
   Settled receipt may still remain on disk and a late record would re-insert
   Pending into a mutual pin. *)
let test_combined_prune_keeps_consumed_row_when_partition_prune_fails () =
  with_temp_base "board-attention-worker-prune-fail-keeps-consumed" @@ fun base_path ->
  let original = record ~base_path (candidate ~id:"candidate-prune-order" ~recorded_at:1.0 ()) in
  let _selected, _completed_judgment = complete_next ~base_path J.Not_relevant in
  Masc.Keeper_registry.set_board_cursor ~base_path "alpha" 50.0 (Some "cursor-post");
  let partition_ledger = P.ledger_path ~base_path ~keeper_name:"alpha" in
  Sys.remove partition_ledger;
  Sys.mkdir partition_ledger 0o700;
  let candidates =
    ok
      "drain seam tolerates partition prune failure without pruning candidate"
      (W.For_testing.prunes_and_read ~base_path ~keeper_name:"alpha" ())
  in
  (match candidates with
   | [ { A.candidate_id; status = A.Consumed _; _ } ]
     when String.equal candidate_id original.candidate_id -> ()
   | _ -> Alcotest.fail "Consumed candidate was pruned despite partition prune failure");
  match A.record ~base_path { original with recorded_at = 99.0 } with
  | A.Duplicate { status = A.Consumed _; _ } -> ()
  | A.Duplicate _ | A.Recorded _ | A.Record_error _ ->
    Alcotest.fail "late record did not deduplicate against retained Consumed row"
;;

(* CORE-P1-07 fail-closed guards: the combined prune must still keep Settled
   receipts when the candidate ledger holds rejected rows or when the candidate
   already holds a recorded judgment. *)
let test_combined_prune_keeps_judged_and_rejected_ledger_receipts_closed () =
  (with_temp_base "board-attention-worker-combined-prune-rejected" @@ fun base_path ->
   let original = record ~base_path (candidate ~id:"candidate-rejected-pin" ~recorded_at:1.0 ()) in
   let _selected, _completed_judgment = complete_next ~base_path J.Not_relevant in
   Sys.remove (A.ledger_path ~base_path ~keeper_name:"alpha");
   (match A.record ~base_path { original with recorded_at = 99.0 } with
    | A.Recorded _ -> ()
    | A.Duplicate _ | A.Record_error _ -> Alcotest.fail "expected Pending fixture row");
   let out = open_out_gen [ Open_append ] 0o600 (A.ledger_path ~base_path ~keeper_name:"alpha") in
   output_string out "not a candidate row\n";
   close_out out;
   (match ok "combined prune with rejected row"
            (P.prune_settled_and_consumed_behind_cursor ~base_path ~keeper_name:"alpha" (50.0, None))
    with
    | 0, Ok 0 -> ()
    | receipts, Ok candidates ->
      Alcotest.failf "expected (0, Ok 0), got (%d, Ok %d)" receipts candidates
    | _, Error detail -> Alcotest.fail detail);
   match (load_one_partition ~base_path).state with
   | P.Settled _ -> ()
   | P.Ready | P.Running _ | P.Completed _ | P.Failed _ | P.Blocked _ ->
     Alcotest.fail "Settled receipt was dropped despite rejected candidate row");
  with_temp_base "board-attention-worker-combined-prune-judged" @@ fun base_path ->
  let original = record ~base_path (candidate ~id:"candidate-judged-pin" ~recorded_at:1.0 ()) in
  let _selected, completed_judgment = complete_next ~base_path J.Relevant in
  ignore
    (ok "settle partition"
       (P.settle ~now:4.0 ~base_path ~partition:(load_one_partition ~base_path))
     : P.t);
  ignore
    (recorded "record judgment"
       (A.record_judgment ~base_path original completed_judgment)
     : A.candidate);
  (match ok "combined prune with Judged candidate"
           (P.prune_settled_and_consumed_behind_cursor ~base_path ~keeper_name:"alpha" (50.0, None))
   with
   | 0, Ok 0 -> ()
   | receipts, Ok candidates ->
     Alcotest.failf "expected (0, Ok 0), got (%d, Ok %d)" receipts candidates
   | _, Error detail -> Alcotest.fail detail);
  match (load_one_candidate ~base_path).status, (load_one_partition ~base_path).state with
  | A.Judged _, P.Settled _ -> ()
  | (A.Pending _ | A.Judged _ | A.Consumed _ | A.Judgment_failed _), _ ->
    Alcotest.fail "Settled receipt of a Judged candidate was dropped"
;;

let suites =
  [ ( "settlement and pruning"
    , [ Alcotest.test_case
            "drain prunes consumed rows behind the board cursor"
            `Quick
            test_drain_prunes_consumed_rows_behind_the_board_cursor
      ; Alcotest.test_case
            "drain drops the settled receipt of a consumed candidate"
            `Quick
            test_drain_drops_the_settled_receipt_of_a_consumed_candidate
      ; Alcotest.test_case
            "drain then settle leaves a settled receipt without a live row"
            `Quick
            test_drain_then_settle_does_not_mint_a_ready_root
      ; Alcotest.test_case
            "owner settlement before the prunes does not mint a ready root"
            `Quick
            test_owner_settlement_before_the_prunes_does_not_mint_a_ready_root
      ; Alcotest.test_case
            "owner settlement between the prunes does not mint a ready root"
            `Quick
            test_owner_settlement_between_the_prunes_does_not_mint_a_ready_root
      ; Alcotest.test_case
            "a drain settles the root a crash left after consumption"
            `Quick
            test_a_drain_settles_the_root_a_crash_left_after_consumption
      ; Alcotest.test_case
            "completed snapshot delivers every relevant judgment FIFO"
            `Quick test_completed_snapshot_delivers_all_relevant_in_order
      ; Alcotest.test_case
            "a conflicting receipt holds only its candidate"
            `Quick (test_completed_snapshot_receipt_retry `Conflict)
      ; Alcotest.test_case "an unreadable receipt holds only its candidate"
            `Quick (test_completed_snapshot_receipt_retry `Unreadable)
      ; Alcotest.test_case "an incomplete shared ledger preserves a pending sibling"
            `Quick (test_completed_snapshot_receipt_retry `Ledger)
      ; Alcotest.test_case "a shared queue error preserves the remainder"
            `Quick (test_completed_snapshot_receipt_retry `Queue)
      ; Alcotest.test_case
            "completed snapshot walks past a judgment its candidate refused"
            `Quick test_completed_snapshot_walks_past_a_refused_judgment
      ; Alcotest.test_case "completed snapshot holds a member behind an unreadable row"
            `Quick test_completed_snapshot_holds_a_member_behind_an_unreadable_row
      ; Alcotest.test_case
            "completed snapshot capture defers new completions to the next wake"
            `Quick test_completed_snapshot_captures_settle_and_continues_waking
      ; Alcotest.test_case
            "settle walk lets another fiber run between captured members \
             (task-2234)"
            `Quick test_settle_walk_yields_between_captured_members
      ; Alcotest.test_case
            "discards do not hold the owner delivery slot"
            `Quick
            test_discards_do_not_hold_the_owner_delivery_slot
      ; Alcotest.test_case
            "a not-relevant judgment settles without an owner turn (task-1666)"
            `Quick
            test_a_not_relevant_judgment_settles_without_an_owner_turn
      ; Alcotest.test_case
            "settle_completed_snapshot terminalizes a partition whose candidate was retired"
            `Quick
            test_settle_completed_snapshot_terminalizes_a_partition_whose_candidate_was_retired
      ; Alcotest.test_case
            "the drain blocks a root whose candidate is gone and judges the next"
            `Quick
            test_drain_blocks_a_root_whose_candidate_is_gone_and_judges_the_next
      ; Alcotest.test_case
            "the drain keeps a root blocked when the ledger holds an unreadable row"
            `Quick
            test_drain_keeps_a_root_blocked_when_the_ledger_holds_an_unreadable_row
      ; Alcotest.test_case
            "re-recorded Pending behind a Settled receipt recovers on drain"
            `Quick
            test_mutual_pin_re_recorded_pending_behind_settled_recovers_on_drain
      ; Alcotest.test_case
            "combined prune keeps Consumed row when partition prune fails"
            `Quick
            test_combined_prune_keeps_consumed_row_when_partition_prune_fails
      ; Alcotest.test_case
            "combined prune keeps Settled receipts for Judged and rejected ledgers"
            `Quick
            test_combined_prune_keeps_judged_and_rejected_ledger_receipts_closed
      ] )
  ]

(** Which pass a confirmation owes a payout for (RFC-goal-candle-ledger 3.1, 3.2). *)

module E = Candle_event

let ok_or_fail = function
  | Ok value -> value
  | Error detail -> Alcotest.failf "%s" detail
;;

let at text = ok_or_fail (Candle_time.of_rfc3339 text)
let pass_text = "2026-09-28T06:32:00Z"

let snapshot ?(goal_id = "goal-1") ?(request_id = "req-1") ?(verification_run_id = "run-1") ?(passed_at = pass_text) () : E.t =
  { at = at "2026-09-28T06:32:01Z"
  ; body =
      E.Snapshot
        { goal_id
        ; request_id
        ; verification_run_id
        ; criterion_revision = "rev-1"
        ; passed_at = at passed_at
        ; goal_created_at = at "2026-09-20T01:00:00Z"
        ; due_date = None
        ; title = "Ship the ledger"
        ; measure = Goal_measure_fixture.measure
        ; procedure = "read the fixture"
        ; linked_task_ids = []
        }
  }
;;

let owed ?(goal_id = "goal-1") ?(request_id = "req-1") ?(verification_run_id = "run-1") ?(passed_at = pass_text) () : E.t =
  { at = at "2026-09-29T05:00:01Z"
  ; body =
      E.Payout_owed
        { goal_id
        ; request_id
        ; verification_run_id
        ; passed_at = at passed_at
        ; confirmed_at = at "2026-09-29T05:00:00Z"
        }
  }
;;

let candidates_row ?(goal_id = "goal-1") ?(request_id = "req-1") ?(verification_run_id = "run-1")
    ?(keepers = [ "keeper-a" ]) ?(fenced = false) () : E.t =
  let row : E.candidate_observation =
    { goal_id
    ; request_id
    ; verification_run_id
    ; tasks = []
    ; candidate_task_ids = [ "task-1" ]
    ; candidate_keepers = keepers
    ; candidate_task_keepers = ["task-1", List.nth_opt keepers 0]
    }
  in
  { at = at "2026-09-29T05:10:00Z"
  ; body = if fenced then E.Candidates_fenced row else E.Candidates row
  }
;;

let unattributed ?(goal_id = "goal-1") ?(request_id = "req-1") ?(verification_run_id = "run-1") () : E.t =
  { at = at "2026-09-29T05:20:00Z"
  ; body = E.Unattributed { goal_id; request_id; verification_run_id; reason = E.No_candidates }
  }
;;

let pass = Alcotest.testable (fun ppf time -> Format.pp_print_string ppf (Candle_time.to_rfc3339 time)) Candle_time.equal

let owed_pass ?(goal_id = "goal-1") ?(request_id = "req-1") ?(verification_run_id = "run-1") ?(passed_at = pass_text) events =
  Candle_payout.owed_pass ~goal_id ~request_id ~verification_run_id ~passed_at events
;;

let check_owed label expected events =
  Alcotest.check (Alcotest.option pass) label expected (owed_pass events)
;;

let test_a_confirmed_pass_with_a_snapshot_is_owed () =
  check_owed "the pass the Snapshot wrote" (Some (at pass_text)) [ snapshot () ]
;;

let test_no_snapshot_owes_nothing () =
  check_owed "an empty ledger" None [];
  check_owed "another Goal's Snapshot" None [ snapshot ~goal_id:"goal-2" () ];
  check_owed "another request's Snapshot" None [ snapshot ~request_id:"req-2" () ];
  check_owed "another verifier run in the same second" None
    [ snapshot ~verification_run_id:"other-run" () ];
  check_owed
    "the same request passed at another time"
    None
    [ snapshot ~passed_at:"2026-09-28T06:32:01Z" () ]
;;

let test_the_pass_time_is_compared_in_the_ledgers_form () =
  Alcotest.check
    (Alcotest.option pass)
    "the same instant written with an offset"
    None
    (owed_pass ~passed_at:"2026-09-28T15:32:00+09:00" [ snapshot () ])
;;

let test_the_matching_snapshot_is_found_among_others () =
  check_owed
    "before and after it, and a copy of it"
    (Some (at pass_text))
    [ snapshot ~request_id:"req-0" ~passed_at:"2026-09-27T06:00:00Z" ()
    ; snapshot ()
    ; snapshot ~goal_id:"goal-2" ()
    ; snapshot ()
    ; snapshot ~request_id:"req-2" ~passed_at:"2026-09-29T01:00:00Z" ()
    ]
;;

let test_a_goal_that_owes_already_owes_no_more () =
  check_owed "the same pass" None [ snapshot (); owed () ];
  check_owed
    "a later pass of the same Goal"
    None
    [ snapshot ()
    ; owed ()
    ; snapshot ~request_id:"req-2" ~passed_at:"2026-09-29T01:00:00Z" ()
    ];
  check_owed
    "a Goal whose payout is settled"
    None
    [ snapshot ()
    ; owed ()
    ; unattributed ()
    ; snapshot ~request_id:"req-2" ~passed_at:"2026-09-29T01:00:00Z" ()
    ]
;;

let test_another_goals_payout_does_not_block () =
  check_owed
    "goal-2 owes, goal-1 is confirmed"
    (Some (at pass_text))
    [ snapshot (); snapshot ~goal_id:"goal-2" (); owed ~goal_id:"goal-2" () ]
;;

let state_testable =
  Alcotest.testable
    (fun ppf (state : Candle_payout.state) ->
       match state with
       | Candle_payout.No_obligation -> Format.pp_print_string ppf "No_obligation"
       | Candle_payout.Failed (w, reason) ->
         Format.fprintf ppf "Failed %s/%s: %s" w.goal_id w.verification_run_id (E.payout_failure_kind reason)
       | Candle_payout.Settled -> Format.pp_print_string ppf "Settled"
       | Candle_payout.Waiting w -> Format.fprintf ppf "Waiting %s/%s" w.goal_id w.request_id)
    ( = )
;;

let waiting_for ?(goal_id = "goal-1") ?(request_id = "req-1") ?(verification_run_id = "run-1") () : Candle_payout.waiting =
  { goal_id
  ; request_id
  ; verification_run_id
  ; passed_at = at pass_text
  ; confirmed_at = at "2026-09-29T05:00:00Z"
  }
;;

let test_the_state_of_a_goals_payout () =
  let state events = Candle_payout.state ~goal_id:"goal-1" events in
  Alcotest.check state_testable "nothing" Candle_payout.No_obligation (state []);
  Alcotest.check
    state_testable
    "a snapshot alone owes nothing"
    Candle_payout.No_obligation
    (state [ snapshot () ]);
  Alcotest.check
    state_testable
    "an open PayoutOwed waits"
    (Candle_payout.Waiting (waiting_for ()))
    (state [ snapshot (); owed () ]);
  Alcotest.check
    state_testable
    "candidates do not close it"
    (Candle_payout.Waiting (waiting_for ()))
    (state [ snapshot (); owed (); candidates_row () ]);
  Alcotest.check
    state_testable
    "Unattributed settles it"
    Candle_payout.Settled
    (state [ snapshot (); owed (); candidates_row ~keepers:[] (); unattributed () ]);
  Alcotest.check
    state_testable
    "another Goal's Unattributed does not"
    (Candle_payout.Waiting (waiting_for ()))
    (state [ snapshot (); owed (); unattributed ~goal_id:"goal-2" () ])
;;

let test_the_last_open_payout_is_the_one_that_waits () =
  Alcotest.check
    state_testable
    "the later PayoutOwed"
    (Candle_payout.Waiting (waiting_for ~request_id:"req-2" ()))
    (Candle_payout.state
       ~goal_id:"goal-1"
       [ owed (); owed ~request_id:"req-2" () ])
;;

let test_every_waiting_goal_is_listed_once_in_the_order_it_first_owed () =
  let listed =
    Candle_payout.waiting
      [ owed ~goal_id:"goal-b" ()
      ; owed ~goal_id:"goal-a" ()
      ; owed ~goal_id:"goal-b" ~request_id:"req-2" ()
      ; owed ~goal_id:"goal-c" ()
      ; unattributed ~goal_id:"goal-c" ()
      ]
  in
  Alcotest.(check (list (pair string string)))
    "goal-b and goal-a, each once; goal-c is settled"
    [ "goal-b", "req-2"; "goal-a", "req-1" ]
    (List.map (fun (w : Candle_payout.waiting) -> w.goal_id, w.request_id) listed)
;;

let test_history_orders_obligations_and_scopes_evidence () =
  let module H = Candle_payout.History in
  let a = snapshot ~goal_id:"a" () and b = snapshot ~goal_id:"b" () in
  let first = owed ~goal_id:"b" () and second = owed ~goal_id:"a" () in
  let revision = owed ~goal_id:"b" ~verification_run_id:"retry" () in
  let grant = { E.at = at pass_text; body = E.Granted {keeper="k";amount_milli=1;reason="gift"} } in
  let before = List.fold_left (fun h row -> ok_or_fail (H.replay h row))
    H.empty [a; b; first; grant; second] in
  let after = ok_or_fail (H.replay before revision) in
  let visited = ref [] in
  let pending = H.map_waiting after (fun w rows ->
    visited := w.goal_id :: !visited;
    Alcotest.(check bool) "only the Goal's rows in file order" true
      (rows = if w.goal_id = "b" then [b;first;revision] else [a;second]);
    w.verification_run_id) in
  Alcotest.(check (list string)) "visit by first obligation" ["b";"a"] (List.rev !visited);
  Alcotest.(check (list string)) "current runs" ["retry";"run-1"] pending;
  Alcotest.(check bool) "the original snapshot is unchanged" true (H.events before ~goal_id:"b" = [b;first]);
  Alcotest.(check bool) "unrelated terminal row refused" true
    (Result.is_error (H.append after (unattributed ~goal_id:"unknown" ())))
;;

let test_a_new_obligation_needs_a_goal_that_owes_nothing () =
  let given_up : E.t =
    { at = at "2026-09-29T05:20:00Z"
    ; body =
        E.Payout_failed
          { goal_id = "goal-1"; request_id = "req-1"; verification_run_id = "run-1"
          ; reason = E.Unreadable_due_date "bad" }
    }
  in
  let another_run = owed ~request_id:"req-2" ~verification_run_id:"run-2" () in
  List.iter
    (fun (what, rows, (row : E.t), admitted) ->
       Alcotest.(check bool) (what ^ ": written") admitted
         (Result.is_ok (Candle_payout.validate_record rows row.body));
       Alcotest.(check bool) (what ^ ": read back") true
         (Result.is_ok (Candle_payout.validate_replay rows row.body)))
    [ "nothing was owed yet", [ snapshot () ], owed (), true
    ; "another run while one is open", [ snapshot (); owed () ], another_run, false
    ; "another run after a settlement", [ snapshot (); owed (); unattributed () ], another_run, false
    ; "another run after a failure", [ snapshot (); owed (); given_up ], another_run, true
    ; "the run that was given up", [ snapshot (); owed (); given_up ], owed (), false
    ]
;;

let test_a_payout_takes_its_pass_from_the_matching_snapshot () =
  let events =
    [ snapshot ~request_id:"req-0" ~passed_at:"2026-09-27T06:00:00Z" ()
    ; snapshot ()
    ; owed ()
    ]
  in
  (match Candle_payout.pass_of (waiting_for ()) events with
   | Some found ->
     Alcotest.(check (list string)) "linked Tasks" [] found.linked_task_ids;
     Alcotest.check pass "goal_created_at" (at "2026-09-20T01:00:00Z") found.goal_created_at
   | None -> Alcotest.fail "the matching Snapshot was not found");
  Alcotest.(check bool)
    "none for a request that has no Snapshot"
    true
    (Option.is_none (Candle_payout.pass_of (waiting_for ~request_id:"req-9" ()) events))
;;

let test_a_payout_finds_the_candidates_written_for_its_request () =
  let events =
    [ owed (); candidates_row ~request_id:"req-0" ~keepers:[ "old" ] ()
    ; candidates_row ~verification_run_id:"other-run" ~keepers:[ "orphan" ] ()
    ; candidates_row () ]
  in
  (match Candle_payout.candidate_row (waiting_for ()) events with
   | Some (found, provenance) ->
     Alcotest.(check bool) "unfenced observation" true (provenance = Candle_payout.Unfenced);
     Alcotest.(check (list string)) "keepers" [ "keeper-a" ] found.candidate_keepers;
     Alcotest.(check (list string)) "tasks" [ "task-1" ] found.candidate_task_ids
   | None -> Alcotest.fail "the Candidates row was not found");
  let fenced = candidates_row ~fenced:true ~keepers:["first"] () in
  (match Candle_payout.candidate_row (waiting_for ()) (fenced :: events) with
   | Some (first, Backlog_fenced) ->
     Alcotest.(check (list string)) "first row and its fence stay together" ["first"] first.candidate_keepers
   | Some (_, Unfenced) | None -> Alcotest.fail "the first candidate row was not retained");
  Alcotest.(check bool)
    "none before they are written"
    true
    (Option.is_none (Candle_payout.candidate_row (waiting_for ()) [ owed () ]))
;;

let done_at time = E.Done { completed_at = at time }

let found ?(assignee = Some "keeper-a") ?(status = done_at "2026-09-25T00:00:00Z") () =
  E.Found { title = "t"; assignee; status }
;;

let decide_result ?(keepers = [ "keeper-a"; "keeper-b" ]) tasks =
  Candle_payout.decide_candidates
    ~goal_created_at:(at "2026-09-20T01:00:00Z")
    ~confirmed_at:(at "2026-09-29T05:00:00Z")
    ~is_keeper:(fun name -> List.mem name keepers)
    tasks
;;

let decide ?keepers tasks =
  match decide_result ?keepers tasks with
  | Ok decided -> decided
  | Error issues -> Alcotest.fail (String.concat "; " (List.map Candle_payout.window_issue_to_string issues))
;;

let ids (decided : Candle_payout.candidates) = decided.candidate_task_ids

let test_a_candidate_task_was_done_between_the_goal_and_the_confirmation () =
  let tasks_done_at time = [ "task-1", found ~status:(done_at time) () ] in
  let check_candidate label expected time =
    Alcotest.(check (list string)) label expected (ids (decide (tasks_done_at time)))
  in
  check_candidate "well inside" [ "task-1" ] "2026-09-25T00:00:00Z";
  check_candidate "the second after the Goal was created" [ "task-1" ] "2026-09-20T01:00:01Z";
  check_candidate "before the Goal existed" [] "2026-09-19T00:00:00Z";
  check_candidate "after the confirmation" [] "2026-09-29T05:00:01Z"
;;

let test_same_second_or_missing_task_never_decides_a_partial_set () =
  let check_issue label expected tasks =
    match decide_result tasks with
    | Ok _ -> Alcotest.fail (label ^ ": unexpectedly decided candidates")
    | Error issues -> Alcotest.(check bool) label true (List.exists expected issues) in
  let inside = "inside", found () in
  check_issue "creation boundary"
    (function Candle_payout.Same_second {task_id="creation"; boundary=Goal_created; _} -> true | _ -> false)
    [ inside; "creation", found ~status:(done_at "2026-09-20T01:00:00Z") () ];
  check_issue "confirmation boundary"
    (function Candle_payout.Same_second {task_id="confirmation"; boundary=Human_confirmed; _} -> true | _ -> false)
    [ inside; "confirmation", found ~status:(done_at "2026-09-29T05:00:00Z") () ];
  check_issue "missing Task"
    (function Candle_payout.Task_missing {task_id="missing"} -> true | _ -> false)
    [ inside; "missing", E.Deleted ];
  let instant = at "2026-09-29T05:00:00Z" in
  let issues = Candle_payout.window_issues ~goal_created_at:instant ~confirmed_at:instant
      [ "both", found ~status:(done_at "2026-09-29T05:00:00Z") () ] in
  Alcotest.(check int) "both boundaries are retained" 2 (List.length issues);
  let reversed = Candle_payout.window_issues
      ~goal_created_at:(at "2026-09-29T05:00:01Z") ~confirmed_at:instant [ inside ] in
  Alcotest.(check bool) "reversed clock is a separate issue" true
    (List.exists (function Candle_payout.Reversed_window _ -> true | _ -> false) reversed)
;;

let test_only_a_done_task_found_in_a_store_is_a_candidate () =
  Alcotest.(check (list string))
    "every other status and done"
    [ "task-7" ]
    (ids
       (decide
          [ "task-1", found ~status:E.Todo ()
          ; "task-2", found ~status:E.Claimed ()
          ; "task-3", found ~status:E.In_progress ()
          ; "task-4", found ~status:E.Awaiting_verification ()
          ; "task-5", found ~status:E.Cancelled ()
          ; "task-7", found ()
          ]))
;;

let test_candidate_keepers_are_the_keepers_among_the_candidate_assignees () =
  let decided =
    decide
      [ "task-1", found ~assignee:(Some "keeper-b") ()
      ; "task-2", found ~assignee:(Some "keeper-a") ()
      ; "task-3", found ~assignee:(Some "keeper-b") ()
      ; "task-4", found ~assignee:(Some "a-human") ()
      ; "task-5", found ~assignee:None ()
      ; "task-6", found ~assignee:(Some "keeper-a") ~status:E.In_progress ()
      ]
  in
  Alcotest.(check (list string))
    "each keeper once, in name order"
    [ "keeper-a"; "keeper-b" ]
    decided.candidate_keepers;
  Alcotest.(check (list string))
    "the candidate Tasks, in the Snapshot's order"
    [ "task-1"; "task-2"; "task-3"; "task-4"; "task-5" ]
    decided.candidate_task_ids
;;

let test_a_keeper_of_a_task_that_is_not_a_candidate_is_not_a_candidate_keeper () =
  Alcotest.(check (list string))
    "keeper-b's Task was done before the Goal"
    [ "keeper-a" ]
    (decide
       [ "task-1", found ~assignee:(Some "keeper-a") ()
       ; "task-2", found ~assignee:(Some "keeper-b") ~status:(done_at "2026-09-01T00:00:00Z") ()
       ])
      .candidate_keepers
;;

let test_no_linked_task_means_no_candidates () =
  let decided = decide [] in
  Alcotest.(check (list string)) "tasks" [] decided.candidate_task_ids;
  Alcotest.(check (list string)) "keepers" [] decided.candidate_keepers
;;

let test_validate_settlement_rejects_partial_keeper_suppression_for_same_assignee () =
  let snap : E.t =
    { at = at "2026-09-28T06:32:01Z"
    ; body =
        E.Snapshot
          { goal_id = "goal-1"
          ; request_id = "req-1"
          ; verification_run_id = "run-1"
          ; criterion_revision = "rev-1"
          ; passed_at = at pass_text
          ; goal_created_at = at "2026-09-20T01:00:00Z"
          ; due_date = None
          ; title = "Ship the ledger"
          ; measure = Goal_measure_fixture.measure
          ; procedure = "read the fixture"
          ; linked_task_ids = [ "task-1"; "task-2"; "task-3" ]
          }
    }
  in
  let candidates ?(task1_keeper = Some "keeper-a") () : E.t =
    { at = at "2026-09-29T05:10:00Z"
    ; body =
        E.Candidates
          { goal_id = "goal-1"
          ; request_id = "req-1"
          ; verification_run_id = "run-1"
          ; tasks =
              [ "task-1", found ~assignee:(Some "keeper-a") ()
              ; "task-2", found ~assignee:(Some "keeper-a") ()
              ; "task-3", found ~assignee:(Some "keeper-b") ()
              ]
          ; candidate_task_ids = [ "task-1"; "task-2"; "task-3" ]
          ; candidate_keepers = [ "keeper-a"; "keeper-b" ]
          ; candidate_task_keepers =
              [ "task-1", task1_keeper
              ; "task-2", Some "keeper-a"
              ; "task-3", Some "keeper-b"
              ]
          }
    }
  in
  let trace run_id : Candle_appraisal.trace =
    { Candle_appraisal.run_id; slot_id = "test.slot" }
  in
  let relations =
    [ { Candle_appraisal.task_id = "task-1"
      ; relation = Candle_appraisal.Related
      ; trace = trace "r1"
      }
    ; { Candle_appraisal.task_id = "task-2"
      ; relation = Candle_appraisal.Unrelated
      ; trace = trace "r2"
      }
    ; { Candle_appraisal.task_id = "task-3"
      ; relation = Candle_appraisal.Related
      ; trace = trace "r3"
      }
    ]
  in
  let identity : Candle_appraisal.identity =
    { goal_id = "goal-1"; request_id = "req-1"; verification_run_id = "run-1" }
  in
  let payment weights =
    E.Paid
      (ok_or_fail
         (Candle_payment.make
            ~distribution:
              { Candle_math.share_rounding = Candle_math.Largest_remainder
              ; tie_break = Candle_math.Name_ascending
              ; deduction_rounding = Candle_math.Floor
              }
            ~identity
            ~grade:(Option.get (Candle_grade.of_string "small"))
            ~total_milli:1000
            ~grade_trace:(trace "g")
            ~relations
            ~weights_trace:(trace "w")
            ~weight_max:10
            ~deduction_rate:10
            ~deduction_floor:200
            ~overdue_hours:0
            ~weights))
  in
  let waiting = waiting_for () in
  Alcotest.(check bool)
    "consistent per-task keeper classification settles both related keepers"
    true
    (Result.is_ok
       (Candle_payout.validate_settlement
          waiting
          [ snap; owed (); candidates () ]
          (payment [ "keeper-a", 5; "keeper-b", 5 ])));
  Alcotest.(check bool)
    "suppressing an admitted keeper to None on one of its tasks is rejected even when candidate_keepers still matches"
    true
    (Result.is_error
       (Candle_payout.validate_settlement
          waiting
          [ snap; owed (); candidates ~task1_keeper:None () ]
          (payment [ "keeper-b", 5 ])))
;;

let test_validate_settlement_requires_matching_failed_due_date () =
  let snap ?due_date () : E.t =
    { at = at "2026-09-28T06:32:01Z"
    ; body =
        E.Snapshot
          { goal_id = "goal-1"
          ; request_id = "req-1"
          ; verification_run_id = "run-1"
          ; criterion_revision = "rev-1"
          ; passed_at = at pass_text
          ; goal_created_at = at "2026-09-20T01:00:00Z"
          ; due_date
          ; title = "Ship the ledger"
          ; measure = Goal_measure_fixture.measure
          ; procedure = "read the fixture"
          ; linked_task_ids = [ "task-1" ]
          }
    }
  in
  let cand : E.t =
    { at = at "2026-09-29T05:10:00Z"
    ; body =
        E.Candidates
          { goal_id = "goal-1"
          ; request_id = "req-1"
          ; verification_run_id = "run-1"
          ; tasks = [ "task-1", found ~assignee:(Some "keeper-a") () ]
          ; candidate_task_ids = [ "task-1" ]
          ; candidate_keepers = [ "keeper-a" ]
          ; candidate_task_keepers = [ "task-1", Some "keeper-a" ]
          }
    }
  in
  let failed due_date =
    E.Payout_failed
      { goal_id = "goal-1"
      ; request_id = "req-1"
      ; verification_run_id = "run-1"
      ; reason = E.Unreadable_due_date due_date
      }
  in
  let waiting = waiting_for () in
  Alcotest.(check bool)
    "matching unreadable due_date is accepted"
    true
    (Result.is_ok
       (Candle_payout.validate_settlement
          waiting
          [ snap ~due_date:"not-a-date" (); owed (); cand ]
          (failed "not-a-date")));
  Alcotest.(check bool)
    "mismatched due_date is rejected"
    true
    (Result.is_error
       (Candle_payout.validate_settlement
          waiting
          [ snap ~due_date:"2026-09-27" (); owed (); cand ]
          (failed "not-a-date")));
  Alcotest.(check bool)
    "missing Snapshot due_date cannot settle as Payout_failed"
    true
    (Result.is_error
       (Candle_payout.validate_settlement
          waiting
          [ snap ?due_date:None (); owed (); cand ]
          (failed "not-a-date")))
;;

let test_goal_observation_preserves_owed_held_and_terminal_facts () =
  let open Candle_goal_observation in
  let base = [snapshot (); owed ()] in
  (match project ~goal_id:"other" base with No_recorded_obligation -> () | _ -> Alcotest.fail "another Goal leaked into the projection");
  (match project ~goal_id:"goal-1" base with
   | Owed {snapshot=Snapshot_matching; stage=Candidates_unrecorded; _} -> ()
   | _ -> Alcotest.fail "unprepared payout was not owed");
  let conflict = match snapshot () with
    | {E.at; body=E.Snapshot s} -> {E.at; body=E.Snapshot {s with title="conflicting title"}}
    | _ -> Alcotest.fail "snapshot fixture" in
  (match project ~goal_id:"goal-1" (base @ [conflict]) with
   | Owed {snapshot=Snapshot_conflicting; _} -> ()
   | _ -> Alcotest.fail "conflicting Snapshot was hidden");
  let task = E.Found {title="task"; assignee=Some "keeper-a";
                      status=E.Done {completed_at=at "2026-09-20T01:00:00Z"}} in
  let linked_snapshot = match snapshot () with
    | {E.at; body=E.Snapshot s} -> {E.at; body=E.Snapshot {s with linked_task_ids=["task-1"]}}
    | _ -> Alcotest.fail "snapshot fixture" in
  let linked_base = [linked_snapshot; owed ()] in
  let held = {E.at=at "2026-09-29T05:10:00Z"; body=E.Candidate_window_held
    {goal_id="goal-1"; request_id="req-1"; verification_run_id="run-1";
     passed_at=at pass_text; confirmed_at=at "2026-09-29T05:00:00Z";
     tasks=["task-1", task]; task_keepers=["task-1", E.Keeper_name "keeper-a"]}} in
  Alcotest.(check bool) "hold is accepted against its preceding ledger" true
    (Result.is_ok (Candle_payout.validate_record linked_base held.body));
  (match project ~goal_id:"goal-1" (linked_base @ [held]) with
   | Held {origin=Stored; issues=Complete_issues [Candle_payout.Same_second {task_id="task-1";_}];_} -> ()
   | _ -> Alcotest.fail "stored boundary hold was lost");
  (match project ~goal_id:"goal-1" (linked_base @ [held; conflict]) with
   | Held {snapshot=Snapshot_conflicting; issues=Complete_issues [Candle_payout.Same_second {task_id="task-1";_}];_} -> ()
   | _ -> Alcotest.fail "later Snapshot conflict erased the stored hold's evidence");
  let legacy = {E.at=at "2026-09-29T05:10:00Z"; body=E.Candidates
    {goal_id="goal-1"; request_id="req-1"; verification_run_id="run-1";
     tasks=["task-1", E.Found {title="task";assignee=Some "keeper-a";status=E.In_progress}];
     candidate_task_ids=[];candidate_keepers=[];candidate_task_keepers=[]}} in
  (match project ~goal_id:"goal-1" (linked_base @ [legacy]) with
   | Held {origin=Derived_candidates; issues=Complete_issues [Candle_payout.Unfenced_nonterminal {task_id="task-1"}];_} -> ()
   | _ -> Alcotest.fail "legacy nonterminal hold was lost");
  (match project ~goal_id:"goal-1" (linked_base @ [legacy; conflict]) with
   | Held {origin=Derived_candidates; snapshot=Snapshot_conflicting;
           issues=Snapshot_independent_issues [Candle_payout.Unfenced_nonterminal {task_id="task-1"}];_} -> ()
   | _ -> Alcotest.fail "Snapshot conflict erased a snapshot-independent hold");
  let incomplete = {E.at=at "2026-09-29T05:10:00Z"; body=E.Candidates
    {goal_id="goal-1";request_id="req-1";verification_run_id="run-1";tasks=[];
     candidate_task_ids=[];candidate_keepers=[];candidate_task_keepers=[]}} in
  (match project ~goal_id:"goal-1" (linked_base @ [incomplete]) with
   | Owed {stage=Candidates_inconsistent;_} -> ()
   | _ -> Alcotest.fail "incomplete candidate evidence was reported as consistent");
  (match project ~goal_id:"goal-1" (base @ [unattributed ()]) with
   | Unattributed {reason=No_candidates;_} -> ()
   | _ -> Alcotest.fail "unattributed was confused with paid");
  let failed reason = {E.at=at "2026-09-29T05:20:00Z"; body=E.Payout_failed
    {goal_id="goal-1"; request_id="req-1";verification_run_id="run-1";reason}} in
  (match project ~goal_id:"goal-1" (base @ [failed (E.Unreadable_due_date "bad")]) with
   | Payout_failed {reason=Unreadable_due_date;_} -> () | _ -> Alcotest.fail "failed obligation was hidden");
  (match project ~goal_id:"goal-1" (base @ [failed (E.Judgment_refused {appraisal_id="appraisal-1"})]) with
   | Payout_failed {reason=Judgment_refused;_} -> () | _ -> Alcotest.fail "refused judgment was hidden")
;;

let test_goal_observation_wire_is_closed_and_goal_bound () =
  let open Candle_goal_observation in
  let id = {request_id="req-1"; verification_run_id="run-1"} in
  let values = [
    {configuration=Off; ledger=Missing};
    {configuration=Disabled; ledger=Unavailable Invalid_row};
    {configuration=Enabled; ledger=Observed (Owed {identity=id; snapshot=Snapshot_conflicting; stage=Candidates_unchecked})};
    {configuration=Off; ledger=Observed (Held {identity=id; snapshot=Snapshot_matching; origin=Stored;
      issues=Complete_issues [Candle_payout.Same_second {task_id="task-1"; boundary=Human_confirmed;
                                                        completed_at=at "2026-09-29T05:00:00Z"}]})};
    {configuration=Off; ledger=Observed (Unattributed {identity=id; recorded_at=at pass_text; reason=No_candidates})};
    {configuration=Off; ledger=Observed (Payout_failed {identity=id; reason=Unreadable_due_date})};
    {configuration=Off; ledger=Observed (Payout_failed {identity=id; reason=Judgment_refused})};
    {configuration=Off; ledger=Observed (Paid {identity=id; recorded_at=at pass_text;
      allocations=[{keeper="keeper-a"; weight=7; amount_milli=max_int}]})}
  ] in
  List.iter (fun value ->
    let json = to_yojson ~goal_id:"goal-1" value in
    let decoded = of_yojson ~goal_id:"goal-1" json |> ok_or_fail in
    Alcotest.(check string) "roundtrip" (Yojson.Safe.to_string json) (Yojson.Safe.to_string (to_yojson ~goal_id:"goal-1" decoded));
    Alcotest.(check bool) "foreign Goal rejected" true (Result.is_error (of_yojson ~goal_id:"other" json));
    let incomplete = match json with `Assoc fields -> `Assoc (List.remove_assoc "execution" fields) | _ -> assert false in
    Alcotest.(check bool) "missing execution axis rejected" true (Result.is_error (of_yojson ~goal_id:"goal-1" incomplete))) values
;;

let test_a_release_closes_the_held_window_once () =
  let task = E.Found {title="task"; assignee=Some "keeper-a";
                      status=E.Done {completed_at=at "2026-09-20T01:00:00Z"}} in
  let linked_snapshot = match snapshot () with
    | {E.at; body=E.Snapshot s} -> {E.at; body=E.Snapshot {s with linked_task_ids=["task-1"]}}
    | _ -> Alcotest.fail "snapshot fixture" in
  let linked_base = [linked_snapshot; owed ()] in
  let w : Candle_payout.waiting = {goal_id="goal-1"; request_id="req-1"; verification_run_id="run-1";
    passed_at=at pass_text; confirmed_at=at "2026-09-29T05:00:00Z"} in
  let held = {E.at=at "2026-09-29T05:10:00Z"; body=E.Candidate_window_held
    {goal_id="goal-1"; request_id="req-1"; verification_run_id="run-1";
     passed_at=at pass_text; confirmed_at=at "2026-09-29T05:00:00Z";
     tasks=["task-1", task]; task_keepers=["task-1", E.Keeper_name "keeper-a"]}} in
  let released = {E.at=at "2026-09-29T05:20:00Z"; body=E.Candidate_window_released
    {goal_id="goal-1"; request_id="req-1"; verification_run_id="run-1"}} in
  let after_hold = linked_base @ [held] in
  let after_release = after_hold @ [released] in
  Alcotest.(check bool) "the open hold is found" true
    (Option.is_some (Candle_payout.held_window_of w after_hold));
  Alcotest.(check bool) "a release is accepted against the open hold" true
    (Result.is_ok (Candle_payout.validate_record after_hold released.body));
  Alcotest.(check bool) "a release without a hold is refused" true
    (Result.is_error (Candle_payout.validate_record linked_base released.body));
  Alcotest.(check bool) "the released window returns no hold" true
    (Option.is_none (Candle_payout.held_window_of w after_release));
  Alcotest.(check bool) "the release is recorded" true
    (Candle_payout.released_of w after_release);
  let second_hold = {held with E.at=at "2026-09-29T05:30:00Z"} in
  Alcotest.(check bool) "a released window cannot hold again" true
    (Result.is_error (Candle_payout.validate_record after_release second_hold.body));
  let fresh = {E.at=at "2026-09-29T05:35:00Z"; body=E.Candidates_fenced
    {goal_id="goal-1"; request_id="req-1"; verification_run_id="run-1";
     tasks=["task-1", task]; candidate_task_ids=["task-1"];
     candidate_keepers=["keeper-a"]; candidate_task_keepers=["task-1", Some "keeper-a"]}} in
  Alcotest.(check bool) "a fresh observation is admitted after the release" true
    (Result.is_ok (Candle_payout.validate_record after_release fresh.body));
  let closure = {E.at=at "2026-09-29T05:40:00Z"; body=E.Unattributed
    {goal_id="goal-1"; request_id="req-1"; verification_run_id="run-1"; reason=E.Window_released}} in
  Alcotest.(check bool) "window_released settles the released window" true
    (Result.is_ok (Candle_payout.validate_record after_release closure.body));
  Alcotest.(check bool) "window_released without a release is refused" true
    (Result.is_error (Candle_payout.validate_record after_hold closure.body));
  Alcotest.(check bool) "hold release and closure replay in file order" true
    (Result.is_ok (Candle_payout.validate_replay linked_base held.body)
     && Result.is_ok (Candle_payout.validate_replay after_hold released.body)
     && Result.is_ok (Candle_payout.validate_replay after_release closure.body))
;;

let () =
  Alcotest.run
    "candle_payout"
    [ ( "observation"
      , [ Alcotest.test_case "Goal payout facts remain distinct" `Quick test_goal_observation_preserves_owed_held_and_terminal_facts
        ; Alcotest.test_case "wire is closed and Goal-bound" `Quick test_goal_observation_wire_is_closed_and_goal_bound ] )
    ; ( "state"
      , [ Alcotest.test_case "the state of a Goal's payout" `Quick test_the_state_of_a_goals_payout
        ; Alcotest.test_case "the last open payout is the one that waits" `Quick
            test_the_last_open_payout_is_the_one_that_waits
        ; Alcotest.test_case "every waiting goal is listed once in the order it first owed" `Quick
            test_every_waiting_goal_is_listed_once_in_the_order_it_first_owed
        ; Alcotest.test_case "payout histories isolate evidence and preserve obligation order" `Quick
            test_history_orders_obligations_and_scopes_evidence
        ; Alcotest.test_case "a new obligation needs a goal that owes nothing" `Quick
            test_a_new_obligation_needs_a_goal_that_owes_nothing
        ; Alcotest.test_case "a payout takes its pass from the matching snapshot" `Quick
            test_a_payout_takes_its_pass_from_the_matching_snapshot
        ; Alcotest.test_case "a payout finds the candidates written for its request" `Quick
            test_a_payout_finds_the_candidates_written_for_its_request
        ] )
    ; ( "decide_candidates"
      , [ Alcotest.test_case "a candidate task was done between the goal and the confirmation" `Quick
            test_a_candidate_task_was_done_between_the_goal_and_the_confirmation
        ; Alcotest.test_case "same-second or missing Task never decides a partial set" `Quick
            test_same_second_or_missing_task_never_decides_a_partial_set
        ; Alcotest.test_case "only a done task found in a store is a candidate" `Quick
            test_only_a_done_task_found_in_a_store_is_a_candidate
        ; Alcotest.test_case "candidate keepers are the keepers among the candidate assignees" `Quick
            test_candidate_keepers_are_the_keepers_among_the_candidate_assignees
        ; Alcotest.test_case "a keeper of a task that is not a candidate is not a candidate keeper" `Quick
            test_a_keeper_of_a_task_that_is_not_a_candidate_is_not_a_candidate_keeper
        ; Alcotest.test_case "no linked task means no candidates" `Quick
            test_no_linked_task_means_no_candidates
        ] )
    ; ( "validate_settlement"
      , [ Alcotest.test_case "rejects partial keeper suppression for same assignee" `Quick
            test_validate_settlement_rejects_partial_keeper_suppression_for_same_assignee
        ; Alcotest.test_case "requires matching failed due date" `Quick
            test_validate_settlement_requires_matching_failed_due_date
        ] )
    ; ( "owed_pass"
      , [ Alcotest.test_case "a confirmed pass with a snapshot is owed" `Quick
            test_a_confirmed_pass_with_a_snapshot_is_owed
        ; Alcotest.test_case "no snapshot owes nothing" `Quick test_no_snapshot_owes_nothing
        ; Alcotest.test_case "the pass time is compared in the ledger's form" `Quick
            test_the_pass_time_is_compared_in_the_ledgers_form
        ; Alcotest.test_case "the matching snapshot is found among others" `Quick
            test_the_matching_snapshot_is_found_among_others
        ; Alcotest.test_case "a goal that owes already owes no more" `Quick
            test_a_goal_that_owes_already_owes_no_more
        ; Alcotest.test_case "another goal's payout does not block" `Quick
            test_another_goals_payout_does_not_block
        ] )
    ; ( "released_window"
      , [ Alcotest.test_case "a release closes the held window once" `Quick
            test_a_release_closes_the_held_window_once
        ] )
    ]
;;

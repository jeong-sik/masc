module VP = Masc.Verification_protocol
module CA = Masc.Completion_authority_agent

let content_contains content needle =
  let nl = String.length needle and hl = String.length content in
  let rec loop i =
    i + nl <= hl
    && (String.equal (String.sub content i nl) needle || loop (i + 1))
  in
  nl = 0 || loop 0
;;

let check_names content needles =
  List.iter
    (fun needle ->
       Alcotest.(check bool)
         (Printf.sprintf "content names %S" needle)
         true
         (content_contains content needle))
    needles
;;

let test_system_llm_authority_helpers_are_typed () =
  (match
     Masc.Completion_authority_agent.For_testing.evidence_refs_of_output
       (`Assoc [ "evidence_refs", `List [ `String "note:one"; `String "artifact:two" ] ])
   with
   | Ok [ "note:one"; "artifact:two" ] -> ()
   | Ok _ | Error _ -> Alcotest.fail "evidence refs must preserve the typed list"
  );
  match
    Masc.Completion_authority_agent.For_testing.completion_verdict_of_review
      (Masc.Task.Anti_rationalization.Reject { reason = "missing evidence"; flaws = None })
  with
  | Masc_domain.Verdict_rejected { reason; flaws = _ } ->
    Alcotest.(check string) "typed rejection reason" "missing evidence" reason
  | Masc_domain.Verdict_approved -> Alcotest.fail "reject must remain a rejection"

(* A retryable review waits the maintenance pulse, and longer only while the
   slot that refused it rests after a provider rate limit: a retry inside
   that rest would send the whole review to a slot that just refused it. The
   pulse stays the shortest wait. *)
let test_retry_waits_out_a_resting_slot () =
  let delay = CA.For_testing.retry_delay_of_paths ~retry_interval_sec:60.0 ~now:1000.0 in
  Alcotest.(check (float 0.0)) "a serving slot waits the pulse" 60.0
    (delay [Masc.Keeper_walk_rest.Path_serving]);
  Alcotest.(check (float 0.0)) "a slot resting past the pulse is waited out" 300.0
    (delay
       [Masc.Keeper_walk_rest.Path_resting
          { release_at = 1300.0; release_basis = Masc.Keeper_walk_rest.Stated_by_provider }]);
  Alcotest.(check (float 0.0)) "a rest shorter than the pulse still waits the pulse" 60.0
    (delay
       [Masc.Keeper_walk_rest.Path_resting
          { release_at = 1010.0; release_basis = Masc.Keeper_walk_rest.Bounded_by_masc }]);
  let resting release_at = Masc.Keeper_walk_rest.Path_resting
      { release_at; release_basis = Masc.Keeper_walk_rest.Bounded_by_masc } in
  Alcotest.(check (float 0.0)) "a final quota refusal cannot hold an earlier candidate for 33 hours" 60.0
    (delay [resting 1060.0; resting 121000.0]);
  Alcotest.(check (float 0.0)) "rest order does not change the earliest retry" 60.0
    (delay [resting 121000.0; resting 1060.0]);
  Alcotest.(check (float 0.0)) "all resting candidates wait until the first can serve" 300.0
    (delay [resting 121000.0; resting 1300.0])

let not_reviewed_stop ~retryable_runtimes =
  CA.For_testing.Not_reviewed
    { gate = "evaluator_unavailable"
    ; detail = "Payment required"
    ; evaluator_runtime = "ollama_cloud.deepseek"
    ; retryable_runtimes
    ; model_absent_runtimes = []
    }
;;

(* Audit U2 (2026-09-12) and its Codex review: the Board sentence is
   projected from the scheduler's answer, not from the attempt's request. A
   timer this stall armed names the lane interval; a timer it joined, or one
   already holding its key, names no number it does not hold. *)
let test_system_llm_retry_disposition_is_typed () =
  let module For_testing = CA.For_testing in
  (match For_testing.retry_request_of_stop_cause (not_reviewed_stop ~retryable_runtimes:[ "slot" ]) with
   | For_testing.Retry_requested -> ()
   | For_testing.Observe_original_requested | For_testing.No_retry_requested ->
     Alcotest.fail "a candidate whose failure passes with time must request a retry");
  (match For_testing.retry_request_of_stop_cause (not_reviewed_stop ~retryable_runtimes:[]) with
   | For_testing.No_retry_requested -> ()
   | For_testing.Observe_original_requested | For_testing.Retry_requested ->
     Alcotest.fail "a review with no such candidate must request nothing");
  let disposition =
    For_testing.stall_disposition_of_scheduling ~retry_interval_sec:60.0
  in
  (match disposition For_testing.Retry_not_requested with
   | VP.No_retry_armed -> ()
   | VP.Original_observation_scheduled _ | VP.Original_repair_required
   | VP.Retry_scheduled _ -> Alcotest.fail "a request for nothing must not post a retry");
  (match disposition (For_testing.Retry_admitted For_testing.Armed_timer) with
   | VP.Retry_scheduled { delay = VP.Full_interval { seconds } } ->
     Alcotest.(check (float 0.0))
       "a timer this stall armed names the lane interval" 60.0 seconds
   | VP.Original_observation_scheduled _ | VP.Original_repair_required
   | VP.Retry_scheduled { delay = VP.Shared_timer } | VP.No_retry_armed ->
     Alcotest.fail "an armed timer must post the full interval");
  List.iter
    (fun admission ->
       match disposition (For_testing.Retry_admitted admission) with
       | VP.Retry_scheduled { delay = VP.Shared_timer } -> ()
       | VP.Retry_scheduled { delay = VP.Full_interval _ } ->
         Alcotest.fail "a joined timer must not promise the full interval"
       | VP.Original_observation_scheduled _ | VP.Original_repair_required
       | VP.No_retry_armed -> Alcotest.fail "a joined timer is still an armed retry")
    [ For_testing.Joined_running_timer; For_testing.Already_pending ]

(* audit-adversarial-20260912 L1: one WARN template ("deferred") covered a
   Task nobody would judge again and a Task retried every minute alike, and
   the only line telling them apart was written at a level the file did not
   keep. The line is now chosen by the disposition the scheduler answered
   with, so it says which of the two things happens next, and a stop names
   its constructor. *)
let preparation_stop outlook =
  CA.For_testing.Infrastructure_unavailable
    { stage = Masc.Verification_run_registry.Review_preparation
    ; detail = "verification root unreadable: Not_found"
    ; outlook
    }
;;

let raised_stop = CA.For_testing.Raised { detail = "Failure(\"boom\")" }

let retryable_stop = not_reviewed_stop ~retryable_runtimes:[ "ollama_cloud.deepseek" ]

(* Every constructor once, each with the label its line must carry. *)
let stop_causes_with_labels =
  [ ( preparation_stop CA.For_testing.Not_known_to_pass
    , "Infrastructure_unavailable{stage=review_preparation}" )
  ; ( CA.For_testing.Commit_failed
        { detail = "cas mismatch"; outlook = CA.For_testing.Not_known_to_pass }
    , "Commit_failed" )
  ; ( not_reviewed_stop ~retryable_runtimes:[]
    , "Not_reviewed{gate=evaluator_unavailable,slot=ollama_cloud.deepseek}" )
  ; raised_stop, "Raised"
  ]
;;

let full_interval = VP.Retry_scheduled { delay = VP.Full_interval { seconds = 60.0 } }

let shared_timer = VP.Retry_scheduled { delay = VP.Shared_timer }

(* A stop comes back by itself only when typed evidence says that time can
   clear it: a reviewer that may serve again, a store that did not answer, a
   lock another writer held. *)
let test_only_a_stop_that_time_can_clear_requests_a_retry () =
  let refused_by_task error =
    CA.For_testing.commit_failed_of_waiting
      (Not_applied (CA.For_testing.Workspace_commit_refused error))
  in
  List.iter
    (fun (label, cause) ->
       match CA.For_testing.retry_request_of_stop_cause cause with
       | CA.For_testing.Retry_requested -> ()
       | CA.For_testing.Observe_original_requested | CA.For_testing.No_retry_requested ->
         Alcotest.failf "%s must request a retry" label)
    [ "a reviewer that may serve again", retryable_stop
    ; "a preparation that passes with time", preparation_stop CA.For_testing.Passes_with_time
    ; ( "a verdict that met a held Task lock"
      , refused_by_task
          (Masc_domain.System
             (Masc_domain.System_error.LockContention
                { key = "tasks:.backlog"
                ; refusal = Masc_domain.System_error.Attempts_spent { attempts = 50 }
                })) )
    ; ( "a verdict whose Task could not be read"
      , refused_by_task (Masc_domain.System (Masc_domain.System_error.IoError "unreadable backlog")) )
    ; ( "a verdict whose record store did not answer"
      , CA.For_testing.commit_failed_of_load_error
          (Masc.Verifier_review_owner.Load_store_unavailable "store closed") )
    ; ( "a verdict whose Task nobody could look at"
      , CA.For_testing.commit_failed_of_waiting (Not_read "unreadable backlog") )
    ; "a verdict that its Task does not show", CA.For_testing.commit_failed_of_waiting Not_shown
    ];
  List.iter
    (fun (label, cause) ->
       match CA.For_testing.retry_request_of_stop_cause cause with
       | CA.For_testing.No_retry_requested -> ()
       | CA.For_testing.Observe_original_requested | CA.For_testing.Retry_requested ->
         Alcotest.failf "%s must not request a retry" label)
    (List.map (fun (cause, label) -> label, cause) stop_causes_with_labels
     @ [ ( "a verdict the Task's state refuses"
         , refused_by_task (Masc_domain.Task (Masc_domain.Task_error.InvalidState "already done")) )
       ; ( "a verdict on a replaced submission"
         , refused_by_task
             (Masc_domain.Task
                (Masc_domain.Task_error.VerificationSuperseded
                   { task_id = "task-1"; requested = "vrf-1"; current = "vrf-2" })) )
       ; ( "a verdict whose record is corrupt"
         , CA.For_testing.commit_failed_of_load_error
             (Masc.Verifier_review_owner.Corrupt_original "digest mismatch") )
       ])
;;

(* [since_seq] is exclusive and the ring's first entry carries seq 0, so an
   empty ring has to sit below it rather than at it. *)
let ring_cursor () =
  match Log.Ring.recent ~limit:1 () with
  | entry :: _ -> entry.Log.Ring.seq
  | [] -> -1
;;

(* The Misc entries one call appends, oldest first, with what it returned. *)
let misc_entries_of run =
  let cursor = ring_cursor () in
  let value = run () in
  value, Log.Ring.recent ~since_seq:cursor ~module_filter:"Misc" ~order:`Oldest_first ()
;;

let at_level expected (entry : Log.Ring.entry) =
  Alcotest.(check string) "severity"
    (Log.level_to_string expected) (Log.level_to_string entry.Log.Ring.level)
;;

(* Codex review of #35354: the production contract, not the formatter. Every
   stop cause reaches the ring as one WARN naming its constructor, and the
   retry case reaches it as one WARN saying so. *)
let test_announce_stall_logs_one_warn_per_stop_cause_and_for_the_retry () =
  let announce ~cause ~disposition =
    let (), entries =
      misc_entries_of (fun () ->
        CA.For_testing.announce_stall
          ~task_id:"task-1480" ~verification_id:"vrf-2" ~cause ~disposition)
    in
    entries
  in
  let one_warn ~needle entries =
    match entries with
    | [ entry ] ->
      at_level Log.Warn entry;
      check_names entry.Log.Ring.message [ needle; "task-1480"; "vrf-2" ]
    | other -> Alcotest.failf "expected one line, got %d" (List.length other)
  in
  List.iter
    (fun (cause, label) ->
       one_warn ~needle:("stopped: " ^ label)
         (announce ~cause ~disposition:VP.No_retry_armed))
    stop_causes_with_labels;
  List.iter
    (fun (disposition, needle) ->
       one_warn ~needle (announce ~cause:retryable_stop ~disposition))
    [ full_interval, "will retry"; shared_timer, "in=shared_timer" ]
;;

(* One submission must review that submission. The backlog read stays whole —
   the daemon still needs fresh task state — but the scope decides which awaiting
   entries it acts on, so an unrelated submit no longer re-reviews every other
   awaiting Task (task-443, 2026-08-23: 45 attempts in 5h on the same input). *)
let test_scan_scope_limits_a_submission_to_its_own_verification () =
  let module For_testing = Masc.Completion_authority_agent.For_testing in
  let key task_id verification_id : For_testing.review_key =
    { task_id; verification_id }
  in
  let stuck = key "task-443" "vrf-1" in
  let fresh = key "task-465" "vrf-9" in
  let entries = [ stuck, "producer-a"; fresh, "producer-b" ] in
  let names selected =
    List.map
      (fun ((k : For_testing.review_key), _) -> k.task_id ^ "/" ^ k.verification_id)
      selected
  in
  Alcotest.(check (list string))
    "a named target reviews only itself"
    [ "task-465/vrf-9" ]
    (names (For_testing.entries_in_scope ~scope:(For_testing.Targets [ fresh ]) entries));
  Alcotest.(check (list string))
    "boot recovery still reads everything"
    [ "task-443/vrf-1"; "task-465/vrf-9" ]
    (names (For_testing.entries_in_scope ~scope:For_testing.Whole_backlog entries));
  (* An awaited verification whose judgment has no confirmed commit is found
     twice, and is one review. *)
  let found_twice = entries @ [ stuck, "producer-a" ] in
  Alcotest.(check (list string))
    "a sweep reviews each verification once"
    [ "task-443/vrf-1"; "task-465/vrf-9" ]
    (names (For_testing.entries_in_scope ~scope:For_testing.Whole_backlog found_twice));
  Alcotest.(check (list string))
    "a named target is reviewed once"
    [ "task-443/vrf-1" ]
    (names (For_testing.entries_in_scope ~scope:(For_testing.Targets [ stuck; stuck ]) found_twice));
  (* A re-submission carries a new verification_id, so it is a different key and
     is admitted; the stale key matches nothing and drops out on its own. *)
  Alcotest.(check (list string))
    "a stale target admits nothing"
    []
    (names
       (For_testing.entries_in_scope
          ~scope:(For_testing.Targets [ key "task-443" "vrf-0" ])
          entries));
  Alcotest.(check (list string))
    "an empty target list reviews nothing"
    []
    (names (For_testing.entries_in_scope ~scope:(For_testing.Targets []) entries))

module Line = Masc.Completion_review_line

let line_key : Line.Key.t = { task_id = "task-443"; verification_id = "vrf-1" }

(* A verification waits in line once, and a wake that comes while it runs is
   handed back when the run ends. *)
let test_a_wake_during_a_review_is_kept () =
  let line = Line.create () in
  Alcotest.(check bool) "a wake stands in line" true (Line.enter line line_key);
  Alcotest.(check bool) "a second wake takes no second place" false (Line.enter line line_key);
  Alcotest.(check bool) "its turn comes" true (Line.begin_turn line line_key);
  Alcotest.(check bool) "a wake during the run takes no place" false (Line.enter line line_key);
  Alcotest.(check bool) "the run hands the wake back" true (Line.finish line line_key);
  Alcotest.(check bool) "the wake stands in line" true (Line.enter line line_key);
  Alcotest.(check bool) "its turn comes again" true (Line.begin_turn line line_key);
  Alcotest.(check bool) "a run nobody woke hands nothing back" false (Line.finish line line_key)

(* The operator settles a verification without standing in line. A place it had
   there is not lost: the claim hands it back as a wake. *)
let test_a_claim_keeps_the_place_it_takes () =
  let line = Line.create () in
  Alcotest.(check bool) "a wake stands in line" true (Line.enter line line_key);
  Alcotest.(check bool) "a claim takes it over" true (Line.claim line line_key);
  Alcotest.(check bool) "nobody else claims it meanwhile" false (Line.claim line line_key);
  Alcotest.(check bool) "the place in line is gone" false (Line.begin_turn line line_key);
  Alcotest.(check bool) "the claim hands the wake back" true (Line.finish line line_key);
  Alcotest.(check bool) "a claim on an idle verification is free" true (Line.claim line line_key);
  Alcotest.(check bool) "and hands nothing back" false (Line.finish line line_key)

(* Release each real retry fiber explicitly, so simultaneous deferrals and
   arrivals during dispatch are exercised without a wall-clock delay. *)
let with_retry_interval f =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5.0 (fun () ->
    Eio.Switch.run (fun sw ->
      let timers = Eio.Stream.create 4 in
      let waits = ref 0 in
      let wait () =
        incr waits;
        let released, release = Eio.Promise.create () in
        Eio.Stream.add timers release;
        Eio.Promise.await released
      in
      f ~sw ~wait ~waits ~timers))

let retry_key task_id verification_id : CA.For_testing.review_key =
  { task_id; verification_id }

(* The scheduler answers with a closed sum; these tests ask two yes/no
   questions of it: did new work enter the batch, and did this request arm
   the timer. *)
let admitted : CA.For_testing.retry_admission -> bool = function
  | CA.For_testing.Armed_timer | CA.For_testing.Joined_running_timer -> true
  | CA.For_testing.Already_pending -> false

let armed : CA.For_testing.retry_admission -> bool = function
  | CA.For_testing.Armed_timer -> true
  | CA.For_testing.Joined_running_timer | CA.For_testing.Already_pending -> false

let retry_scope_names scope entries =
  CA.For_testing.entries_in_scope ~scope entries
  |> List.map (fun ((key : CA.For_testing.review_key), _) ->
       key.task_id ^ "/" ^ key.verification_id)
  |> List.sort String.compare

(* Codex review of #35352: the projection is fed by the scheduler's own
   answers. The first deferral arms the timer and is told the full interval;
   a second verification joining the batch, and the first key arriving again
   while pending, are told the shared timer — 1 s after the post if they
   joined 59 s in, so no number. *)
let test_joining_a_running_retry_timer_posts_no_interval () =
  with_retry_interval (fun ~sw ~wait ~waits ~timers ->
    let delivered = Eio.Stream.create 1 in
    let admit =
      CA.For_testing.make_retry_scheduler ~sw ~wait
        ~dispatch:(Eio.Stream.add delivered)
    in
    let disposition admission =
      CA.For_testing.stall_disposition_of_scheduling ~retry_interval_sec:60.0
        (CA.For_testing.Retry_admitted admission)
    in
    let first = admit (CA.For_testing.Targets [ retry_key "task-a" "vrf-1" ]) in
    (match disposition first with
     | VP.Retry_scheduled { delay = VP.Full_interval { seconds } } ->
       Alcotest.(check (float 0.0)) "the first deferral armed the timer" 60.0 seconds
     | VP.Original_observation_scheduled _ | VP.Original_repair_required
   | VP.Retry_scheduled { delay = VP.Shared_timer } | VP.No_retry_armed ->
       Alcotest.fail "the first deferral must arm the full interval");
    let joined = admit (CA.For_testing.Targets [ retry_key "task-b" "vrf-2" ]) in
    let repeated = admit (CA.For_testing.Targets [ retry_key "task-a" "vrf-1" ]) in
    List.iter
      (fun admission ->
         match disposition admission with
         | VP.Retry_scheduled { delay = VP.Shared_timer } -> ()
         | VP.Retry_scheduled { delay = VP.Full_interval _ } ->
           Alcotest.fail "a later arrival must not be promised the full interval"
         | VP.Original_observation_scheduled _ | VP.Original_repair_required
         | VP.No_retry_armed -> Alcotest.fail "a later arrival is still retried")
      [ joined; repeated ];
    Alcotest.(check int) "one timer for the whole batch" 1 !waits;
    Eio.Promise.resolve (Eio.Stream.take timers) ();
    let (_ : CA.For_testing.scan_scope) = Eio.Stream.take delivered in
    ())

let test_retry_batch_keeps_concurrent_verifications () =
  let a = retry_key "task-a" "vrf-1" in
  let b = retry_key "task-b" "vrf-1" in
  let c = retry_key "task-a" "vrf-2" in
  List.iter
    (fun keys ->
      with_retry_interval (fun ~sw ~wait ~waits ~timers ->
        let delivered = Eio.Stream.create 1 in
        let admit =
          CA.For_testing.make_retry_scheduler ~sw ~wait
            ~dispatch:(Eio.Stream.add delivered)
        in
        let accepted =
          Eio.Fiber.List.map
            (fun key -> admit (CA.For_testing.Targets [ key ])) keys
        in
        Alcotest.(check (list bool)) "each concurrent deferral is retained"
          (List.map (fun _ -> true) keys) (List.map admitted accepted);
        Alcotest.(check int) "exactly one deferral armed the shared timer" 1
          (List.length (List.filter armed accepted));
        Alcotest.(check bool) "same verification shares its pending retry" false
          (admitted (admit (CA.For_testing.Targets [ a ])));
        let release = Eio.Stream.take timers in
        Alcotest.(check int) "all pending keys share one interval" 1 !waits;
        Eio.Promise.resolve release ();
        let scope = Eio.Stream.take delivered in
        let entries =
          List.map (fun key -> key, ())
            (retry_key "task-a" "vrf-older" :: keys)
        in
        Alcotest.(check (list string)) "only the exact deferred verifications retry"
          (retry_scope_names (CA.For_testing.Targets keys) entries)
          (retry_scope_names scope entries)))
    [ [ a; b ]; [ a; b; c ] ]

let test_retry_batch_keeps_backlog_read_recovery () =
  let a = retry_key "task-a" "vrf-1" in
  let b = retry_key "task-b" "vrf-2" in
  let open CA.For_testing in
  List.iter
    (fun scopes ->
      with_retry_interval (fun ~sw ~wait ~waits ~timers ->
        let delivered = Eio.Stream.create 1 in
        let admit = make_retry_scheduler ~sw ~wait ~dispatch:(Eio.Stream.add delivered) in
        let schedule scope = admitted (admit scope) in
        List.iter
          (fun scope ->
            Alcotest.(check bool) "new retry scope is admitted" true (schedule scope))
          scopes;
        Alcotest.(check bool) "repeated read failure shares the sweep" false
          (schedule Whole_backlog);
        let release = Eio.Stream.take timers in
        Alcotest.(check int) "read recovery and named retries share one timer" 1 !waits;
        Eio.Promise.resolve release ();
        Alcotest.(check bool) "a failed whole-backlog read is read whole again" true
          (Eio.Stream.take delivered = Whole_backlog)))
    [ [ Targets [ a ]; Whole_backlog; Targets [ b ] ]
    ; [ Whole_backlog; Targets [ a ]; Targets [ b ] ]
    ]

let test_retry_arrival_during_drain_keeps_its_next_batch () =
  let a = retry_key "task-a" "vrf-1" in
  let b = retry_key "task-b" "vrf-2" in
  let c = retry_key "task-c" "vrf-3" in
  with_retry_interval (fun ~sw ~wait ~waits ~timers ->
    let delivered = Eio.Stream.create 2 in
    let during_dispatch = ref None in
    let dispatch scope =
      Eio.Stream.add delivered scope;
      match !during_dispatch with
      | None -> ()
      | Some enqueue ->
        during_dispatch := None;
        Alcotest.(check bool) "an arrival during dispatch starts the next batch" true
          (enqueue (CA.For_testing.Targets [ b ]))
    in
    let admit = CA.For_testing.make_retry_scheduler ~sw ~wait ~dispatch in
    let schedule scope = admitted (admit scope) in
    during_dispatch := Some schedule;
    Alcotest.(check bool) "first retry is admitted" true
      (schedule (CA.For_testing.Targets [ a ]));
    Eio.Promise.resolve (Eio.Stream.take timers) ();
    let entries = [ a, (); b, (); c, () ] in
    Alcotest.(check (list string)) "first drain owns only its detached batch"
      [ "task-a/vrf-1" ] (retry_scope_names (Eio.Stream.take delivered) entries);
    let release_next = Eio.Stream.take timers in
    Alcotest.(check bool) "a third deferral joins the new batch" true
      (schedule (CA.For_testing.Targets [ c ]));
    Alcotest.(check bool) "new batch still owns its first arrival" false
      (schedule (CA.For_testing.Targets [ b ]));
    Eio.Promise.resolve release_next ();
    Alcotest.(check (list string)) "the next drain keeps both new arrivals"
      [ "task-b/vrf-2"; "task-c/vrf-3" ]
      (retry_scope_names (Eio.Stream.take delivered) entries);
    Alcotest.(check int) "one interval per drained batch" 2 !waits)

let test_cancelled_retry_does_not_publish_into_a_fresh_runtime () =
  let observed = ref [] in
  let dispatch scope = observed := scope :: !observed in
  (try
     with_retry_interval (fun ~sw ~wait ~waits:_ ~timers ->
       let admit = CA.For_testing.make_retry_scheduler ~sw ~wait ~dispatch in
       let schedule scope = admitted (admit scope) in
       Alcotest.(check bool) "retry is pending before cancellation" true
         (schedule
            (CA.For_testing.Targets [ retry_key "task-awaiting" "vrf-awaiting" ]));
       let (_ : unit Eio.Promise.u) = Eio.Stream.take timers in
       Eio.Switch.fail sw Exit)
   with
   | Exit -> ());
  Alcotest.(check int) "cancelled timer never dispatches" 0 (List.length !observed);
  with_retry_interval (fun ~sw ~wait ~waits:_ ~timers ->
    let delivered, resolve_delivered = Eio.Promise.create () in
    let admit =
      CA.For_testing.make_retry_scheduler ~sw ~wait
        ~dispatch:(fun scope -> dispatch scope; Eio.Promise.resolve resolve_delivered scope)
    in
    let schedule scope = admitted (admit scope) in
    Alcotest.(check bool) "fresh runtime admits recovery of awaiting tasks" true
      (schedule CA.For_testing.Whole_backlog);
    Eio.Promise.resolve (Eio.Stream.take timers) ();
    Alcotest.(check bool) "recovery is the fresh whole-backlog scope" true
      (Eio.Promise.await delivered = CA.For_testing.Whole_backlog))

(* The routing is pure and read off the status: a submission is reviewed, and
   a Task that is not awaiting anything is not an obligation. *)
let test_admission_reads_the_status () =
  let module For_testing = Masc.Completion_authority_agent.For_testing in
  Alcotest.(check bool)
    "a submission is reviewed by the system lane"
    true
    (For_testing.admission_of_status
       (Masc_domain.AwaitingVerification
          { assignee = "keeper-a"
          ; started_at = "2026-09-05T00:00:00Z"
          ; submitted_at = "2026-09-05T00:01:00Z"
          ; verification_id = "vrf-routing"
          })
     = For_testing.Review_completion);
  Alcotest.(check bool)
    "a Task that is not awaiting anything is not an obligation"
    true
    (For_testing.admission_of_status
       (Masc_domain.InProgress
          { assignee = "keeper-a"; started_at = "2026-09-05T00:00:00Z" })
     = For_testing.Not_awaiting)

(* The completion authority no longer mints a random actor
   per judgement. N judgements registered with the agent's authority identity
   must all record the same fixed [authority_actor] — the [verifier_exact]
   lane id — so verdicts aggregate by actor; run identity stays with
   [verification_id]. *)
let test_judgements_share_fixed_authority_actor () =
  let module R = Masc.Verification_run_registry in
  let registry = R.create () in
  let authority =
    Masc_domain.System_llm_agent
      { agent_run_id = CA.For_testing.authority_actor }
  in
  for i = 1 to 3 do
    let verification_id = Printf.sprintf "vrf-fixed-actor-%d" i in
    R.register_running
      registry
      ~verification_id
      ~task_id:(Printf.sprintf "task-fixed-actor-%d" i)
      ~producer:"keeper-producer-agent"
      ~authority_kind:(Masc.Verification_run_registry.authority_kind_of_completion_authority authority)
      ~authority_actor:(Masc_domain.completion_authority_actor authority)
      ~started_at:(100.0 +. Float.of_int i);
    R.mark_completed
      registry
      ~verification_id
      ~outcome:(R.Approved { reason = "" })
      ~tools:[]
      ~elapsed_s:1.0
      ()
  done;
  let actors =
    R.list_runs registry
    |> List.map (fun (run : R.run) -> run.authority_actor)
    |> List.sort_uniq String.compare
  in
  Alcotest.(check int)
    "all three judgements were recorded"
    3
    (List.length (R.list_runs registry));
  Alcotest.(check (list string))
    "every judgement records the same fixed authority actor"
    [ "verifier_exact" ]
    actors
;;

let suites =
  [ ( "retries and timers"
    , [ Alcotest.test_case "system LLM helpers keep typed facts" `Quick
        test_system_llm_authority_helpers_are_typed
      ; Alcotest.test_case "system LLM retry disposition is typed" `Quick
        test_system_llm_retry_disposition_is_typed
      ; Alcotest.test_case "a retry waits out a resting slot" `Quick
        test_retry_waits_out_a_resting_slot
      ; Alcotest.test_case "only a stop that time can clear requests a retry" `Quick
        test_only_a_stop_that_time_can_clear_requests_a_retry
      ; Alcotest.test_case "announce_stall logs one WARN per stop cause and for the retry" `Quick
        test_announce_stall_logs_one_warn_per_stop_cause_and_for_the_retry
      ; Alcotest.test_case "joining a running retry timer posts no interval" `Quick
        test_joining_a_running_retry_timer_posts_no_interval
      ; Alcotest.test_case "concurrent verification retries share one timer without losing keys" `Quick
        test_retry_batch_keeps_concurrent_verifications
      ; Alcotest.test_case "named retries retain a concurrent failed-backlog sweep" `Quick
        test_retry_batch_keeps_backlog_read_recovery
      ; Alcotest.test_case "arrivals during retry dispatch keep the next batch" `Quick
        test_retry_arrival_during_drain_keeps_its_next_batch
      ; Alcotest.test_case "cancelled retries do not publish into a fresh runtime" `Quick
        test_cancelled_retry_does_not_publish_into_a_fresh_runtime
      ; Alcotest.test_case "admission reads the status" `Quick
        test_admission_reads_the_status
      ; Alcotest.test_case "scan scope limits a submission to its own verification" `Quick
        test_scan_scope_limits_a_submission_to_its_own_verification
      ; Alcotest.test_case "a wake during a review is kept" `Quick
        test_a_wake_during_a_review_is_kept
      ; Alcotest.test_case "a claim keeps the place it takes" `Quick
        test_a_claim_keeps_the_place_it_takes
      ; Alcotest.test_case "judgements share the fixed authority actor" `Quick
        test_judgements_share_fixed_authority_actor
      ] )
  ]

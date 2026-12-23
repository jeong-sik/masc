open Alcotest

module Registry = Masc.Keeper_tool_approval_registry

(* Real clock with sub-second waits for the cases that need only "before"
   and "after"; the mock clock for the one case that needs two wake-ups in a
   fixed order inside one scheduler pass. *)

let outcome_to_string : Registry.outcome -> string = function
  | Registry.Answered Registry.Approve -> "approved"
  | Registry.Answered Registry.Deny -> "denied"
  | Registry.Timed_out -> "timed_out"
  | Registry.Invalidated -> "invalidated"
  | Registry.Displaced -> "displaced"

let outcome = testable (Fmt.of_to_string outcome_to_string) ( = )

let with_env f = Eio_main.run (fun env -> f ~clock:(Eio.Stdenv.clock env))

let keeper = "keeper.one"

(* Answer a wait once it has actually opened. Sleeping first would be a race:
   settle before await registers returns false and the waiter then blocks for
   the whole timeout. *)
let settle_when_pending registry ~clock ~tool_call_id decision =
  let rec wait_for_registration attempts =
    if Registry.pending registry = [] && attempts > 0 then begin
      Eio.Time.sleep clock 0.005;
      wait_for_registration (attempts - 1)
    end
  in
  wait_for_registration 100;
  let pending = Registry.pending registry |> List.find (fun (p : Registry.pending) ->
      p.keeper_name = keeper && p.tool_call_id = tool_call_id) in
  Registry.settle registry ~keeper_name:keeper ~tool_call_id
    ~approval_id:pending.approval_id decision

let test_an_answer_releases_the_wait () =
  with_env (fun ~clock ->
      let registry = Registry.create () in
      let settled = ref false in
      let result =
        Eio.Fiber.pair
          (fun () ->
            Registry.await registry ~clock ~on_registered:Fun.id ~approval_id:(Random_id.uuid_v7 ()) ~tool_name:"Execute" ~args:"{}"
                ~question:"run?" ~because:"policy: ask" ~keeper_name:keeper
              ~tool_call_id:"call-1" ~timeout_sec:5.0)
          (fun () ->
            settled :=
              settle_when_pending registry ~clock ~tool_call_id:"call-1"
                Registry.Approve)
        |> fst
      in
      check outcome "the waiter gets the operator's answer"
        (Registry.Answered Registry.Approve) result;
      check bool "and settle reports that someone was waiting" true !settled;
      check int "the wait is gone" 0 (List.length (Registry.pending registry)))

let test_only_the_accepted_person_settles () =
  with_env (fun ~clock ->
    let registry = Registry.create () in
    let owner = Outside_text_laws.Slack_account (Some "workspace", "owner") in
    let call = "a" and id = "q" in
    let settle ?reviewer () =
      Registry.settle ?reviewer registry ~keeper_name:keeper ~tool_call_id:call
        ~approval_id:id Registry.Approve
    in
    let check_owner reviewer =
      check int "authority reads are outside the lock" 1 (List.length (Registry.pending registry));
      if reviewer = owner then Registry.Authorized else Registry.Unauthorized
    in
    let result, reviewer =
      Registry.await_reviewed ~check_reviewer:check_owner registry ~clock ~timeout_sec:5.0
        ~keeper_name:keeper ~tool_call_id:call ~approval_id:id ~tool_name:"Execute"
        ~question:"run?" ~because:"review" ~args:"{}"
        ~on_registered:(fun () ->
          check bool "a service cannot settle" false (settle ());
          check bool "same id in another workspace" false
            (settle ~reviewer:(Slack_account (Some "other", "owner")) ());
          check bool "still open for the owner" true (settle ~reviewer:owner ()))
    in
    check outcome "accepted" (Registry.Answered Registry.Approve) result;
    check bool "actual answerer" true (reviewer = Some owner);
    check bool "exactly once" false (settle ~reviewer:owner ()))

let test_review_does_not_reserve_the_question () =
  with_env (fun ~clock ->
    let registry = Registry.create () in
    let owner = Outside_text_laws.Slack_account (Some "team", "owner") in
    let other = Outside_text_laws.Slack_account (Some "team", "other") in
    let settle reviewer claim decision =
      Registry.settle_reviewed ~reviewer ~claim registry ~keeper_name:keeper
        ~tool_call_id:"same-call" ~approval_id:"same-question" decision
    in
    let check_reviewer reviewer =
      if reviewer = owner then Registry.Authorized
      else (
        (* The owner answers while the other actor's check is in progress. *)
        check bool "the owner's denial wins" true
          (settle owner (fun () -> true) Registry.Deny = Registry.Settled);
        Registry.Unauthorized)
    in
    let result, reviewer =
      Registry.await_reviewed ~check_reviewer registry ~clock ~timeout_sec:5.0
        ~keeper_name:keeper ~tool_call_id:"same-call" ~approval_id:"same-question"
        ~tool_name:"Execute" ~question:"run?" ~because:"review" ~args:"{}"
        ~on_registered:(fun () ->
          check bool "losing the prompt claim leaves the wait open" true
            (settle owner (fun () -> false) Registry.Approve = Registry.Claim_lost);
          check bool "the other actor never claims or replaces the owner's decision" true
            (settle other (fun () -> fail "unauthorized claim") Registry.Approve
             = Registry.Reviewer_unauthorized))
    in
    check outcome "denied once" (Registry.Answered Registry.Deny) result;
    check bool "reviewer is the winner" true (reviewer = Some owner))

let test_a_denial_is_carried_as_itself () =
  with_env (fun ~clock ->
      let registry = Registry.create () in
      let result =
        Eio.Fiber.pair
          (fun () ->
            Registry.await registry ~clock ~on_registered:Fun.id ~approval_id:(Random_id.uuid_v7 ()) ~tool_name:"Execute" ~args:"{}"
                ~question:"run?" ~because:"policy: ask" ~keeper_name:keeper
              ~tool_call_id:"call-2" ~timeout_sec:5.0)
          (fun () ->
            ignore
              (settle_when_pending registry ~clock ~tool_call_id:"call-2"
                 Registry.Deny))
        |> fst
      in
      check outcome "denial is not an absence of approval, it is a decision"
        (Registry.Answered Registry.Deny) result)

let test_a_wait_nobody_answers_times_out () =
  with_env (fun ~clock ->
      let registry = Registry.create () in
      let result =
        Registry.await registry ~clock ~on_registered:Fun.id ~approval_id:(Random_id.uuid_v7 ()) ~tool_name:"Execute" ~args:"{}"
                ~question:"run?" ~because:"policy: ask" ~keeper_name:keeper
          ~tool_call_id:"call-3" ~timeout_sec:0.05
      in
      check outcome "the turn is released rather than parked forever"
        Registry.Timed_out result;
      (* The entry has to be gone on this path too, or a later answer would
         find a waiter that no longer exists. *)
      check int "and the wait is cleaned up" 0
        (List.length (Registry.pending registry)))

let test_answering_a_wait_that_already_timed_out_reports_it () =
  with_env (fun ~clock ->
      let registry = Registry.create () in
      let approval_id = Random_id.uuid_v7 () in
      let timed_out =
        Registry.await registry ~clock ~on_registered:Fun.id ~approval_id ~tool_name:"Execute" ~args:"{}"
                ~question:"run?" ~because:"policy: ask" ~keeper_name:keeper
          ~tool_call_id:"call-4" ~timeout_sec:0.02
      in
      check outcome "the wait ended on its own" Registry.Timed_out timed_out;
      check bool "a late answer says nothing was listening" false
        (Registry.settle registry ~keeper_name:keeper ~tool_call_id:"call-4" ~approval_id
           Registry.Approve))

let test_answering_an_unknown_call_reports_it () =
  with_env (fun ~clock:_ ->
      let registry = Registry.create () in
      check bool "no wait, no success" false
        (Registry.settle registry ~keeper_name:keeper
           ~tool_call_id:"never-asked" ~approval_id:(Random_id.uuid_v7 ()) Registry.Approve))

let test_a_second_wait_on_the_same_id_displaces_the_first () =
  with_env (fun ~clock ->
      let registry = Registry.create () in
      (* Both waits are on one id, so an answer cannot be meant for both. The
         first is told it was displaced instead of sharing the second's
         answer, which would approve a call its operator never saw. *)
      let first, second =
        Eio.Fiber.pair
          (fun () ->
            Registry.await registry ~clock ~on_registered:Fun.id ~approval_id:(Random_id.uuid_v7 ()) ~tool_name:"Execute" ~args:"{}"
                ~question:"run?" ~because:"policy: ask" ~keeper_name:keeper
              ~tool_call_id:"call-5" ~timeout_sec:5.0)
          (fun () ->
            let rec wait_for_first attempts =
              if Registry.pending registry = [] && attempts > 0 then begin
                Eio.Time.sleep clock 0.005;
                wait_for_first (attempts - 1)
              end
            in
            wait_for_first 100;
            Eio.Fiber.pair
              (fun () ->
                Registry.await registry ~clock ~on_registered:Fun.id ~approval_id:(Random_id.uuid_v7 ()) ~tool_name:"Execute" ~args:"{}"
                ~question:"run?" ~because:"policy: ask" ~keeper_name:keeper
                  ~tool_call_id:"call-5" ~timeout_sec:5.0)
              (fun () ->
                Eio.Time.sleep clock 0.02;
                ignore
                  (settle_when_pending registry ~clock
                     ~tool_call_id:"call-5" Registry.Approve))
            |> fst)
      in
      check outcome "the first wait is told it was displaced" Registry.Displaced
        first;
      check outcome "and only the second gets the answer"
        (Registry.Answered Registry.Approve) second)

let test_waits_are_scoped_to_their_keeper () =
  with_env (fun ~clock ->
      let registry = Registry.create () in
      let result =
        Eio.Fiber.pair
          (fun () ->
            Registry.await registry ~clock ~on_registered:Fun.id ~approval_id:(Random_id.uuid_v7 ()) ~tool_name:"Execute" ~args:"{}"
                ~question:"run?" ~because:"policy: ask" ~keeper_name:"keeper.one"
              ~tool_call_id:"shared-id" ~timeout_sec:0.15)
          (fun () ->
            let rec wait_for_registration attempts =
              if Registry.pending registry = [] && attempts > 0 then begin
                Eio.Time.sleep clock 0.005;
                wait_for_registration (attempts - 1)
              end
            in
            wait_for_registration 100;
            (* Same call id, different keeper. Tool call ids are unique per
               provider stream, not across keepers. *)
            Registry.settle registry ~keeper_name:"keeper.two"
              ~tool_call_id:"shared-id"
              ~approval_id:(List.hd (Registry.pending registry)).approval_id Registry.Approve)
      in
      check outcome "the other keeper's answer does not release this wait"
        Registry.Timed_out (fst result);
      check bool "and it reports that nothing was waiting" false (snd result))

let test_review_invalidated_during_replacement () =
  Eio_mock.Backend.run @@ fun () ->
  let clock = Eio_mock.Clock.make () and registry = Registry.create () in
  let checking, start = Eio.Promise.create () and resume, finish = Eio.Promise.create () in
  let check_reviewer _ =
    Eio.Promise.resolve start ();
    Eio.Promise.await resume;
    Registry.Obsolete
  in
  let old = Random_id.uuid_v7 () and fresh = Random_id.uuid_v7 () in
  Eio.Switch.run @@ fun sw ->
  let wait ?check_reviewer approval_id =
    Eio.Fiber.fork_promise ~sw (fun () ->
      Registry.await_reviewed ?check_reviewer registry ~clock ~timeout_sec:5.
        ~keeper_name:keeper ~tool_call_id:"reused" ~approval_id ~tool_name:"Execute"
        ~on_registered:Fun.id ~args:"{}" ~question:"run?" ~because:"review")
  in
  let answer approval_id =
    Registry.settle registry ~reviewer:Outside_text_laws.Operator_console
      ~keeper_name:keeper ~tool_call_id:"reused" ~approval_id Registry.Approve
  in
  let first = wait ~check_reviewer old in
  let stale = Eio.Fiber.fork_promise ~sw (fun () -> answer old) in
  Eio.Promise.await checking;
  let second = wait fresh in
  Eio.Promise.resolve finish ();
  check bool "invalidated answer cannot settle a replacement" false (Eio.Promise.await_exn stale);
  check outcome "first was already displaced" Registry.Displaced (fst (Eio.Promise.await_exn first));
  check int "not an answer" 0 (Registry.outcome_totals registry).answered_total;
  check bool "new request remains open" true (answer fresh);
  check outcome "only its own answer" (Registry.Answered Registry.Approve)
    (fst (Eio.Promise.await_exn second))
;;

let test_stale_approval_cannot_answer_a_replacement () =
  Eio_mock.Backend.run (fun () ->
    let clock = Eio_mock.Clock.make () in
    Eio_mock.Clock.set_time clock 0.0;
    let registry = Registry.create () in
    Eio.Switch.run (fun sw ->
      let wait () = Eio.Fiber.fork_promise ~sw (fun () ->
        Registry.await registry ~clock ~on_registered:Fun.id ~approval_id:(Random_id.uuid_v7 ())
          ~tool_name:"Edit" ~args:"{}" ~question:"edit?" ~because:"replacement fixture"
          ~keeper_name:keeper ~tool_call_id:"recycled" ~timeout_sec:5.0) in
      let first = wait () in
      let presented = List.hd (Registry.pending registry) in
      let second = wait () in
      let replacement = List.hd (Registry.pending registry) in
      check bool "each actual wait has its own identity" false
        (presented.approval_id = replacement.approval_id);
      List.iter (fun approval_id ->
        List.iter (fun decision ->
          check bool "an old or unknown identity cannot answer the replacement" false
            (Registry.settle registry ~keeper_name:keeper ~tool_call_id:"recycled"
               ~approval_id decision)) [Registry.Approve; Registry.Deny])
        [presented.approval_id; Random_id.uuid_v7 ()];
      check (list string) "rejected answers preserve the current wait"
        [replacement.approval_id]
        (Registry.pending registry |> List.map (fun (p : Registry.pending) -> p.approval_id));
      check int "rejected answers count no approval" 0
        (Registry.outcome_totals registry).answered_total;
      check bool "the current observed identity answers exactly its wait" true
        (Registry.settle registry ~keeper_name:keeper ~tool_call_id:"recycled"
           ~approval_id:replacement.approval_id Registry.Approve);
      check outcome "the old wait was displaced" Registry.Displaced (Eio.Promise.await_exn first);
      check outcome "the replacement receives only its own answer"
        (Registry.Answered Registry.Approve) (Eio.Promise.await_exn second);
      check bool "a consumed answer is not reused" false
        (Registry.settle registry ~keeper_name:keeper ~tool_call_id:"recycled"
           ~approval_id:replacement.approval_id Registry.Approve);
      check int "only the actual answer is counted" 1
        (Registry.outcome_totals registry).answered_total))

let test_pending_lists_open_waits_oldest_first () =
  with_env (fun ~clock ->
      let registry = Registry.create () in
      Eio.Fiber.all
        [ (fun () ->
            ignore
              (Registry.await registry ~clock ~on_registered:Fun.id ~approval_id:(Random_id.uuid_v7 ()) ~tool_name:"Execute" ~args:"{}"
                ~question:"run?" ~because:"policy: ask" ~keeper_name:keeper
                 ~tool_call_id:"call-a" ~timeout_sec:0.2))
        ; (fun () ->
            Eio.Time.sleep clock 0.01;
            ignore
              (Registry.await registry ~clock ~on_registered:Fun.id ~approval_id:(Random_id.uuid_v7 ()) ~tool_name:"Execute" ~args:"{}"
                ~question:"run?" ~because:"policy: ask" ~keeper_name:keeper
                 ~tool_call_id:"call-b" ~timeout_sec:0.2))
        ; (fun () ->
            Eio.Time.sleep clock 0.05;
            check (list string) "both waits are listed, in the order they opened"
              [ "call-a"; "call-b" ]
              (Registry.pending registry
               |> List.map (fun (p : Registry.pending) -> p.tool_call_id));
            (* The listing describes the ask, so an operator who is not the
               owning stream can still decide (masc#30034). *)
            match Registry.pending registry with
            | first :: _ ->
                check string "the listing carries the tool" "Execute"
                  first.tool_name;
                check bool "the listing carries the exact approval identity" true
                  (first.approval_id <> "");
                check string "the listing carries the question" "run?"
                  first.question;
                check bool "the listing carries when it was asked" true
                  (first.asked_at > 0.);
                check (option (float 0.0001)) "the listing carries the wait's budget"
                  (Some 0.2) first.timeout_sec
            | [] -> fail "expected a pending wait to describe")
        ])

let test_a_cancelled_wait_leaves_nothing_behind () =
  with_env (fun ~clock ->
      let registry = Registry.create () in
      (* Cancellation is the ordinary way a turn ends early -- an operator
         interrupts it. The waiter has to come off the list then too, or the
         next call with the same id is displaced by a ghost. *)
      Eio.Fiber.first
        (fun () ->
          ignore
            (Registry.await registry ~clock ~on_registered:Fun.id ~approval_id:(Random_id.uuid_v7 ()) ~tool_name:"Execute" ~args:"{}"
                ~question:"run?" ~because:"policy: ask" ~keeper_name:keeper
               ~tool_call_id:"call-cancel" ~timeout_sec:5.0))
        (fun () -> Eio.Time.sleep clock 0.02);
      check int "the cancelled wait is not still registered" 0
        (List.length (Registry.pending registry)))

(* The per-keeper stance the gate consults. Auto is the absent default, so
   setting it back removes the override rather than storing a synonym. *)
module Mode = Masc.Keeper_tool_approval_mode

let test_mode_defaults_to_auto_and_yolo_is_an_override () =
  (* [Mode.set] persists beside the other gate state before it moves the
     in-memory stance, so it needs a workspace and answers with a result. *)
  let base_path = Filename.temp_file "approval-mode-registry" "" in
  Sys.remove base_path;
  Sys.mkdir base_path 0o700;
  let set modes mode =
    match Mode.set modes ~base_path ~actor:"registry-test" ~keeper_name:"alpha" mode with
    | Ok (Mode.Applied | Mode.Applied_audit_failed _) -> ()
    | Error detail -> Alcotest.failf "setting the stance failed: %s" detail in
  let modes = Mode.create () in
  check bool "unspoken keeper is auto" true
    (Mode.resolve modes ~keeper_name:"alpha" = Mode.Auto);
  set modes Mode.Yolo;
  check bool "set stance resolves" true
    (Mode.resolve modes ~keeper_name:"alpha" = Mode.Yolo);
  check (list string) "only moved keepers are listed" [ "alpha" ]
    (List.map fst (Mode.overrides modes));
  set modes Mode.Auto;
  check bool "auto removes the override" true (Mode.overrides modes = []);
  check bool "and resolves as the default again" true
    (Mode.resolve modes ~keeper_name:"alpha" = Mode.Auto)

let test_mode_labels_round_trip () =
  List.iter
    (fun mode ->
      match Mode.mode_of_string (Mode.mode_to_string mode) with
      | Some decoded -> check bool "round trip" true (decoded = mode)
      | None -> fail "mode label failed to decode")
    [ Mode.Auto; Mode.Yolo ];
  check bool "unknown label is refused" true
    (Mode.mode_of_string "chaotic" = None)

let test_decision_labels_round_trip () =
  List.iter
    (fun decision ->
      check (option string) "a label decodes back to what it named"
        (Some (Registry.decision_to_string decision))
        (Registry.decision_of_string (Registry.decision_to_string decision)
         |> Option.map Registry.decision_to_string))
    [ Registry.Approve; Registry.Deny ];
  check bool "an unknown label is not guessed at" true
    (Option.is_none (Registry.decision_of_string "maybe"))

(* An answer settled as the timeout passed is the answer. The operator was
   told it applied ([settle] returned [true]); the wait raced the answer
   against the timer with [Fiber.first], which kept the timer's wake-up when
   it was queued first, and the call ran as timed out under an approval. The
   mock clock queues the timer's wake-up first on purpose. *)
let test_an_answer_settled_as_the_timeout_passed_is_the_answer () =
  Eio_mock.Backend.run (fun () ->
      let clock = Eio_mock.Clock.make () in
      Eio_mock.Clock.set_time clock 0.0;
      let registry = Registry.create () in
      Eio.Switch.run (fun sw ->
          let waited =
            Eio.Fiber.fork_promise ~sw (fun () ->
                Registry.await registry ~clock ~on_registered:Fun.id ~approval_id:(Random_id.uuid_v7 ()) ~tool_name:"Execute" ~args:"{}"
                  ~question:"run?" ~because:"policy: ask" ~keeper_name:keeper
                  ~tool_call_id:"call-late" ~timeout_sec:1.0)
          in
          check int "the wait is registered" 1 (List.length (Registry.pending registry));
          let approval_id = (List.hd (Registry.pending registry)).approval_id in
          Eio_mock.Clock.set_time clock 1.0;
          check bool "the operator is told the answer applied" true
            (Registry.settle registry ~keeper_name:keeper ~tool_call_id:"call-late" ~approval_id
               Registry.Approve);
          check outcome "the answer that arrived is the outcome"
            (Registry.Answered Registry.Approve)
            (Eio.Promise.await_exn waited)))

let test_on_registered_failure_cleans_up_the_wait () =
  with_env (fun ~clock ->
    let exception Publication_failed in
    let registry = Registry.create () in
    let approval_id = Random_id.uuid_v7 () in
    let seen = ref [] in
    let raised =
      try
        ignore (Registry.await registry ~clock ~approval_id
          ~on_registered:(fun () ->
            seen := Registry.pending registry;
            raise Publication_failed)
          ~keeper_name:keeper ~tool_call_id:"publication-failed" ~tool_name:"Edit"
          ~args:"{}" ~question:"edit?" ~because:"publication failure" ~timeout_sec:1.0);
        false
      with Publication_failed -> true in
    check bool "the publisher's failure propagates" true raised;
    check (list string) "the callback observes its registered identity" [approval_id]
      (List.map (fun (row : Registry.pending) -> row.approval_id) !seen);
    check int "publication failure leaves no orphaned wait" 0
      (List.length (Registry.pending registry));
    check int "publication failure is not a timeout" 0
      (Registry.outcome_totals registry).timed_out_total)

let test_cancellation_during_on_registered_cleans_up_the_wait () =
  with_env (fun ~clock ->
    let registry = Registry.create () in
    let approval_id = Random_id.uuid_v7 () in
    let entered, announce = Eio.Promise.create () in
    let blocked, _ = Eio.Promise.create () in
    let seen = ref [] in
    Eio.Fiber.first
      (fun () ->
        ignore (Registry.await registry ~clock ~approval_id
          ~on_registered:(fun () ->
            seen := Registry.pending registry;
            Eio.Promise.resolve announce ();
            Eio.Promise.await blocked)
          ~keeper_name:keeper ~tool_call_id:"publication-cancelled" ~tool_name:"Edit"
          ~args:"{}" ~question:"edit?" ~because:"publication cancellation" ~timeout_sec:1.0))
      (fun () -> Eio.Promise.await entered);
    check (list string) "cancellation reached an actual registered publication" [approval_id]
      (List.map (fun (row : Registry.pending) -> row.approval_id) !seen);
    check int "cancelling publication removes its own wait" 0
      (List.length (Registry.pending registry));
    check int "publication cancellation is not a timeout" 0
      (Registry.outcome_totals registry).timed_out_total)

let test_an_answer_during_delayed_publication_stays_answered () =
  Eio_mock.Backend.run (fun () ->
    let clock = Eio_mock.Clock.make () in
    Eio_mock.Clock.set_time clock 0.0;
    let registry = Registry.create () in
    let approval_id = Random_id.uuid_v7 () in
    let entered, announce = Eio.Promise.create () in
    let release, finish_publication = Eio.Promise.create () in
    let callbacks = ref 0 in
    let settled = ref false in
    Eio.Switch.run (fun sw ->
      let waited = Eio.Fiber.fork_promise ~sw (fun () ->
        Registry.await registry ~clock ~approval_id
          ~on_registered:(fun () ->
            incr callbacks;
            settled := Registry.settle registry ~keeper_name:keeper
              ~tool_call_id:"publication-delayed" ~approval_id Registry.Approve;
            Eio.Promise.resolve announce ();
            Eio.Promise.await release)
          ~keeper_name:keeper ~tool_call_id:"publication-delayed" ~tool_name:"Edit"
          ~args:"{}" ~question:"edit?" ~because:"delayed publication" ~timeout_sec:1.0) in
      Eio.Promise.await entered;
      Eio_mock.Clock.set_time clock 1.0;
      Eio.Promise.resolve finish_publication ();
      check outcome "a successful answer survives publication crossing the old deadline"
        (Registry.Answered Registry.Approve) (Eio.Promise.await_exn waited);
      check bool "the immediate answer actually settled" true !settled;
      check int "the publication callback runs once" 1 !callbacks;
      let totals = Registry.outcome_totals registry in
      check int "the answer is counted once" 1 totals.answered_total;
      check int "publication time never turns the answer into a timeout" 0 totals.timed_out_total))

let test_waits_are_scoped_to_their_workspace () =
  Eio_mock.Backend.run (fun () ->
    let clock = Eio_mock.Clock.make () in
    Eio_mock.Clock.set_time clock 0.0;
    let registry = Registry.create () in
    let approval_a = Random_id.uuid_v7 () in
    let approval_b = Random_id.uuid_v7 () in
    Eio.Switch.run (fun sw ->
      let wait_a = Eio.Fiber.fork_promise ~sw (fun () ->
        Registry.await ~base_path:"/ws/a" registry ~clock ~on_registered:Fun.id
          ~approval_id:approval_a ~tool_name:"Execute" ~args:"{}"
          ~question:"run a?" ~because:"policy: ask" ~keeper_name:keeper
          ~tool_call_id:"shared-call" ~timeout_sec:5.0) in
      let wait_b = Eio.Fiber.fork_promise ~sw (fun () ->
        Registry.await ~base_path:"/ws/b" registry ~clock ~on_registered:Fun.id
          ~approval_id:approval_b ~tool_name:"Execute" ~args:"{}"
          ~question:"run b?" ~because:"policy: ask" ~keeper_name:keeper
          ~tool_call_id:"shared-call" ~timeout_sec:5.0) in
      check (list string) "workspace a lists only its own wait" [ approval_a ]
        (Registry.pending ~base_path:"/ws/a" registry
         |> List.map (fun (p : Registry.pending) -> p.approval_id));
      check (list string) "workspace b lists only its own wait" [ approval_b ]
        (Registry.pending ~base_path:"/ws/b" registry
         |> List.map (fun (p : Registry.pending) -> p.approval_id));
      check bool "workspace b cannot settle workspace a's wait" false
        (Registry.settle ~base_path:"/ws/b" registry ~keeper_name:keeper
           ~tool_call_id:"shared-call" ~approval_id:approval_a Registry.Approve);
      check bool "workspace a settles its own wait" true
        (Registry.settle ~base_path:"/ws/a" registry ~keeper_name:keeper
           ~tool_call_id:"shared-call" ~approval_id:approval_a Registry.Approve);
      check bool "workspace b settles its own wait" true
        (Registry.settle ~base_path:"/ws/b" registry ~keeper_name:keeper
           ~tool_call_id:"shared-call" ~approval_id:approval_b Registry.Deny);
      check outcome "workspace a receives approve without displacement"
        (Registry.Answered Registry.Approve) (Eio.Promise.await_exn wait_a);
      check outcome "workspace b receives deny without displacement"
        (Registry.Answered Registry.Deny) (Eio.Promise.await_exn wait_b)))

let test_wait_ends_during_review () =
  Eio_mock.Backend.run (fun () ->
    let clock = Eio_mock.Clock.make () in
    Eio_mock.Clock.set_time clock 0.;
    Eio.Switch.run @@ fun sw ->
    let registry = Registry.create () in
    let approval_id = Random_id.uuid_v7 () and tool_call_id = "review-overtaken" in
    let reviewer = Outside_text_laws.Slack_account (Some "team", "owner") in
    let started, start = Eio.Promise.create () in
    let ready, release = Eio.Promise.create () in
    let waited = Eio.Fiber.fork_promise ~sw (fun () ->
      Registry.await_reviewed ~check_reviewer:(fun _ ->
        Eio.Promise.resolve start ();
        Eio.Promise.await ready;
        Registry.Authorized)
        registry ~clock ~on_registered:Fun.id ~approval_id ~tool_name:"Execute"
        ~args:"{}" ~question:"run?" ~because:"review" ~keeper_name:keeper
        ~tool_call_id ~timeout_sec:1.) in
    let claims = ref 0 in
    let answer = Eio.Fiber.fork_promise ~sw (fun () ->
      Registry.settle_reviewed ~reviewer ~claim:(fun () -> incr claims; true)
        registry ~keeper_name:keeper ~tool_call_id ~approval_id Registry.Approve) in
    Eio.Promise.await started;
    Eio_mock.Clock.set_time clock 1.;
    check outcome "the timer got the waiter" Registry.Timed_out
      (fst (Eio.Promise.await_exn waited));
    Eio.Promise.resolve release ();
    check bool "the answer needs a late review" true
      (Eio.Promise.await_exn answer = Registry.No_waiter);
    check int "the stale review cannot close the card" 0 !claims)

let test_on_timed_out_orders_racing_settle () =
  Eio_mock.Backend.run (fun () ->
    let clock = Eio_mock.Clock.make () in
    Eio_mock.Clock.set_time clock 0.0;
    let registry = Registry.create () in
    let approval_id = Random_id.uuid_v7 () in
    let started_p, started_r = Eio.Promise.create () in
    let finish_p, finish_r = Eio.Promise.create () in
    let noted = ref false in
    Eio.Switch.run (fun sw ->
      let waited = Eio.Fiber.fork_promise ~sw (fun () ->
        Registry.await ~base_path:"/ws/a"
          ~on_timed_out:(fun () ->
            Eio.Promise.resolve started_r ();
            Eio.Promise.await finish_p;
            noted := true)
          registry ~clock ~on_registered:Fun.id ~approval_id
          ~tool_name:"Execute" ~args:"{}" ~question:"run?" ~because:"policy: ask"
          ~keeper_name:keeper ~tool_call_id:"call-timeout-order" ~timeout_sec:1.0) in
      Eio_mock.Clock.set_time clock 1.0;
      Eio.Promise.await started_p;
      let saw_noted_after_settle = ref false in
      let claims = ref 0 in
      let claim () = incr claims; true in
      let settle () =
        Registry.settle_reviewed ~base_path:"/ws/a" ~claim registry ~keeper_name:keeper
          ~tool_call_id:"call-timeout-order" ~approval_id Registry.Approve
      in
      let settler = Eio.Fiber.fork_promise ~sw (fun () ->
        let res = settle () in
        saw_noted_after_settle := !noted;
        res) in
      Eio.Promise.resolve finish_r ();
      check bool "only the journal may handle the racing answer" true
        (Eio.Promise.await_exn settler = Registry.No_waiter);
      check bool "a retry still requires the journal's reviewer check" true
        (settle () = Registry.No_waiter);
      check int "neither answer claimed the live card before journal review" 0 !claims;
      check bool "racing settle observes on_timed_out completion before returning" true
        !saw_noted_after_settle;
      check outcome "waiter resolves to Timed_out" Registry.Timed_out
        (Eio.Promise.await_exn waited)))

let () =
  run "keeper_tool_approval_registry"
    [ ( "answering"
      , [ test_case "an answer releases the wait" `Quick
            test_an_answer_releases_the_wait
        ; test_case "an answer settled as the timeout passed is the answer" `Quick
            test_an_answer_settled_as_the_timeout_passed_is_the_answer
        ; test_case "only the authorized human settles" `Quick test_only_the_accepted_person_settles
        ; test_case "review does not reserve the question" `Quick test_review_does_not_reserve_the_question
        ; test_case "a denial is carried as itself" `Quick
            test_a_denial_is_carried_as_itself
        ; test_case "decision labels round-trip" `Quick
            test_decision_labels_round_trip
        ] )
    ; ( "gate stance"
      , [ test_case "auto is the absent default; yolo is an override" `Quick
            test_mode_defaults_to_auto_and_yolo_is_an_override
        ; test_case "mode labels round-trip" `Quick
            test_mode_labels_round_trip
        ] )
    ; ( "nobody answers"
      , [ test_case "a wait nobody answers times out" `Quick
            test_a_wait_nobody_answers_times_out
        ; test_case "a late answer reports that nothing was listening" `Quick
            test_answering_a_wait_that_already_timed_out_reports_it
        ; test_case "answering an unknown call reports it" `Quick
            test_answering_an_unknown_call_reports_it
        ; test_case "the wait ends during a reviewer check" `Quick
            test_wait_ends_during_review
        ; test_case "on_timed_out orders racing settle" `Quick
            test_on_timed_out_orders_racing_settle
        ] )
    ; ( "identity and cleanup"
      , [ test_case "a second wait on the same id displaces the first" `Quick
            test_a_second_wait_on_the_same_id_displaces_the_first
        ; test_case "a stale review cannot close a replacement while checking" `Quick
            test_review_invalidated_during_replacement
        ; test_case "a stale approval cannot answer a replacement wait" `Quick
            test_stale_approval_cannot_answer_a_replacement
        ; test_case "waits are scoped to their keeper" `Quick
            test_waits_are_scoped_to_their_keeper
        ; test_case "waits are scoped to their workspace" `Quick
            test_waits_are_scoped_to_their_workspace
        ; test_case "pending lists open waits oldest first" `Quick
            test_pending_lists_open_waits_oldest_first
        ; test_case "a cancelled wait leaves nothing behind" `Quick
            test_a_cancelled_wait_leaves_nothing_behind
        ; test_case "a failed registered publisher leaves no wait" `Quick
            test_on_registered_failure_cleans_up_the_wait
        ; test_case "cancelling a registered publisher leaves no wait" `Quick
            test_cancellation_during_on_registered_cleans_up_the_wait
        ; test_case "an answer during delayed publication stays answered" `Quick
            test_an_answer_during_delayed_publication_stays_answered
        ] )
    ]

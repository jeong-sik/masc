(* What a restart does with each stored receipt, and how a rerun is taken. *)

open Walk_store_support

let test_restart_decisions () =
  with_masc_dir (fun masc_dir ->
      let stored = key ~event:"stored" () in
      ignore (claim ~masc_dir stored);
      let written = write_answer ~masc_dir stored in
      make_foreign ~masc_dir stored;
      (match restart ~masc_dir stored with
       | Rs.Restart_recover { result = R.Answered answer as result; _ } ->
         Alcotest.(check bool) "recovers the stored answer" true (A.equal_answer_ref answer written);
         ignore (ok "settle with it" (settle ~masc_dir stored result []))
       | Rs.Restart_recover { result = R.Answered_reviewed _ | R.Blocked _ | R.Failed _; _ } ->
         Alcotest.fail "an answer no review passed was recovered as another result"
       | ( Rs.Restart_none _ | Rs.Restart_already_taken _ | Rs.Restart_rerun _
         | Rs.Restart_resend _ ) as other ->
         Alcotest.failf "stored answer: got %s" (restart_name other));
      let stale = key ~event:"stale" () in
      ignore (claim ~masc_dir stale);
      ignore (write_answer ~input_rev:"in-0" ~masc_dir stale);
      make_foreign ~masc_dir stale;
      Alcotest.(check string) "answer for another input" "rerun"
        (restart_name (restart ~masc_dir stale));
      let other_policy = key ~event:"other-policy" () in
      ignore (claim ~masc_dir other_policy);
      ignore (write_answer ~policy:(policy_with "decl-2") ~masc_dir other_policy);
      make_foreign ~masc_dir other_policy;
      Alcotest.(check string) "answer for another policy" "rerun"
        (restart_name (restart ~masc_dir other_policy));
      let settled = key ~event:"settled" () in
      ignore (answered ~masc_dir settled [ "a" ]);
      let resend_id () =
        match restart ~masc_dir settled with
        | Rs.Restart_resend { output_event_id; _ } -> output_event_id
        | ( Rs.Restart_none _ | Rs.Restart_already_taken _ | Rs.Restart_recover _
          | Rs.Restart_rerun _ ) as other ->
          Alcotest.failf "settled: got %s" (restart_name other)
      in
      let first = resend_id () in
      Alcotest.(check string) "output id from the key" (K.output_event_id settled) first;
      Alcotest.(check string) "same id again" first (resend_id ());
      let emitted = key ~event:"emitted" () in
      ignore (answered ~masc_dir emitted []);
      ignore (ok "emit" (Rc.mark_emitted ~masc_dir ~key:emitted ~now));
      Alcotest.(check string) "emitted" "none" (restart_name (restart ~masc_dir emitted));
      let scan = ok "scan" (Rs.scan ~masc_dir) in
      Alcotest.(check int) "scan reads all" 5 (List.length scan.receipts);
      Alcotest.(check int) "scan unread" 0 (List.length scan.unread))

(* A walk runs again only when a restart finds no result, and only once:
   the take writes this process's incarnation, and a claim of this process
   is never a rerun. *)
let test_take_rerun () =
  with_masc_dir (fun masc_dir ->
      let own = key ~event:"own" () in
      ignore (claim ~masc_dir own);
      Alcotest.(check string) "own claim is not a rerun" "already_taken"
        (restart_name (restart ~masc_dir own));
      let own_answered = key ~event:"own-answered" () in
      ignore (claim ~masc_dir own_answered);
      ignore (write_answer ~masc_dir own_answered);
      Alcotest.(check string) "own claim with its answer is left to its walk" "already_taken"
        (restart_name (restart ~masc_dir own_answered));
      let left = key ~event:"left" () in
      ignore (claim ~masc_dir left);
      make_foreign ~masc_dir left;
      let before = read_receipt ~masc_dir left in
      (match restart ~masc_dir left with
       | Rs.Restart_rerun taken ->
         Alcotest.(check (option string)) "taken by this process"
           (Some (I.to_string (I.this_process ()))) (incarnation taken);
         Alcotest.(check bool) "the rerun reads the claimed input" true
           (before.claim.input = input && taken.claim.input = input);
         Alcotest.(check (float 0.)) "claim time kept" before.claim.claimed_at
           taken.claim.claimed_at;
         Alcotest.(check (option string)) "written" (incarnation taken)
           (incarnation (read_receipt ~masc_dir left))
       | ( Rs.Restart_none _ | Rs.Restart_already_taken _ | Rs.Restart_recover _
         | Rs.Restart_resend _ ) as other ->
         Alcotest.failf "foreign claim: got %s" (restart_name other));
      Alcotest.(check string) "second take refused" "already_taken"
        (restart_name (restart ~masc_dir left));
      expect_error "no receipt" "receipt_missing"
        (Rs.on_restart ~masc_dir (key ~event:"none" ())))

let test_tampered_answer () =
  with_masc_dir (fun masc_dir ->
      let k = key () in
      ignore (claim ~masc_dir k);
      let r = write_answer ~masc_dir k in
      Alcotest.(check sha256) "idempotent rewrite" r.digest (write_answer ~masc_dir k).digest;
      write_raw (answer_path ~masc_dir r) (String.concat "" [ read_raw (answer_path ~masc_dir r); " " ]);
      expect_error "read" "digest_mismatch" (A.read ~masc_dir r);
      make_foreign ~masc_dir k;
      expect_error "restart" "digest_mismatch" (Rs.on_restart ~masc_dir k);
      expect_error "settle" "digest_mismatch" (settle ~masc_dir k (R.Answered r) []);
      expect_error "rewrite over other bytes" "answer_conflict"
        (A.write ~masc_dir ~key:k ~input_rev ~policy ~body:"hello" ~review:A.Unreviewed))

(* A walk that names a reviewer has an answer stored only with its pass, and
   a walk that names none never has one stored as passed. The receipt says
   which it settled with, and a restart recovers the same. *)
let test_a_reviewed_answer_is_stored_with_its_pass () =
  with_masc_dir (fun masc_dir ->
      let reviewed = policy_with ~review:(reviewer_policy "checker-1") "decl-1" in
      Alcotest.(check bool) "a reviewer is part of the policy" false (K.equal_policy reviewed policy);
      Alcotest.(check bool) "so is what the reviewer declares" false
        (K.equal_policy reviewed (policy_with ~review:(reviewer_policy "checker-2") "decl-1"));
      Alcotest.(check bool) "and the memory the reviewer was given" false
        (K.equal_policy reviewed
           (policy_with ~review:(reviewer_policy ~memory_rev:"mem-1" "checker-1") "decl-1"));
      (match K.policy_of_yojson (K.policy_to_yojson reviewed) with
       | Ok back -> Alcotest.(check bool) "the policy reads back" true (K.equal_policy back reviewed)
       | Error detail -> Alcotest.fail detail);
      Alcotest.(check bool) "a policy without a reviewer is written without the member" true
        (match K.policy_to_yojson policy with
         | `Assoc fields -> not (List.mem_assoc "review" fields)
         | _ -> false);
      Alcotest.(check bool) "a reviewer has no reviewer" true
        (Result.is_error
           (K.make_policy ~decl_hash:"decl-1" ~tools:[] ~memory_rev:None ~review:(Some reviewed)));
      let k = key () in
      ignore (ok "claim" (Rc.claim ~masc_dir ~key:k ~policy:reviewed ~input ~now));
      expect_error "a draft is not stored" "bad_input"
        (A.write ~masc_dir ~key:k ~input_rev ~policy:reviewed ~body:"hello" ~review:A.Unreviewed);
      expect_error "a pass needs a reviewer" "bad_input"
        (A.write ~masc_dir ~key:k ~input_rev ~policy ~body:"hello" ~review:A.Passed);
      Alcotest.(check bool) "nothing is stored yet" true
        (Option.is_none (ok "find" (A.find_complete ~masc_dir ~key:k ~input_rev ~policy:reviewed)));
      let passed = write_answer ~policy:reviewed ~review:A.Passed ~masc_dir k in
      (match (ok "read" (A.read ~masc_dir passed)).review with
       | A.Passed -> ()
       | A.Unreviewed -> Alcotest.fail "the pass was not stored");
      expect_error "a plain result over a passed answer" "answer_off_claim"
        (settle ~masc_dir k (R.Answered passed) []);
      make_foreign ~masc_dir k;
      (match restart ~masc_dir k with
       | Rs.Restart_recover { result = R.Answered_reviewed answer as result; _ } ->
         Alcotest.(check bool) "recovers the passed answer" true (A.equal_answer_ref answer passed);
         let settled = ok "settle with it" (settle ~masc_dir k result []) in
         (match (read_receipt ~masc_dir settled.key).stage with
          | R.Settled { settlement = { result = R.Answered_reviewed stored; _ }; _ } ->
            Alcotest.(check bool) "the receipt reads back as reviewed" true
              (A.equal_answer_ref stored passed)
          | R.Settled { settlement = { result = R.Answered _ | R.Blocked _ | R.Failed _; _ }; _ }
          | R.Claimed _ | R.Emitted _ -> Alcotest.fail "the receipt did not settle as reviewed")
       | Rs.Restart_recover { result = R.Answered _ | R.Blocked _ | R.Failed _; _ } ->
         Alcotest.fail "a passed answer was recovered as another result"
       | ( Rs.Restart_none _ | Rs.Restart_already_taken _ | Rs.Restart_rerun _
         | Rs.Restart_resend _ ) as other ->
         Alcotest.failf "passed answer: got %s" (restart_name other));
      let plain = key ~event:"plain" () in
      ignore (claim ~masc_dir plain);
      let unreviewed = write_answer ~masc_dir plain in
      expect_error "a reviewed result over a plain answer" "answer_off_claim"
        (settle ~masc_dir plain (R.Answered_reviewed unreviewed) []))

let test_resend_checks_the_settled_answer () =
  with_masc_dir (fun masc_dir ->
      let k = key () in
      let answer = answered ~masc_dir k [ "a"; "b" ] in
      let path = answer_path ~masc_dir answer in
      let original = read_raw path in
      let refused reason =
        expect_error "restart" reason (Rs.on_restart ~masc_dir k);
        expect_error "send" reason (Rc.plan_sends ~masc_dir ~key:k ~allowed_now:[ "a" ])
      in
      let other = write_answer ~input_rev:"older" ~masc_dir k in
      let point_to (stored : A.answer_ref) =
        edit_receipt ~masc_dir k [ "stage"; "result"; "digest" ]
          (`String (Agent_core_sha256.to_hex stored.digest))
      in
      point_to other;
      refused "answer_off_claim";
      point_to answer;
      let plan = ok "restore" (Rc.plan_sends ~masc_dir ~key:k ~allowed_now:[ "a"; "b" ]) in
      Alcotest.(check (list string)) "a revoked route stays closed" [ "a" ] plan.send_now;
      write_raw path (original ^ " ");
      refused "digest_mismatch";
      Unix.unlink path;
      refused "answer_missing";
      let plan = ok "revoke" (Rc.plan_sends ~masc_dir ~key:k ~allowed_now:[]) in
      Alcotest.(check (list string)) "no delivery owed" [] plan.send_now;
      ignore (ok "emit" (Rc.mark_emitted ~masc_dir ~key:k ~now));
      Alcotest.(check string) "closed" "none" (restart_name (restart ~masc_dir k)))

let cases =
  [ Alcotest.test_case "decisions per stage" `Quick test_restart_decisions
  ; Alcotest.test_case "a rerun is taken once" `Quick test_take_rerun
  ; Alcotest.test_case "resend checks the settled answer" `Quick test_resend_checks_the_settled_answer
  ; Alcotest.test_case "tampered answer is an error" `Quick test_tampered_answer
  ; Alcotest.test_case "a reviewed answer is stored with its pass" `Quick
      test_a_reviewed_answer_is_stored_with_its_pass
  ]

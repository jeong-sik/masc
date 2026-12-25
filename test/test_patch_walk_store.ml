(* Walk receipt and answer store (RFC-a-patch-cable-runs-a-named-keeper-walk
   §3.5, §3.11). Links only masc.patch_walk_store and its deps. *)

open Walk_store_support
module P = Patch_walk_answer_prune

let test_key_ids () =
  let k1 = key () and k2 = key ~event:"evt-2" () in
  Alcotest.(check string) "same key, same output id" (K.output_event_id k1)
    (K.output_event_id (key ()));
  Alcotest.(check bool) "keys differ" false
    (Agent_core_sha256.equal (K.digest k1) (K.digest k2));
  Alcotest.(check bool) "output id is not the input event" false
    (String.equal (K.output_event_id k1) k1.event_id);
  Alcotest.(check bool) "output id is not the receipt id" false
    (String.equal (K.output_event_id k1) (K.receipt_id k1));
  ignore (Result.get_error (K.of_strings ~patch_id:"guests" ~walk_id:"imp" ~event_id:"  "));
  ignore (Result.get_error (K.of_strings ~patch_id:"Guests" ~walk_id:"imp" ~event_id:"e"));
  let twice =
    ok_s "policy" (K.make_policy ~decl_hash:"d" ~tools:[ L.Web_search; L.Web_search ] ~memory_rev:None
         ~review:None)
  in
  Alcotest.(check int) "tools stored once" 1 (List.length twice.tools)

let test_duplicate_claims () =
  with_masc_dir (fun masc_dir ->
      let k = key () in
      (match claim ~masc_dir k with
       | Rc.Admitted r ->
         Alcotest.(check (option string)) "claimed by this process"
           (Some (I.to_string (I.this_process ()))) (incarnation r)
       | (Rc.Already_claimed _ | Rc.Settled_awaiting_emit _ | Rc.Already_emitted _) as other ->
         Alcotest.failf "first: %s" (admission_name other));
      let second =
        ok "second"
          (Rc.claim ~masc_dir ~key:k ~policy:(policy_with "decl-2") ~input:{ input with text = "Another question." }
             ~now:(now +. 5.))
      in
      Alcotest.(check string) "second" "already_claimed" (admission_name second);
      (match second with
       | Rc.Already_claimed r ->
         Alcotest.(check bool) "first claim kept" true (r.claim.input = input);
         Alcotest.(check string) "first policy kept" "decl-1" r.claim.policy.decl_hash
       | Rc.Admitted _ | Rc.Settled_awaiting_emit _ | Rc.Already_emitted _ -> ());
      Alcotest.(check int) "one receipt" 1 (List.length (receipt_files masc_dir));
      ignore (answered ~masc_dir (key ~event:"evt-9" ()) []);
      Alcotest.(check string) "claim after settle" "settled_awaiting_emit"
        (admission_name (claim ~masc_dir (key ~event:"evt-9" ()))))

(* Processes that claim one key at once: the rename-noreplace publish lets
   exactly one of them write Claimed. Each child waits for a start file so
   the claims overlap, and exits 0 when admitted, 1 when it found the
   receipt, 2 on an error. *)
let test_concurrent_claims () =
  with_masc_dir (fun masc_dir ->
      let k = key () in
      let start = Filename.concat masc_dir "start" in
      let children = 8 in
      let child () =
        while not (Sys.file_exists start) do
          Unix.sleepf 0.001
        done;
        match Rc.claim ~masc_dir ~key:k ~policy ~input ~now with
        | Ok (Rc.Admitted _) -> 0
        | Ok (Rc.Already_claimed _ | Rc.Settled_awaiting_emit _ | Rc.Already_emitted _) -> 1
        | Error _ -> 2
      in
      let pids =
        List.init children (fun _ ->
            match Unix.fork () with
            | 0 -> Unix._exit (child ())
            | pid -> pid)
      in
      write_raw start "";
      let codes =
        List.map
          (fun pid ->
            match Unix.waitpid [] pid with
            | _, Unix.WEXITED code -> code
            | _, (Unix.WSIGNALED _ | Unix.WSTOPPED _) -> 3)
          pids
      in
      let count c = List.length (List.filter (Int.equal c) codes) in
      Alcotest.(check int) "one admitted" 1 (count 0);
      Alcotest.(check int) "the rest found it" (children - 1) (count 1);
      Alcotest.(check int) "one receipt" 1 (List.length (receipt_files masc_dir)))

let test_settle_needs_claim_and_answer () =
  with_masc_dir (fun masc_dir ->
      let k = key () in
      let unwritten =
        { A.key = k; digest = Agent_core_sha256.digest_string "never written" }
      in
      expect_error "no claim" "receipt_missing"
        (settle ~masc_dir k (R.Failed L.Walk_error) []);
      ignore (claim ~masc_dir k);
      expect_error "answer not written" "answer_missing"
        (settle ~masc_dir k (R.Answered unwritten) []);
      Alcotest.(check string) "still claimed" "claimed"
        (stage_name (Option.get (ok "read" (Rc.read ~masc_dir k))));
      let stale = write_answer ~input_rev:"in-0" ~masc_dir k in
      expect_error "answer for another input" "answer_off_claim"
        (settle ~masc_dir k (R.Answered stale) []);
      let other_policy = write_answer ~policy:(policy_with "decl-2") ~masc_dir k in
      expect_error "answer for another policy" "answer_off_claim"
        (settle ~masc_dir k (R.Answered other_policy) []);
      expect_error "duplicate recipient" "bad_input"
        (settle ~masc_dir k (R.Failed L.Walk_error) [ "a"; "a" ]);
      let r = write_answer ~masc_dir k in
      let settled = ok "settle" (settle ~masc_dir k (R.Answered r) [ "a"; "b" ]) in
      Alcotest.(check (list string)) "pending" [ "a=pending"; "b=pending" ] (statuses settled);
      expect_error "settle twice" "step_refused" (settle ~masc_dir k (R.Answered r) []))

let test_emit_waits_for_pending () =
  with_masc_dir (fun masc_dir ->
      let k = key () in
      ignore (claim ~masc_dir k);
      expect_error "emit claimed" "step_refused" (Rc.mark_emitted ~masc_dir ~key:k ~now);
      ignore (ok "settle" (settle ~masc_dir k (R.Failed L.Runtime_refused) [ "a"; "b" ]));
      expect_error "both pending" "step_refused" (Rc.mark_emitted ~masc_dir ~key:k ~now);
      ignore (ok "a" (Rc.record_send ~masc_dir ~key:k ~recipient:"a" L.Send_accepted));
      expect_error "b pending" "step_refused" (Rc.mark_emitted ~masc_dir ~key:k ~now);
      let later = ok "b later" (Rc.record_send ~masc_dir ~key:k ~recipient:"b" L.Send_retry_later) in
      Alcotest.(check (list string)) "retry keeps pending" [ "a=accepted"; "b=pending" ]
        (statuses later);
      expect_error "b still pending" "step_refused" (Rc.mark_emitted ~masc_dir ~key:k ~now);
      ignore (ok "b refused" (Rc.record_send ~masc_dir ~key:k ~recipient:"b" L.Send_refused));
      let emitted = ok "emit" (Rc.mark_emitted ~masc_dir ~key:k ~now:(now +. 9.)) in
      Alcotest.(check string) "emitted" "emitted" (stage_name emitted);
      Alcotest.(check (list string)) "kept statuses" [ "a=accepted"; "b=undeliverable" ]
        (statuses emitted);
      expect_error "emit twice" "step_refused" (Rc.mark_emitted ~masc_dir ~key:k ~now))

let test_not_allowed_is_never_sent () =
  with_masc_dir (fun masc_dir ->
      let k = key () in
      ignore (claim ~masc_dir k);
      expect_error "plan on claimed" "not_settled" (Rc.plan_sends ~masc_dir ~key:k ~allowed_now:[]);
      ignore (ok "settle" (settle ~masc_dir k (R.Failed L.Walk_error) [ "a"; "b" ]));
      let plan = ok "plan" (Rc.plan_sends ~masc_dir ~key:k ~allowed_now:[ "a" ]) in
      Alcotest.(check (list string)) "send a only" [ "a" ] plan.send_now;
      Alcotest.(check (list string)) "b undeliverable" [ "a=pending"; "b=undeliverable" ]
        (statuses plan.receipt);
      expect_error "b is not sent to" "recipient_not_pending"
        (Rc.record_send ~masc_dir ~key:k ~recipient:"b" L.Send_accepted);
      expect_error "c is not a recipient" "unknown_recipient"
        (Rc.record_send ~masc_dir ~key:k ~recipient:"c" L.Send_accepted);
      let again = ok "plan again" (Rc.plan_sends ~masc_dir ~key:k ~allowed_now:[ "a"; "b"; "c" ]) in
      Alcotest.(check (list string)) "no new recipient, b stays out" [ "a" ] again.send_now;
      ignore (ok "a" (Rc.record_send ~masc_dir ~key:k ~recipient:"a" L.Send_already_accepted));
      let last = ok "plan last" (Rc.plan_sends ~masc_dir ~key:k ~allowed_now:[ "a"; "b" ]) in
      Alcotest.(check (list string)) "nothing left" [] last.send_now;
      ignore (ok "emit" (Rc.mark_emitted ~masc_dir ~key:k ~now)))

let test_prune_keeps_held_answers () =
  with_masc_dir (fun masc_dir ->
      let claimed = key ~event:"claimed" () in
      ignore (claim ~masc_dir claimed);
      let claimed_answer = write_answer ~masc_dir claimed in
      let settled_answer = answered ~masc_dir (key ~event:"settled" ()) [ "a" ] in
      let emitted = key ~event:"emitted" () in
      let emitted_answer = answered ~masc_dir emitted [] in
      ignore (ok "emit" (Rc.mark_emitted ~masc_dir ~key:emitted ~now));
      expect_error "negative retention" "bad_input"
        (P.prune ~masc_dir ~now ~retention_days:(-1));
      expect_error "zero retention" "bad_input" (P.prune ~masc_dir ~now ~retention_days:0);
      expect_error "no time" "bad_input" (P.prune ~masc_dir ~now:Float.nan ~retention_days:1);
      let young = ok "young" (P.prune ~masc_dir ~now:(now +. day) ~retention_days:30) in
      Alcotest.(check (list sha256)) "nothing old yet" [] young.removed;
      let report = ok "prune" (P.prune ~masc_dir ~now:(now +. (2. *. day)) ~retention_days:1) in
      Alcotest.(check (list sha256)) "emitted answers go" [ K.digest emitted ] report.removed;
      Alcotest.(check int) "unread" 0 (List.length report.unread);
      ignore (ok "settled kept" (A.read ~masc_dir settled_answer));
      ignore (ok "claimed kept" (A.read ~masc_dir claimed_answer));
      expect_error "emitted removed" "answer_missing" (A.read ~masc_dir emitted_answer);
      Alcotest.(check string) "receipt stays" "emitted"
        (stage_name (Option.get (ok "read" (Rc.read ~masc_dir emitted)))))

let test_identity_mismatch () =
  with_masc_dir (fun masc_dir ->
      let k1 = key () and k2 = key ~event:"evt-2" () in
      ignore (claim ~masc_dir k1);
      write_raw (receipt_path ~masc_dir k2) (read_raw (receipt_path ~masc_dir k1));
      expect_error "claim" "identity_mismatch"
        (Rc.claim ~masc_dir ~key:k2 ~policy ~input ~now);
      expect_error "read" "identity_mismatch" (Rc.read ~masc_dir k2);
      let scan = ok "scan" (Rs.scan ~masc_dir) in
      Alcotest.(check int) "scan keeps the good one" 1 (List.length scan.receipts);
      Alcotest.(check int) "scan names the bad one" 1 (List.length scan.unread))

(* A key folder with no receipt goes once it is older than the retention. *)
let test_prune_orphan_folders () =
  with_masc_dir (fun masc_dir ->
      let old = key ~event:"old" () and fresh = key ~event:"fresh" () in
      ignore (write_answer ~masc_dir old);
      ignore (write_answer ~masc_dir fresh);
      let folder k = A.key_dir ~masc_dir ~key_digest:(K.digest k) in
      Unix.utimes (folder old) now now;
      Unix.utimes (folder fresh) (now +. (3. *. day)) (now +. (3. *. day));
      let report = ok "prune" (P.prune ~masc_dir ~now:(now +. (3. *. day)) ~retention_days:2) in
      Alcotest.(check (list sha256)) "old folder goes" [ K.digest old ] report.removed;
      Alcotest.(check bool) "fresh folder stays" true (Sys.file_exists (folder fresh)))

(* The parent folder lets a file be created and renamed into it but not be
   opened for its sync, so every write fails after its rename. The new file
   is in place, so the step is done. *)
let test_rename_then_sync_failure () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_masc_dir (fun masc_dir ->
      ignore (claim ~masc_dir (key ~event:"first" ()));
      let dir = R.receipts_dir ~masc_dir in
      Unix.chmod dir 0o300;
      Fun.protect
        ~finally:(fun () -> Unix.chmod dir 0o755)
        (fun () ->
          (match Fs_compat.create_file_atomic_staged (Filename.concat dir "probe") "x" with
           | Error { Fs_compat.stage = Fs_compat.After_rename; _ } -> ()
           | Ok () | Error { Fs_compat.stage = Fs_compat.Before_rename; _ } ->
             Alcotest.fail "the folder sync did not fail after the rename");
          let k = key () in
          Alcotest.(check string) "claim" "admitted" (admission_name (claim ~masc_dir k));
          Alcotest.(check string) "claimed on disk" "claimed"
            (stage_name (read_receipt ~masc_dir k));
          let settled = ok "settle" (settle ~masc_dir k (R.Failed L.Walk_error) [ "a" ]) in
          Alcotest.(check string) "settled" "settled" (stage_name settled);
          Alcotest.(check string) "settled on disk" "settled"
            (stage_name (read_receipt ~masc_dir k))))

(* An event of a walk's end points at its answer by the receipt's id and the
   answer's digest, as the next reader finds it. *)
let test_a_pointer_reads_the_stored_answer () =
  with_masc_dir (fun masc_dir ->
      let k = key () in
      let answer = answered ~masc_dir k [ "ana" ] in
      let pointed ~receipt_id ~digest =
        Rc.read_pointed_answer ~masc_dir ~receipt_id
          ~digest:(Agent_core_sha256.to_hex digest)
      in
      (match
         ok "pointed answer"
           (pointed ~receipt_id:(K.receipt_id k) ~digest:answer.digest)
       with
       | Some read -> Alcotest.(check string) "the answer" "hello" read.body
       | None -> Alcotest.fail "the settled answer was not found");
      let absent label ~receipt_id ~digest =
        Alcotest.(check bool) label true
          (Option.is_none (ok label (pointed ~receipt_id ~digest)))
      in
      absent "a receipt that is not there"
        ~receipt_id:(K.receipt_id (key ~event:"evt-2" ()))
        ~digest:answer.digest;
      absent "an answer of another digest" ~receipt_id:(K.receipt_id k)
        ~digest:(Agent_core_sha256.digest_string "never written");
      let written_only = key ~event:"evt-3" () in
      ignore (claim ~masc_dir written_only);
      let draft = write_answer ~masc_dir written_only in
      absent "an answer whose receipt is not settled"
        ~receipt_id:(K.receipt_id written_only) ~digest:draft.digest;
      ignore
        (ok "settle as blocked"
           (settle ~masc_dir written_only
              (R.Blocked Patch_walk_laws.Secret) []));
      absent "an answer its receipt was blocked over"
        ~receipt_id:(K.receipt_id written_only) ~digest:draft.digest;
      expect_error "an id that is no receipt's" "bad_input"
        (pointed ~receipt_id:"run-1" ~digest:answer.digest))

let () =
  Alcotest.run "patch_walk_store"
    [ ( "key", [ Alcotest.test_case "ids derive from the key" `Quick test_key_ids ] )
    ; ( "receipt"
      , [ Alcotest.test_case "duplicate claims give one Claimed" `Quick test_duplicate_claims
        ; Alcotest.test_case "processes claiming at once give one Claimed" `Quick
            test_concurrent_claims
        ; Alcotest.test_case "settle needs Claimed and the answer first" `Quick
            test_settle_needs_claim_and_answer
        ; Alcotest.test_case "Emitted waits for every recipient" `Quick
            test_emit_waits_for_pending
        ; Alcotest.test_case "a recipient not allowed is never sent to" `Quick
            test_not_allowed_is_never_sent
        ; Alcotest.test_case "identity mismatch is an error" `Quick test_identity_mismatch
        ; Alcotest.test_case "a failed folder sync after the rename is done" `Quick
            test_rename_then_sync_failure
        ] )
    ; ("restart", Walk_store_restart_cases.cases)
    ; ( "answers"
      , [ Alcotest.test_case "prune keeps held answers" `Quick test_prune_keeps_held_answers
        ; Alcotest.test_case "prune removes old folders with no receipt" `Quick
            test_prune_orphan_folders
        ; Alcotest.test_case "a pointer reads the stored answer" `Quick
            test_a_pointer_reads_the_stored_answer
        ] )
    ; ("codec", Walk_store_codec_cases.cases)
    ; ("races", Walk_store_race_cases.cases)
    ]

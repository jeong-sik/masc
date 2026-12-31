(* Names and strict readers of the walk store files, and inputs refused
   before anything is written. *)

open Walk_store_support
module N = Patch_walk_names

(* The laws list every walk tool, so the round trip runs over that list.
   They list no values of the other three types: each list below sits next
   to a match that names every value with the name it must be stored as, so
   a value the laws add does not compile here until it is listed. *)

let block_reason_stored = function
  | L.Private_record -> "private_record"
  | L.Another_person -> "another_person"
  | L.Secret -> "secret"
  | L.Internal_id -> "internal_id"
  | L.Off_instructions -> "off_instructions"

let all_block_reasons =
  [ L.Private_record; L.Another_person; L.Secret; L.Internal_id; L.Off_instructions ]

let failure_stored = function
  | L.Runtime_refused -> "runtime_refused"
  | L.Walk_error -> "walk_error"
  | L.Review_runtime_refused -> "review_runtime_refused"
  | L.Review_error -> "review_error"
  | L.Review_no_verdict -> "review_no_verdict"
  | L.Review_many_verdicts -> "review_many_verdicts"
  | L.Input_too_large (L.Size_context_overflow | L.Size_body_refused) -> "input_too_large"
  | L.Provider_held (_ : float) -> "provider_held"
  | L.Model_stopped (L.Stop_output_limit | L.Stop_withheld | L.Stop_repeating) ->
    "model_stopped"

let all_failures =
  [ L.Runtime_refused; L.Walk_error; L.Review_runtime_refused; L.Review_error
  ; L.Review_no_verdict; L.Review_many_verdicts
  ; L.Input_too_large L.Size_context_overflow; L.Input_too_large L.Size_body_refused
  ; L.Provider_held (now +. 90.5)
  ; L.Model_stopped L.Stop_output_limit; L.Model_stopped L.Stop_withheld
  ; L.Model_stopped L.Stop_repeating ]

let status_stored = function
  | L.Recipient_pending -> "pending"
  | L.Recipient_accepted -> "accepted"
  | L.Recipient_undeliverable -> "undeliverable"

let all_statuses = [ L.Recipient_pending; L.Recipient_accepted; L.Recipient_undeliverable ]

let round_trip label ~stored ~name ~of_name all =
  let names = List.map name all in
  Alcotest.(check (list string)) (label ^ " names") (List.map stored all) names;
  Alcotest.(check int) (label ^ " names differ") (List.length all)
    (List.length (List.sort_uniq String.compare names));
  List.iter
    (fun value ->
      match of_name (name value) with
      | Some back when back = value -> ()
      | Some _ | None -> Alcotest.failf "%s %S does not read back" label (name value))
    all;
  Alcotest.(check bool) (label ^ " unknown name") true (Option.is_none (of_name "unknown"))

let test_names () =
  round_trip "walk tool"
    ~stored:(function L.Web_search -> "masc_web_search" | L.Browser_look -> "browser_look")
    ~name:N.walk_tool_name ~of_name:N.walk_tool_of_name L.all_walk_tools;
  round_trip "memory mode"
    ~stored:(function L.Memory_none -> "none" | L.Memory_digest -> "digest")
    ~name:N.memory_name ~of_name:N.memory_of_name
    [ L.Memory_none; L.Memory_digest ];
  round_trip "block reason" ~stored:block_reason_stored ~name:N.block_reason_name
    ~of_name:N.block_reason_of_name all_block_reasons;
  round_trip "recipient status" ~stored:status_stored ~name:N.recipient_status_name
    ~of_name:N.recipient_status_of_name all_statuses

(* A failure's name is only its tag, so the whole value goes through a
   receipt: its size, the time it waits for and its stop come back with it. *)
let test_failures_read_back () =
  with_masc_dir (fun masc_dir ->
      List.iteri
        (fun index failure ->
          let k = key ~event:(Printf.sprintf "failed-%d" index) () in
          let name = failure_stored failure in
          ignore (claim ~masc_dir k);
          ignore (ok name (settle ~masc_dir k (R.Failed failure) []));
          Alcotest.(check string) "its stored name" name (N.failure_name failure);
          match (read_receipt ~masc_dir k).stage with
          | R.Settled { settlement = { result = R.Failed back; _ }; _ } when back = failure -> ()
          | R.Settled _ | R.Claimed _ | R.Emitted _ ->
            Alcotest.failf "%s does not read back as it was written" name)
        all_failures)

(* Each edit makes a file this store never writes; the reader refuses it. *)
let test_strict_reader () =
  with_masc_dir (fun masc_dir ->
      let corrupt_with label k edits =
        let path = receipt_path ~masc_dir k in
        let saved = read_raw path in
        List.iter (fun (names, value) -> edit_receipt ~masc_dir k names value) edits;
        expect_error label "corrupt" (Rc.read ~masc_dir k);
        write_raw path saved;
        ignore (ok (label ^ ": restored") (Rc.read ~masc_dir k))
      in
      let corrupt label k names value = corrupt_with label k [ (names, value) ] in
      let claimed = key ~event:"claimed" () in
      ignore (claim ~masc_dir claimed);
      corrupt "unknown field" claimed [ "extra" ] (`Int 1);
      corrupt "another schema" claimed [ "schema_version" ] (`Int 2);
      corrupt "tools not in the laws' order" claimed [ "claim"; "policy"; "tools" ]
        (`List [ `String "masc_web_search"; `String "masc_web_search" ]);
      corrupt "old tool spelling" claimed [ "claim"; "policy"; "tools" ]
        (`List [ `String "web_search" ]);
      corrupt "claimed without incarnation" claimed [ "stage"; "incarnation" ] `Null;
      corrupt "short incarnation" claimed [ "stage"; "incarnation" ] (`String "abc");
      let settled = key ~event:"settled" () in
      ignore (answered ~masc_dir settled [ "a"; "b" ]);
      corrupt "duplicate recipient" settled [ "stage"; "recipients" ]
        (`List
          [ `Assoc [ ("recipient", `String "a"); ("status", `String "pending") ]
          ; `Assoc [ ("recipient", `String "a"); ("status", `String "accepted") ]
          ]);
      corrupt "answered with a reason" settled [ "stage"; "result"; "reason" ]
        (`String "secret");
      corrupt "settled with incarnation" settled [ "stage"; "incarnation" ]
        (`String (foreign_incarnation ()));
      corrupt_with "emitted with a pending recipient" settled
        [ ([ "stage"; "state" ], `String "emitted"); ([ "stage"; "emitted_at" ], `Float now) ];
      let blocked = key ~event:"blocked" () in
      ignore (claim ~masc_dir blocked);
      ignore (ok "blocked" (settle ~masc_dir blocked (R.Blocked L.Secret) []));
      corrupt "blocked with a digest" blocked [ "stage"; "result"; "digest" ]
        (`String (String.make 64 'a'));
      corrupt "unknown block reason" blocked [ "stage"; "result"; "reason" ] (`String "rude");
      let held = key ~event:"held" () in
      ignore (claim ~masc_dir held);
      ignore (ok "held" (settle ~masc_dir held (R.Failed (L.Provider_held (now +. 60.))) []));
      corrupt "a wait with no time" held [ "stage"; "result"; "until" ] `Null;
      corrupt "a wait with a size" held [ "stage"; "result"; "size" ]
        (`String "context_overflow");
      corrupt "a time on a failure that has none" held [ "stage"; "result"; "failure" ]
        (`String "walk_error"))

(* The Keeper that gets the answer later is told whose text it came from. *)
let test_an_answer_keeps_the_hosts_it_was_written_from () =
  with_masc_dir (fun masc_dir ->
      let read_back r = (ok "read" (A.read ~masc_dir r)).sources in
      let looked =
        write_answer ~sources:[ "news.example.com"; "docs.example.com"; "news.example.com" ]
          ~masc_dir (key ())
      in
      Alcotest.(check (list string)) "each host once"
        [ "docs.example.com"; "news.example.com" ] (read_back looked);
      let from_memory = write_answer ~masc_dir (key ~event:"no-lookup" ()) in
      Alcotest.(check (list string)) "an answer without a lookup" [] (read_back from_memory))

(* Several whole answers for one claim: every reader takes the least
   digest, and a restart recovers with it. *)
let test_least_digest_answer () =
  with_masc_dir (fun masc_dir ->
      let k = key () in
      ignore (claim ~masc_dir k);
      let first = write_answer ~masc_dir k and second = write_answer ~body:"other" ~masc_dir k in
      ignore (write_answer ~policy:(policy_with "decl-2") ~body:"third" ~masc_dir k);
      let least = if String.compare first.digest second.digest <= 0 then first else second in
      (match ok "find" (A.find_complete ~masc_dir ~key:k ~input_rev ~policy) with
       | Some found ->
         Alcotest.(check string) "least digest" least.digest found.answer_ref.digest
       | None -> Alcotest.fail "no answer found");
      Alcotest.(check bool) "another policy is not found" true
        (Option.is_none
           (ok "find other"
              (A.find_complete ~masc_dir ~key:k ~input_rev ~policy:(policy_with "decl-9"))));
      make_foreign ~masc_dir k;
      match restart ~masc_dir k with
      | Rs.Restart_recover { result = R.Answered answer; _ } ->
        Alcotest.(check string) "recovers with it" least.digest answer.digest
      | Rs.Restart_recover { result = R.Answered_reviewed _ | R.Blocked _ | R.Failed _; _ } ->
        Alcotest.fail "recovered as another result"
      | ( Rs.Restart_none _ | Rs.Restart_already_taken _ | Rs.Restart_rerun _
        | Rs.Restart_resend _ ) as other ->
        Alcotest.failf "got %s" (restart_name other))

(* NaN and the infinities have no JSON form: refused before a file is
   written. *)
let test_times_must_be_finite () =
  with_masc_dir (fun masc_dir ->
      let k = key () in
      List.iter
        (fun bad ->
          expect_error "claim" "bad_input" (Rc.claim ~masc_dir ~key:k ~policy ~input ~now:bad))
        [ Float.nan; Float.infinity; Float.neg_infinity ];
      Alcotest.(check bool) "nothing written" false (Sys.file_exists (R.receipts_dir ~masc_dir));
      ignore (claim ~masc_dir k);
      expect_error "settle" "bad_input"
        (Rc.settle ~masc_dir ~key:k ~result:(R.Failed L.Walk_error) ~recipients:[]
           ~wiring_rev:"w" ~now:Float.nan);
      List.iter
        (fun bad ->
          expect_error "a wait until no time" "bad_input"
            (settle ~masc_dir k (R.Failed (L.Provider_held bad)) []))
        [ Float.nan; Float.infinity; Float.neg_infinity ];
      Alcotest.(check string) "still claimed" "claimed" (stage_name (read_receipt ~masc_dir k));
      ignore (ok "settle" (settle ~masc_dir k (R.Failed L.Walk_error) []));
      expect_error "emit" "bad_input" (Rc.mark_emitted ~masc_dir ~key:k ~now:Float.infinity);
      Alcotest.(check string) "still settled" "settled" (stage_name (read_receipt ~masc_dir k)))

let cases =
  [ Alcotest.test_case "names read back as the value they name" `Quick test_names
  ; Alcotest.test_case "a failure reads back whole" `Quick test_failures_read_back
  ; Alcotest.test_case "readers are strict" `Quick test_strict_reader
  ; Alcotest.test_case "an answer keeps the hosts it was written from" `Quick
      test_an_answer_keeps_the_hosts_it_was_written_from
  ; Alcotest.test_case "of several answers, the least digest" `Quick test_least_digest_answer
  ; Alcotest.test_case "times must be finite" `Quick test_times_must_be_finite
  ]

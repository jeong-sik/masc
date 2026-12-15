module A = Masc.Keeper_board_attention_candidate
module Event_queue = Keeper_event_queue
module Event_queue_persistence_source = Keeper_event_queue_persistence
module Event_queue_persistence = struct
  include Event_queue_persistence_source

  let load ~base_path ~keeper_name =
    match load_result ~base_path ~keeper_name with
    | Ok queue -> queue
    | Error detail -> Alcotest.fail detail
  ;;
end
module J = Masc.Keeper_board_attention_judgment
module Wake = Masc.Keeper_board_attention_worker_wake

let rec remove_tree path =
  if Sys.file_exists path
  then
    if Sys.is_directory path
    then (
      Sys.readdir path
      |> Array.iter (fun name -> remove_tree (Filename.concat path name));
      Unix.rmdir path)
    else Sys.remove path
;;

let with_temp_base name f =
  let base_path = Filename.temp_dir name "" in
  Fun.protect ~finally:(fun () -> remove_tree base_path) (fun () -> f base_path)
;;

let ok label = function
  | Ok value -> value
  | Error detail -> Alcotest.failf "%s: %s" label detail
;;

let comment_id raw =
  match Masc.Board.Comment_id.of_string raw with
  | Ok id -> id
  | Error error -> Alcotest.fail (Masc.Board.show_board_error error)
;;

(* Every case in this file delivers against a candidate it just persisted, so
   [Candidate_absent] here is a bug in the fixture, not the outcome under
   test — see test_keeper_board_attention_worker.ml for the terminal-settlement
   coverage of an actually-missing candidate. *)
let delivered label = function
  | Ok (A.Delivered candidate) -> candidate
  | Ok (A.Delivery_held failure) -> Alcotest.failf "%s: %s" label failure.detail
  | Ok A.Candidate_absent ->
    Alcotest.failf "%s: candidate absent (fixture did not persist it)" label
  | Ok (A.Candidate_unreadable { rejected_rows }) ->
    Alcotest.failf "%s: candidate behind %d unreadable row(s)" label rejected_rows
  | Ok (A.Judgment_conflict _) ->
    Alcotest.failf "%s: the candidate already records another judgment" label
  | Error detail -> Alcotest.failf "%s: %s" label detail
;;

let recorded label = function
  | Ok (A.Judgment_on_record candidate) -> candidate
  | Ok (A.Judgment_refused _) ->
    Alcotest.failf "%s: the candidate already records another judgment" label
  | Error detail -> Alcotest.failf "%s: %s" label detail
;;

let signal ?(content = "Persisted Board evidence") ?(updated_at = 42.0) post_id :
  Masc.Board_dispatch.board_signal
  =
  { kind = Masc.Board_dispatch.Board_post_created
  ; post_id
  ; author = "external-author"
  ; title = "Board update"
  ; content
  ; hearth = Some "hearth-1"
  ; updated_at = Some updated_at
  }
;;

let keeper_context ?(board_interests = [ "OCaml"; "runtime" ]) () =
  `Assoc
    [ "lane_keeper_name", `String "alpha"
    ; ( "board_interests"
      , `List (List.map (fun interest -> `String interest) board_interests) )
    ]
;;

(* The writer correctly refuses non-finite floats, so render the row textually
   to model out-of-band corruption of an otherwise current-schema ledger and
   verify that the reader fails closed through its recorded_at finite guard. *)
let render_row_with_non_finite ~field ~literal json =
  match json with
  | `Assoc fields ->
    let rendered =
      List.map
        (fun (key, value) ->
           Printf.sprintf
             "%s:%s"
             (Yojson.Safe.to_string (`String key))
             (if String.equal key field then literal else Yojson.Safe.to_string value))
        fields
    in
    Printf.sprintf "{%s}" (String.concat "," rendered)
  | _ -> Alcotest.fail "candidate JSON is not an object"
;;

let candidate ?(context = keeper_context ()) signal :
  A.candidate
  =
  let keeper_name = "alpha" in
  let candidate_id = A.candidate_id_of_signal ~keeper_name signal in
  { candidate_id
  ; keeper_name
  ; signal
  ; audience = Masc.Board.Discoverable
  ; author = A.Human_author
  ; keeper_context = context
  ; recorded_at = 1.0
  ; status = A.Pending { last_delivery_failure = None }
  }
;;

let judgment decision : A.judgment =
  { verdict = { J.decision; rationale = "typed structured verdict" }
  ; slot_id = "board-attention-primary"
  ; source =
      A.Exact_attempt
        { call_id = "call-board-attention"
        ; plan_fingerprint = "plan-board-attention"
        ; request_body_sha256 = "request-board-attention"
        }
  ; judged_at = 2.0
  }
;;

let judgment_failure ?(last_visit = None) ?(generation = 1) () : A.judgment_failure =
  let rec advance remaining current =
    if remaining = 0
    then current
    else
      advance
        (remaining - 1)
        (ok
           "advance partition generation"
           (Masc.Keeper_board_attention_partition_generation.next current))
  in
  { last_visit
  ; partition_id = "ba-root-judgment-failure"
  ; partition_generation =
      advance generation Masc.Keeper_board_attention_partition_generation.initial
  ; failed_at = 3.0
  }
;;

let http_visit : A.visit =
  A.Http_visit
    { slot_id = "board-attention-primary"
    ; call_id = "call-board-attention"
    ; plan_fingerprint = "plan-board-attention"
    ; request_body_sha256 = "request-board-attention"
    }
;;

let cli_visit : A.visit =
  A.Cli_visit
    { runtime_id = "claude_code.claude-sonnet-5"
    ; call_id = "masc-cli-call"
    ; prompt_sha256 = "prompt-board-attention"
    }
;;

(* A failed candidate keeps the last visit the walk bound, of either kind, or
   none when the walk called no slot. Each shape survives the ledger. *)
let test_a_judgment_failure_round_trips_with_its_last_visit () =
  List.iter
    (fun (label, last_visit) ->
       let original =
         { (candidate (signal ("post-failed-" ^ label))) with
           status =
             A.Judgment_failed
               { failure = judgment_failure ~last_visit (); last_delivery_failure = None }
         }
       in
       match A.candidate_of_json (A.candidate_to_json original) with
       | Ok decoded when decoded = original -> ()
       | Ok _ -> Alcotest.failf "%s judgment failure changed in the round trip" label
       | Error detail -> Alcotest.failf "%s judgment failure did not decode: %s" label detail)
    [ "http", Some http_visit; "cli", Some cli_visit; "none", None ]
;;

(* A failure waiting for its delivery keeps the refusal it met, and a
   consumed failure keeps how it left: each shape survives the ledger. A
   candidate that consumed a failure takes no judgment. *)
let test_a_delivered_failure_round_trips_and_takes_no_judgment () =
  let failure = judgment_failure ~last_visit:(Some http_visit) () in
  let refused : A.delivery_failure =
    { kind = A.Durable_delivery_unavailable; detail = "queue held"; failed_at = 4.0 }
  in
  let states =
    ( "refused"
    , A.Judgment_failed { failure; last_delivery_failure = Some refused } )
    :: List.map
         (fun (label, delivery) ->
            ( label
            , A.Consumed
                { resolution = A.Failed_and_delivered { failure; delivery }
                ; consumed_at = 5.0
                } ))
         [ "enqueued", A.Failure_enqueued_to_keeper_lane
         ; "parent", A.Parent_not_discoverable
         ; "keeper", A.Keeper_authored_not_forwarded
         ]
  in
  List.iter
    (fun (label, status) ->
       let original =
         { (candidate (signal ("post-delivered-failure-" ^ label))) with status }
       in
       match A.candidate_of_json (A.candidate_to_json original) with
       | Ok decoded when decoded = original -> ()
       | Ok _ -> Alcotest.failf "%s failure changed in the round trip" label
       | Error detail -> Alcotest.failf "%s failure did not decode: %s" label detail)
    states;
  with_temp_base "board-attention-delivered-failure" (fun base_path ->
    let consumed =
      { (candidate (signal "post-consumed-failure")) with
        status =
          A.Consumed
            { resolution =
                A.Failed_and_delivered
                  { failure; delivery = A.Failure_enqueued_to_keeper_lane }
            ; consumed_at = 5.0
            }
      }
    in
    (match A.record ~base_path consumed with
     | A.Recorded _ -> ()
     | A.Duplicate _ | A.Record_error _ -> Alcotest.fail "fixture was not recorded");
    (match A.record_judgment ~base_path consumed (judgment J.Relevant) with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "a candidate that consumed a failure took a judgment");
    match A.record_judgment_failure ~base_path ~candidate:consumed failure with
    | Ok repeated when repeated = consumed -> ()
    | Ok _ -> Alcotest.fail "repeating a consumed failure changed the candidate"
    | Error detail -> Alcotest.failf "repeating a consumed failure failed: %s" detail)
;;

(* Nothing moves a failed candidate back to Pending: a judgment for it is
   refused, the same failure again is a no-op, and another failure or a
   judged candidate refuses the record. *)
let test_a_failed_candidate_is_not_judged_again () =
  with_temp_base "board-attention-judgment-failed" (fun base_path ->
    let original = candidate (signal "post-judgment-failed") in
    (match A.record ~base_path original with
     | A.Recorded _ -> ()
     | A.Duplicate _ | A.Record_error _ -> Alcotest.fail "fixture was not recorded");
    let failure = judgment_failure ~last_visit:(Some http_visit) () in
    let failed =
      ok
        "record the judgment failure"
        (A.record_judgment_failure ~base_path ~candidate:original failure)
    in
    (match failed.status with
     | A.Judgment_failed { failure = recorded; last_delivery_failure = None }
       when recorded = failure -> ()
     | A.Judgment_failed _ | A.Pending _ | A.Judged _ | A.Consumed _ ->
       Alcotest.fail "the candidate did not keep the failure it was given");
    (match A.record_judgment_failure ~base_path ~candidate:original failure with
     | Ok repeated when repeated = failed -> ()
     | Ok _ -> Alcotest.fail "repeating the same failure changed the candidate"
     | Error detail -> Alcotest.failf "repeating the same failure failed: %s" detail);
    (match
       A.record_judgment_failure
         ~base_path
         ~candidate:original
         (judgment_failure ~last_visit:None ~generation:2 ())
     with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "a second, different failure replaced the first");
    (match A.record_judgment ~base_path original (judgment J.Relevant) with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "a failed candidate took a judgment");
    (match
       A.apply_judgment_and_deliver
         ~base_path
         ~keeper_name:original.keeper_name
         ~candidate_id:original.candidate_id
         ~judgment:(judgment J.Relevant)
     with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "a failed candidate took a judgment delivery");
    (match A.load_candidates ~base_path ~keeper_name:original.keeper_name with
     | Ok [ { status = A.Judgment_failed { failure = recorded; _ }; _ } ]
       when recorded = failure -> ()
     | Ok _ | Error _ -> Alcotest.fail "the ledger does not hold the first failure");
    let judged_original = candidate (signal "post-judged-before-failure") in
    (match A.record ~base_path judged_original with
     | A.Recorded _ -> ()
     | A.Duplicate _ | A.Record_error _ -> Alcotest.fail "judged fixture was not recorded");
    let (_ : A.candidate) =
      recorded
        "judge the second fixture"
        (A.record_judgment ~base_path judged_original (judgment J.Relevant))
    in
    match A.record_judgment_failure ~base_path ~candidate:judged_original failure with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail "a judged candidate recorded a judgment failure")
;;

let invalid_judgment_fixtures () =
  let valid = judgment J.Not_relevant in
  let vendor_provenance : A.system_one_provenance =
    { destination_uri = "https://api.typesafe.ai/v1/systemone"
    ; answering_model_id = "jev-latest"
    ; request_body_sha256 = String.make 64 'a'
    }
  in
  [ ( "blank verdict rationale"
    , { valid with
        verdict = { valid.verdict with rationale = " \t" }
      } )
  ; "blank slot_id", { valid with slot_id = "\n" }
  ; ( "blank call_id"
    , { valid with
        source =
          A.Exact_attempt
            { call_id = " "
            ; plan_fingerprint = "plan-board-attention"
            ; request_body_sha256 = "request-board-attention"
            }
      } )
  ; ( "blank plan_fingerprint"
    , { valid with
        source =
          A.Exact_attempt
            { call_id = "call-board-attention"
            ; plan_fingerprint = "\t"
            ; request_body_sha256 = "request-board-attention"
            }
      } )
  ; ( "blank request_body_sha256"
    , { valid with
        source =
          A.Exact_attempt
            { call_id = "call-board-attention"
            ; plan_fingerprint = "plan-board-attention"
            ; request_body_sha256 = "\r\n"
            }
      } )
  ; ( "blank vendor destination"
    , { valid with
        source =
          A.Vendor_system_one { vendor_provenance with destination_uri = "\t" }
      } )
  ; ( "blank vendor answering model"
    , { valid with
        source =
          A.Vendor_system_one
            { vendor_provenance with answering_model_id = "\t" }
      } )
  ; ( "blank vendor request digest"
    , { valid with
        source =
          A.Vendor_system_one
            { vendor_provenance with request_body_sha256 = "\t" }
      } )
  ; ( "vendor answering model differs from slot_id"
    , { valid with
        source = A.Vendor_system_one vendor_provenance
      } )
  ; "NaN judged_at", { valid with judged_at = Float.nan }
  ; "+Infinity judged_at", { valid with judged_at = Float.infinity }
  ; "-Infinity judged_at", { valid with judged_at = Float.neg_infinity }
  ]
;;

let record ~base_path candidate =
  match A.record ~base_path candidate with
  | A.Recorded candidate -> candidate
  | A.Duplicate _ -> Alcotest.fail "first record was a duplicate"
  | A.Record_error detail -> Alcotest.failf "candidate record failed: %s" detail
;;

let load_one ~base_path =
  match ok "load candidate" (A.load_candidates ~base_path ~keeper_name:"alpha") with
  | [ candidate ] -> candidate
  | candidates -> Alcotest.failf "expected one candidate, got %d" (List.length candidates)
;;

(* A vote signal round-trips through the candidate codec with its payload
   under the [vote] key that only vote rows carry. *)
let test_vote_signal_codec_round_trips_without_widening_other_rows () =
  let vote_signal : Masc.Board_dispatch.board_signal =
    { (signal "post-vote") with
      kind =
        Masc.Board_dispatch.Board_vote_cast
          { target = Masc.Board_dispatch.Vote_on_comment "c-1"
          ; target_author = "alpha-agent"
          ; voter = "external-author"
          ; direction = Masc.Board.Up
          }
    }
  in
  let original = candidate vote_signal in
  let encoded = A.candidate_to_json original in
  Alcotest.(check bool)
    "vote candidate roundtrip"
    true
    (ok "decode vote candidate" (A.candidate_of_json encoded) = original);
  let signal_keys (json : Yojson.Safe.t) =
    match json with
    | `Assoc fields -> List.map fst fields |> List.sort String.compare
    | _ -> Alcotest.fail "signal codec did not produce an object"
  in
  Alcotest.(check (list string))
    "vote row carries the vote key"
    [ "author"
    ; "comment_id"
    ; "content"
    ; "hearth"
    ; "kind"
    ; "parent_id"
    ; "post_id"
    ; "reaction"
    ; "title"
    ; "updated_at"
    ; "vote"
    ]
    (signal_keys (A.signal_to_yojson vote_signal));
  Alcotest.(check (list string))
    "post row keeps the non-vote shape"
    [ "author"
    ; "comment_id"
    ; "content"
    ; "hearth"
    ; "kind"
    ; "parent_id"
    ; "post_id"
    ; "reaction"
    ; "title"
    ; "updated_at"
    ]
    (signal_keys (A.signal_to_yojson (signal "post-plain")));
  Alcotest.(check bool)
    "a vote and a post on the same post_id are distinct candidates"
    false
    (String.equal
       (A.candidate_id_of_signal ~keeper_name:"alpha" vote_signal)
       (A.candidate_id_of_signal ~keeper_name:"alpha" (signal "post-vote")))
;;

let test_codec_and_context_identity_are_strict () =
  let original =
    candidate
      ~context:(keeper_context ~board_interests:[ "OCaml"; "runtime" ] ())
      (signal "post-codec")
  in
  let encoded = A.candidate_to_json original in
  Alcotest.(check bool)
    "candidate roundtrip"
    true
    (ok "decode candidate" (A.candidate_of_json encoded) = original);
  let old_schema =
    match encoded with
    | `Assoc fields ->
      `Assoc
        (List.map
           (fun (name, value) ->
              if String.equal name "schema_version"
              then name, `Int 6
              else name, value)
           fields)
    | _ -> Alcotest.fail "candidate codec did not produce an object"
  in
  (match A.candidate_of_json old_schema with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "candidate schema v6 was accepted");
  (* v9 is a hard cut: a v8 row, or a row that does not name its author, is
     a rejected row. *)
  let rewritten rewrite =
    match encoded with
    | `Assoc fields -> `Assoc (rewrite fields)
    | _ -> Alcotest.fail "candidate codec did not produce an object"
  in
  (match
     A.candidate_of_json
       (rewritten
          (List.map (fun (name, value) ->
             if String.equal name "schema_version" then name, `Int 8 else name, value)))
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "candidate schema v8 was accepted");
  (match A.candidate_of_json (rewritten (List.remove_assoc "author")) with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a candidate without an author was accepted");
  (match
     A.candidate_of_json
       (rewritten
          (List.map (fun (name, value) ->
             if String.equal name "author" then name, `String "operator" else name, value)))
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "an unknown candidate author was accepted");
  (* The audience is the event-time audience pinned at record. A row that
     omits it or carries null is not a candidate. *)
  let with_audience_rewritten rewrite =
    match encoded with
    | `Assoc fields -> `Assoc (rewrite fields)
    | _ -> Alcotest.fail "candidate codec did not produce an object"
  in
  (match
     A.candidate_of_json
       (with_audience_rewritten (List.remove_assoc "audience"))
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a candidate row without an audience was accepted");
  (match
     A.candidate_of_json
       (with_audience_rewritten
          (List.map (fun (name, value) ->
             if String.equal name "audience" then name, `Null else name, value)))
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a candidate row with a null audience was accepted");
  let left = ok "left context" (A.Context_key.of_candidate original) in
  let reordered =
    candidate
      ~context:
        (match keeper_context ~board_interests:[ "OCaml"; "runtime" ] () with
         | `Assoc fields -> `Assoc (List.rev fields)
         | _ -> assert false)
      (signal "post-reordered")
    |> A.Context_key.of_candidate
    |> ok "reordered context"
  in
  Alcotest.(check bool)
    "object field order is not context identity"
    true
    (A.Context_key.equal left reordered);
  let changed_list =
    candidate
      ~context:(keeper_context ~board_interests:[ "Board"; "runtime" ] ())
      (signal "post-list-order")
    |> A.Context_key.of_candidate
    |> ok "changed list context"
  in
  Alcotest.(check bool)
    "a different normalized interest list changes context identity"
    false
    (A.Context_key.equal left changed_list);
  let noncanonical =
    candidate
      ~context:(keeper_context ~board_interests:[ "runtime"; "OCaml" ] ())
      (signal "post-noncanonical-interests")
    |> A.candidate_to_json
  in
  (match A.candidate_of_json noncanonical with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "non-normalized Board interests were accepted");
  (* 중복 keeper_context 키를 거부하는지 보던 검사가 있었다. keeper_context 가
     재료의 필드가 된 뒤로는 그 상태를 만들 수 없어 지웠다. *)
  ()
;;

let ledger_path ~base_path =
  Filename.concat
    (Filename.concat
       (Common.masc_dir_from_base_path ~base_path)
       "board_attention_candidates")
    "alpha.jsonl"
;;

(* Fixtures replace the ledger through a sibling file and a rename, so the
   store gets a new inode. The ledger is read through the [Fs_compat] private
   JSONL cursor family, which treats a same-inode file that grew as appended
   bytes; only the rename models what an operator or another process does. *)
let replace_ledger_bytes path bytes =
  let staged = path ^ ".replace" in
  Out_channel.with_open_bin staged (fun channel -> output_string channel bytes);
  Sys.rename staged path
;;

let write_ledger_rows ~base_path rows =
  replace_ledger_bytes
    (ledger_path ~base_path)
    (String.concat "" (List.map (fun row -> Yojson.Safe.to_string row ^ "\n") rows))
;;

let expect_record_error ?expected_detail ~base_path label candidate =
  match A.record ~base_path candidate with
  | A.Record_error detail ->
    Option.iter
      (fun expected ->
         Alcotest.(check string) (label ^ " error") expected detail)
      expected_detail
  | A.Recorded _ | A.Duplicate _ -> Alcotest.fail (label ^ " was recorded")
;;

(* 요청은 후보의 현재 signal 과 최소 Keeper 역할로만 만든다. 원장의
   과거 Board thread 는 이 경계를 넘지 않는다. *)
let test_judgment_requests_project_only_current_signal_and_keeper_role () =
  let source = signal "post-canonical-request" in
  let original = candidate source in
  let role =
    `Assoc
      [ "name", `String original.keeper_name
      ; "board_interests", `List [ `String "OCaml"; `String "runtime" ]
      ]
  in
  let item =
    `Assoc
      [ "candidate_id", `String original.candidate_id
      ; "signal", A.signal_to_yojson original.signal
      ]
  in
  Alcotest.(check bool)
    "run-record request has the exact narrow shape"
    true
    (ok "build judgment request" (A.judgment_request original)
     = `Assoc
         [ "candidate_id", `String original.candidate_id
         ; "signal", A.signal_to_yojson original.signal
         ; "keeper_role", role
         ]);
  Alcotest.(check bool)
    "singleton request has the exact narrow shape"
    true
    (ok "build singleton judgment request" (A.singleton_judgment_request original)
     = `Assoc [ "keeper_role", role; "items", `List [ item ] ])
;;

let test_old_relevant_comment_cannot_override_current_unrelated_signal () =
  let current_signal =
    { (signal
         ~content:"Lunch is available in the kitchen."
         "post-current-unrelated-comment") with
      kind =
        Masc.Board_dispatch.Board_comment_added
          { comment_id = comment_id "c-00000000000000000000000000000002"
          ; parent_id = None
          }
    }
  in
  let original = candidate current_signal in
  let old_relevant_comment =
    `Assoc
      [ "id", `String "c-00000000000000000000000000000001"
      ; "content", `String "@alpha perform the specialist review"
      ]
  in
  let legacy_v6 =
    match A.candidate_to_json original with
    | `Assoc fields ->
      `Assoc
        (List.map
           (function
             | "schema_version", _ -> "schema_version", `Int 6
             | "status", _ ->
               ( "status"
               , `Assoc
                   [ "kind", `String "pending"
                   ; ( "material"
                     , `Assoc
                         [ "post", `Null
                         ; "comments", `List [ old_relevant_comment ]
                         ] )
                   ; "last_delivery_failure", `Null
                   ] )
             | field -> field)
           fields)
    | _ -> Alcotest.fail "candidate codec did not produce an object"
  in
  (match A.candidate_of_json legacy_v6 with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "v6 history-bearing candidate was accepted");
  let request =
    ok
      "build current-signal-only request"
      (A.singleton_judgment_request original)
  in
  Alcotest.(check bool)
    "the current unrelated comment is the only Board content sent"
    true
    (request
     = `Assoc
         [ ( "keeper_role"
           , `Assoc
               [ "name", `String "alpha"
               ; "board_interests", `List [ `String "OCaml"; `String "runtime" ]
               ] )
         ; ( "items"
           , `List
               [ `Assoc
                   [ "candidate_id", `String original.candidate_id
                   ; "signal", A.signal_to_yojson current_signal
                   ] ] )
         ])
;;

let test_distinct_comment_ids_with_the_same_body_are_distinct_candidates () =
  let make raw_comment_id =
    { (signal ~content:"same body" "post-comment-identity") with
      kind =
        Masc.Board_dispatch.Board_comment_added
          { comment_id = comment_id raw_comment_id; parent_id = None }
    }
  in
  let first = make "c-00000000000000000000000000000001" in
  let second = make "c-00000000000000000000000000000002" in
  Alcotest.(check bool)
    "producer comment identity, not body text, owns candidate identity"
    false
    (String.equal
       (A.candidate_id_of_signal ~keeper_name:"alpha" first)
       (A.candidate_id_of_signal ~keeper_name:"alpha" second))
;;

let test_comment_visibility_refuses_a_non_eio_caller () =
  let comment = { (signal "post-comment") with
    kind = Masc.Board_dispatch.Board_comment_added
      { comment_id = comment_id "c-00000000000000000000000000000001"; parent_id = None } } in
  match A.candidate_parent_visibility_filter (candidate comment) with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "a non-Eio caller cannot read the Board parent"
;;

let test_every_candidate_kind_checks_the_stored_parent () =
  with_temp_base "board-attention-parent-kinds" @@ fun base_path ->
  let recipient_lookup = Masc.Recipient_lookup.make (fun candidate ->
    Ok (Result.to_option
      (Masc.Board.Agent_id.parse (Masc.Recipient_lookup.Candidate.to_string candidate)))) in
  Masc_test_deps.Board_attention_parent_fixture.with_source ~recipient_lookup
    ~base_path @@ fun () ->
  let public_id = Masc_test_deps.Board_attention_parent_fixture.post_id "public-parent" in
  let direct = match Masc.Board_dispatch.create_post ~author:"external-author"
      ~content:"@alpha retained Direct evidence" ~visibility:Masc.Board.Direct
      ~post_kind:Masc.Board.Human_post () with
    | Ok post -> post
    | Error error -> Alcotest.fail (Masc.Board.Post_publication_failure.to_string error) in
  let direct_id = Masc.Board.Post_id.to_string direct.id in
  let kinds post_id =
    [ Masc.Board_dispatch.Board_post_created
    ; Board_post_updated { content_updated_at = 42.0 }
    ; Board_comment_added
        { comment_id = comment_id "c-00000000000000000000000000000001"; parent_id = None }
    ; Board_reaction_changed
        { target_type = Masc.Board.Reaction_post; target_id = post_id
        ; user_id = "reactor"; emoji = "👍"; reacted = true }
    ; Board_vote_cast
        { target = Vote_on_post post_id; target_author = "external-author"
        ; voter = "voter"; direction = Masc.Board.Up }
    ] in
  List.iter (fun (post_id, expected) ->
    List.iter (fun kind ->
      let row = candidate { (signal post_id) with kind } in
      match A.candidate_parent_visibility_filter row with
      | Ok actual -> Alcotest.(check bool) "stored parent controls every kind" true
          (actual = expected)
      | Error detail -> Alcotest.fail detail) (kinds post_id))
    [public_id, A.Keep_discoverable_comment; direct_id, A.Skip_non_discoverable_comment]
;;

(* A purged keeper's Board attention ledgers go with it: a same-name successor
   must not inherit another keeper's Ready roots and quarantines. The plan
   names both ledgers, and the path the purge removes is the file [record]
   wrote. *)
let test_purge_removes_both_board_attention_ledgers () =
  let module Shutdown = Masc.Keeper_shutdown_types in
  let plan =
    Shutdown.dashboard_purge_artifact_plan
      ~keeper_name:"alpha"
      { Shutdown.requested_name = "alpha" }
  in
  Alcotest.(check bool)
    "plan removes the candidate ledger"
    true
    (List.exists (fun entry -> entry = Shutdown.Keeper_board_attention_candidates_artifact) plan);
  Alcotest.(check bool)
    "plan removes the partition ledger"
    true
    (List.exists (fun entry -> entry = Shutdown.Keeper_board_attention_partitions_artifact) plan);
  with_temp_base "board-attention-candidate-ledger-path" @@ fun base_path ->
  ignore (record ~base_path (candidate (signal "post-ledger-path")));
  Alcotest.(check bool)
    "the ledger path is the file record wrote"
    true
    (Sys.file_exists (A.ledger_path ~base_path ~keeper_name:"alpha"))
;;

let test_purge_invalidates_cached_candidates_and_retains_lock () =
  with_temp_base "board-attention-candidate-purge" @@ fun base_path ->
  let first = candidate (signal "purge-candidate-before") in
  ignore (record ~base_path first);
  ignore (ok "warm candidate cache" (A.load_candidates ~base_path ~keeper_name:"alpha"));
  let path = A.ledger_path ~base_path ~keeper_name:"alpha" in
  let lock_path = Fs_compat.private_jsonl_lock_path path in
  (match A.purge ~base_path ~keeper_name:"alpha" with
   | Ok () -> ()
   | Error detail -> Alcotest.failf "candidate purge failed: %s" detail);
  Alcotest.(check bool) "candidate data is gone" false (Sys.file_exists path);
  Alcotest.(check bool) "candidate stable lock remains" true (Sys.file_exists lock_path);
  Alcotest.(check (list string))
    "candidate cache is empty after purge"
    []
    (List.map (fun (candidate : A.candidate) -> candidate.candidate_id)
       (ok "load after candidate purge" (A.load_candidates ~base_path ~keeper_name:"alpha")));
  let successor = candidate (signal "purge-candidate-after") in
  ignore (record ~base_path successor);
  Alcotest.(check (list string))
    "same-name successor starts from an empty candidate ledger"
    [ successor.candidate_id ]
    (List.map (fun (candidate : A.candidate) -> candidate.candidate_id)
       (ok "load successor candidate" (A.load_candidates ~base_path ~keeper_name:"alpha")))
;;

(* A crash in the middle of an append leaves a final row with no newline.
   General reads refuse it; process-start recovery cuts it and the rows
   written before it stay readable. *)
let test_process_start_recovery_cuts_a_torn_tail () =
  with_temp_base "board-attention-candidate-torn-tail" @@ fun base_path ->
  let kept = candidate (signal "torn-tail-kept") in
  ignore (record ~base_path kept);
  let path = A.ledger_path ~base_path ~keeper_name:"alpha" in
  let channel = open_out_gen [ Open_append; Open_binary ] 0o600 path in
  output_string channel {|{"kind":|};
  close_out channel;
  (match A.load_candidates_with_rejections ~base_path ~keeper_name:"alpha" with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a general read accepted the torn tail");
  (match A.recover_for_process_start ~base_path ~keeper_name:"alpha" with
   | Ok () -> ()
   | Error detail -> Alcotest.failf "process-start recovery failed: %s" detail);
  Alcotest.(check (list string))
    "the row written before the crash is readable"
    [ kept.candidate_id ]
    (List.map (fun (candidate : A.candidate) -> candidate.candidate_id)
       (ok "load after recovery" (A.load_candidates ~base_path ~keeper_name:"alpha")));
  let next = candidate (signal "torn-tail-next") in
  ignore (record ~base_path next);
  Alcotest.(check (list string))
    "the ledger takes the next row"
    (List.sort String.compare [ kept.candidate_id; next.candidate_id ])
    (List.sort String.compare
       (List.map (fun (candidate : A.candidate) -> candidate.candidate_id)
          (ok "load after the next row" (A.load_candidates ~base_path ~keeper_name:"alpha"))))
;;

let test_edit_candidates_preserve_revision_identity () =
  with_temp_base "board-edit-candidates" @@ fun base_path ->
  let edited at =
    { (signal "post-edited") with
      kind = Masc.Board_dispatch.Board_post_updated { content_updated_at = at }
    }
  in
  let first = candidate (edited 10.0) in
  let persisted = record ~base_path first in
  let replay = candidate { (edited 10.0) with updated_at = Some 99.0 } in
  (match A.record ~base_path replay with
   | A.Duplicate existing ->
     Alcotest.(check bool) "same edit converges" true (existing = persisted)
   | _ -> Alcotest.fail "same edit was not deduplicated");
  let next = candidate (edited 20.0) in
  ignore (record ~base_path next);
  let loaded = ok "reload edits" (A.load_candidates ~base_path ~keeper_name:"alpha") in
  Alcotest.(check int) "different edits remain separate" 2 (List.length loaded);
  Alcotest.(check bool) "typed edit survives persistence" true
    (List.exists (fun item -> item.A.signal = next.signal) loaded);
  let invalid fields =
    match A.candidate_to_json first with
    | `Assoc candidate_fields ->
      let json = `Assoc (List.map (function
        | "signal", `Assoc signal_fields -> "signal", `Assoc (fields signal_fields)
        | field -> field) candidate_fields) in
      Alcotest.(check bool) "invalid edit coordinate rejected" true
        (Result.is_error (A.candidate_of_json json))
    | _ -> Alcotest.fail "candidate encoder did not emit an object"
  in
  invalid (List.remove_assoc "content_updated_at");
  invalid (fun fields -> ("content_updated_at", `Float nan)
    :: List.remove_assoc "content_updated_at" fields)
;;

let test_codec_rejects_malformed_comment_identity () =
  let valid = candidate (signal "post-record-validation") in
  let invalid_signal replacements =
    let replace fields =
      List.map
        (fun (key, value) ->
           key, Option.value ~default:value (List.assoc_opt key replacements))
        fields
    in
    match A.candidate_to_json valid with
    | `Assoc candidate_fields ->
      `Assoc
        (List.map
           (function
             | "signal", `Assoc signal_fields -> "signal", `Assoc (replace signal_fields)
             | field -> field)
           candidate_fields)
    | _ -> Alcotest.fail "candidate codec did not produce an object"
  in
  let expect_rejected label json =
    match A.candidate_of_json json with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail (label ^ " was decoded")
  in
  expect_rejected
    "comment signal without producer identity"
    (invalid_signal [ "kind", `String "comment_added" ]);
  expect_rejected
    "comment signal with a non-Board id"
    (invalid_signal
       [ "kind", `String "comment_added"; "comment_id", `String "comment-two" ]);
  expect_rejected
    "non-comment signal carrying comment identity"
    (invalid_signal
       [ "comment_id", `String "c-00000000000000000000000000000003" ])
;;

let test_pending_row_has_no_board_thread_history () =
  let pending = candidate (signal "post-no-history") in
  let status =
    match A.candidate_to_json pending with
    | `Assoc fields -> List.assoc "status" fields
    | _ -> Alcotest.fail "candidate codec did not produce an object"
  in
  Alcotest.(check bool)
    "pending row has no post or comments snapshot"
    true
    (status
     = `Assoc
         [ "kind", `String "pending"
         ; "last_delivery_failure", `Null
         ])
;;

let test_judgment_write_invariant_rejects_blank_provenance () =
  with_temp_base "board-attention-candidate-judgment-invariant" @@ fun base_path ->
  let persisted =
    record ~base_path (candidate (signal "post-judgment-invariant"))
  in
  let valid = judgment J.Not_relevant in
  let invalid_judgments = invalid_judgment_fixtures () in
  List.iter
    (fun (label, invalid) ->
       match A.record_judgment ~base_path persisted invalid with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail (label ^ " judgment was recorded"))
    invalid_judgments;
  let terminal = candidate (signal "post-consumed-invariant") in
  let invalid_terminal =
    { terminal with
      status =
        A.Consumed
          { resolution =
              A.Judged_and_delivered
                { judgment =
                    { valid with
                      verdict = { valid.verdict with rationale = " " }
                    }
                ; delivery = A.Not_relevant
                }
          ; consumed_at = 3.0
          }
    }
  in
  expect_record_error
    ~base_path
    "Consumed candidate with blank verdict"
    invalid_terminal;
  match (load_one ~base_path).status with
  | A.Pending { last_delivery_failure = None } -> ()
  | A.Pending { last_delivery_failure = Some _ }
  | A.Judged _
  | A.Judgment_failed _
  | A.Consumed _ ->
    Alcotest.fail "rejected judgment changed the durable Pending candidate"
;;

(* A cli-slot judgment carries no receipt, so the decoder must accept it
   without one -- and must still refuse the receipt keys, which would say an
   AGENT_CORE attempt happened when none did. *)
let test_cli_lane_slot_judgment_round_trips_without_a_receipt () =
  let judgment : A.judgment =
    { verdict = { J.decision = J.Relevant; rationale = "answered by a cli slot" }
    ; slot_id = "claude_code.claude-sonnet-5"
    ; source = A.Cli_lane_slot
    ; judged_at = 3.0
    }
  in
  (match A.judgment_of_yojson (A.judgment_to_yojson judgment) with
   | Error detail -> Alcotest.failf "cli judgment did not round-trip: %s" detail
   | Ok decoded ->
     Alcotest.(check string)
       "the answering client survives the round trip"
       judgment.slot_id
       decoded.slot_id;
     (match decoded.source with
      | A.Cli_lane_slot -> ()
      | A.Exact_attempt _ ->
        Alcotest.fail "a cli judgment decoded as an exact attempt"
      | A.Vendor_system_one _ ->
        Alcotest.fail "a cli judgment decoded as a vendor answer"));
  let with_receipt =
    match A.judgment_to_yojson judgment with
    | `Assoc fields ->
      `Assoc
        (List.map
           (function
             | "source", `Assoc source ->
               "source", `Assoc (source @ [ "call_id", `String "call-invented" ])
             | field -> field)
           fields)
    | other -> other
  in
  (match A.judgment_of_yojson with_receipt with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a cli source carrying a receipt key was accepted")
;;

(* A vendor judgment names the exact outbound request and the response that
   answered it. The decoder keeps those coordinates and refuses an incomplete
   source or an AGENT_CORE receipt key. *)
let test_vendor_judgment_round_trips_with_its_provenance () =
  let expected_digest = String.make 64 'a' in
  let judgment : A.judgment =
    { verdict = { J.decision = J.Not_relevant; rationale = "answered by a vendor" }
    ; slot_id = "jev-latest"
    ; source =
        A.Vendor_system_one
          { destination_uri = "https://api.typesafe.ai/v1/systemone"
          ; answering_model_id = "jev-latest"
          ; request_body_sha256 = expected_digest
          }
    ; judged_at = 4.0
    }
  in
  (match A.judgment_of_yojson (A.judgment_to_yojson judgment) with
   | Error detail -> Alcotest.failf "vendor judgment did not round-trip: %s" detail
   | Ok decoded ->
     (match decoded.source with
      | A.Vendor_system_one provenance ->
        Alcotest.(check string)
          "the destination survives the round trip"
          "https://api.typesafe.ai/v1/systemone"
          provenance.destination_uri;
        Alcotest.(check string)
          "the answering model survives the round trip"
          "jev-latest"
          provenance.answering_model_id;
        Alcotest.(check string)
          "the exact request digest survives the round trip"
          expected_digest
          provenance.request_body_sha256
      | A.Cli_lane_slot -> Alcotest.fail "a vendor judgment decoded as a cli slot"
      | A.Exact_attempt _ ->
        Alcotest.fail "a vendor judgment decoded as an exact attempt"));
  let with_source source =
    match A.judgment_to_yojson judgment with
    | `Assoc fields ->
      `Assoc
        (List.map
           (function
             | "source", _ -> "source", source
             | field -> field)
           fields)
    | other -> other
  in
  List.iter
    (fun (label, source) ->
       match A.judgment_of_yojson (with_source source) with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail (label ^ " was accepted"))
    [ ( "a vendor source carrying a receipt key"
      , `Assoc
          [ "kind", `String "vendor_system_one"
          ; "endpoint", `String "https://api.typesafe.ai/v1/systemone"
          ; "model", `String "jev-latest"
          ; "request_body_sha256", `String expected_digest
          ; "call_id", `String "call-invented"
          ] )
    ; ( "an incomplete vendor source"
      , `Assoc [ "kind", `String "vendor_system_one" ] )
    ]
;;

let test_direct_judgment_decoder_enforces_invariant () =
  List.iter
    (fun (label, invalid) ->
       match A.judgment_of_yojson (A.judgment_to_yojson invalid) with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail (label ^ " was accepted by judgment decoder"))
    (invalid_judgment_fixtures ())
;;

let test_non_finite_lifecycle_times_are_rejected () =
  with_temp_base "board-attention-candidate-finite-times" @@ fun base_path ->
  let valid = candidate (signal "post-finite-times") in
  expect_record_error
    ~base_path
    "NaN recorded_at"
    { valid with recorded_at = Float.nan };
  let infinite_failure : A.delivery_failure =
    { kind = A.Durable_delivery_unavailable
    ; detail = "injected non-finite failure time"
    ; failed_at = Float.infinity
    }
  in
  expect_record_error
    ~base_path
    "infinite delivery failed_at"
    { valid with
      status =
        A.Pending
          { last_delivery_failure = Some infinite_failure }
    };
  expect_record_error
    ~base_path
    "negative-infinite consumed_at"
    { valid with
      status =
        A.Consumed
          { resolution = A.Judged_and_delivered { judgment = judgment J.Not_relevant; delivery = A.Not_relevant }
          ; consumed_at = Float.neg_infinity
          }
    };
  Alcotest.(check int)
    "non-finite records did not poison the ledger"
    0
    (ok
       "load after rejected non-finite records"
       (A.load_candidates ~base_path ~keeper_name:valid.keeper_name)
     |> List.length);
  ignore (record ~base_path valid : A.candidate);
  let ledger_path =
    Filename.concat
      (Filename.concat
         (Common.masc_dir_from_base_path ~base_path)
         "board_attention_candidates")
      "alpha.jsonl"
  in
  let non_finite_row =
    render_row_with_non_finite
      ~field:"recorded_at"
      ~literal:"Infinity"
      (A.candidate_to_json valid)
  in
  replace_ledger_bytes ledger_path (non_finite_row ^ "\n");
  (* The row must never become a candidate. It no longer fails the whole read —
     one bad row used to stop the lane and block the compaction that removes it
     — so the reason is asserted where it is now carried, in the rejection
     list. *)
  (match
     A.load_candidates_with_rejections ~base_path ~keeper_name:valid.keeper_name
   with
   | Error detail -> Alcotest.failf "reader failed instead of rejecting a row: %s" detail
   | Ok (candidates, rejected) ->
     Alcotest.(check int)
       "non-finite row is not loaded"
       0
       (List.length candidates);
     (match rejected with
      | [ (_, detail) ] ->
        let expected = "board attention candidate.recorded_at must be finite" in
        if not (String.ends_with ~suffix:expected detail)
        then
          Alcotest.failf
            "non-finite durable candidate returned the wrong reader error: %s"
            detail
      | rejected ->
        Alcotest.failf
          "expected exactly one rejected row, got %d"
          (List.length rejected)));
  match A.load_candidates ~base_path ~keeper_name:valid.keeper_name with
  | Error detail -> Alcotest.failf "load_candidates failed on a skippable row: %s" detail
  | Ok candidates ->
    Alcotest.(check int)
      "load accepted no non-finite candidate"
      0
      (List.length candidates)
;;

let test_non_finite_current_signal_is_rejected () =
  with_temp_base "board-attention-candidate-signal-finite" @@ fun base_path ->
  let base = candidate (signal "post-signal-finite") in
  let at_signal value =
    (* [candidate] derives candidate_id by serializing the signal, which yojson 3
       refuses to do for a non-finite float. Hash a finite placeholder and inject
       the value afterwards: the stored record, not the id, is under test. *)
    let placeholder = { (signal "post-signal-finite") with updated_at = Some 0.0 } in
    let candidate = candidate placeholder in
    let source = { candidate.signal with updated_at = Some value } in
    { candidate with signal = source }
  in
  let locations =
    [ ( "signal.updated_at"
      , Some
          "invalid Board attention candidate: candidate.signal.updated_at must \
           be finite"
      , at_signal )
    ]
  in
  let non_finite_values =
    [ "NaN", Float.nan
    ; "+Infinity", Float.infinity
    ; "-Infinity", Float.neg_infinity
    ]
  in
  List.iter
    (fun (location, expected_detail, make_candidate) ->
       List.iter
         (fun (number, value) ->
            expect_record_error
              ?expected_detail
              ~base_path
              (number ^ " at " ^ location)
              (make_candidate value))
         non_finite_values)
    locations;
  Alcotest.(check int)
    "non-finite signal fixtures left no durable row"
    0
    (ok
       "load after rejected request fixtures"
       (A.load_candidates ~base_path ~keeper_name:base.keeper_name)
     |> List.length)
;;

let test_finite_numeric_boundary_is_persisted () =
  with_temp_base "board-attention-candidate-finite-boundary" @@ fun base_path ->
  let signal =
    { (signal "post-finite-boundary") with
      updated_at = Some Float.max_float
    }
  in
  let original = candidate signal in
  let persisted = record ~base_path original in
  Alcotest.(check bool)
    "largest finite magnitudes round-trip"
    true
    (load_one ~base_path = persisted)
;;

let test_record_dedupes_exact_identity_and_rejects_conflict () =
  with_temp_base "board-attention-candidate-record" @@ fun base_path ->
  let original = candidate (signal "post-record") in
  let persisted = record ~base_path original in
  (match A.record ~base_path original with
   | A.Duplicate duplicate ->
     Alcotest.(check bool) "exact duplicate" true (duplicate = persisted)
   | A.Recorded _ | A.Record_error _ -> Alcotest.fail "exact duplicate was not deduped");
  (* #28607 regression: the backlog scanner re-synthesizes the same post's
     [Board_post_created] signal with a moved [updated_at]/[content] every
     cycle. Under the typed event identity (keeper, kind, post_id) that
     re-mint must converge to the already-persisted candidate instead of
     minting a fresh one (68 candidates = 68 model judgments for one post). *)
  (* Both volatile axes drift on a real re-scan: a comment bumps the post's
     updated_at, and edits change content. The fixture must move both or a
     hash that quietly re-admits one of them survives this test. *)
  let rescanned =
    candidate
      (signal ~content:"different evidence" ~updated_at:99.5 "post-record")
  in
  (match A.record ~base_path rescanned with
   | A.Duplicate duplicate ->
     Alcotest.(check bool) "re-scan converges to original" true (duplicate = persisted)
   | A.Recorded _ -> Alcotest.fail "re-scanned post minted a second candidate"
   | A.Record_error _ -> Alcotest.fail "re-scanned post was rejected");
  let conflicting =
    { original with signal = signal "post-other" }
  in
  (match A.record ~base_path conflicting with
   | A.Record_error _ -> ()
   | A.Recorded _ | A.Duplicate _ -> Alcotest.fail "identity conflict was accepted");
  Alcotest.(check bool) "conflict preserved original" true (load_one ~base_path = original)
;;

(* A rejected record is still evidence of an obligation. Valid candidates
   remain usable, while writes preserve the original bytes even when ordinary
   decoded-row compaction would otherwise run. *)
let test_unreadable_row_does_not_hide_the_rest () =
  with_temp_base "board-attention-candidate-partial-read" @@ fun base_path ->
  let persisted = record ~base_path (candidate (signal "post-partial")) in
  let path =
    Filename.concat
      (Filename.concat
         (Filename.concat base_path ".masc")
         "board_attention_candidates")
      "alpha.jsonl"
  in
  let good = In_channel.with_open_bin path In_channel.input_all in
  let unsupported =
    match A.candidate_to_json persisted with
    | `Assoc fields -> `Assoc (("schema_version", `Int (-1)) :: List.remove_assoc "schema_version" fields)
    | _ -> Alcotest.fail "candidate fixture is not an object"
  in
  let rejected = "{not-json}\n" ^ Yojson.Safe.to_string unsupported ^ "\n" in
  let original = rejected ^ String.concat "" (List.init 5 (fun _ -> good)) in
  replace_ledger_bytes path original;
  let loaded, rejections = ok "read rejected evidence"
      (A.load_candidates_with_rejections ~base_path ~keeper_name:"alpha") in
  Alcotest.(check bool) "readable candidate survives" true (loaded = [ persisted ]);
  Alcotest.(check int) "both rejected rows remain visible" 2 (List.length rejections);
  let second = record ~base_path (candidate (signal "post-partial-second")) in
  let third = record ~base_path (candidate (signal "post-partial-third")) in
  let after = In_channel.with_open_bin path In_channel.input_all in
  Alcotest.(check bool) "writes preserve every original byte" true
    (String.starts_with ~prefix:original after);
  let loaded, rejections = ok "reload rejected evidence after writes"
      (A.load_candidates_with_rejections ~base_path ~keeper_name:"alpha") in
  Alcotest.(check bool) "new valid candidates remain usable" true
    (loaded = [ persisted; second; third ]);
  Alcotest.(check int) "writes do not erase rejected obligations" 2
    (List.length rejections)
;;

(* A candidate whose only row the decoder refuses is not known to be gone:
   the refused row may still hold it. Delivery answers that as a value, writes
   nothing, and a repaired ledger delivers the same request (#38068). *)
let test_delivery_behind_an_unreadable_row_is_not_absence () =
  with_temp_base "board-attention-candidate-delivery-unreadable" @@ fun base_path ->
  Masc_test_deps.Board_attention_parent_fixture.with_source ~base_path @@ fun () ->
  let post_id =
    Masc_test_deps.Board_attention_parent_fixture.post_id "post-unreadable-delivery"
  in
  let persisted = record ~base_path (candidate (signal post_id)) in
  let path = ledger_path ~base_path in
  let readable = In_channel.with_open_bin path In_channel.input_all in
  let unreadable = "{not-json}\n" in
  replace_ledger_bytes path unreadable;
  let deliver () =
    A.apply_judgment_and_deliver
      ~base_path
      ~keeper_name:persisted.keeper_name
      ~candidate_id:persisted.candidate_id
      ~judgment:(judgment J.Relevant)
  in
  (match deliver () with
   | Ok (A.Candidate_unreadable { rejected_rows }) ->
     Alcotest.(check int) "the refused row is counted" 1 rejected_rows
   | Ok A.Candidate_absent ->
     Alcotest.fail "a candidate behind a refused row was reported absent"
   | Ok (A.Delivered _) -> Alcotest.fail "an unreadable candidate was delivered"
   | Ok (A.Delivery_held failure) -> Alcotest.fail failure.detail
   | Ok (A.Judgment_conflict _) ->
     Alcotest.fail "an unreadable candidate reported a judgment conflict"
   | Error detail ->
     Alcotest.failf "the unreadable candidate was not returned as a value: %s" detail);
  Alcotest.(check string)
    "nothing was written behind the refused row"
    unreadable
    (In_channel.with_open_bin path In_channel.input_all);
  replace_ledger_bytes path readable;
  let consumed = delivered "deliver after repair" (deliver ()) in
  match consumed.status with
  | A.Consumed _ -> ()
  | A.Pending _ | A.Judged _ | A.Judgment_failed _ ->
    Alcotest.fail "the repaired candidate did not reach Consumed"
;;

let test_record_requests_worker_without_invoking_judgment () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  with_temp_base "board-attention-candidate-wake" @@ fun base_path ->
  let registration =
    ok "register worker" (Wake.register ~sw ~base_path ~keeper_name:"alpha")
  in
  let original = candidate (signal "post-wake") in
  let accepted =
    Domain.spawn (fun () -> A.record_and_wake ~base_path original)
    |> Domain.join
    |> ok "record and wake"
  in
  (match accepted with
   | { A.persistence = A.Candidate_recorded
     ; wake = A.Judgment_worker_requested Wake.Signaled
     ; candidate = persisted
     } ->
     (match persisted.status with
      | A.Pending { last_delivery_failure = None } -> ()
      | A.Pending { last_delivery_failure = Some _ }
      | A.Judged _
      | A.Consumed _
      | A.Judgment_failed _ ->
        Alcotest.fail "producer performed judgment work")
   | _ -> Alcotest.fail "candidate returned the wrong worker-wake acceptance");
  match Wake.await registration with
  | Wake.Wake -> ()
  | Wake.Registration_closed -> Alcotest.fail "worker registration closed"
;;

let test_not_relevant_delivery_is_idempotent () =
  with_temp_base "board-attention-candidate-not-relevant" @@ fun base_path ->
  let persisted = record ~base_path (candidate (signal "post-not-relevant")) in
  let verdict = judgment J.Not_relevant in
  ignore
    (recorded "record judgment" (A.record_judgment ~base_path persisted verdict)
      : A.candidate);
  (* [persisted] still says Pending, so this refusal is the comparison the
     ledger lock makes against the row written above. *)
  (match
     A.record_judgment
       ~base_path
       persisted
       (judgment J.Relevant)
   with
   | Ok (A.Judgment_refused { recorded }) ->
     Alcotest.(check bool)
       "the refusal carries the judgment on record"
       true
       (recorded = verdict)
   | Ok (A.Judgment_on_record _) ->
     Alcotest.fail "conflicting durable judgment was accepted"
   | Error detail ->
     Alcotest.failf "the refusal was not returned as a value: %s" detail);
  let consumed =
    delivered
      "apply judgment"
      (A.apply_judgment_and_deliver
         ~base_path
         ~keeper_name:persisted.keeper_name
         ~candidate_id:persisted.candidate_id
         ~judgment:verdict)
  in
  (match consumed.status with
   | A.Consumed { resolution = A.Judged_and_delivered { delivery = A.Not_relevant; _ }; _ } -> ()
   | A.Pending _ | A.Judged _ | A.Consumed _ | A.Judgment_failed _ ->
     Alcotest.fail "not-relevant judgment did not reach Consumed");
  let replayed =
    delivered
      "replay judgment"
      (A.apply_judgment_and_deliver
         ~base_path
         ~keeper_name:persisted.keeper_name
         ~candidate_id:persisted.candidate_id
         ~judgment:verdict)
  in
  Alcotest.(check bool) "terminal replay is idempotent" true (replayed = consumed);
  let conflicting = judgment J.Relevant in
  (match
     A.apply_judgment_and_deliver
       ~base_path
       ~keeper_name:persisted.keeper_name
       ~candidate_id:persisted.candidate_id
       ~judgment:conflicting
   with
   | Ok (A.Delivery_held failure) -> Alcotest.fail failure.detail
   | Ok (A.Judgment_conflict { recorded; offered }) ->
     Alcotest.(check bool)
       "the conflict carries the judgment on record"
       true
       (recorded = verdict);
     Alcotest.(check bool)
       "the conflict carries the refused judgment"
       true
       (offered = conflicting)
   | Ok (A.Delivered _) ->
     Alcotest.fail "conflicting terminal judgment was accepted"
   | Ok A.Candidate_absent ->
     Alcotest.fail "the consumed candidate was reported absent"
   | Ok (A.Candidate_unreadable _) ->
     Alcotest.fail "the consumed candidate was reported unreadable"
   | Error detail ->
     Alcotest.failf "the conflict was not returned as a value: %s" detail);
  Alcotest.(check bool)
    "a refused judgment leaves the candidate as it was"
    true
    (load_one ~base_path = consumed)
;;

let test_relevant_delivery_uses_exact_candidate_identity () =
  with_temp_base "board-attention-candidate-relevant" @@ fun base_path ->
  Masc_test_deps.Board_attention_parent_fixture.with_source ~base_path @@ fun () ->
  let post_id = Masc_test_deps.Board_attention_parent_fixture.post_id "post-relevant" in
  let persisted = record ~base_path (candidate (signal post_id)) in
  let consumed =
    delivered
      "apply relevant judgment"
      (A.apply_judgment_and_deliver
         ~base_path
         ~keeper_name:persisted.keeper_name
         ~candidate_id:persisted.candidate_id
         ~judgment:(judgment J.Relevant))
  in
  (match consumed.status with
   | A.Consumed { resolution = A.Judged_and_delivered { delivery = A.Enqueued_to_keeper_lane; _ }; _ } -> ()
   | A.Pending _ | A.Judged _ | A.Consumed _ | A.Judgment_failed _ ->
     Alcotest.fail "relevant judgment consumed without durable enqueue");
  match
    Event_queue_persistence.load
      ~base_path
      ~keeper_name:persisted.keeper_name
    |> Event_queue.to_list
  with
  | [ { payload = Event_queue.Board_attention attention; _ } ] ->
    Alcotest.(check string)
      "exact candidate delivery identity"
      persisted.candidate_id
      attention.candidate_id
  | _ -> Alcotest.fail "relevant judgment did not enqueue one Board_attention event"
;;

let only_selection ~base_path =
  match ok "select candidate" (Event_queue_persistence.pending_selections_result
                                 ~base_path ~keeper_name:"alpha") with
  | [ row ] -> row
  | _ -> Alcotest.fail "expected one Board event"
;;

let check_empty_queue ~base_path =
  Alcotest.(check int) "no duplicate row" 0
    (Event_queue_persistence.load ~base_path ~keeper_name:"alpha" |> Event_queue.length)
;;

let test_failed_delivery_ack_before_consumption () =
  with_temp_base "board-failure-ack" @@ fun base_path ->
  Masc_test_deps.Board_attention_parent_fixture.with_source ~base_path @@ fun () ->
  let post = Masc_test_deps.Board_attention_parent_fixture.post_id "failure-ack" in
  let persisted = record ~base_path (candidate (signal post)) in
  let failed = ok "record failure" (A.record_judgment_failure ~base_path ~candidate:persisted
                                      (judgment_failure ())) in
  let deliver () =
    match failed.status with
    | A.Judgment_failed state -> ok "deliver failure" (A.consume_failed ~base_path failed state)
    | _ -> Alcotest.fail "failure did not reach ledger" in
  (match deliver () with
   | A.Failure_consumed { wake = Some _; _ } -> ()
   | _ -> Alcotest.fail "failure did not reach the queue");
  (* Restore just the producer's pre-consumption row. The Keeper can
     observe and ACK the queue even if that last write failed. *)
  write_ledger_rows ~base_path [ A.candidate_to_json failed ];
  ok "ack prior delivery" (Event_queue_persistence.ack_pending_result ~base_path
    ~keeper_name:"alpha" ~selection:(only_selection ~base_path) ());
  (match deliver () with
   | A.Failure_consumed { candidate = { status = A.Consumed _; _ }; wake = None } -> ()
   | _ -> Alcotest.fail "restored failure requested a wake or remained unconsumed");
  check_empty_queue ~base_path
;;

let test_displaced_legacy_transition () =
  with_temp_base "board-ledger-upgrade" @@ fun base_path ->
  Masc_test_deps.Board_attention_parent_fixture.with_source ~base_path @@ fun () ->
  let module Store = Event_queue_persistence in
  let module Registry = Masc.Keeper_registry_event_queue in
  let module Ledger = Masc.Keeper_reaction_ledger in
  let keeper_name = "alpha" in
  let post = Masc_test_deps.Board_attention_parent_fixture.post_id "before-upgrade" in
  let persisted = record ~base_path (candidate (signal post)) in
  let candidate_id = persisted.candidate_id in
  let judgment = judgment J.Relevant in
  let judged = recorded "judged" (A.record_judgment ~base_path persisted judgment) in
  let deliver () = delivered "deliver judged"
      (A.apply_judgment_and_deliver ~base_path ~keeper_name ~candidate_id ~judgment) in
  ignore (deliver () : A.candidate);
  write_ledger_rows ~base_path [ A.candidate_to_json judged ];
  let cancel id =
    let selection = only_selection ~base_path in
    let cancellation : Store.accepted_cancellation =
      { source = selection.source; source_incarnation = selection.admitted_revision;
        operator_operation_id = id; reason = "legacy cancellation" } in
    let receipt =
      match ok "cancel" (Store.cancel_pending_accepted_result
                           ~base_path ~keeper_name ~applied_at:1700000000. ~cancellation ()) with
      | Store.Transition_applied receipt -> receipt
      | _ -> Alcotest.fail "expected a fresh cancellation" in
    ok "project actual reaction" (Ledger.project_event_queue_transition_outbox_result
        ~base_path ~keeper_name ~expected_transition_id:receipt.transition_id);
    selection.source in
  let first = cancel "cancel-first" in
  let other = match first.payload with
    | Event_queue.Board_attention attention ->
      { first with payload = Board_attention { attention with candidate_id = "other" } }
    | _ -> Alcotest.fail "expected Board attention" in
  let enqueue id = Registry.enqueue_if_missing_durable_result ~event_id:id ~base_path keeper_name in
  (match enqueue "other" other with
   | Registry.Enqueued -> ()
   | _ -> Alcotest.fail "post id suppressed another candidate");
  ignore (cancel "cancel-other" : Event_queue.stimulus);
  let owner = Store.resolve_owner_identity ~base_path ~keeper_name
              |> Result.map_error Store.owner_identity_error_to_string |> ok "resolve owner" in
  let marker = Store.For_testing.board_receipt_path owner ~candidate_id in
  (* A pre-upgrade producer left only its canonical reaction behind. *)
  Unix.unlink marker;
  Store.For_testing.reset_snapshot_cache_for_testing ();
  (match enqueue candidate_id {first with post_id = "different-post"} with
   | Registry.Identity_conflict _ -> ()
   | _ -> Alcotest.fail "the legacy receipt certified changed input");
  (match (deliver ()).status with
   | A.Consumed { resolution = A.Judged_and_delivered {delivery = A.Enqueued_to_keeper_lane; _}; _ } -> ()
   | _ -> Alcotest.fail "replay did not finish the original consumption");
  Alcotest.(check bool) "receipt imported" true (Sys.file_exists marker);
  check_empty_queue ~base_path
;;

let ledger_rows ~base_path =
  In_channel.with_open_bin (ledger_path ~base_path) In_channel.input_all
  |> String.split_on_char '\n'
  |> List.filter (fun line -> not (String.equal (String.trim line) ""))
;;

(* RFC main-domain-scheduler-latency §8 P4a: an update appends the rows it
   changes after the store's end. The bytes already on disk stay in place. *)
let test_update_appends_after_existing_rows () =
  with_temp_base "board-attention-candidate-append" @@ fun base_path ->
  let first = record ~base_path (candidate (signal "append-first")) in
  let before = In_channel.with_open_bin (ledger_path ~base_path) In_channel.input_all in
  let second = record ~base_path (candidate (signal "append-second")) in
  let after = In_channel.with_open_bin (ledger_path ~base_path) In_channel.input_all in
  let before_length = String.length before in
  Alcotest.(check bool)
    "second write kept the first row's bytes in place"
    true
    (String.length after > before_length
     && String.equal (String.sub after 0 before_length) before);
  Alcotest.(check int) "two rows on disk" 2 (List.length (ledger_rows ~base_path));
  Alcotest.(check bool)
    "reader answers in first-index order"
    true
    (ok "load" (A.load_candidates ~base_path ~keeper_name:"alpha") = [ first; second ])
;;

(* Dead rows stay bounded: once the decoded rows exceed twice the live set,
   the next write rewrites the store as the latest set. The reader's answer
   is the same before and after the rewrite. *)
let test_write_compacts_when_dead_rows_exceed_the_bound () =
  with_temp_base "board-attention-candidate-compaction" @@ fun base_path ->
  let first = record ~base_path (candidate (signal "compact-first")) in
  (* Five rows for one id: one live, four dead. Written behind the cache so
     the next access must notice the store changed. *)
  write_ledger_rows ~base_path (List.init 5 (fun _ -> A.candidate_to_json first));
  Alcotest.(check bool)
    "reader sees the replaced store"
    true
    (ok "load" (A.load_candidates ~base_path ~keeper_name:"alpha") = [ first ]);
  let second = record ~base_path (candidate (signal "compact-second")) in
  Alcotest.(check int)
    "six decoded rows for two live exceed the bound, so the write rewrote the store"
    2
    (List.length (ledger_rows ~base_path));
  Alcotest.(check bool)
    "reader answers the latest set in first-index order"
    true
    (ok "load" (A.load_candidates ~base_path ~keeper_name:"alpha") = [ first; second ]);
  let third = record ~base_path (candidate (signal "compact-third")) in
  Alcotest.(check int)
    "three decoded rows for three live are within the bound, so the write appended"
    3
    (List.length (ledger_rows ~base_path));
  Alcotest.(check bool)
    "reader after the append"
    true
    (ok "load" (A.load_candidates ~base_path ~keeper_name:"alpha")
     = [ first; second; third ])
;;

(* A store replaced behind the cache (another process, or a test fixture) is
   read again in full; the cached cursor no longer names the file's end. *)
let test_replaced_store_is_reread_and_appended_after () =
  with_temp_base "board-attention-candidate-replaced" @@ fun base_path ->
  let original = record ~base_path (candidate (signal "replaced-original")) in
  Alcotest.(check bool)
    "cached read"
    true
    (ok "load" (A.load_candidates ~base_path ~keeper_name:"alpha") = [ original ]);
  let replacement_a = candidate (signal "replaced-a") in
  let replacement_b = candidate (signal "replaced-b") in
  write_ledger_rows
    ~base_path
    [ A.candidate_to_json replacement_a; A.candidate_to_json replacement_b ];
  Alcotest.(check bool)
    "reader sees the replacement, not the cache"
    true
    (ok "load" (A.load_candidates ~base_path ~keeper_name:"alpha")
     = [ replacement_a; replacement_b ]);
  let appended = record ~base_path (candidate (signal "replaced-appended")) in
  Alcotest.(check bool)
    "write appended after the replacement"
    true
    (ok "load" (A.load_candidates ~base_path ~keeper_name:"alpha")
     = [ replacement_a; replacement_b; appended ]);
  Alcotest.(check int) "three rows on disk" 3 (List.length (ledger_rows ~base_path))
;;

(* #33322. The ledger lock is held across the store transaction, and from an
   Eio fiber that transaction runs its Unix I/O in a systhread, so the holder
   yields while locked. A second fiber on the same domain that reads or writes
   the same ledger meanwhile must wait for it. With a Stdlib mutex the second
   fiber re-locked the domain's own mutex and got
   [Sys_error "Mutex.lock: Resource deadlock avoided"]; on 2026-09-05 four
   keepers each lost a turn to that in the first five seconds after boot. *)
let test_fibers_on_one_domain_share_the_ledger_lock () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.on_release sw Fs_compat.clear_fs;
  with_temp_base "board-attention-candidate-fibers" @@ fun base_path ->
  let first = record ~base_path (candidate (signal "fibers-first")) in
  let read_answers = ref [] in
  Eio.Fiber.all
    [ (fun () ->
        List.iter
          (fun i ->
             ignore
               (record ~base_path (candidate (signal (Printf.sprintf "fibers-write-%d" i)))))
          [ 1; 2; 3 ])
    ; (fun () ->
        List.iter
          (fun _ ->
             read_answers
             := ok "load while a writer holds the ledger"
                  (A.load_candidates ~base_path ~keeper_name:"alpha")
                :: !read_answers;
             Eio.Fiber.yield ())
          [ 1; 2; 3 ])
    ];
  let final = ok "load" (A.load_candidates ~base_path ~keeper_name:"alpha") in
  Alcotest.(check int) "every write landed" 4 (List.length final);
  Alcotest.(check bool)
    "the first candidate is still first"
    true
    (match final with
     | head :: _ -> head = first
     | [] -> false);
  Alcotest.(check int) "every read answered" 3 (List.length !read_answers);
  Alcotest.(check bool)
    "every read answered candidates that are in the final ledger"
    true
    (List.for_all
       (fun answer -> List.for_all (fun c -> List.mem c final) answer)
       !read_answers)
;;

(* A comment's replay coordinate pairs its creation time with the parent post
   id, as signal_after_cursor does. At an equal timestamp the parent post
   decides: a comment on a post after the cursor stays even when its own
   comment id sorts before the cursor's post id. *)
let test_prune_compares_comment_by_parent_post_id () =
  with_temp_base "board-attention-candidate-prune-comment" @@ fun base_path ->
  let consumed_comment ~post_id =
    let base = signal post_id in
    let comment_signal =
      { base with
        updated_at = Some 10.0
      ; kind =
          Masc.Board_dispatch.Board_comment_added
            { comment_id = comment_id "c-00000000000000000000000000000001"
            ; parent_id = None
            }
      }
    in
    { (candidate comment_signal) with
      status =
        A.Consumed
          { resolution = A.Judged_and_delivered { judgment = judgment J.Not_relevant; delivery = A.Not_relevant }
          ; consumed_at = 11.0
          }
    }
  in
  let behind = consumed_comment ~post_id:"post-a" in
  let ahead = consumed_comment ~post_id:"post-z" in
  List.iter (fun one -> ignore (record ~base_path one : A.candidate)) [ behind; ahead ];
  Alcotest.(check int)
    "only the comment whose parent post is at or before the cursor is pruned"
    1
    (ok
       "prune"
       (A.prune_consumed_behind_cursor ~base_path ~keeper_name:"alpha" ~open_partition_candidates:[] (10.0, Some "post-m")));
  Alcotest.(check bool)
    "the comment on the later post survives"
    true
    (ok "load" (A.load_candidates ~base_path ~keeper_name:"alpha") = [ ahead ])
;;

(* #41422: the prune is the replay gate mirrored — it removes a Consumed row
   exactly when the replay gate (signal_after_cursor's strict token compare)
   can never re-mint its signal: post_created with its creation coordinate,
   comments with the comment's creation coordinate, at or before the
   cursor. Ahead of the cursor, without a replay coordinate (reactions,
   votes), and in every non-terminal status the row stays. The rewrite
   happens even below the append-vs-rewrite compaction bound, and a
   rejected row blocks it. *)
let test_prune_consumed_behind_cursor () =
  with_temp_base "board-attention-candidate-prune" @@ fun base_path ->
  let consumed ~post_id ~ts status =
    let signal = { (signal post_id) with updated_at = Some ts } in
    { (candidate signal) with status }
  in
  let judged = judgment J.Not_relevant in
  let behind =
    consumed
      ~post_id:"prune-behind"
      ~ts:10.0
      (A.Consumed
         { resolution = A.Judged_and_delivered { judgment = judged; delivery = A.Not_relevant }
         ; consumed_at = 11.0
         })
  in
  let ahead =
    consumed
      ~post_id:"prune-ahead"
      ~ts:99.0
      (A.Consumed
         { resolution = A.Judged_and_delivered { judgment = judged; delivery = A.Not_relevant }
         ; consumed_at = 100.0
         })
  in
  let pending = candidate (signal "prune-pending") in
  let without_coordinate =
    let base = signal "prune-vote" in
    let vote_signal =
      { base with
        kind =
          Masc.Board_dispatch.Board_vote_cast
            { target = Masc.Board_dispatch.Vote_on_post "prune-vote"
            ; target_author = "external-author"
            ; voter = "external-author"
            ; direction = Masc.Board.Up
            }
      }
    in
    { (candidate vote_signal) with
      status =
        A.Consumed
          { resolution = A.Judged_and_delivered { judgment = judged; delivery = A.Not_relevant }
          ; consumed_at = 11.0
          }
    }
  in
  List.iter
    (fun one -> ignore (record ~base_path one : A.candidate))
    [ behind; ahead; pending; without_coordinate ];
  Alcotest.(check int)
    "a consumed row whose partition is still open stays"
    0
    (ok
       "prune with the row's partition open"
       (A.prune_consumed_behind_cursor
          ~base_path
          ~keeper_name:"alpha"
          ~open_partition_candidates:[ behind.candidate_id ]
          (50.0, None)));
  let pruned =
    ok "prune behind cursor" (A.prune_consumed_behind_cursor ~base_path ~keeper_name:"alpha" ~open_partition_candidates:[] (50.0, None))
  in
  Alcotest.(check int) "one consumed row behind the cursor was pruned" 1 pruned;
  let survivors =
    ok "load after prune" (A.load_candidates ~base_path ~keeper_name:"alpha")
  in
  Alcotest.(check bool)
    "ahead, pending, and coordinate-less rows survive"
    true
    (survivors = [ ahead; pending; without_coordinate ]);
  Alcotest.(check int)
    "the prune rewrote the store even below the compaction bound"
    3
    (List.length (ledger_rows ~base_path));
  Alcotest.(check int)
    "pruning again changes nothing"
    0
    (ok "idempotent prune" (A.prune_consumed_behind_cursor ~base_path ~keeper_name:"alpha" ~open_partition_candidates:[] (50.0, None)))
;;

let test_actual_write_metadata_preserves_the_store_result () =
  with_temp_base "board_candidate_source" (fun base_path ->
    let module Change = Masc.Keeper_board_attention_change in
    let changes = ref [] in
    let unsubscribe = Change.subscribe (fun change -> changes := change :: !changes) in
    let unsubscribe_failure = Change.subscribe (fun _ -> raise Exit) in
    Fun.protect ~finally:(fun () -> unsubscribe_failure (); unsubscribe ()) (fun () ->
      let row = candidate (signal "source-owner-post") in
      (match A.record ~base_path row with
       | A.Recorded _ -> ()
       | Duplicate _ -> Alcotest.fail "new source row was a duplicate"
       | Record_error detail -> Alcotest.fail detail);
      (match !changes with
       | [change] ->
           Alcotest.(check string) "the actual write captures its original canonical root"
             (Fs_compat.realpath_lenient (Common.masc_dir_from_base_path ~base_path)) change.canonical_masc_root;
           Alcotest.(check string) "the actual Keeper owns the source" "alpha" change.keeper_name;
           (match change.source with Candidate -> () | Partition -> Alcotest.fail "wrong ledger source")
       | [] | _ :: _ :: _ -> Alcotest.fail "actual append did not notify once");
      Alcotest.(check int) "listener failure cannot undo the original durable append" 1
        (List.length (ok "read actual source row" (A.load_candidates ~base_path ~keeper_name:"alpha")));
      (match A.record ~base_path row with
       | Duplicate _ -> ()
       | Recorded _ -> Alcotest.fail "duplicate appended again"
       | Record_error detail -> Alcotest.fail detail);
      Alcotest.(check int) "an unchanged duplicate has no publication attempt" 1 (List.length !changes);
      (match A.record ~base_path {row with recorded_at = nan} with
       | Record_error _ -> () | Recorded _ | Duplicate _ -> Alcotest.fail "invalid source row was accepted");
      Alcotest.(check int) "rejected validation has no publication attempt" 1 (List.length !changes);
      ignore (ok "purge actual source" (A.purge ~base_path ~keeper_name:"alpha"));
      Alcotest.(check int) "actual purge also notifies the source owner" 2 (List.length !changes);
      Alcotest.(check int) "purged original source is empty" 0
        (List.length (ok "read purged source" (A.load_candidates ~base_path ~keeper_name:"alpha")))))
;;

let test_stat_fast_path_detects_external_mutations_and_fails_closed () =
  with_temp_base "board-attention-candidate-stat-fastpath" @@ fun base_path ->
  let path = ledger_path ~base_path in
  let lock_path = Fs_compat.private_jsonl_lock_path path in
  (* 1. Missing ledger: warm cache then re-read unchanged. *)
  Alcotest.(check (list string))
    "missing ledger initially empty"
    []
    (List.map (fun (c : A.candidate) -> c.candidate_id)
       (ok "cold missing load" (A.load_candidates ~base_path ~keeper_name:"alpha")));
  Alcotest.(check (list string))
    "warm missing load stays empty"
    []
    (List.map (fun (c : A.candidate) -> c.candidate_id)
       (ok "warm missing load" (A.load_candidates ~base_path ~keeper_name:"alpha")));
  (* 2. External file creation invalidates the missing stamp. *)
  let first = candidate (signal "stat-fastpath-first") in
  write_ledger_rows ~base_path [ A.candidate_to_json first ];
  Alcotest.(check bool)
    "external creation after missing stamp is observed"
    true
    (ok "load after external create" (A.load_candidates ~base_path ~keeper_name:"alpha")
     = [ first ]);
  Alcotest.(check bool)
    "warm present load returns cached state"
    true
    (ok "warm present load" (A.load_candidates ~base_path ~keeper_name:"alpha")
     = [ first ]);
  (match ok "warm lookup" (A.lookup ~base_path ~keeper_name:"alpha" ~candidate_id:first.candidate_id) with
   | A.In_ledger found ->
     Alcotest.(check bool) "warm lookup matches candidate" true (found = first)
   | A.Not_in_ledger | A.Behind_rejected_rows _ ->
     Alcotest.fail "warm lookup missed cached candidate");
  (* 3. External append and external torn tail both invalidate the present stamp. *)
  let second = candidate (signal "stat-fastpath-second") in
  Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600 path (fun ch ->
    output_string ch (Yojson.Safe.to_string (A.candidate_to_json second) ^ "\n"));
  Alcotest.(check bool)
    "external append is observed"
    true
    (ok "load after external append" (A.load_candidates ~base_path ~keeper_name:"alpha")
     = [ first; second ]);
  Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600 path (fun ch ->
    output_string ch {|{"kind":|});
  (match A.load_candidates ~base_path ~keeper_name:"alpha" with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "stat fast path accepted an externally appended torn tail");
  ignore (ok "recover torn tail" (A.recover_for_process_start ~base_path ~keeper_name:"alpha"));
  Alcotest.(check bool)
    "recovered rows stay readable"
    true
    (ok "load after recovery" (A.load_candidates ~base_path ~keeper_name:"alpha")
     = [ first; second ]);
  (* 4. Lock permission and size tampering both invalidate the lock stamp and fail closed. *)
  Unix.chmod lock_path 0o644;
  (match A.load_candidates ~base_path ~keeper_name:"alpha" with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "stat fast path ignored unexpected lock permissions");
  Unix.chmod lock_path 0o600;
  Alcotest.(check bool)
    "restored lock permissions allow reading again"
    true
    (ok "load after lock perm restore" (A.load_candidates ~base_path ~keeper_name:"alpha")
     = [ first; second ]);
  let original_lock_bytes = In_channel.with_open_bin lock_path In_channel.input_all in
  Out_channel.with_open_bin lock_path (fun ch -> output_string ch "xx");
  (match A.load_candidates ~base_path ~keeper_name:"alpha" with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "stat fast path ignored invalid lock file length");
  Out_channel.with_open_bin lock_path (fun ch -> output_string ch original_lock_bytes);
  Alcotest.(check bool)
    "restored lock bytes allow reading again"
    true
    (ok "load after lock bytes restore" (A.load_candidates ~base_path ~keeper_name:"alpha")
     = [ first; second ]);
  (* 5. External unlink, symlink (dangling and regular), and directory fail closed
     even when preceded by a warmed Data_missing stamp. *)
  Unix.unlink path;
  Alcotest.(check (list string))
    "external unlink reloads as empty"
    []
    (List.map (fun (c : A.candidate) -> c.candidate_id)
       (ok "load after unlink" (A.load_candidates ~base_path ~keeper_name:"alpha")));
  Unix.symlink (Filename.concat base_path "nonexistent-target.jsonl") path;
  (match A.load_candidates ~base_path ~keeper_name:"alpha" with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "stat fast path accepted a dangling symlink");
  Unix.unlink path;
  ignore (ok "rewarm missing before symlink" (A.load_candidates ~base_path ~keeper_name:"alpha"));
  let target = Filename.concat base_path "symlink-target.jsonl" in
  Out_channel.with_open_bin target (fun ch ->
    output_string ch (Yojson.Safe.to_string (A.candidate_to_json first) ^ "\n"));
  Unix.symlink target path;
  (match A.load_candidates ~base_path ~keeper_name:"alpha" with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "stat fast path accepted a symlink to a regular file");
  Unix.unlink path;
  ignore (ok "rewarm missing before mkdir" (A.load_candidates ~base_path ~keeper_name:"alpha"));
  Unix.mkdir path 0o700;
  (match A.load_candidates ~base_path ~keeper_name:"alpha" with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "stat fast path accepted a directory at the ledger path");
  Unix.rmdir path;
  Alcotest.(check (list string))
    "removing directory restores empty read"
    []
    (List.map (fun (c : A.candidate) -> c.candidate_id)
       (ok "load after rmdir" (A.load_candidates ~base_path ~keeper_name:"alpha")))
;;

let () =
  Alcotest.run
    "keeper_board_attention_candidate"
    [ ( "durable candidate"
      , [ Alcotest.test_case "actual write metadata preserves its durable outcome" `Quick
            test_actual_write_metadata_preserves_the_store_result
        ; Alcotest.test_case
            "stat fast path detects external mutations and fails closed"
            `Quick
            test_stat_fast_path_detects_external_mutations_and_fails_closed
        ; Alcotest.test_case
            "an unreadable row does not hide the rest"
            `Quick
            test_unreadable_row_does_not_hide_the_rest
        ; Alcotest.test_case
            "delivery behind an unreadable row is not absence"
            `Quick
            test_delivery_behind_an_unreadable_row_is_not_absence
        ; Alcotest.test_case
            "a keeper purge removes both Board attention ledgers"
            `Quick
            test_purge_removes_both_board_attention_ledgers
        ; Alcotest.test_case
            "candidate purge invalidates cache and retains stable lock"
            `Quick
            test_purge_invalidates_cached_candidates_and_retains_lock
        ; Alcotest.test_case
            "process-start recovery cuts a torn tail"
            `Quick
            test_process_start_recovery_cuts_a_torn_tail
        ; Alcotest.test_case
            "codec and context identity are strict"
            `Quick
            test_codec_and_context_identity_are_strict
        ; Alcotest.test_case
            "vote signal codec round trips without widening other rows"
            `Quick
            test_vote_signal_codec_round_trips_without_widening_other_rows
        ; Alcotest.test_case
            "a judgment failure round-trips with its last visit"
            `Quick
            test_a_judgment_failure_round_trips_with_its_last_visit
        ; Alcotest.test_case
            "a failed candidate is not judged again"
            `Quick
            test_a_failed_candidate_is_not_judged_again
        ; Alcotest.test_case
            "a delivered failure round-trips and takes no judgment"
            `Quick
            test_a_delivered_failure_round_trips_and_takes_no_judgment
        ; Alcotest.test_case
            "judgment requests project only current signal and keeper role"
            `Quick
            test_judgment_requests_project_only_current_signal_and_keeper_role
        ; Alcotest.test_case
            "old relevant comment cannot override current unrelated signal"
            `Quick
            test_old_relevant_comment_cannot_override_current_unrelated_signal
        ; Alcotest.test_case
            "edit candidates preserve revision identity"
            `Quick
            test_edit_candidates_preserve_revision_identity
        ; Alcotest.test_case
            "distinct comment ids with the same body are distinct candidates"
            `Quick
            test_distinct_comment_ids_with_the_same_body_are_distinct_candidates
        ; Alcotest.test_case
            "comment visibility refuses a non-Eio caller"
            `Quick
            test_comment_visibility_refuses_a_non_eio_caller
        ; Alcotest.test_case
            "every candidate kind checks the stored parent"
            `Quick
            test_every_candidate_kind_checks_the_stored_parent
        ; Alcotest.test_case
            "pending row has no Board thread history"
            `Quick
            test_pending_row_has_no_board_thread_history
        ; Alcotest.test_case
            "codec rejects malformed comment identity"
            `Quick
            test_codec_rejects_malformed_comment_identity
        ; Alcotest.test_case
            "judgment write invariant rejects blank provenance"
            `Quick
            test_judgment_write_invariant_rejects_blank_provenance
        ; Alcotest.test_case
            "direct judgment decoder enforces invariant"
            `Quick
            test_direct_judgment_decoder_enforces_invariant
        ; Alcotest.test_case
            "a cli-slot judgment round trips without a receipt"
            `Quick
            test_cli_lane_slot_judgment_round_trips_without_a_receipt
        ; Alcotest.test_case
            "a vendor judgment round trips with its provenance"
            `Quick
            test_vendor_judgment_round_trips_with_its_provenance
        ; Alcotest.test_case
            "non-finite lifecycle times are rejected"
            `Quick
            test_non_finite_lifecycle_times_are_rejected
        ; Alcotest.test_case
            "non-finite current signal is rejected"
            `Quick
            test_non_finite_current_signal_is_rejected
        ; Alcotest.test_case
            "finite numeric boundary is persisted"
            `Quick
            test_finite_numeric_boundary_is_persisted
        ; Alcotest.test_case
            "record dedupes exact identity"
            `Quick
            test_record_dedupes_exact_identity_and_rejects_conflict
        ; Alcotest.test_case
            "record requests worker without judgment"
            `Quick
            test_record_requests_worker_without_invoking_judgment
        ; Alcotest.test_case
            "not relevant delivery is idempotent"
            `Quick
            test_not_relevant_delivery_is_idempotent
        ; Alcotest.test_case
            "relevant delivery uses exact identity"
            `Quick
            test_relevant_delivery_uses_exact_candidate_identity
        ; Alcotest.test_case "ack before failure consumption" `Quick
            test_failed_delivery_ack_before_consumption
        ; Alcotest.test_case "replay after pre-upgrade cancellation" `Quick
            test_displaced_legacy_transition
        ; Alcotest.test_case
            "update appends after existing rows"
            `Quick
            test_update_appends_after_existing_rows
        ; Alcotest.test_case
            "write compacts when dead rows exceed the bound"
            `Quick
            test_write_compacts_when_dead_rows_exceed_the_bound
        ; Alcotest.test_case
            "replaced store is reread and appended after"
            `Quick
            test_replaced_store_is_reread_and_appended_after
        ; Alcotest.test_case
            "fibers on one domain share the ledger lock"
            `Quick
            test_fibers_on_one_domain_share_the_ledger_lock
        ; Alcotest.test_case
            "prune removes consumed rows the replay gate cannot re-mint"
            `Quick
            test_prune_consumed_behind_cursor
        ; Alcotest.test_case
            "prune compares a comment by its parent post id"
            `Quick
            test_prune_compares_comment_by_parent_post_id
        ] )
    ]
;;

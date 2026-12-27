(** Tests for Eval_calibration — verdict logging, divergence analysis,
    and few-shot calibration example generation.

    All tests use temporary directories and Eio_main.run for
    Dated_jsonl mutex safety. *)

open Alcotest
module Cal = Masc.Eval_calibration
module AR = Masc.Task.Anti_rationalization

let read_ok = function
  | Ok value -> value
  | Error error -> fail (Dated_jsonl.read_error_to_string error)

let read_window ?since ~base_path ~max_rows () =
  Cal.read_history ?since ~base_path ~max_rows () |> read_ok |> Cal.window

let examples ~base_path ~max_examples =
  match Cal.select_examples ~base_path ~max_examples with
  | Ok selected -> selected
  | Error (Cal.Read_failed error) -> fail (Dated_jsonl.read_error_to_string error)
  | Error (Cal.Incomplete_history n) -> failf "%d unreadable rows" n

(* [select_examples] renders the rejected-label prose and
   [format_few_shot_block] the few-shot templates from
   config/prompts/eval.calibration.few_shot.md through the prompt registry. *)
let () =
  Masc.Prompt_defaults.init ()
;;

let test_counter = ref 0

let tmpdir () =
  incr test_counter;
  let dir = Filename.concat
    (Filename.get_temp_dir_name ())
    (Printf.sprintf "eval_cal_test_%d_%d_%d"
       (Unix.getpid ()) !test_counter
       (int_of_float (Unix.gettimeofday () *. 1000.0))) in
  (try Unix.mkdir dir 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  dir

let make_req ?(title = "Fix auth bug") ?(desc = "Fix the login issue")
    ?(notes = "Implemented JWT refresh token rotation") ?(agent = "alice") ()
  : AR.review_request =
  { task_title = title; task_description = desc;
    completion_notes = notes; agent_name = agent; task_id = "test-task-eval";
    evidence_refs = [];
    evidence_images = [] }

let make_result ?(verdict = AR.Approve "") ?(runtime = "verifier")
    ?gen_runtime ?evaluator_execution () : AR.review_result =
  { verdict = Some verdict; evaluator_runtime = runtime;
    generator_runtime = gen_runtime; evaluator_execution;
    gate = AR.Structured_tool; fallback_reason = None;
      retryable_runtimes = []; model_absent_runtimes = [] }

(* ================================================================ *)
(* Hashing tests                                                     *)
(* ================================================================ *)

let test_notes_hash_deterministic () =
  let h1 = Cal.notes_hash ~task_title:"t" ~notes:"n" in
  let h2 = Cal.notes_hash ~task_title:"t" ~notes:"n" in
  check string "same input -> same hash" (h1 :> string) (h2 :> string)

let test_notes_hash_sensitive () =
  let h1 = Cal.notes_hash ~task_title:"t1" ~notes:"n" in
  let h2 = Cal.notes_hash ~task_title:"t2" ~notes:"n" in
  check bool "different input -> different hash" true (h1 <> h2)

let test_notes_hash_length () =
  let h = Cal.notes_hash ~task_title:"t" ~notes:"n" in
  check int "SHA256 hex = 64 chars" 64 (String.length (h :> string))

let expected_default_notes_hash =
  "1c82730a31bb70ffd25a1f14e8e6791aac785d8b7c56523313e3b994493b8666"

let default_notes_hash () =
  let req = make_req () in
  Cal.notes_hash ~task_title:req.task_title ~notes:req.completion_notes

let test_notes_hash_known_vector () =
  check string "SHA256(title + newline + notes)" expected_default_notes_hash
    (default_notes_hash () :> string)

(* ================================================================ *)
(* Record verdict tests                                              *)
(* ================================================================ *)

(* [Query.harnessHealth] passes user-supplied dates into [read_window]. A date
   narrows the request, so it must not read more rows than the bound. *)
let test_a_date_filter_does_not_remove_the_row_cap () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir () in
    Cal.record_verdict ~base_path:dir ~task_id:"cap-seed" ~req:(make_req ()) ~result:(make_result ()) ();
    (* Replicate the row the public API just wrote rather than hand-writing the
       record schema, so this test survives changes to that shape. *)
    let store = Cal.store ~base_path:dir in
    let template =
      match Dated_jsonl.read_recent store 1 with
      | [ row ] -> row
      | _ -> fail "expected exactly one seeded record"
    in
    let max_rows = 10 in
    for _ = 1 to 2 * max_rows do
      Dated_jsonl.append store template
    done;
    let verdicts ?since () =
      List.length (read_window ?since ~base_path:dir ~max_rows ()).verdicts
    in
    check int "an unfiltered read keeps the bound" max_rows (verdicts ());
    check int "a date filter keeps the same bound" max_rows
      (verdicts ~since:"2020-01-01" ())

(* The store opens where the workspace keeps its state, under [.masc]. *)
let test_verdicts_live_under_the_masc_directory () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir () in
  Cal.record_verdict ~base_path:dir ~task_id:"home" ~req:(make_req ()) ~result:(make_result ()) ();
  check int "the verdict is read back" 1
    (List.length (Dated_jsonl.read_recent (Cal.store ~base_path:dir) 10));
  check bool "the store is under .masc" true
    (Sys.is_directory (Filename.concat dir ".masc/verdicts"));
  check bool "nothing is written beside .masc" false
    (Sys.file_exists (Filename.concat dir "data"))

(* Two workspaces in one process keep their own ledgers: a verdict and a
   label written for one are invisible to the other. *)
let test_two_workspaces_keep_separate_ledgers () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let first = tmpdir () in
  let second = tmpdir () in
  let req = make_req ~title:"Shared task" ~notes:"same notes" () in
  Cal.record_verdict ~base_path:first ~task_id:"first" ~req ~result:(make_result ()) ();
  Cal.record_human_label ~shared_note:None ~base_path:second
    ~notes_hash:(Cal.notes_hash ~task_title:"Shared task" ~notes:"same notes")
    ~human_verdict:Cal.Reject_label ~labeler:"operator" ~reason:"other workspace";
  let total base_path =
    List.length (read_window ~base_path ~max_rows:10 ()).verdicts
  in
  check int "the first workspace holds its verdict" 1 (total first);
  check int "the second workspace holds no verdict" 0 (total second);
  check int "a label in the second workspace makes no divergence in the first" 0
    (List.length (read_ok (Cal.find_divergences ~base_path:first ())).divergences)

let test_record_verdict_writes () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir () in
  let req = make_req () in
  let result = make_result () in
  Cal.record_verdict ~base_path:dir ~task_id:"task-1" ~req ~result ();
  let store = Cal.store ~base_path:dir in
  let records = Dated_jsonl.read_recent store 10 in
  check bool "at least 1 record written" true (List.length records >= 1);
  let first = List.hd records in
  let rt = Yojson.Safe.Util.(first |> member "record_type" |> to_string) in
  check string "record_type = verdict" "verdict" rt

let test_record_verdict_reject () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir () in
  let req = make_req () in
  let result =
    make_result ~verdict:(AR.Reject { reason = "vague notes"; flaws = None }) ()
  in
  Cal.record_verdict ~base_path:dir ~task_id:"task-2" ~req ~result ();
  let store = Cal.store ~base_path:dir in
  let records = Dated_jsonl.read_recent store 10 in
  let first = List.hd records in
  let v = Yojson.Safe.Util.(first |> member "verdict" |> to_string) in
  check string "verdict = reject:vague notes" "reject:vague notes" v

let test_record_verdict_approve_with_reason () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir () in
  let req = make_req () in
  let result =
    make_result ~verdict:(AR.Approve "verified artifact and board comment") ()
  in
  Cal.record_verdict ~base_path:dir ~task_id:"task-approve-reason" ~req ~result ();
  let store = Cal.store ~base_path:dir in
  let records = Dated_jsonl.read_recent store 10 in
  let first = List.hd records in
  let v = Yojson.Safe.Util.(first |> member "verdict" |> to_string) in
  check string "verdict preserves approve reason"
    "approve:verified artifact and board comment" v;
  (match Cal.verdict_of_string v with
   | Some (AR.Approve "verified artifact and board comment") -> ()
   | _ -> Alcotest.fail "expected roundtrip to parse approve reason")

let test_record_verdict_hash_matches () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir () in
  let req = make_req () in
  let result = make_result () in
  Cal.record_verdict ~base_path:dir ~task_id:"task-3" ~req ~result ();
  let store = Cal.store ~base_path:dir in
  let records = Dated_jsonl.read_recent store 10 in
  let first = List.hd records in
  let stored_hash = Yojson.Safe.Util.(first |> member "notes_hash" |> to_string) in
  check string "record stores the independently pinned hash"
    expected_default_notes_hash stored_hash

(* ================================================================ *)
(* Human label tests                                                 *)
(* ================================================================ *)

let test_record_human_label () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir () in
  Cal.record_human_label ~shared_note:None ~base_path:dir
    ~notes_hash:(default_notes_hash ()) ~human_verdict:Cal.Reject_label
    ~labeler:"vincent" ~reason:"work was incomplete";
  let store = Cal.store ~base_path:dir in
  let records = Dated_jsonl.read_recent store 10 in
  let first = List.hd records in
  let rt = Yojson.Safe.Util.(first |> member "record_type" |> to_string) in
  let hv = Yojson.Safe.Util.(first |> member "human_verdict" |> to_string) in
  check string "record_type = label" "label" rt;
  check string "human_verdict = reject" "reject" hv

(* ================================================================ *)
(* Divergence analysis tests                                         *)
(* ================================================================ *)

let test_find_divergences_false_positive () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir () in
  let req = make_req ~title:"FP task" ~notes:"looks ok but not" () in
  let result = make_result ~verdict:(AR.Approve "") () in
  Cal.record_verdict ~base_path:dir ~task_id:"t1" ~req ~result ();
  let hash = Cal.notes_hash ~task_title:"FP task" ~notes:"looks ok but not" in
  Cal.record_human_label ~shared_note:None ~base_path:dir
    ~notes_hash:hash ~human_verdict:Cal.Reject_label
    ~labeler:"vincent" ~reason:"did not address the task";
  let divs = (read_ok (Cal.find_divergences ~base_path:dir ())).divergences in
  check int "1 divergence found" 1 (List.length divs);
  let d = List.hd divs in
  check string "evaluator approved" "approve"
    (Cal.verdict_to_string d.evaluator_verdict);
  check string "human rejected" "reject"
    (Cal.label_verdict_to_string d.human_verdict)

let test_find_divergences_false_negative () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir () in
  let req = make_req ~title:"FN task" ~notes:"actually good work" () in
  let result =
    make_result ~verdict:(AR.Reject { reason = "unclear"; flaws = None }) ()
  in
  Cal.record_verdict ~base_path:dir ~task_id:"t2" ~req ~result ();
  let hash = Cal.notes_hash ~task_title:"FN task" ~notes:"actually good work" in
  Cal.record_human_label ~shared_note:None ~base_path:dir
    ~notes_hash:hash ~human_verdict:Cal.Approve_label
    ~labeler:"vincent" ~reason:"";
  let divs = (read_ok (Cal.find_divergences ~base_path:dir ())).divergences in
  check int "1 divergence found" 1 (List.length divs);
  let d = List.hd divs in
  check string "human approved" "approve"
    (Cal.label_verdict_to_string d.human_verdict)

let test_find_divergences_agreement () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir () in
  let req = make_req ~title:"OK task" ~notes:"done correctly" () in
  let result = make_result ~verdict:(AR.Approve "") () in
  Cal.record_verdict ~base_path:dir ~task_id:"t3" ~req ~result ();
  let hash = Cal.notes_hash ~task_title:"OK task" ~notes:"done correctly" in
  Cal.record_human_label ~shared_note:None ~base_path:dir
    ~notes_hash:hash ~human_verdict:Cal.Approve_label
    ~labeler:"vincent" ~reason:"";
  let divs = (read_ok (Cal.find_divergences ~base_path:dir ())).divergences in
  check int "no divergences when agreement" 0 (List.length divs)

let test_find_divergences_no_labels () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir () in
  let req = make_req () in
  let result = make_result () in
  Cal.record_verdict ~base_path:dir ~task_id:"t4" ~req ~result ();
  let divs = (read_ok (Cal.find_divergences ~base_path:dir ())).divergences in
  check int "no divergences without labels" 0 (List.length divs)

(* ================================================================ *)
(* Store reading tests                                               *)
(* ================================================================ *)

(* A verdict and a label come back from the store as the records that were
   written, optional parts included. *)
let test_written_records_are_read_back () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir () in
  let evaluator_execution =
    match
      Runtime_response_identity.make ~execution_id:"execution-judge" ~actor:"judge"
        ~runtime_id:"verifier" ~response_id:"response-judge" ~provider_id:"provider"
        ~model_id:"model-b" ~tool_use_id:"call-judge" ~provider_turn:1
        ~source_tool_use_ordinal:0
    with
    | Ok identity -> identity
    | Error detail -> fail detail
  in
  let req = make_req ~title:"Round trip" ~notes:"with: colons" () in
  Cal.record_verdict ~base_path:dir ~task_id:"plain" ~req:(make_req ())
    ~result:(make_result ()) ();
  Cal.record_verdict ~base_path:dir ~task_id:"full" ~req
    ~result:
      (make_result ~verdict:(AR.Reject { reason = "vague: no evidence"; flaws = None }) ~gen_runtime:"producer"
         ~evaluator_execution ())
    ();
  let hash = Cal.notes_hash ~task_title:"Round trip" ~notes:"with: colons" in
  Cal.record_human_label ~shared_note:None ~base_path:dir ~notes_hash:hash ~human_verdict:Cal.Approve_label
    ~labeler:"vincent" ~reason:"evidence was attached";
  let window = read_window ~base_path:dir ~max_rows:10 () in
  check int "every row was readable" 0 window.unreadable_rows;
  (match window.verdicts with
   | [ plain; full ] ->
     check string "plain task" "plain" plain.task_id;
     check bool "a standalone verdict names no retained review" true
       (Option.is_none plain.review_source);
     check bool "plain verdict" true (plain.verdict = AR.Approve "");
     check (option string) "plain has no generator" None plain.generator_runtime;
     check bool "plain has no evaluator identity" true (plain.evaluator_execution = None);
     check string "full task" "full" full.task_id;
     check string "full title" "Round trip" full.task_title;
     check string "full agent" "alice" full.agent_name;
     check string "full hash" (hash :> string) (full.notes_hash :> string);
     check bool "full verdict keeps its reason" true
       (full.verdict = AR.Reject { reason = "vague: no evidence"; flaws = None });
     check string "full evaluator" "verifier" full.evaluator_runtime;
     check (option string) "full generator" (Some "producer") full.generator_runtime;
     check bool "full evaluator identity" true
       (full.evaluator_execution = Some evaluator_execution)
   | rows -> failf "expected two verdicts, read %d" (List.length rows));
  match window.labels with
  | [ label ] ->
    check string "label hash" (hash :> string) (label.notes_hash :> string);
    check bool "label verdict" true (label.human_verdict = Cal.Approve_label);
    check string "labeler" "vincent" label.labeler;
    check string "label reason" "evidence was attached" label.reason
  | rows -> failf "expected one label, read %d" (List.length rows)

(* Rows the current writers do not produce are in no count, list or example,
   and every reader of the store reports how many it passed over. Each row
   below differs from a written one in a single place. *)
let test_rows_no_writer_produces_are_skipped_and_counted () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir () in
  let req = make_req ~title:"Current" ~notes:"current notes" () in
  Cal.record_verdict ~base_path:dir ~task_id:"current" ~req ~result:(make_result ()) ();
  let store = Cal.store ~base_path:dir in
  let written =
    match Dated_jsonl.read_recent store 10 with
    | [ `Assoc fields ] -> fields
    | _ -> fail "expected the one written verdict row"
  in
  let without key = List.filter (fun (name, _) -> not (String.equal name key)) written in
  let replaced key value = (key, value) :: without key in
  let renamed key name = (name, List.assoc key written) :: without key in
  let ref_fields = [ "verification_id", `String "v1"; "attempt", `Int 0 ] in
  let source fields = replaced "review_source" (`Assoc fields) in
  let foreign_rows =
    [ renamed "evaluator_runtime" "evaluator_cascade"
    ; replaced "verdict" (`String "approve_with_minor_documentation_gap:fine")
    ; without "timestamp"
    ; without "producer_execution"
    ; replaced "generator_runtime" (`Int 3)
    ; replaced "record_type" (`String "note")
    ; replaced "notes_hash" (`String "abc")
    ; replaced "review_source" `Null
    ; source [ "verification_id", `String "v1" ]
    ; source [ "verification_id", `String " "; "attempt", `Int 0 ]
    ; source [ "verification_id", `String "v1"; "attempt", `Int (-1) ]
    ; source (("attempt", `Int 1) :: ref_fields)
    ; source (("body", `String "not a reference") :: ref_fields)
    ; ("review_source", `Assoc ref_fields) :: source ref_fields
    ; [ "record_type", `String "label"; "notes_hash", `String "abc" ]
    ]
  in
  List.iter (fun fields -> Dated_jsonl.append store (`Assoc fields)) foreign_rows;
  let foreign = List.length foreign_rows in
  let window = read_window ~base_path:dir ~max_rows:100 () in
  check int "only the written verdict is read" 1 (List.length window.verdicts);
  check int "no label is read" 0 (List.length window.labels);
  check int "the window counts the rows it passed over" foreign window.unreadable_rows;
  let scan = read_ok (Cal.find_divergences ~base_path:dir ()) in
  check int "divergence analysis reports the passed-over rows" foreign scan.unreadable_rows

(* ================================================================ *)
(* Few-shot example tests                                            *)
(* ================================================================ *)

let test_latest_judgment_is_the_evaluators_example () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = tmpdir () in
  let judge task_id verdict =
    let req = { (make_req ()) with task_id } in
    Cal.record_verdict ~base_path ~task_id ~req ~result:(make_result ~verdict ()) ()
  in
  let label human_verdict =
    Cal.record_human_label ~shared_note:None ~base_path ~notes_hash:(default_notes_hash ())
      ~human_verdict ~labeler:"operator" ~reason:"reviewed"
  in
  judge "first" (AR.Approve "ok");
  label Cal.Reject_label;
  judge "second" (AR.Reject { reason = "no file"; flaws = None });
  check int "the new verdict now agrees" 0 (List.length (examples ~base_path ~max_examples:3));
  label Cal.Approve_label;
  let window = read_ok (Cal.read_evaluator_window ~base_path ()) in
  (match Cal.latest_judgments window with
   | [ machine, Some human ] ->
     check string "same submission, latest review" "second" machine.task_id;
     check bool "newest correction" true (human.human_verdict = Cal.Approve_label)
   | _ -> fail "expected one corrected submission");
  match examples ~base_path ~max_examples:3 with
  | [ { correct_verdict = Cal.Verdict_approve; _ } ] -> ()
  | _ -> fail "the evaluator must see the same correction"

let test_damaged_label_does_not_reinstate_a_previous_example () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = tmpdir () in
  let req = make_req () in
  Cal.record_verdict ~base_path ~task_id:req.task_id ~req ~result:(make_result ()) ();
  Cal.record_human_label ~shared_note:None ~base_path ~notes_hash:(default_notes_hash ())
    ~human_verdict:Cal.Reject_label ~labeler:"operator" ~reason:"no proof";
  let store = Cal.store ~base_path in
  let fields =
    match Dated_jsonl.read_recent store 1 with
    | [ `Assoc written ] -> written
    | _ -> fail "expected a human label"
  in
  let replace key value fields = (key, value) :: List.remove_assoc key fields in
  let correction = replace "human_verdict" (`String "approve") fields in
  (match Cal.stored_record_of_json (`Assoc (replace "timestamp" (`Float infinity) correction)) with
   | Error _ -> ()
   | Ok _ -> fail "non-finite label time");
  Dated_jsonl.append store (`Assoc (replace "notes_hash" (`String "abc") correction));
  let window = read_ok (Cal.read_evaluator_window ~base_path ()) in
  check int "one damaged correction" 1 window.unreadable_rows;
  check int "only the previous label was readable" 1 (List.length window.labels);
  match Cal.select_examples ~base_path ~max_examples:3 with
  | Error (Cal.Incomplete_history 1) -> ()
  | Error _ | Ok _ -> fail "a truncated key must not revive a stale example"

let test_incomplete_label_history () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = tmpdir () in
  let req = make_req () in
  Cal.record_verdict ~base_path ~task_id:req.task_id ~req ~result:(make_result ()) ();
  Cal.record_human_label ~shared_note:None ~base_path ~notes_hash:(default_notes_hash ())
    ~human_verdict:Cal.Reject_label ~labeler:"operator" ~reason:"missing change";
  check int "a disagreement is available" 1 (List.length (examples ~base_path ~max_examples:3));
  let store = Cal.store ~base_path in
  let path =
    match read_ok (Dated_jsonl.read_recent_lines_result store 1) with
    | [ path, _ ] -> path
    | _ -> fail "expected the operator's record"
  in
  Fs_compat.append_lines path "{\n";
  let history = read_ok (Cal.read_history ~base_path ~max_rows:3 ()) in
  let recent = Cal.window ~max_rows:2 history in
  check int "the malformed row consumes a place" 0 (List.length recent.verdicts);
  check int "the readable label remains" 1 (List.length recent.labels);
  check int "the damaged entry is visible" 1 recent.unreadable_rows;
  check int "the wider view retains the verdict" 1 (List.length (Cal.window history).verdicts);
  match Cal.select_examples ~base_path ~max_examples:3 with
  | Error (Cal.Incomplete_history 1) -> ()
  | Error _ | Ok _ -> fail "a missing correction cannot be used as a current judgment"

let test_select_examples_max () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir () in
  (* Create 3 false positives *)
  for i = 1 to 3 do
    let title = Printf.sprintf "task-%d" i in
    let notes = Printf.sprintf "notes-%d" i in
    let req = make_req ~title ~notes () in
    let result = make_result ~verdict:(AR.Approve "") () in
    Cal.record_verdict ~base_path:dir ~task_id:(Printf.sprintf "t%d" i) ~req ~result ();
    let hash = Cal.notes_hash ~task_title:title ~notes in
    Cal.record_human_label ~shared_note:None ~base_path:dir
      ~notes_hash:hash ~human_verdict:Cal.Reject_label
      ~labeler:"vincent" ~reason:"bad";
  done;
  let examples = examples ~base_path:dir ~max_examples:2 in
  check int "capped at max_examples" 2 (List.length examples)

let test_select_examples_empty () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = tmpdir () in
  let examples = examples ~base_path:dir ~max_examples:5 in
  check int "empty when no data" 0 (List.length examples)

let test_format_few_shot_block_empty () =
  let block = Cal.format_few_shot_block [] in
  check string "empty list -> empty string" "" block

let index_of ~sub s =
  let ls = String.length sub and l = String.length s in
  let rec scan i =
    if i > l - ls then None
    else if String.sub s i ls = sub then Some i
    else scan (i + 1)
  in
  if ls > l then None else scan 0

let test_format_few_shot_block_nonempty () =
  let examples = [
    { Cal.task_title = "Fix auth";
      notes_excerpt = None;
      correct_verdict = Cal.Verdict_reject "REJECT: evaluator incorrectly approved" };
    { Cal.task_title = "Ship report";
      notes_excerpt = Some (Masc.Harness_note.of_string "attached" |> Result.get_ok);
      correct_verdict = Cal.Verdict_approve };
  ] in
  let block = Cal.format_few_shot_block examples in
  (* Every example reaches the block, in the order it was given. The framing
     around them is prose the prompt asset owns and rewrites, so pinning a
     word out of it says nothing about this function. *)
  match index_of ~sub:"Fix auth" block, index_of ~sub:"Ship report" block with
  | Some first, Some second ->
    check bool "the examples keep the order they were given" true (first < second)
  | None, _ -> fail "the first example is missing from the block"
  | _, None -> fail "the second example is missing from the block"

let test_no_secret_in_unshared_title () =
  let block = Cal.format_few_shot_block
    [ { Cal.task_title = "Inspect snapshot DB_PASSWORD=titlefixture"
      ; notes_excerpt = None; correct_verdict = Cal.Verdict_approve } ] in
  check bool "the reviewer can identify the task" true
    (Option.is_some (index_of ~sub:"Inspect snapshot" block));
  check bool "unshared examples still protect their titles" true
    (Option.is_none (index_of ~sub:"titlefixture" block))

let test_no_secret_in_recorded_excerpt () =
  let text = "Missing field\nDB_PASSWORD=notefixture" in
  let note = Masc.Harness_note.of_string text |> Result.get_ok in
  let block = Cal.format_few_shot_block
    [ { Cal.task_title = "Inspect snapshot"
      ; notes_excerpt = Some note; correct_verdict = Cal.Verdict_approve } ] in
  check bool "ordinary text reaches the reviewer" true
    (Option.is_some (index_of ~sub:"Missing field" block));
  check bool "the recorded value does not reach the reviewer" true
    (Option.is_none (index_of ~sub:"notefixture" block))

let test_share_applies_to_one_human_judgment () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = tmpdir () in
  let req = make_req ~title:"Review\\date\n\"final\"" ~notes:"private review input" () in
  let result = make_result ~verdict:(AR.Approve "private model rationale") () in
  Cal.record_verdict ~base_path ~task_id:req.task_id ~req ~result ();
  let notes_hash = Cal.notes_hash ~task_title:req.task_title ~notes:req.completion_notes in
  let text = "Submitted \"draft\".\n{{correct_verdict}}" in
  let shared = Masc.Harness_note.of_string text |> Result.get_ok in
  let label shared_note =
    Cal.record_human_label ~base_path ~notes_hash ~shared_note
      ~human_verdict:Cal.Reject_label ~labeler:"private labeler" ~reason:"private human rationale"
  in
  let block expected =
    let selected = examples ~base_path ~max_examples:3 in
    (match selected with
     | [ { notes_excerpt; correct_verdict = Cal.Verdict_reject _; _ } ] ->
         check (option string) "only this label's quote" expected (notes_excerpt :> string option)
     | _ -> fail "one corrected approval expected");
    let prompt = Cal.format_few_shot_block selected in
    List.iter (fun sub ->
      check bool "private review data stays out" true (Option.is_none (index_of ~sub prompt)))
      [ req.completion_notes; "private model rationale"; "private labeler"; "private human rationale" ];
    let quoted value = Yojson.Safe.to_string (`String value) in
    check bool "the title is quoted" true (Option.is_some (index_of ~sub:(quoted req.task_title) prompt));
    check bool "the exact note is quoted only while selected" (Option.is_some expected)
      (Option.is_some (index_of ~sub:(quoted text) prompt))
  in
  label None;
  block None;
  label (Some shared);
  block (Some text);
  label None;
  block None;
  let store = Cal.store ~base_path in
  let fields =
    match Dated_jsonl.read_recent store 1 with
    | [ `Assoc fields ] -> fields
    | _ -> fail "expected a recorded correction"
  in
  Dated_jsonl.append store (`Assoc (("shared_note", `String (String.make 201 'a')) :: fields));
  match Cal.select_examples ~base_path ~max_examples:3 with
  | Error (Cal.Incomplete_history 1) -> ()
  | Error _ | Ok _ -> fail "an invalid quotation cannot revive an older one"

(* ================================================================ *)
(* Test Suite                                                        *)
(* ================================================================ *)

let () =
  run "eval_calibration" [
    "hashing", [
      test_case "deterministic" `Quick test_notes_hash_deterministic;
      test_case "sensitive" `Quick test_notes_hash_sensitive;
      test_case "length" `Quick test_notes_hash_length;
      test_case "known vector" `Quick test_notes_hash_known_vector;
    ];
    "record_verdict", [
      test_case "writes to store" `Quick test_record_verdict_writes;
      test_case "verdicts live under .masc" `Quick
        test_verdicts_live_under_the_masc_directory;
      test_case "two workspaces keep separate ledgers" `Quick
        test_two_workspaces_keep_separate_ledgers;
      test_case "a date filter does not remove the row cap" `Quick
        test_a_date_filter_does_not_remove_the_row_cap;
      test_case "reject verdict" `Quick test_record_verdict_reject;
      test_case "approve verdict with reason" `Quick
        test_record_verdict_approve_with_reason;
      test_case "hash matches" `Quick test_record_verdict_hash_matches;
    ];
    "human_label", [
      test_case "writes label" `Quick test_record_human_label;
    ];
    "divergences", [
      test_case "false positive" `Quick test_find_divergences_false_positive;
      test_case "false negative" `Quick test_find_divergences_false_negative;
      test_case "agreement" `Quick test_find_divergences_agreement;
      test_case "no labels" `Quick test_find_divergences_no_labels;
    ];
    "store reading", [
      test_case "written records are read back" `Quick test_written_records_are_read_back;
      test_case "rows no writer produces are skipped and counted" `Quick
        test_rows_no_writer_produces_are_skipped_and_counted;
    ];
    "examples", [
      test_case "a damaged target cannot reinstate a previous label" `Quick
        test_damaged_label_does_not_reinstate_a_previous_example;
      test_case "last verdict and label decide the example" `Quick
        test_latest_judgment_is_the_evaluators_example;
      test_case "an unreadable correction leaves the judge without examples" `Quick
        test_incomplete_label_history;
      test_case "max cap" `Quick test_select_examples_max;
      test_case "empty" `Quick test_select_examples_empty;
      test_case "format empty" `Quick test_format_few_shot_block_empty;
      test_case "format nonempty" `Quick test_format_few_shot_block_nonempty;
      test_case "title without a shared note" `Quick test_no_secret_in_unshared_title;
      test_case "credentials in a recorded quotation" `Quick test_no_secret_in_recorded_excerpt;
      test_case "one human judgment shares one note" `Quick test_share_applies_to_one_human_judgment;
    ];
              ]

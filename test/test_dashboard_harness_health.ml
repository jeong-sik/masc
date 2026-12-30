open Alcotest

module Calibration = Masc.Eval_calibration
module Review = Masc.Task.Anti_rationalization

let harness_response ~base_path query =
  let resp =
    Masc_test_graphql.handle_query
      ~config:(Masc.Workspace.default_config base_path)
      ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request -> Alcotest.failf "expected OK response, got 400: %s" resp.body);
  Yojson.Safe.from_string resp.body

let query_harness_health ~base_path query =
  let json = harness_response ~base_path query in
  check bool "no GraphQL errors" true
    (Yojson.Safe.Util.member "errors" json = `Null);
  Yojson.Safe.Util.(json |> member "data" |> member "harnessHealth")

let temp_dir_counter = ref 0

let with_temp_dir prefix f =
  incr temp_dir_counter;
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf
         "%s-%d-%06d"
         prefix
         (Unix.getpid ())
         !temp_dir_counter)
  in
  Unix.mkdir dir 0o755;
  Fun.protect
    ~finally:(fun () ->
      Masc.Graphql_harness_health.invalidate_harness_health_cache ~base_path:dir ();
      Fs_compat.remove_tree dir)
    (fun () -> f dir)

let sample_hash = String.concat "" (List.init 8 (fun _ -> "0123abcd"))

(* The recent list goes through the store's one decoder: a row the current
   writer does not produce is not listed, and the envelope says how many rows
   were passed over. The row here is a written one whose runtime key carries
   the name an earlier writer used. *)
let test_recent_verdicts_list_only_rows_the_writer_produces () =
  with_temp_dir "harness-recent-verdicts" @@ fun dir ->
  let req : Review.review_request =
    { task_title = "listed"; task_description = "review"; task_id = "task-listed"
    ; completion_notes = "filed"; agent_name = "producer"; evidence_refs = []; evidence_images = [] } in
  let result : Review.review_result =
    { verdict = Some (Review.Reject { reason = "no evidence"; flaws = None })
    ; evaluator_runtime = "judge-alias"; generator_runtime = None
    ; evaluator_execution = None
    ; gate = Review.Structured_tool; fallback_reason = None
    ; retryable_runtimes = []; model_absent_runtimes = [] } in
  Calibration.record_verdict ~base_path:dir ~task_id:"task-listed" ~req ~result ();
  let store = Calibration.store ~base_path:dir in
  let written =
    match Dated_jsonl.read_recent store 10 with
    | [ `Assoc fields ] -> fields
    | _ -> Alcotest.fail "expected the one written verdict row"
  in
  let renamed =
    List.map
      (fun (name, value) ->
         if String.equal name "evaluator_runtime" then "evaluator_cascade", value
         else name, value)
      written
  in
  Dated_jsonl.append store (`Assoc renamed);
  let path =
    match Dated_jsonl.read_recent_lines_result store 1 with
    | Ok [ path, _ ] -> path
    | Ok _ -> fail "missing verdict file"
    | Error error -> fail (Dated_jsonl.read_error_to_string error)
  in
  Fs_compat.append_lines path "{\n";
  let json =
    query_harness_health ~base_path:dir
      {|{
          harnessHealth {
            calibration { totalVerdicts unreadableRecordCount }
            recentVerdicts {
              taskId
              decision
              reason
              evaluatorRuntime
            }
            recentVerdictsUnreadableCount
          }
        }|}
  in
  (match Yojson.Safe.Util.(json |> member "recentVerdicts" |> to_list) with
   | [ row ] ->
     let text name = Yojson.Safe.Util.(row |> member name |> to_string) in
     check string "task" "task-listed" (text "taskId");
     check string "decision" "REJECT" (text "decision");
     check string "reason" "no evidence" (text "reason");
     check string "evaluator" "judge-alias" (text "evaluatorRuntime")
   | rows -> Alcotest.failf "expected one listed verdict, got %d" (List.length rows));
  check int "a malformed document and a record with an unknown shape" 2
    Yojson.Safe.Util.(json |> member "recentVerdictsUnreadableCount" |> to_int);
  check int "the statistics saw both unreadable rows" 2
    Yojson.Safe.Util.(json |> member "calibration" |> member "unreadableRecordCount" |> to_int);
  check int "the statistics count the written verdict only" 1
    Yojson.Safe.Util.(json |> member "calibration" |> member "totalVerdicts" |> to_int);
  let dated = query_harness_health ~base_path:dir
      {|{ harnessHealth(since: "2000-01-01") { recentVerdictsUnreadableCount } }|} in
  check int "date filters also retain unreadable positions" 2
    Yojson.Safe.Util.(dated |> member "recentVerdictsUnreadableCount" |> to_int)

let test_unreadable_store_is_not_cached_as_empty () =
  with_temp_dir "harness-unreadable-store" @@ fun base_path ->
  let root = Dated_jsonl.base_dir (Calibration.store ~base_path) in
  let bad = Filename.concat root "2026-01/01.jsonl" in
  Fs_compat.mkdir_p bad;
  let query = {|{ harnessHealth { calibration { totalVerdicts } } }|} in
  let failed = harness_response ~base_path query in
  let open Yojson.Safe.Util in
  check bool "no successful snapshot on a failed read" true (member "data" failed = `Null);
  check bool "caller sees a read error" true (to_list (member "errors" failed) <> []);
  Unix.rename bad (Filename.concat base_path "aside");
  let recovered = query_harness_health ~base_path query in
  check int "retry sees the now empty directory without cache expiry" 0
    (recovered |> member "calibration" |> member "totalVerdicts" |> to_int)

let test_label_commit_boundary () =
  let module Labels = Dashboard_harness_health in
  with_temp_dir "label-commit" @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let request =
    match Labels.parse_label_body (Printf.sprintf
        {|{"notes_hash":"%s","verdict":"approve","reason":"private"}|} sample_hash) with
    | Ok request -> request
    | Error detail -> fail detail
  in
  let record guard =
    Dated_jsonl.set_append_guard guard;
    Fun.protect ~finally:(fun () -> Dated_jsonl.set_append_guard (fun append -> append ()))
      (fun () -> Labels.record_operator_label ~config ~labeler:"admin" request)
  in
  (match record (fun _ -> ()) with
   | Error Labels.Write_unconfirmed -> ()
   | Error _ | Ok _ -> fail "skipped append cannot acknowledge a correction");
  (match record (fun append -> append (); raise (Sys_error "post-commit failure")) with
   | Error _ -> fail "a committed label must not be requested again"
   | Ok receipt ->
       let field key = Yojson.Safe.Util.member key (Labels.label_receipt_to_yojson receipt) in
       check bool "independent commit and follow-up" true
         (field "state" = `String "recorded" && field "verdict" = `String "approve"
          && field "follow_up" = `String "unconfirmed"));
  match Calibration.read_evaluator_window ~base_path () with
  | Ok { labels = [ label ]; unreadable_rows = 0; _ } ->
      check bool "only the actual append is visible" true
        (label.human_verdict = Calibration.Approve_label
         && String.equal (label.notes_hash :> string) sample_hash)
  | Ok _ | Error _ -> fail "expected one readable judgment"

let test_label_body_approve_parses () =
  match
    Dashboard_harness_health.parse_label_body
      (Printf.sprintf
         {|{"notes_hash": "%s", "verdict": "approve", "reason": ""}|}
         sample_hash)
  with
  | Ok { label_notes_hash; label_verdict; label_reason; selected_note } ->
      Alcotest.(check bool) "no implicit share" true (Option.is_none selected_note);
      Alcotest.(check string) "hash" sample_hash (label_notes_hash :> string);
      Alcotest.(check bool) "approve side" true
        (match label_verdict with
         | Masc.Eval_calibration.Approve_label -> true
         | Masc.Eval_calibration.Reject_label -> false);
      Alcotest.(check string) "reason" "" label_reason
  | Error e -> Alcotest.failf "expected Ok, got: %s" e

let test_label_body_reject_parses () =
  match
    Dashboard_harness_health.parse_label_body
      (Printf.sprintf
         {|{"notes_hash": "%s", "verdict": "reject", "reason": " evidence was sufficient "}|}
         sample_hash)
  with
  | Ok { label_verdict; label_reason; _ } ->
      Alcotest.(check bool) "reject side" true
        (match label_verdict with
         | Masc.Eval_calibration.Reject_label -> true
         | Masc.Eval_calibration.Approve_label -> false);
      Alcotest.(check string) "reason trimmed" "evidence was sufficient"
        label_reason
  | Error e -> Alcotest.failf "expected Ok, got: %s" e

let test_label_body_bad_hash_refused () =
  match
    Dashboard_harness_health.parse_label_body
      {|{"notes_hash": "SHOUTY", "verdict": "approve", "reason": ""}|}
  with
  | Ok _ -> Alcotest.fail "a malformed hash must be refused"
  | Error e ->
      Alcotest.(check bool) "names the hash rule" true
        (Astring.String.is_infix ~affix:"hex" e)

let test_label_quotation_must_be_explicit () =
  let fields =
    [ "notes_hash", `String sample_hash; "verdict", `String "reject"; "reason", `String "private" ]
  in
  let parse extra =
    Dashboard_harness_health.parse_label_body (Yojson.Safe.to_string (`Assoc (fields @ extra)))
  in
  let quote = "The date is absent.\n\"Table 2\" " in
  let chosen = "shared_note", `String quote in
  (match parse [ chosen ] with
   | Error detail -> fail detail
   | Ok { selected_note = Some text; label_reason; _ } ->
       check string "quote is preserved" quote (text :> string);
       check string "the reason stays separate" "private" label_reason
   | Ok _ -> fail "a chosen note must be explicit");
  List.iter (fun extra ->
    check bool "an ambiguous or invalid quotation is refused" true
      (Result.is_error (parse extra)))
    [ [ chosen; chosen ]; [ "shared_note", `Bool true ]; [ "shared_note", `Null ]
    ; [ "shared_note", `String " " ]; [ "shared_note", `String (String.make 201 'n') ]
    ; [ "notes_hash", `String sample_hash ]; [ "share_all", `Bool true ] ]

let test_label_body_unknown_verdict_refused () =
  match
    Dashboard_harness_health.parse_label_body
      (Printf.sprintf
         {|{"notes_hash": "%s", "verdict": "maybe", "reason": ""}|}
         sample_hash)
  with
  | Ok _ -> Alcotest.fail "an unknown verdict word must be refused"
  | Error e ->
      Alcotest.(check bool) "names the vocabulary" true
        (Astring.String.is_infix ~affix:"approve" e)

let () =
  Eio_main.run @@ fun _env ->
  run
    "dashboard_harness_health"
    [
      ( "recent_verdicts",
        [ test_case "only rows the writer produces are listed" `Quick
            test_recent_verdicts_list_only_rows_the_writer_produces;
          test_case "a failed read is distinct from an empty store" `Quick
            test_unreadable_store_is_not_cached_as_empty ] );
      ( "operator_labels",
        [
          test_case "a well-formed approve label parses" `Quick
            test_label_body_approve_parses;
          test_case "a reject label parses with its reason" `Quick
            test_label_body_reject_parses;
          test_case "a malformed notes hash is refused" `Quick
            test_label_body_bad_hash_refused;
          test_case "an unknown verdict word is refused" `Quick
            test_label_body_unknown_verdict_refused;
          test_case "skipped and committed label writes" `Quick test_label_commit_boundary;
        test_case "an optional quotation is unambiguous" `Quick
            test_label_quotation_must_be_explicit;
        ] );
    ]

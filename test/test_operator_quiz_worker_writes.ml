(* Inject at the same file and directory syncs used by the worker. A line
   that is visible after reopening is not evidence that it was synced. *)
open Operator_quiz_worker_harness

type fault = File | Parent

let with_fault fault state run =
  let written = ref false and failed = ref false in
  let fsync fd =
    let kind = (Unix.fstat fd).st_kind in
    if kind = Unix.S_REG then written := true;
    let target = match fault with File -> Unix.S_REG | Parent -> Unix.S_DIR in
    if !written && not !failed && kind = target then begin
      failed := true;
      raise (Unix.Unix_error (Unix.EIO, "fsync", ""))
    end;
    Unix.fsync fd in
  let worker = start ~fsync state in
  ignore (observe worker);
  run worker;
  Alcotest.(check bool) "sync fault reached" true !failed

let unknown request_id response =
  check_string "outcome" "outcome_unknown" (str (get "status" response));
  check_string "request" request_id (str (get "request_id" (get "result" response)))

let failed_compose fault state =
  with_fault fault state (fun worker ->
    let refused = act worker "invalid" [ "kind", `String "compose" ] in
    check_string "nothing started" "failed_before_effect" (str (get "status" refused));
    unknown "opening" (compose worker "opening");
    let log = Filename.concat state "operator-quiz/log.jsonl" in
    let lines = In_channel.with_open_bin log In_channel.input_lines in
    check_int "complete line" 1 (List.length lines);
    let reopened = start state in
    ignore (observe reopened);
    ignore (one "read from the recorded session" (requests reopened));
    ignore (compose reopened "opening");
    check_strings "same request does not append twice" lines (In_channel.with_open_bin log In_channel.input_lines);
    let next = compose worker "next" in
    check_string "a separate action can finish" "confirmed" (str (get "status" next)))

let failed_dispute_body state =
  let first = start state and host = host_with_posts () in
  let ask = asked first host in
  answer_ask host ask (`Assoc [ "kind", `String "chose"; "choice_ids", `List [ `String "a" ] ]);
  run_host first host;
  let log = Filename.concat state "operator-quiz/log.jsonl" in
  let requests_dir = Filename.concat state "operator-quiz/requests" in
  let before = read_file log and kept = Sys.readdir requests_dir in
  with_fault Parent state (fun worker ->
    let response = act worker "appeal"
        [ "kind", `String "dispute"; "ask_id", get "request_id" ask;
          "question_id", `String "q1"; "note", `String "look again" ] in
    unknown "appeal" response;
    check_string "failed before the log append" before (read_file log);
    check_int "a grade request was renamed" (Array.length kept + 1) (Array.length (Sys.readdir requests_dir));
    check_int "no grade was published" 0 (List.length (requests worker)))

let () =
  let case name test = Alcotest.test_case name `Quick (with_dir test) in
  Alcotest.run "operator_quiz_worker_writes"
    [ "act", [
        case "compose file sync" (failed_compose File);
        case "compose directory sync" (failed_compose Parent);
        case "dispute body directory sync before log append" failed_dispute_body;
      ] ]

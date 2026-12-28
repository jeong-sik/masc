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

let retry_worker state path =
  let failed = Unix.stat (Filename.concat state path) in
  let fsync fd =
    let actual = Unix.fstat fd in
    if (failed.st_dev, failed.st_ino) = (actual.st_dev, actual.st_ino)
    then raise (Unix.Unix_error (Unix.EIO, "fsync", ""));
    Unix.fsync fd in
  let worker = start ~fsync state in
  ignore (observe worker);
  worker

let recovered_log_entry state =
  with_fault Parent state (fun worker -> unknown "first" (compose worker "first"));
  let second = retry_worker state "operator-quiz" in
  unknown "second" (compose second "second")

let recovered_session state =
  with_fault File state (fun worker -> unknown "first" (compose worker "first"));
  let again = retry_worker state "operator-quiz/log.jsonl" in
  unknown "first" (compose again "first");
  let ready = start state in
  ignore (observe ready);
  check_string "can resume" "confirmed" (str (get "status" (compose ready "first")));
  check_int "only one session" 1 (log_events (quiz state))

let appeal worker id ask_id =
  act worker id [ "kind", `String "dispute"; "ask_id", `String ask_id;
                  "question_id", `String "q1"; "note", `String "look again" ]

let reuse_grade_body state =
  let module H = Operator_quiz_fake_host in
  let quiz = H.quiz state in
  let session = H.asked quiz [ first_quote ] in
  H.answer quiz session [ Q.Parts.Response.Chose [ "a" ] ];
  let ask = ask_id quiz session in
  let initial = log_events quiz in
  with_fault Parent state (fun worker -> unknown "first" (appeal worker "first" ask));
  let again = retry_worker state "operator-quiz/requests" in
  unknown "retry" (appeal again "retry" ask);
  check_int "do not publish a reference to an unsynced body" initial (log_events quiz);
  let ready = start state in
  ignore (observe ready);
  check_string "published after recovery" "confirmed" (str (get "status" (appeal ready "next" ask)));
  ignore (one "one grade" (requests ready))

let changed_orphan_body state =
  let module H = Operator_quiz_fake_host in
  let quiz = H.quiz state in
  let session = H.asked quiz [ first_quote ] in
  H.answer quiz session [ Q.Parts.Response.Chose [ "a" ] ];
  let ask = ask_id quiz session in
  let initial = log_events quiz in
  let directory = Addon_records.Blobs.directory (Q.Log.blobs state Q.Log.Requests) in
  let before = Sys.readdir directory in
  with_fault Parent state (fun worker -> unknown "first" (appeal worker "first" ask));
  let added = Array.to_list (Sys.readdir directory) |> List.filter (fun f -> not (Array.mem f before)) in
  let file = Filename.concat directory (one "orphaned grade" added) in
  let retained = H.read_file file in
  H.write_file file "{}";
  let ready = start state in
  ignore (observe ready);
  let refused = appeal ready "retry" ask in
  check_string "no write started" "failed_before_effect" (str (get "status" refused));
  check_int "no reference to the wrong body" initial (log_events quiz);
  check_string "do not overwrite existing bytes" "{}" (H.read_file file);
  H.write_file file retained;
  check_string "retry after repair" "confirmed" (str (get "status" (appeal ready "retry" ask)));
  ignore (one "one recovered request" (requests ready))

let interrupted_dispute ~retry_other state =
  let module H = Operator_quiz_fake_host in
  let quiz = H.quiz state in
  let session = H.asked quiz ~questions:2 [ first_quote; (fun p -> draft (material p 1) "keepers") ] in
  H.answer quiz session Q.Parts.Response.[ Chose [ "a" ]; Wrote "they choose" ];
  quiz.host.grade <- status "invalid_output";
  run quiz.host quiz.flow;
  let ask_id = ask_id quiz session in
  (* Only the first line of a dispute batch reached disk. The next compose
     asks for its grade, or the same action does. *)
  let first = Q.Event.Disputed { ask_id; question_id = "q1"; note = "look again"; action_request_id = "d-1" } in
  (match Q.Log.append (Q.Log.create state) [ Q.Event.Grading first ] with
   | Ok () -> ()
   | Error error -> Alcotest.fail (Addon_records.Errors.message error));
  if retry_other then ignore (H.compose ~action:"second" ~opened_at:12. quiz);
  let worker = start state in
  ignore (observe worker);
  let before = log_events quiz in
  let finished = appeal worker "d-1" ask_id in
  check_string "finished" "confirmed" (str (get "status" finished));
  let request_id = str (get "grade_request_id" (get "result" finished)) in
  check_string "a grade of this question" (ask_id ^ "-grade-q1-0") request_id;
  check_int "only the missing request" (if retry_other then before else before + 1) (log_events quiz);
  ignore (one "listed once" (List.filter (fun request -> String.equal (str (get "request_id" request)) request_id)
    (requests worker)));
  check_string "the same answer again" request_id
    (str (get "grade_request_id" (get "result" (appeal worker "d-1" ask_id))))

let recovered_regrade ~complete state =
  let module H = Operator_quiz_fake_host in
  let quiz = H.quiz state in
  let session = H.asked quiz [ first_quote ] in
  H.answer quiz session [ Q.Parts.Response.Wrote "facts" ];
  quiz.host.grade <- status "invalid_output";
  run quiz.host quiz.flow;
  let before = log_events quiz in
  let id = H.compose ~action:"again" quiz in
  check_int "opening and grade" (before + 2) (log_events quiz);
  if not complete then begin
    let path = Flow.log_path quiz.flow in
    let lines = In_channel.with_open_bin path In_channel.input_lines in
    write_file path (String.concat "\n" (List.take (before + 1) lines) ^ "\n")
  end;
  let worker = start state in
  ignore (observe worker);
  let count = log_events quiz in
  let replay = compose worker "again" in
  if complete then begin
    check_string "the complete batch can be confirmed" "confirmed" (str (get "status" replay));
    check_string "session" id (str (get "session_id" (get "result" replay)))
  end else unknown "again" replay;
  check_int "recovery appends nothing" count (log_events quiz)

let grade_on_the_previous_frame_boundary state =
  let module H = Operator_quiz_fake_host in
  let quiz = H.quiz state in
  let session = H.asked quiz [first_quote] in
  (* Isolate the listing boundary from the independent summary envelope. *)
  let prompts = { H.prompts with grade = String.make 8192 'g' } in
  quiz.flow <- Q.Flow.create ~state ~prompts ~fits:H.all_fit;
  H.answer quiz session [Q.Parts.Response.Wrote "facts"];
  quiz.host.grade <- status "invalid_output";
  run quiz.host quiz.flow;
  let original_id = H.compose ~action:"again" quiz in
  let grade = one "pending grade"
    (List.filter (fun request -> get "output" request = `String "grade") (H.listing quiz)) in
  let frame = former_listing_size [grade] in
  let count = log_events quiz in
  let retry max_reply_bytes =
    let worker = start ~max_reply_bytes state in
    ignore (observe worker);
    compose worker "again" in
  let replay = retry frame in
  check_string "recoverable at the old limit" "confirmed" (str (get "status" replay));
  check_string "same session" original_id (str (get "session_id" (get "result" replay)));
  unknown "again" (retry (Worker.Reply.listing_bytes grade - 1));
  check_int "neither replay appends" count (log_events quiz)

let pending_grade_delivery state =
  let module H = Operator_quiz_fake_host in
  let quiz = H.quiz state in
  let session = H.asked quiz [ first_quote ] in
  (* A longer prompt stays in the retained request. The row only shows
     the question, so an observation can still describe a blocked grade. *)
  let prompts = { H.prompts with grade = String.make 32768 'g' } in
  quiz.flow <- Q.Flow.create ~state ~prompts ~fits:H.all_fit;
  H.answer quiz session [ Q.Parts.Response.Wrote "facts" ];
  let grade = one "pending grade" (H.listing quiz) in
  let required = Worker.Reply.bytes (Worker.Reply.listing [ grade ]) in
  ignore (H.compose ~action:"next" quiz);
  let read = one "other pending request" (List.filter (fun req ->
      get "kind" req = `String "read_records") (H.listing quiz)) in
  let count = log_events quiz in
  let grading output =
    get "grading" (get "fields" (one "question" (rows output "quiz/questions"))) in
  let ordinary = start state in
  let args = `Assoc [ "context", context; "binding", `Assoc binding_json; "sources", `List [] ] in
  let original = call ordinary "lane_observe" args in
  let packet = match original.structured_content with Some packet -> packet | None -> Alcotest.fail "no observation" in
  let instance_id = str (get "instance_id" context) in
  let retained = match Lane_worker_reply.observation_bytes ~instance_id ~seq:max_int
    ~encoded_bytes:(String.length (Yojson.Safe.to_string packet)) ~related_ids:(fun _ -> [])
    (items (get "rows" packet)) with
    | Ok size -> Int64.to_int size | Error detail -> Alcotest.fail detail in
  (* Only adding the blocked grade's delivery detail pushes this
     observation over the limit. Keep that detail on the private page. *)
  let boundary = max retained (Worker.Reply.bytes original) in
  let tight = start ~max_reply_bytes:boundary state in
  let brief = observe tight in
  let history = Study_pages.materialize tight (Study_pages.revision brief) in
  let waiting = grading history in
  let details = get "delivery" waiting in
  check_string "the diagnostic survived paging" "exceeds_frame" (str (get "state" details));
  Alcotest.(check bool) "the original grade and its measured size" true
    (get "request_id" waiting = get "request_id" grade
     && get "max_reply_bytes" details = `Int boundary && get "required_bytes" details = `Int required);
  let limit = required - 1 in
  let smaller = start ~max_reply_bytes:limit state in
  let issue = grading (observe smaller) in
  check_string "still waiting" "waiting" (str (get "state" issue));
  Alcotest.(check bool) "unchanged request" true (get "request_id" issue = get "request_id" grade);
  Alcotest.(check bool) "small request still listed" true
    (Yojson.Safe.equal read (one "listed when mixed" (requests smaller)));
  let delivery = get "delivery" issue in
  check_string "observable reason" "exceeds_frame" (str (get "state" delivery));
  Alcotest.(check bool) "actual reserved wire bytes" true (get "required_bytes" delivery = `Int required);
  Alcotest.(check bool) "current limit" true (get "max_reply_bytes" delivery = `Int limit);
  let restored = start ~max_reply_bytes:required state in
  Alcotest.(check bool) "exact boundary clears the diagnostic" true
    (Yojson.Safe.equal (observe ordinary) (observe restored));
  Alcotest.(check bool) "no diagnostic on an eligible grade" true
    (get "delivery" (grading (observe restored)) = `Null);
  let saved = H.session quiz session in
  let posed = one "one question" saved.posed in
  let pending = match Q.Session.outstanding_grade saved posed.question_id with
    | Some requested -> requested
    | None -> Alcotest.fail "grade consumed by observation" in
  let path = H.ok "body path" (Addon_records.Blobs.path (Q.Log.blobs state Q.Log.Requests) pending.digest) in
  Sys.rename path (path ^ ".held");
  Fun.protect ~finally:(fun () -> Sys.rename (path ^ ".held") path) (fun () ->
    let unavailable = grading (observe smaller) in
    check_string "missing body stays pending" "waiting" (str (get "state" unavailable));
    check_string "missing is not oversized" "body_unavailable"
      (str (get "state" (get "delivery" unavailable))));
  Alcotest.(check bool) "reread restored body" true (Yojson.Safe.equal issue (grading (observe smaller)));
  let retained = H.read_file path in
  Fun.protect ~finally:(fun () -> H.write_file path retained) (fun () ->
    H.write_file path (String.make (String.length retained) '!');
    let invalid = grading (observe smaller) in
    check_string "replaced at the same length" "body_unavailable"
      (str (get "state" (get "delivery" invalid))));
  Alcotest.(check bool) "restored bytes are eligible again" true
    (Yojson.Safe.equal (observe ordinary) (observe restored));
  Alcotest.(check bool) "restored bytes recover the measurement" true
    (Yojson.Safe.equal issue (grading (observe smaller)));
  check_int "observations never revise the log" count (log_events quiz)

let independent_grades ~copy_other state =
  let module H = Operator_quiz_fake_host in
  let quiz = H.quiz state in
  let session = H.asked quiz ~questions:2 [ first_quote; (fun p -> draft (material p 1) "keepers") ] in
  H.answer quiz session Q.Parts.Response.[ Wrote "facts"; Wrote "they choose" ];
  let left, right = match H.listing quiz with
    | [left; right] -> left, right
    | _ -> Alcotest.fail "two grades expected" in
  let saved = H.session quiz session in
  let path question_id =
    let pending = match Q.Session.outstanding_grade saved question_id with
      | Some grade -> grade
      | None -> Alcotest.fail "no grade" in
    H.ok "path" (Addon_records.Blobs.path (Q.Log.blobs state Q.Log.Requests) pending.digest) in
  let worker = start state in
  ignore (observe worker);
  let file = path "q1" in
  let backup = file ^ ".held" in
  let result = `Assoc [ "status", `String "invalid_output"; "detail", `String "x" ] in
  let count = log_events quiz in
  Sys.rename file backup;
  Fun.protect ~finally:(fun () -> Sys.rename backup file) (fun () ->
    if copy_other then H.write_file file (H.read_file (path "q2"));
    let available = one "the independent pending grade" (requests worker) in
    Alcotest.(check bool) "the surviving grade keeps its own body" true (Yojson.Safe.equal available right);
    let grades = List.map (fun row -> get "grading" (get "fields" row)) (rows (observe worker) "quiz/questions") in
    let blocked = List.filter (fun grade -> get "delivery" grade <> `Null) grades in
    let issue = one "only the bad body" blocked in
    Alcotest.(check bool) "a copy must not reuse the other grade's measurement" true
      (get "request_id" issue = get "request_id" left);
    Alcotest.(check bool) "not a superseded result" true (Result.is_error (H.deliver quiz left result));
    check_int "nothing consumed on corruption" count (log_events quiz);
    Alcotest.(check bool) "another result can finish" true (H.ok "healthy" (H.deliver quiz right result));
    Alcotest.(check bool) "only an unreadable request is an error" true (Result.is_error (H.listing_result quiz)));
  let restored = start state in
  ignore (observe restored);
  Alcotest.(check bool) "the original request recovers" true
    (Yojson.Safe.equal left (one "restored" (requests restored)));
  Alcotest.(check bool) "retry" true (H.ok "restored" (H.deliver quiz left result));
  check_int "each grade recorded once" (count + 2) (log_events quiz)

let changed_author_body state =
  let module H = Operator_quiz_fake_host in
  let quiz = H.quiz state in
  let first = H.asked quiz [ H.first_quote ] in
  H.answer quiz first [ Q.Parts.Response.Wrote "facts" ];
  quiz.host.board <- quiz.host.board @ [ H.post 4 "another ledger entry" ];
  quiz.host.author <- (fun _ -> None);
  let second = H.compose ~action:"second" quiz in
  H.run quiz.host quiz.flow;
  let author, grade = match H.listing quiz with
    | [author; grade] -> author, grade
    | _ -> Alcotest.fail "author and grade expected" in
  let requested = one "author event" (H.session quiz second).requests in
  let file = H.ok "author path" (Addon_records.Blobs.path (Q.Log.blobs state Q.Log.Requests) requested.digest) in
  let retained = H.read_file file in
  let result = `Assoc ["status", `String "invalid_output"] in
  Fun.protect ~finally:(fun () -> H.write_file file retained) (fun () ->
    H.write_file file (Yojson.Safe.to_string (H.merge author ["system", `String "a different prompt"]));
    Alcotest.(check bool) "same request ID but different content" true (Result.is_error (H.deliver quiz author result));
    Alcotest.(check bool) "grade still visible" true (Yojson.Safe.equal grade (one "grade" (H.listing quiz)));
    Alcotest.(check bool) "grade still deliverable" true (H.ok "deliver grade" (H.deliver quiz grade result)));
  Alcotest.(check bool) "author recovers" true (Yojson.Safe.equal author (one "author" (H.listing quiz)))

let missing_cursor_page state =
  let module H = Operator_quiz_fake_host in
  let quiz = H.quiz state in
  let session = H.asked quiz [ first_quote ] in
  H.answer quiz session [ Q.Parts.Response.Wrote "facts" ];
  let grade = one "pending grade" (H.listing quiz) in
  let page = (List.hd (H.session quiz session).material).digest in
  let file = H.ok "page" (Addon_records.Blobs.path (Q.Log.blobs state Q.Log.Pages) page) in
  ignore (H.compose ~action:"next" quiz);
  let earlier = H.listing quiz in
  let read = one "next read" (List.filter (fun row -> get "kind" row = `String "read_records") earlier) in
  let fresh = H.quiz state in
  let initial = log_events fresh in
  let result = `Assoc ["status", `String "invalid_output"] in
  Sys.rename file (file ^ ".held");
  Fun.protect ~finally:(fun () -> Sys.rename (file ^ ".held") file) (fun () ->
    let remaining = one "independent grade" (H.listing fresh) in
    Alcotest.(check bool) "same grade" true (Yojson.Safe.equal remaining grade);
    Alcotest.(check bool) "blocked read is not superseded" true (Result.is_error (H.deliver fresh read result));
    Alcotest.(check bool) "grade delivers without the cursor" true (H.ok "grade" (H.deliver fresh grade result));
    Alcotest.(check bool) "only blocked read" true (Result.is_error (H.listing_result fresh)));
  Alcotest.(check bool) "original read resumes" true
    (Yojson.Safe.equal read (one "recovered read" (H.listing fresh)));
  check_int "one grade consumed" (initial + 1) (log_events fresh)

let changed_cursor_page state =
  let module H = Operator_quiz_fake_host in
  let quiz = H.quiz state in
  let first = H.asked quiz [ H.first_quote ] in
  H.answer quiz first [ Q.Parts.Response.Chose ["a"] ];
  ignore (H.compose ~action:"next" quiz);
  let original = one "read" (H.listing quiz) in
  let file = (H.session quiz first).material
    |> List.map (fun (event : Q.Event.Material_read.t) ->
        H.ok "page" (Addon_records.Blobs.path (Q.Log.blobs state Q.Log.Pages) event.digest))
    |> List.find (fun file ->
        let body = Yojson.Safe.from_file file in
        get "next_cursor" (get "result" body) = get "after" original) in
  let retained = H.read_file file in
  let body = Yojson.Safe.from_string retained in
  let result = get "result" body in
  let changed = H.merge body ["result", H.merge result ["next_cursor", `String "other"]] in
  let req = get "request" body in
  let swapped = H.merge body ["request", `Assoc [
      "kind", `String "read_file"; "source_id", get "source_id" req; "request_id", get "request_id" req;
      "commit", `String (String.make 40 'a'); "path", `String "a.md"]] in
  List.iter (fun bad ->
    let fresh = H.quiz state in
    H.write_file file (Yojson.Safe.to_string bad);
    Fun.protect ~finally:(fun () -> H.write_file file retained) (fun () ->
      List.iter (fun q ->
        Alcotest.(check bool) "do not reroute this read" true (Result.is_error (H.listing_result q)))
        [fresh; quiz]);
    List.iter (fun q ->
      Alcotest.(check bool) "the original cursor and ID return together" true
        (Yojson.Safe.equal original (one "restored" (H.listing q)))) [fresh; quiz])
    [changed; swapped]

let torn_frame_error ~dispute state =
  let module H = Operator_quiz_fake_host in
  let quiz = H.quiz state in
  let session = H.asked quiz [ first_quote ] in
  let response =
    if dispute then Q.Parts.Response.Chose [ "a" ]
    else Q.Parts.Response.Wrote "facts" in
  H.answer quiz session [ response ];
  quiz.host.grade <- status "invalid_output";
  run quiz.host quiz.flow;
  let ask_id = ask_id quiz session in
  let open_flow () =
    Flow.create ~state ~prompts ~fits:(fun request ->
      not (get "kind" request = `String "exact_output" && get "output" request = `String "grade")) in
  let issue flow =
    if dispute then Result.is_ok (H.dispute { quiz with flow } ~action:"case" ~ask_id "why")
    else Result.is_ok (Flow.compose flow ~action_request_id:"case" ~binding ~opened_at:12. ~questions:1) in
  let path = Flow.log_path quiz.flow in
  Alcotest.(check bool) "original" true (issue (open_flow ()));
  Alcotest.(check bool) "both lines" true (issue (open_flow ()));
  let lines = In_channel.with_open_bin path In_channel.input_lines in
  let prefix = List.take (List.length lines - 1) lines in
  write_file path (String.concat "\n" prefix ^ "\n");
  Alcotest.(check bool) "missing failure line" false (issue (open_flow ()));
  check_strings "no automatic redispatch" prefix (In_channel.with_open_bin path In_channel.input_lines)

let () =
  let case name test = Alcotest.test_case name `Quick (with_dir test) in
  Alcotest.run "operator_quiz_worker_writes"
    [ "act", [
        case "compose file sync" (failed_compose File);
        case "compose directory sync" (failed_compose Parent);
        case "dispute body directory sync before log append" failed_dispute_body;
      ];
      "recovery", [
        case "reopened log directory still refuses sync" recovered_log_entry;
        case "a visible session may still be unsynced" recovered_session;
        case "an existing body needs a durable entry" reuse_grade_body;
        case "a changed orphan cannot be published" changed_orphan_body;
        case "complete regrade on compose" (recovered_regrade ~complete:true);
        case "recover a grade at the previous frame limit" grade_on_the_previous_frame_boundary;
        case "pending grade delivery after a limit change" pending_grade_delivery;
        case "independent grades with one missing body" (independent_grades ~copy_other:false);
        case "independent grades with one copied body" (independent_grades ~copy_other:true);
        case "a changed author cannot hold up an earlier grade" changed_author_body;
        case "a lost cursor page cannot strand a pending grade" missing_cursor_page;
        case "changed cursor and request header" changed_cursor_page;
        case "missing regrade after a session opened" (recovered_regrade ~complete:false);
        case "a dispute lost its oversized grade refusal" (torn_frame_error ~dispute:true);
        case "a compose lost its oversized grade refusal" (torn_frame_error ~dispute:false);
        case "a lone dispute line" (interrupted_dispute ~retry_other:false);
        case "another question follows a torn dispute" (interrupted_dispute ~retry_other:true);
      ] ]

open Masc_tui_protocol
open Test_protocol_net_fixture

let package max_reply_bytes =
  `Assoc ["resources", `Assoc ["max_reply_bytes", `Int max_reply_bytes]]

let page_protocol () =
  let module Pages = Wire_study_pages in
  let revision = " v:오늘 / 1 " and ask_id = "ask-7" in
  let frame = 512 in
  let start marker =
    Pages.start ~instance:(`Assoc ["package", package frame]) ~ask_id marker in
  let rejects label result = Alcotest.(check bool) label true (Result.is_error result) in
  List.iter (fun marker -> rejects "cannot start without an unambiguous revision" (start marker))
    [`Null; `Assoc []; `Assoc ["revision", `String " "];
     `Assoc ["revision", `String revision; "revision", `String "other"]];
  let first = expect_ok "start the published study" (start (`Assoc ["revision", `String revision])) in
  let request cursor offset =
    let args = Pages.arguments cursor in
    Alcotest.(check bool) "the worker sees the original revision and the raw byte offset" true
      (json_field "kind" args = `String "study_page" && json_field "revision" args = `String revision
       && json_field "ask_id" args = `String ask_id && json_field "offset" args = `Int offset)
  in
  request first 0;
  let page ?(revision = revision) ?(ask_id = ask_id) ?(bytes = 3) offset data =
    `Assoc [ "kind", `String "study_page"; "ask_id", `String ask_id; "revision", `String revision;
             "offset", `Int offset; "bytes", `Int bytes; "data_base64", `String data;
             "io.github.jeong-sik/masc.observation-effect", `String "reads_only" ] in
  List.iter (fun invalid -> rejects "the first page must fit and advance" (Pages.decode first invalid))
    [ page 0 ""; page 0 "%%%%"; page 0 "YR=="; page 0 "YWJjZA=="; page (-1) "YQ==";
      page ~bytes:0 0 "YQ=="; page ~bytes:(Sys.max_string_length + 1) 0 "YQ==";
      page ~bytes:frame 0 (String.make (frame + 4) 'A') ];
  let next = match expect_ok "first byte" (Pages.decode first (page 0 "YQ==")) with
    | { data = "a"; next = Some next } -> next
    | _ -> Alcotest.fail "a prefix is not the complete record" in
  request next 1;
  let valid = page 1 "YmM=" in
  List.iter (fun invalid -> rejects "never append a different or stalled page" (Pages.decode next invalid))
    [ page 1 ""; page 0 "YmM="; page 2 "Yw=="; page 1 "YWJj"; page ~bytes:2 1 "Yg==";
      page ~revision:(String.trim revision) 1 "YmM="; page ~ask_id:"other" 1 "YmM=";
      `Assoc (("offset", `Int 1) :: Yojson.Safe.Util.to_assoc valid);
      `Assoc ["kind", `String "study_changed"]; `Assoc ["kind", `String "study_unavailable"] ];
  match expect_ok "last two bytes" (Pages.decode next valid) with
  | { data = "bc"; next = None } -> ()
  | _ -> Alcotest.fail "the reader must stop exactly at the declared length"

let worker_rows () =
  let fixture = "fixtures/operator_quiz/grading/observation.json" in
  let root = if Sys.file_exists "test/fixtures" then "test" else "../.." in
  let output = Yojson.Safe.from_file (Filename.concat root fixture) in
  Yojson.Safe.Util.to_list (json_field "rows" output)

(* The projection used by test_operator_quiz_golden. The host adds the
   instance namespace and the live installation to the worker's output. *)
let observation ?explanation ?citations instance_id =
  let scope row =
    let name = Yojson.Safe.Util.to_string (json_field "lane_id" row) in
    let fields = List.remove_assoc "lane_id" (Yojson.Safe.Util.to_assoc row) in
    let fields = match name, explanation with
      | ("quiz/questions" | "quiz/review"), Some text ->
          let data = Yojson.Safe.Util.to_assoc (json_field "fields" row) in
          let data = match citations with
            | None -> data
            | Some sources -> ("sources", `List sources) :: List.remove_assoc "sources" data in
          let note = `Assoc ["topic", `String "History"; "summary", `String "Keep the original evidence.\n"] in
          ("fields", `Assoc (("study_note", note) :: ("explanation", `String text) :: data))
          :: List.remove_assoc "fields" fields
      | _, (None | Some _) -> fields
    in
    `Assoc (("lane_id", `String (instance_id ^ "/" ^ name)) :: fields)
  in
  let rows = worker_rows () in
  let instance =
    `Assoc [ "instance_id", `String instance_id; "runtime_presence", `String "live"; "stopping", `Bool false;
             "configuration", `Assoc ["id", `String "course"] ]
  in
  `Assoc ["instances", `List [instance]; "rows", `List (List.map scope rows)]

let inline query json =
  match Wire_study.decode query json with
  | Ok (Complete reply) -> Ok reply
  | Ok (Pages _) -> Alcotest.fail "a small study should not need a worker read"
  | Error _ as error -> error

let read_pages () =
  let open Wire_study in
  let study : Wire_lane_addons.study =
    { instance_id = "worker"; questions_lane = "quiz/questions"; sessions_lane = "quiz/sessions";
      measures_lane = "quiz/measures"; review_lane = "quiz/review" } in
  let target = { study; declaration_id = "course"; ask_id = "s01-ask"; title = "Course" } in
  let expected = expect_ok "unabridged study" (inline (Snapshot target) (observation study.instance_id)) in
  let summary = match expected with
    | Results { measures = Some counts; _ } -> counts
    | Results _ | Latest_answer _ | Recorded_awaiting_worker _ -> Alcotest.fail "missing published totals" in
  let decode = decode_pages target ~summary ~waits:Wire_study_wait.empty in
  let rows = worker_rows () in
  let lane id row = json_field "lane_id" row = `String id in
  let in_session id row = json_field "session_id" (json_field "fields" row) = `String id in
  let session id = List.find (fun row -> lane study.sessions_lane row && in_session id row) rows in
  let questions id = List.filter (fun row -> lane study.questions_lane row && in_session id row) rows in
  let reviews = List.filter (lane study.review_lane) rows in
  let totals = List.find (lane study.measures_lane) rows in
  let common = totals :: reviews in
  let bytes rows = Yojson.Safe.to_string (`List rows) in
  let focused = session "s01" :: questions "s01" @ common in
  let result = expect_ok "addressed record" (decode (bytes focused)) in
  Alcotest.(check bool) "all verdicts, review cards, citations and totals survive paging"
    true (result = expected);
  (match expect_ok "new answer before the worker sees it" (decode (bytes common)) with
   | Results { round = []; review = _ :: _; measures = Some _ } -> ()
   | Results _ | Latest_answer _ | Recorded_awaiting_worker _ -> Alcotest.fail "lost the cumulative review");
  let pointer = `Assoc ["lane_id", `String study.measures_lane;
    "fields", `Assoc (("study_pages", `Assoc ["revision", `String "late"])
                       :: Yojson.Safe.Util.to_assoc (json_field "fields" totals))] in
  List.iter (fun payload ->
    Alcotest.(check bool) "a mixed or incomplete record yields no partial score" true
      (Result.is_error (decode payload)))
    [ "["; "{}"; bytes reviews; bytes (totals :: common); bytes (pointer :: reviews);
      bytes (session "s02" :: focused); bytes (session "s02" :: questions "s01" @ common);
      bytes (questions "s02" @ focused); bytes (questions "s01" @ common);
      bytes (`Assoc ["lane_id", `String "other/quiz/review"; "fields", `Assoc []] :: common);
      bytes (`Assoc ["lane_id", `String study.review_lane; "fields", `Assoc []] :: common);
      bytes (`Assoc ["lane_id", `String study.measures_lane;
                     "fields", `Assoc (("invalid", `String "\255")
                       :: Yojson.Safe.Util.to_assoc (json_field "fields" totals))] :: reviews) ]

let grading_waits () =
  let open Wire_study in
  let study : Wire_lane_addons.study =
    { instance_id = "worker"; questions_lane = "quiz/questions"; sessions_lane = "quiz/sessions";
      measures_lane = "quiz/measures"; review_lane = "quiz/review" } in
  let target = { study; declaration_id = "course"; ask_id = "s01-ask"; title = "Course" } in
  let with_field name value json =
    `Assoc ((name, value) :: List.remove_assoc name (Yojson.Safe.Util.to_assoc json)) in
  let rows = worker_rows () in
  let lane row = json_field "lane_id" row in
  let fields = json_field "fields" in
  let session = List.find (fun row -> lane row = `String study.sessions_lane
    && json_field "session_id" (fields row) = `String "s01") rows in
  let question = List.find (fun row -> lane row = `String study.questions_lane
    && json_field "item_id" (fields row) = `String "why") rows in
  let totals = List.find (fun row -> lane row = `String study.measures_lane) rows in
  let marker = with_field "fields"
    (with_field "study_pages" (`Assoc ["revision", `String "v1"]) (fields totals)) totals in
  let refused = parse_json {|{"request_id":"g","reason":{"reason":"provider_unavailable",
    "detail":"private HTTP 401","until":100},"model":{"job":"course/grade","http_429_observed":true}}|} in
  let read ?(complete = true) ?(delivery = []) ?(duplicate = false) ?(verdict = "awaiting_judgment") waiting =
    let host = `Assoc ["waiting_complete", `Bool complete; "waiting", `List waiting] in
    let instance = `Assoc [
      "instance_id", `String study.instance_id; "runtime_presence", `String "live"; "stopping", `Bool false;
      "configuration", parse_json {|{"id":"course","revision":"v1"}|}; "incarnation", `String "worker";
      "phase", parse_json {|{"kind":"attached"}|}; "host_requests", host;
      "package", with_field "exact_outputs" (parse_json {|{"grade":{}}|}) (package 65536) ] in
    let grade = `Assoc (["state", `String "waiting"; "request_id", `String "g"] @ delivery) in
    let updated = fields question |> with_field "verdict" (`String verdict)
        |> with_field "grading" grade |> with_field "judgments" (`List []) in
    let row = with_field "fields" updated question in
    let focused = session :: totals :: (if duplicate then [row; row] else [row]) in
    let qualify row = with_field "lane_id"
        (`String (study.instance_id ^ "/" ^ Yojson.Safe.Util.to_string (lane row))) row in
    let body entries = `Assoc ["instances", `List [instance]; "rows", `List (List.map qualify entries)] in
    let direct = expect_ok "current sheet" (inline (Snapshot target) (body focused)) in
    let paged = match expect_ok "summary" (decode (Snapshot target) (body [marker])) with
      | Complete _ -> Alcotest.fail "expected a private study page"
      | Pages { target; summary; waits; _ } ->
          expect_ok "private page" (decode_pages target ~summary ~waits (Yojson.Safe.to_string (`List focused))) in
    Alcotest.(check bool) "a page inherits only the summary's host observations" true (direct = paged);
    match direct with
    | Results { round = card :: _; _ } -> card.grading_problem
    | _ -> Alcotest.fail "the answered question disappeared" in
  let check = Alcotest.(check bool) in
  let limited = Some (Grade_wait (Some (Provider_unavailable {
      limited = true; authentication = false; denied = false }))) in
  check "only a typed rate limit and no time for an event-driven wait" true (read [refused] = limited);
  check "an earlier verdict does not hide the current grading request" true
    (read ~verdict:"correct" [refused] = limited);
  let open Wire_study_wait in
  let observed ?(extra = []) name =
    let reason = `Assoc (("reason", `String name) :: ("detail", `String "private HTTP 401") :: extra) in
    read [with_field "reason" reason refused] in
  let diagnosed expected = Some (Grade_wait (Some expected)) in
  List.iter (fun (name, expected) ->
      check name true (observed name = diagnosed expected))
    ["lane_unconfigured", Not_connected; "lane_off", Disabled; "no_admitted_slots", No_slots;
     "lane_registry_unavailable", Registry_unavailable; "provider_auth_refused", Authentication_refused;
     "provider_configuration_refused", Configuration_refused; "attempt_in_progress", In_progress;
     "patch_walk_ringing", Awaiting_patch; "patch_walk_awaited", Awaiting_patch;
     "patch_walk_unanswered", Patch_unanswered; "patch_walk_unreadable", Patch_unreadable;
     "patch_walk_refused", Patch_refused; "patch_walk_unheard", Patch_unheard Unknown_cause];
  List.iter (fun (cause, expected) ->
      check cause true (observed ~extra:["cause", `String cause] "patch_walk_unheard" =
                        diagnosed (Patch_unheard expected)))
    ["no_server_fiber", No_server_fiber; "server_stopping", Server_stopping;
     "patches_unread", Patches_unread; "pass_raised", Pass_raised;
     "no_walk_took", No_walk_took; "walk_refused", Walk_refused; "unknown", Unknown_cause];
  let hold name time = observed ~extra:["until", time] name in
  check "a timed hold has a host-published instant" true
    (match hold "every_slot_held" (`Int 2_000_000_000), hold "patch_walk_held" (`Int 2_000_000_000) with
     | Some (Grade_wait (Some (Model_held (Some instant)))),
       Some (Grade_wait (Some (Patch_held (Some at)))) -> String.equal instant at
     | _ -> false);
  check "a malformed time never creates a retry" true
    (hold "every_slot_held" (`Int 0) = diagnosed (Model_held None)
     && hold "patch_walk_held" (`String "private") = diagnosed (Patch_held None));
  let unrelated = with_field "model" (parse_json {|{"job":"another/grade","http_429_observed":true}|}) refused in
  let all = with_field "model" (parse_json {|{"job":"course/grade","http_429_observed":true,
    "http_401_observed":true,"http_403_observed":true}|}) refused in
  check "only the declared job can carry provider flags" true
    (read [unrelated] = diagnosed (Provider_unavailable {limited=false; authentication=false; denied=false})
     && read [all] = diagnosed (Provider_unavailable {limited=true; authentication=true; denied=true}));
  check "a partial or ambiguous observation cannot explain the answer" true
    (List.for_all (fun grade -> grade = Some (Grade_wait None)) [read ~complete:false [refused]; read [refused; refused];
      read ~duplicate:true [refused]; read [with_field "request_id" (`String "other") refused]]);
  check "a worker refusal takes precedence" true
    (read ~delivery:["delivery", parse_json {|{"state":"grants_changed"}|}] [refused] = Some Grants_changed)

let resolve_replacement () =
  let open Wire_study in
  let ask declaration_id ask_id worker answered_at =
    let study = [
      "instance_id", `String worker; "questions_lane", `String "quiz/questions";
      "sessions_lane", `String "quiz/sessions";
      "review_lane", `String "quiz/review"; "measures_lane", `String "quiz/measures" ] in
    `Assoc [ "declaration_id", `String declaration_id; "ask_id", `String ask_id;
             "title", `String "Course"; "asked_at", `Int 1; "questions", `List [];
             "study", `Assoc study;
             "resolution", `Assoc [ "state", `String "answered"; "answered_at", `Int answered_at;
                                    "answered_question_ids", `List [`String "q1"] ] ]
  in
  let others = [ask "other" "s01-ask" "wrong-course" 4; ask "course" "later" "wrong-ask" 3] in
  let newest = expect_ok "latest answered study" (inline Latest (`Assoc ["asks", `List others])) in
  (match newest with
   | Latest_answer (Some { declaration_id = "other"; _ }) -> ()
   | Latest_answer _ | Recorded_awaiting_worker _ | Results _ -> Alcotest.fail "did not find the newest answer");
  let while_stopped ?(rest = others) fields =
    let newer = Yojson.Safe.Util.to_assoc (ask "course" "s01-ask" "gone" 5) in
    let waiting = `Assoc (("study", `Assoc fields) :: List.remove_assoc "study" newer) in
    inline Latest (`Assoc ["asks", `List (waiting :: rest)]) in
  let waiting = ["state", `String "waiting_for_worker"] and disabled = ["state", `String "disabled"] in
  Alcotest.(check bool) "wait for the latest enabled installation during a restart" true
    (while_stopped waiting = Ok (Recorded_awaiting_worker { declaration_id = "course"; ask_id = "s01-ask" }));
  Alcotest.(check bool) "a disabled installation does not hide the latest enabled answer" true
    (while_stopped disabled = Ok newest);
  Alcotest.(check bool) "no worker lookup when all the quizzes are disabled" true
    (while_stopped ~rest:[] disabled = Ok (Latest_answer None));
  List.iter (fun state ->
      Alcotest.(check bool) "a waiting invitation cannot name an old worker" true
        (Result.is_error (while_stopped (("instance_id", `String "gone") :: state))))
    [waiting; disabled];
  let query = Resolve { declaration_id = "course"; ask_id = "s01-ask" } in
  Alcotest.(check string) "only the addressed question"
    "/api/v1/lane-addons/asks?declaration_id=course&ask_id=s01-ask" (path query);
  List.iter (fun row ->
      Alcotest.(check bool) "cannot switch the installation or question" true
        (Result.is_error (inline query row))) others;
  let address = json_field "study" (ask "course" "s01-ask" "replacement" 2) in
  let resolve study resolution =
    expect_ok "resolve answer" (inline query (`Assoc [
        "declaration_id", `String "course"; "ask_id", `String "s01-ask"; "study", study;
        "resolution", resolution ])) in
  let state name = `Assoc ["state", `String name] in
  List.iter (function
      | Latest_answer None -> ()
      | Latest_answer (Some _) | Recorded_awaiting_worker _ | Results _ -> Alcotest.fail "an unavailable question led to a grade")
    [resolve `Null `Null; resolve address (state "open"); resolve address (state "withdrawn")];
  Alcotest.(check bool) "a missing worker does not undo the answer" true
    (resolve `Null (state "answered")
     = Recorded_awaiting_worker { declaration_id = "course"; ask_id = "s01-ask" });
  match resolve address (state "answered") with
  | Latest_answer (Some target) ->
      let snapshot = Snapshot target in
      Alcotest.(check string) "inspect only the worker named by the answer receipt"
        "/api/v1/lane-addons?instance_id=replacement" (path snapshot);
      Alcotest.(check bool) "the original worker no longer supplies the score" true
        (Result.is_error (inline snapshot (observation "old")));
      (match expect_ok "the new worker has this answer" (inline snapshot (observation "replacement")) with
       | Results { round = {item_id = "multi"; _} :: _; _ } -> ()
       | Results _ | Latest_answer _ | Recorded_awaiting_worker _ -> Alcotest.fail "the replacement did not resume this answer")
  | Latest_answer None | Recorded_awaiting_worker _ | Results _ -> Alcotest.fail "the answer was lost during replacement"

let read_observation () =
  resolve_replacement ();
  let open Wire_study in
  let study : Wire_lane_addons.study =
    { instance_id = "worker"; questions_lane = "quiz/questions";
      measures_lane = "quiz/measures"; review_lane = "quiz/review"; sessions_lane = "quiz/sessions" }
  in
  let json = observation study.instance_id in
  let report ?(json = json) ask_id =
    let target = { declaration_id = "course"; ask_id; title = "Course"; study } in
    match expect_ok "published observation" (inline (Snapshot target) json) with
    | Results results -> results
    | Latest_answer _ | Recorded_awaiting_worker _ -> Alcotest.fail "expected the observed round"
  in
  let graded = report "s01-ask" in
  (match graded.round with
   | [ { verdict = Correct; response = Some ["Plans"; "Facts"];
         expected = Choices ["Facts"; "Plans"]; _ };
       { verdict = Void; response = Some ["facts, I think"];
         expected = Withheld; rationale = Some "the quote is gone"; _ };
       { verdict = Skipped; response = None; _ } ] -> ()
   | _ -> Alcotest.fail "the graded round lost the multi-choice, written or skipped answer");
  (match graded.review, graded.measures with
   | [ { item_id = "keepers"; verdict = Skipped; _ };
       { item_id = "twice-judged"; verdict = Incorrect; expected = Withheld; rationale = Some "facts only";
         response = Some ["Facts"]; sources = [{ pin = "p-3"; _ }]; _ };
       { item_id = "twice"; verdict = Incorrect; expected = Choices ["Facts"];
         response = Some ["Plans"]; judgment_id = None; _ } ],
     Some { score = { n = 2; d = 5 }; participation = { n = 5; d = 8 }; _ } -> ()
   | _ -> Alcotest.fail "the review or totals did not come from the worker");
  let review_rows = Yojson.Safe.Util.to_list (json_field "rows" json)
    |> List.filter (fun row ->
         json_field "lane_id" row = `String (study.instance_id ^ "/" ^ study.review_lane)) in
  let review_only = `Assoc ["instances", json_field "instances" json; "rows", `List review_rows] in
  let isolated = report ~json:review_only "s01-ask" in
  Alcotest.(check bool) "review contains the graded responses without any question history" true
    (isolated.round = [] && isolated.review = graded.review);
  Alcotest.(check bool) "the open round has no answer key" true ((report "s06-ask").round = []);
  let target = { declaration_id = "course"; ask_id = "s04-ask"; title = "Course"; study } in
  let observe citations = inline (Snapshot target) (observation ~explanation:"Evidence" ~citations study.instance_id) in
  let source quote = `Assoc ["source_id", `String "Wiki"; "pin", `String "demo@1"; "quote", `String quote] in
  Alcotest.(check bool) "a note cannot be shown with missing or blank evidence" true
    (Result.is_error (observe []) && Result.is_error (observe [source " "]));
  (match expect_ok "original citation" (observe [source "  code\n"]) with
   | Results { round = [{ sources = [{ quote = "  code\n"; _ }]; _ }]; _ } -> ()
   | _ -> Alcotest.fail "a citation lost its original spacing");
  let json = observation ~explanation:"Original reasoning" study.instance_id in
  (match (report ~json "s04-ask").round with
   | [{ item_id = "twice"; verdict = Incorrect; expected = Choices ["Facts"];
        response = Some ["Plans"]; explanation = Some "Original reasoning";
        study_note = Some { topic = "History"; summary = "Keep the original evidence.\n" }; _ }] -> ()
   | _ -> Alcotest.fail "the answer marked by the original key must retain its lesson");
  (match (report ~json "s02-ask").round, (report ~json "s03-ask").round with
   | [ { verdict = Correct; expected = Withheld; explanation = None; study_note = None;
         response = Some ["Plans"]; rationale = Some "both are in the post";
         sources = [{ pin = "p-3"; _ }]; _ } ],
     [ { verdict = Incorrect; expected = Withheld; explanation = None; study_note = None;
         response = Some ["Facts"]; rationale = Some "facts only";
         sources = [{ pin = "p-3"; _ }]; _ } ] -> ()
   | _ -> Alcotest.fail "a reversed judgment must replace the author's lesson in both directions");
  (match report ~json "s01-ask" with
   | { round = [ { expected = Choices _; explanation = Some "Original reasoning"; _ };
                 { expected = Withheld; explanation = None; study_note = None; _ };
                 { verdict = Skipped; expected = Choices _; explanation = Some _; _ } ];
       review = [ { expected = Choices _; explanation = Some _; study_note = Some _; _ };
                  { item_id = "twice-judged"; expected = Withheld; explanation = None; study_note = None;
                    rationale = Some "facts only"; response = Some ["Facts"]; _ };
                  { item_id = "twice"; expected = Choices ["Facts"]; response = Some ["Plans"];
                    explanation = Some "Original reasoning"; _ } ]; _ } -> ()
   | _ -> Alcotest.fail "only usable keys can teach the original explanation in either view")

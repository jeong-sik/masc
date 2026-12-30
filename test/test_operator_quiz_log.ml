(* masc.operator_quiz's log: events read back as written and are written
   byte for byte as the 0.6.x Python worker wrote them, strict lines, and
   the session fold. The cases are those of the Python worker's log tests
   at 8b99be90f7c. *)

module Q = Operator_quiz
module E = Q.Event
module P = Q.Parts
module Session = Q.Session
module Grant = Addon_records.Grant
module Source = Addon_records.Source

let message = Addon_records.Errors.message
let ok what = function Ok value -> value | Error error -> Alcotest.failf "%s: %s" what (message error)
let refused what = function Ok _ -> Alcotest.failf "%s: accepted" what | Error error -> message error
let contains text sub = Addon_records.Json.contains text ~sub
let json = Yojson.Safe.from_string
let fields_of value = match value with `Assoc fields -> fields | _ -> Alcotest.fail "not an object"

let with_dir test () =
  let dir = Filename.temp_dir "operator-quiz" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> test dir)

let read_file path = In_channel.with_open_bin path In_channel.input_all
let write_file path text = Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel text)

let append_file path text =
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 path (fun channel ->
    Out_channel.output_string channel text)

let event = Alcotest.testable (fun ppf event -> Format.pp_print_string ppf (Yojson.Safe.to_string (E.to_json event))) E.equal

let grant source_id kind paths =
  ok "grant" (Grant.of_json (`Assoc [ "source_id", `String source_id; "kind", `String kind;
                                      "paths", `List (List.map (fun path -> `String path) paths) ]))

let grants = [ grant "board" "board" []; grant "masc" "repository" [ "changelog.d/" ] ]
let zeros = String.make 64 '0'

let source =
  ok "source" (Source.of_json (`Assoc [ "kind", `String "board_post"; "source_id", `String "board"; "pin", `String "p-1";
                                        "quote", `String "the ledger records facts"; "sha256", `String zeros ]))

let question =
  fields_of (json {|{"question_id":"q1","header":"Ledger","prompt":"What does the ledger hold?","mode":"single",
                     "free_text":{"kind":"choices_only"},
                     "choices":[{"choice_id":"a","label":"Facts","description":null},
                                {"choice_id":"b","label":"Plans","description":null}]}|})

let opened ?(session_id = "s1") ?(action = "act-1") ?(questions = 1) () =
  E.Session_opened { session_id; action_request_id = action; questions; grants; language = "ko"; opened_at = 1.0 }

let posed_with ?(session_id = "s1") ?(ask_id = "ask-1") ?(question_id = "q1") ?(question = question) key =
  E.Posed { session_id; ask_id; question_id; item_id = "item-1"; topic = "ledger"; question; key;
            explanation = None; study_note = None; sources = [ source ] }

let posed ?session_id ?ask_id ?question_id () = posed_with ?session_id ?ask_id ?question_id (P.Key.Choices [ "a" ])

let answered_with ?(ask_id = "ask-1") response =
  E.Answer_received { ask_id; answers = [ { P.Answer.question_id = "q1"; response } ];
                      responder = [ "surface", `String "tui" ]; answered_at = 2.0 }

let answered ?ask_id ?(choice = "a") () = answered_with ?ask_id (P.Response.Chose [ choice ])
let digest digit = String.make 64 digit
let material session_id request_id = E.Material_read { session_id; request_id; digest = digest '1' }

let requested ?(question_id = "q1") request_id digit =
  E.Grading (E.Grade_requested { ask_id = "ask-1"; question_id; request_id; digest = digest digit })

let judged ?(rationale = "facts") judgment request_id =
  E.Grading (E.Judged { ask_id = "ask-1"; question_id = "q1"; judgment; rationale; request_id })

let grade_failed ?detail kind request_id =
  E.Grading (E.Grade_failed { ask_id = "ask-1"; question_id = "q1"; request_id; kind; detail })

let disputed ?(note = "no") action_request_id =
  E.Grading (E.Disputed { ask_id = "ask-1"; question_id = "q1"; note; action_request_id })

let failed session_id reason = E.Session_failed { session_id; reason }

let author_request =
  E.Exact_requested { session_id = "s1"; request_id = "author-1"; output = P.Exact_output.Author;
                      digest = digest '2'; phase = None }

let context ?(request_id = "author-1") () =
  E.Author_context_recorded { session_id = "s1"; request_id; history_scope = P.History_scope.All }

let every_event =
  [ opened ~questions:3 (); material "s1" "read-1"; author_request; context ();
    E.Draft_rejected { session_id = "s1"; request_id = "author-1"; index = 1; reason = "quote not found in p-2" };
    posed (); answered ();
    requested "ask-1-grade-q1-0" '3'; grade_failed ~detail:"context_overflow" P.Grade_failure.Input_refused "ask-1-grade-q1-0";
    requested "ask-1-grade-q1-1" '4'; judged ~rationale:"the key names plans" P.Judgment.Void "ask-1-grade-q1-1";
    requested "ask-1-grade-q1-2" '5'; judged ~rationale:"facts, not plans" P.Judgment.Incorrect "ask-1-grade-q1-2";
    disputed ~note:"the post says plans too" "d-1";
    requested "ask-1-grade-q1-3" '6'; judged ~rationale:"the post says facts" P.Judgment.Correct "ask-1-grade-q1-3";
    opened ~session_id:"s2" ~action:"act-2" ();
    failed "s2" (P.Failure.Author_input_refused { request_id = "author-2"; refusal = "context_overflow" });
    opened ~session_id:"s3" ~action:"act-3" (); failed "s3" P.Failure.No_material;
    opened ~session_id:"s4" ~action:"act-4" (); failed "s4" (P.Failure.Result_exceeds_frame { request_id = "author-4" });
    opened ~session_id:"s5" ~action:"act-5" ();
    failed "s5" (P.Failure.Author_request_exceeds_frame { request_id = "author-5" }) ]

(* -- The file (LogFile). ------------------------------------------------ *)

let every_event_reads_back_as_written dir =
  let log = Q.Log.create dir in
  ok "append" (Q.Log.append log every_event);
  Alcotest.(check (list event)) "read back" every_event (ok "read" (Q.Log.read log));
  Alcotest.(check int) "sessions" 5 (List.length (ok "fold" (Session.fold every_event)))

(* What the Python worker at 8b99be90f7c wrote (quiz_log.Log.append) for the
   same events. *)
let python_lines =
  [
    {|{"event":"session_opened","session_id":"s1","action_request_id":"act-1","questions":3,"grants":[{"source_id":"board","kind":"board","paths":[]},{"source_id":"masc","kind":"repository","paths":["changelog.d/"]}],"language":"ko","opened_at":1760000000.123456}|};
    {|{"event":"material_read","session_id":"s1","request_id":"read-1","digest":"1111111111111111111111111111111111111111111111111111111111111111"}|};
    {|{"event":"exact_requested","session_id":"s1","request_id":"author-1","output":"author","digest":"2222222222222222222222222222222222222222222222222222222222222222"}|};
    {|{"event":"author_context_recorded","session_id":"s1","request_id":"author-1","history_scope":"open_debt_only"}|};
    {|{"event":"draft_rejected","session_id":"s1","request_id":"author-1","index":0,"reason":"인용 \"p-2\"\\ 없음\n\t\u0001 🧾|} ^ "\u{2028}" ^ {|"}|};
    {|{"event":"posed","session_id":"s1","ask_id":"ask-1","question_id":"q1","item_id":"item-1","topic":"원장","question":{"question_id":"q1","header":"장부","prompt":"What does the \"ledger\" hold?","mode":"single","free_text":{"kind":"choices_only"},"choices":[{"choice_id":"a","label":"Facts","description":null},{"choice_id":"b","label":"Plans","description":null}]},"key":{"kind":"choices","choice_ids":["a"]},"sources":[{"kind":"board_post","source_id":"board","pin":"p-1","quote":"the ledger records facts","sha256":"0000000000000000000000000000000000000000000000000000000000000000"}]}|};
    {|{"event":"posed","session_id":"s1","ask_id":"ask-1","question_id":"q2","item_id":"item-2","topic":"원장","question":{"question_id":"q2","header":"장부","prompt":"What does the \"ledger\" hold?","mode":"single","free_text":{"kind":"choices_only"},"choices":[]},"key":{"kind":"rubric","points":["facts","no plans"]},"sources":[]}|};
    {|{"event":"answer_received","ask_id":"ask-1","answers":[{"question_id":"q1","response":{"kind":"chose","choice_ids":["a","b"]}},{"question_id":"q2","response":{"kind":"wrote","text":"  facts  "}}],"responder":{"surface":"tui","n":1,"x":1.5,"ok":true,"none":null,"list":[1,"a"]},"answered_at":1e+16}|};
    {|{"event":"grade_requested","ask_id":"ask-1","question_id":"q2","request_id":"ask-1-grade-q2-0","digest":"3333333333333333333333333333333333333333333333333333333333333333"}|};
    {|{"event":"grade_failed","ask_id":"ask-1","question_id":"q2","request_id":"ask-1-grade-q2-0","kind":"request_exceeds_frame","detail":null}|};
    {|{"event":"grade_requested","ask_id":"ask-1","question_id":"q2","request_id":"ask-1-grade-q2-1","digest":"4444444444444444444444444444444444444444444444444444444444444444"}|};
    {|{"event":"grade_failed","ask_id":"ask-1","question_id":"q2","request_id":"ask-1-grade-q2-1","kind":"input_refused","detail":"context_overflow"}|};
    {|{"event":"grade_requested","ask_id":"ask-1","question_id":"q2","request_id":"ask-1-grade-q2-2","digest":"5555555555555555555555555555555555555555555555555555555555555555"}|};
    {|{"event":"judged","ask_id":"ask-1","question_id":"q2","judgment":{"kind":"incorrect"},"rationale":"facts, not plans","request_id":"ask-1-grade-q2-2"}|};
    {|{"event":"disputed","ask_id":"ask-1","question_id":"q2","note":"다시","action_request_id":"d-1"}|};
    {|{"event":"session_failed","session_id":"s2","reason":{"kind":"not_allowed","request_id":"ask-2","reason":"no [world.asks]"}}|};
    {|{"event":"session_failed","session_id":"s3","reason":{"kind":"author_invalid_output","request_id":"author-3"}}|};
    {|{"event":"session_failed","session_id":"s4","reason":{"kind":"author_input_refused","request_id":"author-4","refusal":"context_overflow"}}|};
    {|{"event":"session_failed","session_id":"s5","reason":{"kind":"author_outcome_unknown","request_id":"author-5"}}|};
    {|{"event":"session_failed","session_id":"s6","reason":{"kind":"no_question_passed"}}|};
    {|{"event":"session_failed","session_id":"s7","reason":{"kind":"no_material"}}|};
    {|{"event":"session_failed","session_id":"s8","reason":{"kind":"result_exceeds_frame","request_id":"author-8"}}|};
    {|{"event":"session_failed","session_id":"s9","reason":{"kind":"author_request_exceeds_frame","request_id":"author-9"}}|};
    {|{"event":"session_failed","session_id":"s10","reason":{"kind":"ask_request_exceeds_frame","request_id":"ask-10"}}|};
    {|{"event":"session_opened","session_id":"s11","action_request_id":"act-11","questions":1,"grants":[{"source_id":"board","kind":"board","paths":[]}],"language":"en","opened_at":1.5e-05}|}
  ]

let python_events =
  let question = fields_of (json {|{"question_id":"q1","header":"장부","prompt":"What does the \"ledger\" hold?",
                                    "mode":"single","free_text":{"kind":"choices_only"},
                                    "choices":[{"choice_id":"a","label":"Facts","description":null},
                                               {"choice_id":"b","label":"Plans","description":null}]}|}) in
  let rubric_question =
    List.map (function
      | "question_id", _ -> "question_id", `String "q2"
      | "choices", _ -> "choices", `List []
      | field -> field) question in
  let grade request_id kind detail =
    E.Grading (E.Grade_failed { ask_id = "ask-1"; question_id = "q2"; request_id; kind; detail }) in
  [ E.Session_opened { session_id = "s1"; action_request_id = "act-1"; questions = 3; grants; language = "ko";
                       opened_at = 1760000000.123456 };
    material "s1" "read-1"; author_request;
    E.Author_context_recorded { session_id = "s1"; request_id = "author-1"; history_scope = P.History_scope.Open_debt_only };
    E.Draft_rejected { session_id = "s1"; request_id = "author-1"; index = 0;
                       reason = "인용 \"p-2\"\\ 없음\n\t\001 🧾\u{2028}" };
    E.Posed { session_id = "s1"; ask_id = "ask-1"; question_id = "q1"; item_id = "item-1"; topic = "원장"; question;
              key = P.Key.Choices [ "a" ]; explanation = None; study_note = None; sources = [ source ] };
    E.Posed { session_id = "s1"; ask_id = "ask-1"; question_id = "q2"; item_id = "item-2"; topic = "원장";
              question = rubric_question; key = P.Key.Rubric [ "facts"; "no plans" ]; explanation = None;
              study_note = None; sources = [] };
    E.Answer_received
      { ask_id = "ask-1";
        answers = [ { P.Answer.question_id = "q1"; response = P.Response.Chose [ "a"; "b" ] };
                    { P.Answer.question_id = "q2"; response = P.Response.Wrote "  facts  " } ];
        responder = fields_of (json {|{"surface":"tui","n":1,"x":1.5,"ok":true,"none":null,"list":[1,"a"]}|});
        answered_at = 1e16 };
    requested ~question_id:"q2" "ask-1-grade-q2-0" '3'; grade "ask-1-grade-q2-0" P.Grade_failure.Request_exceeds_frame None;
    requested ~question_id:"q2" "ask-1-grade-q2-1" '4';
    grade "ask-1-grade-q2-1" P.Grade_failure.Input_refused (Some "context_overflow");
    requested ~question_id:"q2" "ask-1-grade-q2-2" '5';
    E.Grading (E.Judged { ask_id = "ask-1"; question_id = "q2"; judgment = P.Judgment.Incorrect;
                          rationale = "facts, not plans"; request_id = "ask-1-grade-q2-2" });
    E.Grading (E.Disputed { ask_id = "ask-1"; question_id = "q2"; note = "다시"; action_request_id = "d-1" });
    failed "s2" (P.Failure.Not_allowed { request_id = "ask-2"; reason = "no [world.asks]" });
    failed "s3" (P.Failure.Author_invalid_output { request_id = "author-3" });
    failed "s4" (P.Failure.Author_input_refused { request_id = "author-4"; refusal = "context_overflow" });
    failed "s5" (P.Failure.Author_outcome_unknown { request_id = "author-5" });
    failed "s6" P.Failure.No_question_passed; failed "s7" P.Failure.No_material;
    failed "s8" (P.Failure.Result_exceeds_frame { request_id = "author-8" });
    failed "s9" (P.Failure.Author_request_exceeds_frame { request_id = "author-9" });
    failed "s10" (P.Failure.Ask_request_exceeds_frame { request_id = "ask-10" });
    E.Session_opened { session_id = "s11"; action_request_id = "act-11"; questions = 1; grants = [ List.hd grants ];
                       language = "en"; opened_at = 1.5e-05 } ]

let lines_are_the_python_workers_bytes dir =
  let log = Q.Log.create dir in
  ok "append" (Q.Log.append log python_events);
  Alcotest.(check string) "bytes" (String.concat "" (List.map (fun line -> line ^ "\n") python_lines))
    (read_file (Q.Log.path log));
  Alcotest.(check (list event)) "read back" python_events (ok "read" (Q.Log.read (Q.Log.create dir)))

let an_unknown_field_or_event_names_its_line dir =
  let log = Q.Log.create dir in
  ok "append" (Q.Log.append log [ opened ~questions:3 () ]);
  let line = match E.to_json (opened ~session_id:"s2" ~action:"act-2" ()) with
    | `Assoc fields -> `Assoc (fields @ [ "x", `Int 1 ])
    | _ -> Alcotest.fail "an event is an object" in
  append_file (Q.Log.path log) (Yojson.Safe.to_string line ^ "\n");
  let problem = refused "unknown field" (Q.Log.read (Q.Log.create dir)) in
  Alcotest.(check bool) problem true (contains problem "line 2" && contains problem "unknown field x");
  write_file (Q.Log.path log) {|{"event":"judged_by_vibes"}|} ;
  append_file (Q.Log.path log) "\n";
  let problem = refused "unknown event" (Q.Log.read (Q.Log.create dir)) in
  Alcotest.(check bool) problem true (contains problem "line 1" && contains problem "judged_by_vibes")

(* The 0.6.x Python worker wrote lesson events when a quiz followed a
   lesson. No reader takes them now, so a log that holds one does not
   read. *)
let a_lesson_event_is_an_unknown_event () =
  List.iter (fun line ->
    let problem = refused line (Q.Event_reader.of_json (json line)) in
    Alcotest.(check bool) problem true (contains problem "is not an event of this package"))
    [ {|{"event":"follows_lesson","session_id":"s1","source_id":"lesson","since":1.0}|};
      {|{"event":"lesson_seen","instance_id":"i","observation_seq":1,"sha256":"a","rows":"b","scenes":[]}|};
      {|{"event":"lesson_unreadable","instance_id":"i","observation_seq":1,"sha256":"a","rows":"b","reason":"r"}|};
      {|{"event":"lesson_scope_applied","session_id":"s1","request_id":"author-1","kept":[]}|} ]

let a_session_names_the_grants_it_reads_exactly () =
  let base = match E.to_json (opened ()) with `Assoc fields -> fields | _ -> Alcotest.fail "an object" in
  let with_grants grants = `Assoc (List.map (function "grants", _ -> "grants", json grants | field -> field) base) in
  List.iter (fun (label, grants) -> ignore (refused label (Q.Event_reader.of_json (with_grants grants))))
    [ "a repository grant without paths", {|[{"source_id":"masc","kind":"repository","paths":[]}]|};
      "paths on a board grant", {|[{"source_id":"board","kind":"board","paths":["x/"]}]|};
      "a source named twice",
      {|[{"source_id":"board","kind":"board","paths":[]},{"source_id":"board","kind":"board","paths":[]}]|};
      "no grant", "[]" ]

(* Python kept the last of two equal keys. The question and the responder
   are kept as written, so one naming a key twice at any depth does not
   read, and is not written. *)
let a_kept_object_naming_a_key_twice_does_not_read dir =
  let log = Q.Log.create dir in
  ok "append" (Q.Log.append log [ opened () ]);
  let choices = json {|[{"choice_id":"a","label":"Facts","label":"Plans","description":null}]|} in
  let twice_in_choices = List.map (function "choices", _ -> "choices", choices | field -> field) question in
  let answer responder =
    E.Answer_received { ask_id = "ask-1"; answers = [ { P.Answer.question_id = "q1"; response = P.Response.Chose [ "a" ] } ];
                        responder; answered_at = 2.0 } in
  List.iter (fun (expected, events) ->
    write_file (Q.Log.path log)
      (String.concat "" (List.map (fun event -> Yojson.Safe.to_string (E.to_json event) ^ "\n") (opened () :: events)));
    let problem = refused expected (Q.Log.read (Q.Log.create dir)) in
    Alcotest.(check bool) problem true (contains problem expected && contains problem "line 2");
    ignore (refused ("append: " ^ expected) (Q.Log.append log events)))
    [ "posed.question names header twice",
      [ posed_with ~question:(question @ [ "header", `String "last" ]) (P.Key.Choices [ "a" ]) ];
      "posed.question names label twice", [ posed_with ~question:twice_in_choices (P.Key.Choices [ "a" ]) ];
      "answer_received.responder names surface twice",
      [ answer [ "client", json {|{"surface":"tui","surface":"web"}|} ] ] ]

let an_event_that_would_not_read_back_is_not_written dir =
  let log = Q.Log.create dir in
  ignore (refused "no question" (Q.Log.append log [ opened ~questions:0 () ]));
  Alcotest.(check bool) "no file" false (Sys.file_exists (Q.Log.path log))

(* quiz_log.Blobs(state, kind): the bodies of each kind in their own folder
   beside the log. *)
let kept_bodies_sit_beside_the_log_by_kind dir =
  let body = json {|{"request":{"kind":"read"},"result":{"text":"facts"}}|} in
  let page = digest 'a' and request = digest 'b' in
  let pages = Q.Log.blobs dir Q.Log.Pages and requests = Q.Log.blobs dir Q.Log.Requests in
  ok "page" (Addon_records.Blobs.write pages page body);
  ok "request" (Addon_records.Blobs.write requests request body);
  let file kind digest = Filename.concat (Filename.concat (Filename.concat dir "operator-quiz") kind) (digest ^ ".json") in
  Alcotest.(check (list bool)) "files" [ true; true; false; false ]
    (List.map Sys.file_exists
       [ file "pages" page; file "requests" request; file "pages" request; file "requests" page ]);
  Alcotest.(check bool) "page" true (Yojson.Safe.equal body (ok "read page" (Addon_records.Blobs.read pages page)));
  ignore (refused "a request digest among pages" (Addon_records.Blobs.read pages request))

(* -- Sessions. ------------------------------------------------------------ *)

let fold what events = ok what (Session.fold events)
let states events = List.map (fun (session : Session.t) -> Session.state_name session.state) (fold "fold" events)
let refuses label events = ignore (refused label (Session.fold events))
let request_ids = List.map (fun (requested : E.Grade_requested.t) -> requested.request_id)

let grading_events_follow_their_request () =
  let events = [ opened (); posed (); answered (); requested "g-0" '3' ] in
  let session = List.hd (fold "requested" events) in
  Alcotest.(check (list string)) "waiting" [ "g-0" ] (request_ids (Option.to_list (Session.outstanding_grade session "q1")));
  let session = List.hd (fold "judged" (events @ [ judged P.Judgment.Correct "g-0" ])) in
  Alcotest.(check (list string)) "nothing waits" [] (request_ids (Option.to_list (Session.outstanding_grade session "q1")));
  Alcotest.(check (list string)) "judged" [ "g-0" ]
    (List.map (fun (judged : E.Judged.t) -> judged.request_id) (Session.judgments_of session "q1"))

let a_rubric_key_reads_back_and_takes_no_choice_answer () =
  let rubric_question = List.map (function "choices", _ -> "choices", `List [] | field -> field) question in
  let rubric = posed_with ~question:rubric_question (P.Key.Rubric [ "facts" ]) in
  Alcotest.check event "reads back" rubric (ok "rubric" (Q.Event_reader.of_json (E.to_json rubric)));
  refuses "a choice on a rubric" [ opened (); rubric; answered () ];
  Alcotest.(check (list string)) "a written answer" [ "answered" ]
    (states [ opened (); rubric; answered_with (P.Response.Wrote "facts") ]);
  ignore (refused "no point" (P.Key.of_json (json {|{"kind":"rubric","points":[]}|})))

let an_unknown_grade_failure_or_judgment_kind_is_an_error () =
  let line = match E.to_json (grade_failed P.Grade_failure.Outcome_unknown "g-0") with
    | `Assoc fields -> fields
    | _ -> Alcotest.fail "an object" in
  let replace key value = `Assoc (List.map (fun (name, old) -> if String.equal name key then (name, value) else (name, old)) line) in
  List.iter (fun kind -> ignore (refused (Yojson.Safe.to_string kind) (Q.Event_reader.of_json (replace "kind" kind))))
    [ `String "timeout"; `List []; json {|{"x":1}|}; `Null ];
  ignore (refused "blank detail" (Q.Event_reader.of_json (replace "detail" (`String " "))));
  (* A lone surrogate in a Python string is bytes that are not UTF-8 here. *)
  Alcotest.(check (option string)) "unencodable rationale" (Some "Judged holds text UTF-8 cannot encode")
    (Q.Log.unreadable (judged ~rationale:"\xed\xa0\x80" P.Judgment.Correct "g-0"));
  let judged_line = match E.to_json (judged ~rationale:"r" P.Judgment.Void "g-0") with
    | `Assoc fields -> fields
    | _ -> Alcotest.fail "an object" in
  let with_judgment value = `Assoc (List.map (function "judgment", _ -> "judgment", json value | field -> field) judged_line) in
  ignore (refused "a void with a reason" (Q.Event_reader.of_json (with_judgment {|{"kind":"void","reason":"x"}|})));
  ignore (refused "partial" (Q.Event_reader.of_json (with_judgment {|{"kind":"partial"}|})))

let a_session_goes_from_writing_to_asked_to_answered () =
  Alcotest.(check (list string)) "writing" [ "writing" ] (states [ opened () ]);
  Alcotest.(check (list string)) "asked" [ "asked" ] (states [ opened (); posed () ]);
  let sessions = fold "answered" [ opened (); posed (); answered () ] in
  Alcotest.(check (list string)) "answered" [ "answered" ]
    (List.map (fun (session : Session.t) -> Session.state_name session.state) sessions);
  Alcotest.(check (option string)) "ask" (Some "ask-1") (Session.ask_id (List.hd sessions))

let author_context_is_bound_to_its_current_request () =
  let scope events = (List.hd (fold "context" events)).history_scope in
  Alcotest.(check bool) "recorded" true (scope [ opened (); author_request; context () ] = Some P.History_scope.All);
  Alcotest.(check bool) "not recorded" true (scope [ opened (); author_request ] = None);
  List.iteri (fun index events -> refuses (Printf.sprintf "case %d" index) events)
    [ [ opened (); context () ];
      [ opened (); author_request; context ~request_id:"other" () ];
      [ opened (); author_request; context (); context () ];
      [ opened (); author_request; posed (); context () ] ];
  ignore (refused "unknown scope"
            (Q.Event_reader.of_json (json {|{"event":"author_context_recorded","session_id":"s1","request_id":"author-1",
                                "history_scope":"unknown"}|})));
  (* A new author request starts without a scope until its own context. *)
  let again = E.Exact_requested { session_id = "s1"; request_id = "author-2"; output = P.Exact_output.Author;
                                  digest = digest '3'; phase = None } in
  Alcotest.(check bool) "reset" true (scope [ opened (); author_request; context (); again ] = None);
  Alcotest.(check bool) "recorded again" true
    (scope [ opened (); author_request; context (); again; context ~request_id:"author-2" () ] = Some P.History_scope.All);
  let grade = E.Exact_requested { session_id = "s1"; request_id = "grade-1"; output = P.Exact_output.Grade;
                                  digest = digest '4'; phase = None } in
  refuses "the context of a grade request" [ opened (); grade; context ~request_id:"grade-1" () ]

let a_later_compose_supersedes_only_a_writing_session () =
  match fold "two" [ opened (); opened ~session_id:"s2" ~action:"act-2" () ] with
  | [ first; second ] ->
    Alcotest.(check (pair string (option string))) "first" ("superseded", Some "s2")
      (Session.state_name first.state, Session.superseded_by first);
    Alcotest.(check string) "second" "writing" (Session.state_name second.state);
    Alcotest.(check (list string)) "an asked one stays" [ "asked"; "writing" ]
      (states [ opened (); posed (); opened ~session_id:"s2" ~action:"act-2" () ])
  | _ -> Alcotest.fail "two sessions"

let a_failed_session_keeps_its_reason () =
  let failure_json session = Option.map P.Failure.to_json (Session.failure session) in
  let check label failure events =
    let session = List.hd (fold label events) in
    Alcotest.(check string) label "failed" (Session.state_name session.state);
    Alcotest.(check bool) label true (failure_json session = Some (P.Failure.to_json failure)) in
  let failure = P.Failure.Not_allowed { request_id = "author-1"; reason = "this package declares no output author" } in
  check "writing" failure [ opened (); failed "s1" failure ];
  let refused_ask = P.Failure.Not_allowed { request_id = "ask-1"; reason = "no [world.asks]" } in
  check "asked" refused_ask [ opened (); posed (); failed "s1" refused_ask ]

(* The flow refuses a dispute while a grade request waits, and the question
   row offers none: both read this standing. *)
let a_waiting_grade_request_stands_in_the_way_of_a_dispute () =
  let standing events = match fold "standing" events with
    | session :: _ -> Session.dispute_standing session "q1"
    | [] -> Alcotest.fail "no session" in
  let answered_start = [ opened (); posed (); answered () ] in
  let name = function
    | Session.Disputable _ -> "disputable"
    | Session.Not_answered -> "not answered"
    | Session.Grade_waiting request_id -> "waiting " ^ request_id in
  Alcotest.(check string) "asked" "not answered" (name (standing [ opened (); posed () ]));
  Alcotest.(check string) "answered" "disputable" (name (standing answered_start));
  Alcotest.(check string) "waiting" "waiting g-0" (name (standing (answered_start @ [ requested "g-0" '3' ])));
  Alcotest.(check string) "judged" "disputable"
    (name (standing (answered_start @ [ requested "g-0" '3'; judged P.Judgment.Correct "g-0" ])))

let history_that_contradicts_itself_is_an_error () =
  let start = [ opened () ] in
  let superseded = start @ [ opened ~session_id:"s2" ~action:"act-2" () ] in
  let answered_start = start @ [ posed (); answered () ] in
  List.iter (fun (label, events) -> refuses label events)
    [ "a question for a superseded session", superseded @ [ posed () ];
      "an answer to an ask nobody posed", start @ [ answered ~ask_id:"ask-9" () ];
      "a second answer", answered_start @ [ answered () ];
      "a failure after the answer", answered_start @ [ failed "s1" P.Failure.No_material ];
      "a failure of a superseded session", superseded @ [ failed "s1" P.Failure.No_material ];
      "material for a session that was asked", start @ [ posed (); material "s1" "read-1" ];
      "an event for a session never opened", [ posed ~session_id:"s9" () ];
      "one question posed twice", start @ [ posed (); posed () ];
      "a grade request before the answer", start @ [ posed (); requested "g-0" '3' ];
      "a grade request for a question not posed", answered_start @ [ requested ~question_id:"q9" "g-0" '3' ];
      "a second grade request while one waits", answered_start @ [ requested "g-0" '3'; requested "g-1" '4' ];
      "a judgment with no waiting request", answered_start @ [ judged P.Judgment.Correct "g-0" ];
      "a judgment for another request",
      answered_start @ [ requested "g-0" '3'; grade_failed P.Grade_failure.Outcome_unknown "g-1" ];
      "a dispute while a grade request waits", answered_start @ [ requested "g-0" '3'; disputed "d-1" ];
      "one dispute action written twice",
      answered_start @ [ disputed "d-1"; requested "g-0" '3'; grade_failed P.Grade_failure.Outcome_unknown "g-0";
                         disputed "d-1" ];
      "a dispute before the answer", start @ [ posed (); disputed "d-1" ];
      "one grade request id written twice",
      answered_start @ [ requested "g-0" '3'; grade_failed P.Grade_failure.Outcome_unknown "g-0"; requested "g-0" '4' ];
      "a question posed under a second ask", start @ [ posed (); posed ~ask_id:"ask-2" ~question_id:"q2" () ];
      "an ask of another session",
      start @ [ posed (); opened ~session_id:"s2" ~action:"act-2" (); posed ~session_id:"s2" () ] ]

let () =
  Alcotest.run "operator_quiz_log"
    [ "file",
      [ Alcotest.test_case "every event reads back as written" `Quick (with_dir every_event_reads_back_as_written);
        Alcotest.test_case "lines are the Python worker's bytes" `Quick (with_dir lines_are_the_python_workers_bytes);
        Alcotest.test_case "an unknown field or event names its line" `Quick
          (with_dir an_unknown_field_or_event_names_its_line);
        Alcotest.test_case "a lesson event is an unknown event" `Quick a_lesson_event_is_an_unknown_event;
        Alcotest.test_case "a session names the grants it reads exactly" `Quick
          a_session_names_the_grants_it_reads_exactly;
        Alcotest.test_case "a kept object naming a key twice does not read" `Quick
          (with_dir a_kept_object_naming_a_key_twice_does_not_read);
        Alcotest.test_case "an event that would not read back is not written" `Quick
          (with_dir an_event_that_would_not_read_back_is_not_written);
        Alcotest.test_case "kept bodies sit beside the log by kind" `Quick
          (with_dir kept_bodies_sit_beside_the_log_by_kind) ];
      "sessions",
      [ Alcotest.test_case "grading events follow their request" `Quick grading_events_follow_their_request;
        Alcotest.test_case "a rubric key reads back and takes no choice answer" `Quick
          a_rubric_key_reads_back_and_takes_no_choice_answer;
        Alcotest.test_case "an unknown grade failure or judgment kind is an error" `Quick
          an_unknown_grade_failure_or_judgment_kind_is_an_error;
        Alcotest.test_case "writing, asked, answered" `Quick a_session_goes_from_writing_to_asked_to_answered;
        Alcotest.test_case "author context is bound to its current request" `Quick
          author_context_is_bound_to_its_current_request;
        Alcotest.test_case "a later compose supersedes only a writing session" `Quick
          a_later_compose_supersedes_only_a_writing_session;
        Alcotest.test_case "a failed session keeps its reason" `Quick a_failed_session_keeps_its_reason;
        Alcotest.test_case "a waiting grade request stands in the way of a dispute" `Quick
          a_waiting_grade_request_stands_in_the_way_of_a_dispute;
        Alcotest.test_case "history that contradicts itself is an error" `Quick
          history_that_contradicts_itself_is_an_error ] ]

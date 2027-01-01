(* Exercise the worker tools and the saved answers with a real reply envelope.
   A single entry may cross a page boundary, including inside a UTF-8 scalar. *)
open Operator_quiz_worker_harness
open Study_pages
module Response = Operator_quiz.Parts.Response

let id ask = str (get "request_id" ask)

let miss ~explanation worker host =
  ignore (observe worker);
  ignore (compose worker "new");
  host.author <- answering [(fun payload -> merge (first_quote payload) ["explanation", `String explanation])];
  run_host worker host;
  let ask = one "first ask" (requests worker) in
  answer_ask host ask (Response.to_json (Response.Chose ["b"]));
  run_host worker host;
  id ask

let review worker request_id =
  act worker request_id ["kind", `String "compose"; "mode", `String "review"; "questions", `Int 1]

let actual_manifest_frame state =
  let manifest = match Worker.Manifest.load () with
    | Ok value -> value | Error detail -> Alcotest.fail detail in
  let frame = manifest.max_reply_bytes in
  let worker = start ~max_reply_bytes:frame state and host = host_with_posts () in
  (* A review refers back to the first question. Its explanation appears
     twice in the study but only once in the log. Fill three quarters of a
     reply so the draft fits and even the Base64 log alone cannot fit. *)
  let explanation = "왜 바뀌었나요?\n" ^ String.make (frame - frame / 4) 'm' in
  let ask_id = miss ~explanation worker host in
  let snapshot = observe worker in
  let rev = revision snapshot in
  let before = read worker (arguments ~ask:ask_id rev 0) in
  check "one round needs more than a reply" true (number (get "bytes" before) > frame);
  let focus = materialize ~ask:ask_id worker rev in
  let answer = one "answer" (rows focus "quiz/questions") in
  check "the explanation survives" true (str (field "explanation" answer) = explanation);
  let missed = one "open item" (rows focus "quiz/review") in
  check "same evidence" true (field "sources" answer = field "sources" missed);
  let book = field "study_note" answer in
  check "the answered question and the review carry the same note across pages" true
    (book = field "study_note" missed && get "topic" book = field "topic" answer
     && get "summary" book = `String "The ledger separates facts from plans.");
  let again = review worker "repeat" in
  check_string "review was accepted" "confirmed" (str (get "status" again));
  let during = revision (get "output" again) in
  let ask = one "review ask" (requests worker) in
  let second = id ask in
  let offset = String.length (Base64.decode_exn (str (get "data_base64" before))) in
  check_string "no joining across a new round" "study_changed"
    (str (get "kind" (read worker (arguments ~ask:ask_id rev offset))));
  let waiting = materialize ~ask:second worker during in
  check_int "no answer key for an open question" 0 (List.length (rows waiting "quiz/questions"));
  check_int "pending is not another grade" 1 (number (get "d" (measure "score" waiting)));
  answer_ask host ask (Response.to_json (Response.Chose ["a"]));
  let answer = Hashtbl.find host.answers second in
  Hashtbl.replace host.answers second (merge answer ["answered_at", `Float 1_800_086_400.]);
  run_host worker host;
  let after = observe worker in
  let fraction n d = `Assoc ["n", `Int n; "d", `Int d] in
  check "both submissions counted" true (measure "score" after = fraction 1 2);
  check "remembered the next day" true (measure "recovery" after = fraction 1 1);
  let final = revision after in
  let recent = materialize ~ask:second worker final in
  check_int "miss cleared" 0 (List.length (rows recent "quiz/review"));
  let answer = one "only the requested answer" (rows recent "quiz/questions") in
  let session = one "only its score" (rows recent "quiz/sessions") in
  check "answer belongs to the requested session" true
    (field "ask_id" answer = `String second && field "session_id" answer = field "session_id" session);
  let reopened = start ~max_reply_bytes:frame state in
  check_string "a restart projects the same answers" final (revision (observe reopened));
  let full = materialize reopened final in
  let large = observe (start ~max_reply_bytes:(frame * 3) state) in
  check "all lanes match an unpaged observation" true (Yojson.Safe.equal large full);
  let log = read_file (Filename.concat state "operator-quiz/log.jsonl") in
  check "the encoded log alone crosses the shipped limit" true
    (String.length (Base64.encode_string log) > frame);
  let export = act reopened "backup" ["kind", `String "export"] in
  check_string "no backup was written" "failed_before_effect" (str (get "status" export));
  check "no partial artifact" true (get "output" export = `Null);
  check_string "the refusal did not invalidate the page" "study_page"
    (str (get "kind" (read reopened (arguments final 0))));
  host.board <- host.board @ [post 2003 "a new implementation detail"];
  let command = compose reopened "newer" in
  check_string "new composition" "confirmed" (str (get "status" command));
  check_string "the recorded read is pending" "read_records"
    (str (get "kind" (one "next read" (requests reopened))))

let namespace_and_binding state =
  let worker = start state in
  let ask = miss ~explanation:"현재 기록을 확인합니다." worker (host_with_posts ()) in
  let full = observe worker in
  let encoded = String.length (Yojson.Safe.to_string full) in
  let instance_id = str (get "instance_id" context) in
  let namespaced = List.map (fun row ->
    merge row [
      "lane_id", `String (instance_id ^ "/" ^ str (get "lane_id" row));
      "id", `String (instance_id ^ "/" ^ string_of_int max_int ^ "/" ^ str (get "id" row))
    ]) (items (get "rows" full)) in
  let retained = String.length (Yojson.Safe.to_string (merge full ["rows", `List namespaced])) in
  let exact = start ~max_reply_bytes:retained state in
  check "an exact fit needs no page" true (Yojson.Safe.equal full (observe exact));
  let limit = retained - 1 in
  check "the raw packet and its wire reply fit" true
    (encoded < limit && Worker.Reply.bytes (Worker.Reply.observation full) <= limit);
  let tight = start ~max_reply_bytes:limit state in
  let brief = observe tight in
  let rev = revision brief in
  check "the namespaced boundary still yields every row" true
    (Yojson.Safe.equal (materialize tight rev) full);
  let same = observe tight in
  check_string "no false change on a fresh read" rev (revision same);
  let page = read tight (arguments rev 0) in
  let total = number (get "bytes" page) in
  List.iter (fun args ->
    let rejected = read tight args in
    check_string "invalid page" "study_unavailable" (str (get "kind" rejected));
    check "no data on refusal" true (get "data_base64" rejected = `Null))
    [arguments rev (-1); arguments rev total; arguments ~ask:"" rev 0;
     ("ask_id", `Null) :: arguments rev 0; ("offset", `Int 0) :: arguments rev 0];
  let missing = materialize ~ask:(ask ^ "-other") tight rev in
  check_int "an unknown ask cannot read other answers" 0 (List.length (rows missing "quiz/questions"));
  ignore (refused tight "lane_observe" (`Assoc ["context", context; "sources", `List []; "binding", `Assoc []]));
  check_string "the old binding is no longer readable" "study_unavailable"
    (str (get "kind" (read tight (arguments rev 0))));
  let renewed = observe tight in
  check "reopening did not change the log" true
    (Yojson.Safe.equal (materialize tight (revision renewed)) full)

let export_with_pages state =
  let worker = start state in
  ignore (miss ~explanation:(String.make 16_384 'x') worker (host_with_posts ()));
  let full = observe worker in
  let export w = act w "backup" ["kind", `String "export"] in
  let broad = export worker in
  let size = Worker.Reply.bytes (Worker.Reply.action broad) in
  let tight = start ~max_reply_bytes:(size - 1) state in
  ignore (observe tight);
  let backed = export tight in
  check_string "the artifact can accompany the summary" "confirmed" (str (get "status" backed));
  let output = get "output" backed in
  let artifact = one "complete artifact" (items (get "artifacts" output)) in
  let data = str (get "data_base64" artifact) in
  let log = read_file (Filename.concat (Filename.concat state "operator-quiz") "log.jsonl") in
  check "the original log" true (Base64.decode_exn data = log);
  check_string "the receipt points to that log" (sha256 log) (str (get "sha256" (get "result" backed)));
  check "the archive serves the study without the private backup" true
    (Yojson.Safe.equal (materialize tight (revision output)) full);
  let small = start ~max_reply_bytes:(String.length data) state in
  let first = observe small in
  let refused = export small in
  check_string "a bare file without its envelope would fit" "failed_before_effect" (str (get "status" refused));
  check "no incomplete backup" true (get "output" refused = `Null);
  check "the same study is still readable" true
    (Yojson.Safe.equal (materialize small (revision first)) full)

let () =
  let case name test = Alcotest.test_case name `Quick (with_dir test) in
  Alcotest.run "operator quiz pages" [
    "study", [ case "review, grade and compose beyond the shipped frame" actual_manifest_frame;
               case "a backup must fit together with its receipt" export_with_pages;
               case "the stored size, invalid cursors and a change of grants" namespace_and_binding ]
  ]

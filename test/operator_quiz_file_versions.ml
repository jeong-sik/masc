(* The installation can limit which versions enter note preparation.
   Exercise the retained author requests, not a separate file selector. *)
open Operator_quiz_fake_host
module W = Operator_quiz_worker_harness

let check = Alcotest.(check bool)
let send quiz request result = check "accepted" true (ok "deliver" (deliver quiz request result))
let option_key = "repository_file_versions"
let latest = option_key, `String "last_read"
let path = "changelog.d/sample.md"
let other = "changelog.d/other.md"
let pin n name = hex40 n ^ ":" ^ name

let populate ?(old = "old text") host =
  host.commits <- [commit 1 [path; other]; commit 2 [path]];
  host.files <- [((hex40 1, path), old); ((hex40 1, other), "unchanged");
                 ((hex40 2, path), "new text")]

let prepare quiz id =
  run quiz.host quiz.flow;
  exact_payload (first_of quiz id)

let all_versions settings state =
  let quiz = quiz state in
  populate quiz.host;
  let id = compose ~binding:(settings @ binding_of [repo]) quiz in
  let study = get "study" (Yojson.Safe.from_string (read_file (log_path quiz))) in
  check "ordinary rounds keep their old encoding" true (get option_key study = `Null);
  let input = prepare quiz id in
  W.check_strings "both versions, the other file and both commits"
    [hex40 1; hex40 2; pin 1 path; pin 1 other; pin 2 path] (pins_of input)

let no_stale_fallback state =
  let host = fake_host ~frame:210 () in
  let quiz = quiz ~host state in
  let kept = "changelog.d/kept.md" in
  host.commits <- [commit 1 [path; other; kept]; commit 2 [path; other; kept]];
  host.files <- [((hex40 1, path), "since deleted"); ((hex40 1, other), "formerly text");
                 ((hex40 1, kept), "first"); ((hex40 2, kept), String.make 2048 'y')];
  host.produce <- (fun request ->
    if get "commit" request = `String (hex40 2) && get "path" request = `String other then
      framed host request (`Assoc ["status", `String "file"; "source_id", get "source_id" request;
        "commit", get "commit" request; "path", `String other; "encoding", `String "base64";
        "sha256", `String (sha256 "\255"); "content", `String "/w=="; "bytes", `Int 1])
    else default_produce host request);
  let id = compose ~binding:(latest :: binding_of [repo]) quiz in
  W.check_strings "a missing file and a binary file cannot resurrect older text"
    [hex40 1; hex40 2; pin 2 kept] (pins_of (prepare quiz id))

let sources_and_restarts state =
  let quiz = quiz ~host:(fake_host ~page_size:1 ()) state in
  populate quiz.host;
  quiz.host.board <- [post 1 "a post"; post 2 "another"];
  let mirror = merge repo ["source_id", `String "mirror"; "repository_id", `String "second"] in
  let grants = binding_of [repo; mirror; board] in
  let id = compose ~binding:(latest :: grants) quiz in
  quiz.flow <- Flow.create ~state ~prompts ~fits:all_fit;
  W.check_string "changing the installation cannot reopen the round" id (compose ~binding:grants quiz);
  let input = prepare quiz id in
  let from source =
    List.filter_map (fun record ->
        if get "source_id" record = `String source then Some (str (get "pin" record)) else None)
      (items (get "material" input)) in
  List.iter (fun source ->
      W.check_strings "a path is local to one source"
        [hex40 1; hex40 2; pin 1 other; pin 2 path] (from source)) ["masc"; "mirror"];
  W.check_strings "other records stay in place" ["p-1"; "p-2"] (from "board");
  let observed = W.observe ~binding:(["sources", `List []; "timezone", `String "Asia/Seoul"] @ grants)
      (W.start state) in
  let row = get "fields" (one "round" (W.rows observed "quiz/sessions")) in
  check "the row reports the applied setting" true (get option_key row = snd latest);
  let request = one "retained request" (restarted_listing quiz) in
  send quiz request (`Assoc ["status", `String "input_refused"; "kind", `String "context_overflow"]);
  let retry = pins_of (exact_payload (first_of quiz id)) in
  check "a retry can only shrink this selection" true
    (retry <> [] && List.length retry < List.length (pins_of input)
     && List.for_all (fun key -> List.mem key (pins_of input)) retry)

let citations_and_cursors state =
  let quiz = quiz ~fits:(fun request -> String.length (dumps request) < 4096) state in
  populate ~old:(String.make 9000 'x') quiz.host;
  let grants = binding_of [repo] in
  let id = compose ~binding:(latest :: grants) quiz in
  let input = prepare quiz id in
  W.check_strings "an omitted version takes no room from the earlier commits"
    [hex40 1; hex40 2; pin 1 other; pin 2 path] (pins_of input);
  check "the original read still happened" true
    (List.exists (fun r -> get "kind" r = `String "read_file" && get "commit" r = `String (hex40 1)
                         && get "path" r = `String path) quiz.host.listed);
  let current = material input 3 in
  let omitted = draft (merge current ["pin", `String (pin 1 path)]) "xxxx" in
  let kept = draft current "new text" in
  send quiz (first_of quiz id)
    (author_result ~notes:[note_from ~summary:"Omitted" omitted; note_from ~summary:"Current" kept] ~questions:[]);
  let writer = first_of quiz id in
  let book = exact_payload writer in
  let note = one "only a selected source can supply fresh evidence" (items (get "notes" book)) in
  check "writer sees the valid note only" true
    (get "summary" note = `String "Current" && get "material" book = `Null);
  let note_id = str (get "note_id" note) in
  send quiz writer (author_result ~notes:[] ~questions:[question_from ~note_id kept]);
  let notes = get "study_notes" (first_of quiz id) in
  answer quiz id [Q.Parts.Response.Skipped];
  let review = compose ~action:"review" ~mode:(Q.Parts.Study.Review ()) ~binding:(latest :: grants) quiz in
  check "review repeats the same open book" true (get "study_notes" (first_of quiz review) = notes);
  answer ~at:20. quiz review [Q.Parts.Response.Skipped];
  quiz.host.commits <- quiz.host.commits @ [commit 3 [path]; commit 4 [path]];
  quiz.host.files <- quiz.host.files @ [((hex40 3, path), "third"); ((hex40 4, path), "fourth")];
  let next = compose ~action:"all" ~binding:grants quiz in
  W.check_strings "switching back to all keeps the cursor and applies to the next round"
    [hex40 3; hex40 4; pin 3 path; pin 4 path] (pins_of (prepare quiz next))

let invalid_settings state =
  let worker = W.start state in
  let quiz = quiz state in
  List.iter (fun value ->
      ignore (W.observe worker);
      let binding = (option_key, value) :: W.binding_json in
      ignore (W.refused worker "lane_observe"
                (`Assoc ["context", W.context; "binding", `Assoc binding; "sources", `List []]));
      let answer = W.compose worker "refused" in
      check "the worker drops the old binding and issues no request" true
        (get "status" answer = `String "failed_before_effect"
         && get "request_id" (get "result" answer) = `String "refused"
         && get "output" answer = `Null && W.requests worker = []);
      check "the flow also refuses this value before opening" true
        (Result.is_error (Flow.compose quiz.flow ~action_request_id:"bad" ~questions:1 ~binding ~opened_at:1.)))
    [`String "first"; `Null; `Bool true];
  check "no read started" true (sessions quiz = []);
  ignore (compose ~binding:(latest :: binding_of [repo]) quiz);
  let log = log_path quiz in
  let opening = Yojson.Safe.from_string (read_file log) in
  let study = merge (get "study" opening) [option_key, `String "first"] in
  write_file log (dumps (merge opening ["study", study]) ^ "\n");
  quiz.flow <- Flow.create ~state ~prompts ~fits:all_fit;
  check "corrupt policy cannot expand a restarted round" true (Result.is_error (listing_result quiz))

let cases =
  let case name test = Alcotest.test_case name `Quick (with_dir test) in
  [case "omitted keeps every version" (all_versions []);
   case "all keeps every version" (all_versions [option_key, `String "all"]);
   case "last read can be missing, binary or delivered in pieces" no_stale_fallback;
   case "a selection survives restart, rebind, pagination and a smaller retry" sources_and_restarts;
   case "scope applies before sizing, through citations, and only for the round" citations_and_cursors;
   case "invalid policies do not grant a fallback" invalid_settings]

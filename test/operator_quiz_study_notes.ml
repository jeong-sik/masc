(* The two model deliveries are independent. Never use a live installation
   or provider to test a quiz. *)
open Operator_quiz_fake_host
module W = Operator_quiz_worker_harness

let check = Alcotest.(check bool)
let json = Alcotest.(check (testable Yojson.Safe.pp Yojson.Safe.equal))
let send quiz request result = check "accepted" true (ok "deliver" (deliver quiz request result))
let fields output lane = get "fields" (one lane (W.rows output lane))
let refusals output = get "author_refusals" (fields output "quiz/measures")

let prepare quiz action =
  let id = compose ~action ~questions:2 quiz in
  run quiz.host quiz.flow;
  id, first_of quiz id

let restart quiz =
  quiz.flow <- Flow.create ~state:quiz.state ~prompts ~fits:all_fit

let only_the_kept_notes_can_be_asked state =
  let quiz = quiz state in
  let raw_only = "A separate incident in the same post." in
  let quote = "Only completed operations are recorded." in
  let summary = "The journal tracks completed work, so a plan alone leaves no entry." in
  quiz.host.board <- [post 1 (quote ^ " " ^ raw_only); post 2 "A second topic."];
  let id, first = prepare quiz "round" in
  let records = exact_payload first in
  let ledger = draft ~topic:"Journal" (material records 0) quote in
  let unused = draft ~topic:"Planning" (material records 1) "A second topic." in
  let invalid = draft ~topic:"Unseen" (material records 1) quote in
  let proposed = [note_from ~summary:"unverified" invalid; note_from ~summary ledger;
                  note_from ~summary:"unused" unused] in
  send quiz first (author_result ~notes:proposed ~questions:[]);
  let second = first_of quiz id in
  let input = exact_payload second in
  check "only notes reach the question writer"
    true (get "material" input = `Null && get "items" input = `Null
          && not (Json.contains (Yojson.Safe.to_string input) ~sub:raw_only));
  let selected = match items (get "notes" input) with
    | [ kept; other ] ->
      json "the verified summary" (`String summary) (get "summary" kept);
      json "another usable note" (`String "Planning") (get "topic" other);
      str (get "note_id" kept)
    | _ -> Alcotest.fail "a forged quote reached the question writer, or a sound note was lost" in
  let questions = [ question_from ~note_id:"from-another-round" ledger; question_from ~note_id:selected ledger ] in
  let result = author_result ~notes:[] ~questions in
  quiz.host.board <- [post 1 "Edited after note preparation."];
  restart quiz;
  let original = quiz.host.scopes in
  quiz.host.scopes <- record_scopes (binding_of [wiki]);
  check "grant change withholds the prepared request and refuses its result" true
    (Result.is_error (listing_result quiz) && Result.is_error (deliver quiz second result));
  quiz.host.scopes <- original;
  json "worker restart uses the original note" second (first_of quiz id);
  send quiz second result;
  let ask = first_of quiz id in
  let q = one "question bound to an offered note" (items (get "questions" ask)) in
  let notes = get "study_notes" ask in
  json "only the selected topic and its excerpt are public before answering"
    (`List [`Assoc ["question_id", get "question_id" q; "topic", `String "Journal";
                    "summary", `String summary; "quotes", strings [quote]]]) notes;
  check "no key, rubric or explanation" true
    (List.for_all (fun field -> get field q = `Null) ["key"; "rubric"; "explanation"]);
  json "the same open book after restarting" ask (one "ask after restart" (restarted_listing quiz));
  let output = W.observe (W.start state) in
  check "no lessons until the operator answers" true
    (W.rows output "quiz/questions" = [] && W.rows output "quiz/review" = []);
  json "changing phase is not a refusal" (`Int 0) (refusals output);
  let rejected = items (get "rejected_drafts" (fields output "quiz/sessions")) in
  let rejected_first phase request =
    List.exists (fun row -> get "phase" row = `String phase
        && get "request_id" row = get "request_id" request && get "index" row = `Int 0) rejected in
  check "rejections at the same index name their own request and phase" true
    (List.length rejected = 2 && rejected_first "prepare_notes" first && rejected_first "write_questions" second);
  answer quiz id [Q.Parts.Response.Skipped];
  let published = W.observe (W.start state) in
  List.iter (fun lane ->
    let row = fields published lane in
    json "the same study note after submission"
      (`Assoc ["topic", `String "Journal"; "summary", `String summary]) (get "study_note" row);
    json "only the evidence shown with that note" (`String quote)
      (get "quote" (one "source" (items (get "sources" row))))) ["quiz/questions"; "quiz/review"];
  let again = compose ~mode:(Q.Parts.Study.Review ()) ~action:"again" quiz in
  json "a direct review carries the original note" notes (get "study_notes" (first_of quiz again))

let each_attempt_keeps_its_evidence state =
  let quiz = quiz state in
  let earlier = asked quiz [first_quote] in
  answer quiz earlier [Q.Parts.Response.Skipped];
  let before = fields (W.observe (W.start state)) "quiz/questions" in
  let quote = "A plan enters the ledger only after completion." in
  quiz.host.board <- quiz.host.board @ [post 4 quote];
  quiz.host.author <- (fun _ -> None);
  let id, first = prepare quiz "revisited" in
  let input = exact_payload first in
  let reask = [str (get "item_id" (one "prior miss" (items (get "items" input))))] in
  let candidate = draft ~topic:"Completion" ~reask (material input 0) quote in
  let summary = "Check completion before recording a plan." in
  send quiz first (author_result ~notes:[note_from ~summary candidate] ~questions:[]);
  let writer = first_of quiz id in
  let note_id = str (get "note_id" (one "note" (items (get "notes" (exact_payload writer))))) in
  send quiz writer (author_result ~notes:[] ~questions:[question_from ~note_id candidate]);
  let open_review = fields (W.observe (W.start state)) "quiz/review" in
  json "an open re-ask cannot change review evidence" (get "sources" before) (get "sources" open_review);
  answer ~at:20. quiz id [Q.Parts.Response.Skipped];
  let output = W.observe (W.start state) in
  let question session_id =
    W.rows output "quiz/questions" |> List.map (get "fields")
    |> List.filter (fun row -> get "session_id" row = `String session_id) |> one "answer" in
  json "the first answer keeps its original lesson" before (question earlier);
  let review = fields output "quiz/review" in
  json "the item still belongs to its first topic" (get "topic" before) (get "topic" review);
  List.iter (fun row ->
    json "the lesson follows the attempted question"
      (`Assoc ["topic", `String "Completion"; "summary", `String summary]) (get "study_note" row);
    json "only the new quote belongs to this lesson" (`String quote)
      (get "quote" (one "citation" (items (get "sources" row))))) [question id; review];
  check "the item still retains both attempts' evidence" true
    (List.length (items (get "sources" (fields output "quiz/items"))) = 2)

let no_shortcut state =
  let quiz = quiz state in
  let first_id, first = prepare quiz "no-notes" in
  send quiz first (author_result ~notes:[] ~questions:[]);
  check "no raw question fallback" true (listing quiz = [] && failure quiz first_id = failure_json "no_note_passed" []);
  let second_id, second = prepare quiz "mixed" in
  let candidate = first_quote (exact_payload second) in
  send quiz second (author_result ~notes:[note_from ~summary:"Proposed" candidate]
                      ~questions:[question_from ~note_id:"n1" candidate]);
  check "preparation cannot also pose a question" true
    (listing quiz = [] && (session quiz second_id).posed = [] && state_of quiz second_id = "failed");
  let third_id, third = prepare quiz "retry" in
  let proposal = note_from ~summary:"Eligible" (first_quote (exact_payload third)) in
  send quiz third (author_result ~notes:[proposal] ~questions:[]);
  let request = first_of quiz third_id in
  send quiz request (`Assoc ["status", `String "input_refused"; "kind", `String "context_overflow"]);
  check "no retry with raw material when a single note cannot fit"
    true (listing quiz = [] && state_of quiz third_id = "failed");
  json "only the terminal size refusal counts" (`Int 1) (refusals (W.observe (W.start state)))

let refusal_of_history_only state =
  let quiz = quiz state in
  let earlier = asked quiz [first_quote] in
  answer quiz earlier [Q.Parts.Response.Chose ["a"]];
  quiz.host.author <- (fun _ -> None);
  let id, first = prepare quiz "history" in
  let input = exact_payload first in
  check "only an already mastered item remains" true
    (get "material" input = `List [] && items (get "items" input) <> []);
  send quiz first (`Assoc ["status", `String "input_refused"; "kind", `String "context_overflow"]);
  restart quiz;
  check "the empty reduction retains the refusal and does not send an empty request" true
    (listing quiz = [] && Session.failure (session quiz id) =
       Some (Q.Parts.Failure.Author_input_refused
               { request_id = str (get "request_id" first); refusal = "context_overflow" }));
  json "a refusal of history alone counts once" (`Int 1) (refusals (W.observe (W.start state)))

let refusal_narrows_the_book state =
  let quiz = quiz state in
  let id, first = prepare quiz "narrow" in
  let payload = exact_payload first in
  let earlier = first_quote payload and later = draft (material payload 1) "keepers" in
  send quiz first (author_result ~notes:[note_from ~summary:"First" earlier; note_from ~summary:"Next" later] ~questions:[]);
  let second = first_of quiz id in
  let retained = List.nth (items (get "notes" (exact_payload second))) 1 in
  send quiz second (`Assoc ["status", `String "input_refused"; "kind", `String "context_overflow"]);
  let retry = first_of quiz id in
  let smaller = exact_payload retry in
  json "retried only a subset of the original notes" (`List [retained]) (get "notes" smaller);
  json "no records reinstated" `Null (get "material" smaller);
  send quiz retry (author_result ~notes:[] ~questions:[
    question_from ~note_id:"n1" earlier; question_from ~note_id:(str (get "note_id" retained)) later ]);
  let posed = one "the omitted note is no longer eligible" (session quiz id).posed in
  check "the remaining evidence is unchanged" true (posed.study_note = Some "Next");
  json "one retry of the writer counts once" (`Int 1) (refusals (W.observe (W.start state)))

let changed_phase_stops_dispatch state =
  let quiz = quiz state in
  let _, request = prepare quiz "changed" in
  let log = log_path quiz in
  let change line =
    if String.equal line "" then line else
      let event = Yojson.Safe.from_string line in
      if get "event" event = `String "exact_requested" then
        dumps (merge event [ "phase", `String "write_questions" ])
      else line in
  write_file log (String.split_on_char '\n' (read_file log) |> List.map change |> String.concat "\n");
  restart quiz;
  check "a claimed writer cannot receive a retained material request" true
    (Result.is_error (listing_result quiz)
     && Result.is_error (deliver quiz request (author_result ~notes:[] ~questions:[])))

let unscoped_request_cannot_restart state =
  let quiz = quiz state in
  let session_id = compose quiz in
  let request_id = session_id ^ "-author-0" in
  let payload = `Assoc ["history_scope", `String "all"; "items", `List []; "material", `List [post 1 "raw"]] in
  let body = `Assoc ["kind", `String "exact_output"; "request_id", `String request_id; "output", `String "author";
                    "messages", `List [`Assoc ["role", `String "user"; "text", `String (dumps payload)]]] in
  let digest = ok "digest" (Q.Store.digest body) in
  ok "keep" (Addon_records.Blobs.write (Q.Log.blobs state Q.Log.Requests) digest body);
  ok "log" (Q.Log.append (Q.Log.create state)
    [Q.Event.Exact_requested {session_id; request_id; output = Q.Parts.Exact_output.Author; digest; phase = None}]);
  restart quiz;
  check "a valid digest cannot send unscoped records to a writer" true (Result.is_error (listing_result quiz));
  let replacement, request = prepare quiz "replace" in
  check "a fresh round starts with the authorized records" true
    (state_of quiz session_id = "superseded" && state_of quiz replacement = "writing"
     && get "phase" (exact_payload request) = `String "prepare_notes")

let review_opened_during_writing state =
  let quiz = quiz state in
  let prior = asked quiz [first_quote] in
  answer quiz prior [Q.Parts.Response.Skipped];
  quiz.host.author <- (fun _ -> None);
  let id, first = prepare quiz "writer" in
  let item = one "miss" (items (get "items" (exact_payload first))) in
  let source = one "evidence" (items (get "sources" item)) in
  let draft = draft ~reask:[str (get "item_id" item)] source (str (get "quote" source)) in
  send quiz first (author_result ~notes:[note_from ~summary:"Earlier miss" draft] ~questions:[]);
  let writer = first_of quiz id in
  let note_id = str (get "note_id" (one "prepared" (items (get "notes" (exact_payload writer))))) in
  let review = compose ~mode:(Q.Parts.Study.Review ()) ~action:"again" quiz in
  send quiz writer (author_result ~notes:[] ~questions:[question_from ~note_id draft]);
  check "a concurrent review reserves the item" true
    (state_of quiz review = "asked" && state_of quiz id = "failed" && (session quiz id).posed = [])

let cases =
  let case name test = Alcotest.test_case name `Quick (with_dir test) in
  [case "the checked open book survives rebind, restart, answering and review" only_the_kept_notes_can_be_asked;
   case "review evidence belongs to the last answered question" each_attempt_keeps_its_evidence;
   case "empty and mixed proposals cannot bypass note preparation" no_shortcut;
   case "a rejected review history can shrink to nothing" refusal_of_history_only;
   case "question retries can only narrow their book" refusal_narrows_the_book;
   case "the logged phase must match the retained body" changed_phase_stops_dispatch;
   case "an unscoped request cannot restart" unscoped_request_cannot_restart;
   case "a review opened during writing keeps its item" review_opened_during_writing]

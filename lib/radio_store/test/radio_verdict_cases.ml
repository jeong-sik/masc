module Copy = Radio_store.Copy
module Database = Radio_store.Database
module Laws = Radio_scripts_laws
module Script = Radio_store.Script
module Verdict = Radio_store.Script_verdict

open Radio_desk_fixture

let source = "https://news.example/first"
let other = "https://news.example/second"
let held url = { Verdict.url; not_fetched = None }

let script db ?(id = "first") ?(copy = {|{"text":"Back to the studio"}|}) () =
  write db (fun w ->
    Script.add w ~id ~channel:"main" ~author:"rin" ~programme:"show" ~context:[] (ok (Copy.of_string copy)) ~at:100.)

let ask db ?(text = "Judge this") ?(sources = []) kept =
  write db (fun w -> Verdict.ask w kept { text; sources } ~at:101.)

(* A question that holds the text of whatever the script cites. *)
let question (kept : Script.kept) =
  { Verdict.text = "Judge this"; sources = List.map held (Copy.sources kept.version.copy) }

let answer ?(note = "It says something new") ?(sources = []) ?excerpt verdict =
  let excerpt = match excerpt with None -> [] | Some id -> [ "excerpt", `String id ] in
  `Assoc
    [ "status", `String "answered";
      "output", `Assoc ([ "verdict", `String verdict; "note", `String note;
                          "sources", `List (List.map (fun url -> `String url) sources) ] @ excerpt);
      "patch_walk", `Assoc [ "patch_id", `String "desk"; "walk_id", `String "editor" ] ]

let settle db (asked : Verdict.asked) result =
  require "the station asked this"
    (write db (fun w -> Verdict.settle w ~request_id:asked.request_id result ~at:102.))

let ending (asked : Verdict.asked) = Option.map (fun (outcome, _) -> Verdict.outcome_to_string outcome) asked.outcome
let ended = Alcotest.(check (option string))
let state (kept : Script.kept) = Script.state_to_string kept.script.sc_state
let stands = Alcotest.(check string)
let open_ids db = List.map (fun (asked : Verdict.asked) -> asked.request_id) (ok (Verdict.open_ db))
let open_ = Alcotest.(check (list string))
let line db = List.map (fun (kept : Script.kept) -> kept.script.sc_id) (ok (Script.in_line db ~programme:"show" ()))
let find db id = require "the script" (ok (Script.find db id))

let approval db =
  let kept = script db () in
  let asked = ask db ~sources:[ held source ] kept in
  let asked, kept = settle db asked (answer "approve" ~note:" Worth hearing " ~sources:[ other; source ]) in
  ended "the answer counts" (Some "approve") (ending asked);
  Alcotest.(check bool) "only the sound is missing" true (Laws.to_record kept.script);
  let review = require "the review" kept.version.review in
  Alcotest.(check (option string)) "with its reason" (Some "Worth hearing") review.feedback;
  open_ "nothing is asked any more" [] (open_ids db);
  (* The host may deliver a result twice. *)
  let again, kept = settle db asked (answer "revise") in
  ended "the first answer stays" (Some "approve") (ending again);
  Alcotest.(check bool) "and so does the approval" true (Laws.to_record kept.script)

let rewrite db =
  let first = ask db (script db ()) in
  let _, kept = settle db first (answer "revise" ~note:"Say where it happened") in
  stands "back with its author" "changes_requested" (state kept);
  Alcotest.(check (list string)) "it keeps its place in the line" [ "first" ] (line db);
  Alcotest.(check bool) "judged words are not asked about again" true
    (Result.is_error (Database.transaction db (fun w -> Verdict.ask_again w kept { text = "Judge"; sources = [] } ~at:103.)));
  let kept = write db (fun w ->
    Script.revise w "first" ~revision:1 (ok (Copy.of_string {|{"text":"Back to the studio in Seoul"}|})) ~at:104.) in
  let second = ask db kept in
  Alcotest.(check (pair int int)) "new words, first round" (2, 1) (second.revision, second.round);
  open_ "only the new words are asked about" [ second.request_id ] (open_ids db);
  let _, kept = settle db first (answer "approve") in
  stands "an answer about the old words" "in_review" (state kept);
  Alcotest.(check bool) "approves nothing" false (Laws.to_record kept.script)

(* A script that nobody could judge lets the next one through, and the same
   words get a question of their own. *)
let unjudged db =
  let handed = script db () in
  let first = ask db ~sources:[ held source ] handed in
  let invitation = Database.transaction db (fun w ->
    Script.invite_the_editor w ~installation:"station" handed ~at:101. ()) in
  Alcotest.(check bool) "the patch already has this revision" true (Result.is_error invitation);
  let _next = script db ~id:"second" () in
  Alcotest.(check (list string)) "both wait" [ "first"; "second" ] (line db);
  let asked, kept = settle db first (answer "approve") in
  ended "the source was not confirmed" (Some "source_not_confirmed") (ending asked);
  stands "the author has it" "changes_requested" (state kept);
  Alcotest.(check bool) "without a decision" true (Option.is_none kept.version.review);
  Alcotest.(check (list string)) "the next one is first" [ "second" ] (line db);
  Alcotest.(check bool) "the editor's turn moved on" true (ok (Script.at_the_head db (find db "second")));
  let again = write db (fun w ->
    Verdict.ask_again w kept { text = "Judge this"; sources = [ held source ] } ~at:103.) in
  Alcotest.(check (pair int int)) "the same words, second round" (1, 2) (again.revision, again.round);
  Alcotest.(check bool) "another request" false (String.equal first.request_id again.request_id);
  let _, kept = settle db first (answer "approve" ~sources:[ source ]) in
  Alcotest.(check bool) "the first round is over" false (Laws.to_record kept.script);
  let _, kept = settle db again (answer "approve" ~sources:[ source ]) in
  Alcotest.(check bool) "the second one counts" true (Laws.to_record kept.script)

(* The presenter's own pick does not hold up a song that a listener asked for. *)
let requested db =
  let copy ?(request = "") track =
    Printf.sprintf
      {|{"text":"Listen","track_id":"%s","recording":{"id":"%s","source":"youtube","artist":"A","title":"B","seconds":200}%s}|}
      track track request in
  let own = ask db (script db ~id:"own" ~copy:(copy "ABCDEFGHIJK") ()) in
  let talk = ask db (script db ~id:"talk" ()) in
  let _elsewhere = write db (fun w ->
    Script.add w ~id:"elsewhere" ~channel:"night" ~author:"rin" ~programme:"late" ~context:[]
      (ok (Copy.of_string (copy "ABCDEFGHIJK"))) ~at:100.) in
  let asked = ask db
      (script db ~id:"asked" ~copy:(copy "ZZYYXXWWVVU" ~request:{|,"request_id":"request-1"|}) ()) in
  let due () =
    List.map (fun (kept : Script.kept) -> kept.script.sc_id)
      (ok (Radio_store.Retakes.candidates (Radio_store.Retakes.create db) ~channels:[ "main" ] ~now:(fun () -> 103.))) in
  Alcotest.(check (list string)) "only the presenter's pick goes back" [ "talk"; "asked"; "own" ] (line db);
  Alcotest.(check bool) "another programme keeps its order" true
    (ok (Script.at_the_head db (find db "elsewhere")));
  let _ = settle db asked (answer "approve") in
  Alcotest.(check (list string)) "the words before it are still with the patch" [] (due ());
  let _ = settle db talk (answer "revise") in
  Alcotest.(check (list string)) "a rewrite keeps its place" [] (due ());
  write db (fun w -> Result.map (ignore : bool -> unit) (Script.withdraw w "talk" ~reason:"withdrawn" ~at:103.));
  Alcotest.(check (list string)) "recorded while the pick is with the patch" [ "asked" ] (due ());
  let _ = settle db own (answer "approve") in
  Alcotest.(check (list string)) "an accepted pick has its turn" [ "own" ] (due ())

let faults db =
  let check id ?copy ?sources result expected =
    let asked, kept = settle db (ask db ?sources (script db ~id ?copy ())) result in
    ended id (Some expected) (ending asked);
    Alcotest.(check bool) (id ^ ": nobody judged it") true (Laws.unjudged kept.script) in
  check "blank" (answer "revise" ~note:" \n ") "no_note";
  check "unread" ~sources:[ held source; { url = other; not_fetched = Some "the page has no text" } ]
    (answer "approve" ~sources:[ source; other ]) "source_not_held";
  check "passage" ~copy:{|{"text":"As they said","excerpt_id":"passage-1"}|}
    (answer "approve") "excerpt_not_confirmed";
  check "another passage" (answer "approve" ~excerpt:"passage-1") "excerpt_not_confirmed";
  check "no song" (answer "reselect") "no_song_to_change";
  check "no verdict" (answer "maybe") "invalid_output";
  List.iter (fun status -> check status (`Assoc [ "status", `String status ]) status)
    [ "invalid_output"; "input_refused"; "output_limit_reached"; "result_exceeds_frame"; "outcome_unknown";
      "not_allowed"; "request_id_reused" ];
  let asked = ask db (script db ~id:"unknown end" ()) in
  let result = `Assoc [ "status", `String "later" ] in
  Alcotest.(check bool) "no end that the host has" true
    (Result.is_error (Database.transaction db (fun w ->
       Verdict.settle w ~request_id:asked.request_id result ~at:102.)));
  open_ "the question stays open" [ asked.request_id ] (open_ids db);
  Alcotest.(check bool) "nobody asked this" true
    (Option.is_none (write db (fun w -> Verdict.settle w ~request_id:"unknown" result ~at:102.)))

let cited =
  Printf.sprintf
    {|{"text":"The last bus leaves at eight.","script_sources":[
        {"publisher":"Transit","checked_on":"1970-01-01","url":"%s","fact":"Eight on weekdays"},
        {"publisher":"Transit","checked_on":"1970-01-01","url":"%s","fact":"None on holidays"}]}|}
    source other

(* Whoever builds the question cannot forget a source of the script. *)
let sourced db =
  let kept = script db ~copy:cited () in
  let without sources =
    Alcotest.(check bool) "not asked without the source" true
      (Result.is_error (Database.transaction db (fun w -> Verdict.ask w kept { text = "Judge"; sources } ~at:101.))) in
  List.iter without [ []; [ held other ]; [ held source ] ];
  open_ "nothing was asked" [] (open_ids db);
  let unread = { Verdict.url = source; not_fetched = Some "the server answered with HTTP 404" } in
  let first = ask db ~sources:[ unread; held other ] kept in
  let again = require "the question" (ok (Verdict.find db first.request_id)) in
  Alcotest.(check (list (option string))) "why its text is missing" [ unread.not_fetched; None ]
    (List.map (fun (one : Verdict.source) -> one.not_fetched) again.sources);
  let both = answer "approve" ~sources:[ source; other ] in
  let asked, kept = settle db first both in
  ended "nobody can confirm what was not sent" (Some "source_not_held") (ending asked);
  let second = write db (fun w ->
    Verdict.ask_again w kept { text = "Judge this"; sources = [ held source; held other ] } ~at:103.) in
  let _, kept = settle db second both in
  Alcotest.(check bool) "sent and confirmed" true (Laws.to_record kept.script)

(* The question is open, but the script was decided elsewhere by then. *)
let overtaken db =
  let kept = script db () in
  let asked = ask db kept in
  let _decided = write db (fun w ->
    Script.ruled w kept (Script.Accepts { feedback = Some "Heard it" }) ~by:"editor" ~at:101.5) in
  open_ "still open" [ asked.request_id ] (open_ids db);
  let asked, kept = settle db asked (answer "revise") in
  ended "the answer is not taken" (Some "dropped") (ending asked);
  Alcotest.(check bool) "the script keeps its decision" true (Laws.to_record kept.script);
  open_ "and the question is over" [] (open_ids db)

let withdrawn db =
  let asked = ask db ~text:"Private words" (script db ()) in
  Alcotest.(check bool) "given up" true
    (write db (fun w -> Script.withdraw w "first" ~reason:"withdrawn" ~at:102.));
  open_ "no question is left" [] (open_ids db);
  let kept = require "the question" (ok (Verdict.find db asked.request_id)) in
  Alcotest.(check bool) "nor its words" true (Option.is_none kept.request);
  let asked, script = settle db asked (answer "approve") in
  ended "a late answer is not taken" (Some "dropped") (ending asked);
  stands "the script stays given up" "cancelled" (state script)

let request (asked : Verdict.asked) = Yojson.Safe.to_string (require "the request" asked.request)

let before_the_restart db =
  let kept = script db () in
  let asked = ask db ~text:"오늘 나간 말: 없음" ~sources:[ held source ] kept in
  asked.request_id, request asked

(* What was said lately has changed by then, but the request has not. *)
let after_the_restart (request_id, words) db =
  let asked = ask db ~text:"오늘 나간 말: 하나" (find db "first") in
  Alcotest.(check string) "the same request" request_id asked.request_id;
  Alcotest.(check string) "in the same words" words (request asked);
  open_ "asked once" [ request_id ] (open_ids db)

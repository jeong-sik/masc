(* What a patch gets to see of a presenter's script. *)
module Config = Radio_station.Config
module Copy = Radio_store.Copy
module Database = Radio_store.Database
module Db = Addon_database
module Json = Yojson.Safe.Util
module Question = Radio_store.Script_question
module Script = Radio_store.Script
module Verdict = Radio_store.Script_verdict

open Radio_desk_fixture

let station = ok (Config.of_toml {|
station = { timezone = "UTC" }
participants = { newsroom = ["editor"] }
[[channels]]
id = "main"
name = "Main"
shows = [ { start_hour = 0, end_hour = 1, title = "Night", host = "hana" },
          { start_hour = 1, end_hour = 2, title = "Dawn", host = "mina" },
          { start_hour = 2, end_hour = 3, title = "Morning", host = "rin" } ]
|})

let hour = 3600.
let during_the_morning = (2. *. hour) +. 300.

let heard ?(kind = "voice") db n speaker at words =
  Radio_break_cases.change db
    "INSERT INTO segments(id,kind,status,speaker,text,audio_file,duration,programme_key, \
                          created_at,started_at,ends_at,start_seq) \
     VALUES (?1,?6,'finished',?2,?3,'voice',10,'show',?4,?4,?4+10,?5)"
    [ Db.text (Printf.sprintf "line-%d" n); Db.text speaker; Db.text words; Db.real at; Db.number n; Db.text kind ]

let url = "https://transit.example/bus"

let holidays = "https://transit.example/holidays"

let copy ?request ?(urls = [ url ]) words =
  let source url =
    `Assoc [ "publisher", `String "Transit"; "checked_on", `String "1970-01-01"; "url", `String url;
             "fact", `String "Eight on weekdays" ] in
  let request = Option.fold ~none:[] ~some:(fun id -> [ "request_id", `String id ]) request in
  Yojson.Safe.to_string (`Assoc ([ "text", `String words; "script_sources", `List (List.map source urls) ] @ request))

let page = { Question.title = Some "Timetable"; text = String.make 4000 'x' ^ " weekdays until eight" }

let bytes json = String.length (Yojson.Safe.to_string json)

let desk ?(most = max_int) ?(fetched = fun _ -> Ok page) () : Question.desk =
  { previous = (fun _ _ _ -> Ok None); passage = (fun _ _ -> Ok None); fetched; size = bytes; most }

let context db = Radio_assignment_cases.context db station during_the_morning

(* The station composes it in the transaction that files the script. *)
let compose ?ctx ?overflow ?most ?fetched db kept =
  let ctx = match ctx with Some ctx -> ctx | None -> context db in
  Database.transaction db (fun w -> Question.write ?overflow (Database.reading w) ctx (desk ?most ?fetched ()) kept)

let shown (question : Verdict.question) = Yojson.Safe.from_string question.text
let strings name rows = List.map (fun row -> Json.to_string (Json.member name row)) rows
let list name json = Json.to_list (Json.member name json)
let texts = Alcotest.(check (list string))
let not_fetched = List.map (fun (source : Verdict.source) -> source.url, source.not_fetched)
let sources = Alcotest.(check (list (pair string (option string))))

let lines db =
  heard db 1 "hana" (0.5 *. hour) "Good night";
  heard db 2 "mina" (1.5 *. hour) "The first trains are running";
  heard db 3 "rin" (2. *. hour +. 60.) "Good morning"

let whole db =
  lines db;
  heard ~kind:"spot" db 4 "station" ((2. *. hour) +. 120.) "Rain until noon";
  let request = Radio_assignment_cases.new_request db ~channel:"main" ~listener:"Jun"
      ~query:"Is there a late bus?" ~at:(2. *. hour) in
  let first = Radio_verdict_cases.script db ~copy:(copy ~request "The last bus leaves at eight") () in
  let asked = Radio_verdict_cases.ask db ~sources:[ Radio_verdict_cases.held url ] first in
  let _ = Radio_verdict_cases.settle db asked (Radio_verdict_cases.answer "revise" ~note:"Say on which days") in
  let ctx = context db and better = ok (Copy.of_string (copy ~request "On weekdays the last bus leaves at eight")) in
  let question, asked = write db (fun w ->
    let open Result.Syntax in
    let* kept = Script.revise w "first" ~revision:1 better ~at:104. in
    let* question = Question.write (Database.reading w) ctx (desk ()) kept in
    let+ asked = Verdict.ask w kept question ~at:105. in
    question, asked) in
  let json = shown question in
  Alcotest.(check string) "the words to judge" "On weekdays the last bus leaves at eight"
    Json.(json |> member "draft" |> member "copy" |> member "text" |> to_string);
  texts "what was said of the words before them" [ "Say on which days" ]
    (strings "feedback" (list "earlier_versions" json));
  texts "the source as the station found it" [ page.text ] (strings "text" (list "sources" json));
  sources "which the records say, too" [ url, None ] (not_fetched asked.sources);
  Alcotest.(check string) "what the listener wrote" "Is there a late bus?"
    Json.(json |> member "listener_request" |> member "query" |> to_string);
  texts "this programme and the one before it, with what the station announced"
    [ "Rain until noon"; "Good morning"; "The first trains are running" ]
    (strings "text" (list "recently_aired" json));
  let notice row = Json.member "station_notice" row = `Bool true in
  texts "and which of them nobody said in a conversation" [ "Rain until noon" ]
    (strings "text" (List.filter notice (list "recently_aired" json)))

let room db =
  lines db;
  let kept = Radio_verdict_cases.script db ~copy:(copy "The last bus leaves at eight") () in
  let size = bytes (Verdict.widest_request kept (ok (compose db kept)).text) in
  let exact = ok (compose db kept ~most:size) in
  Alcotest.(check int) "all of it in just enough room" 2 (List.length (list "recently_aired" (shown exact)));
  let tight = ok (compose db kept ~most:(size - 1)) in
  sources "the source stays" [ url, None ] (not_fetched tight.sources);
  texts "and the last line" [ "Good morning" ] (strings "text" (list "recently_aired" (shown tight)));
  Alcotest.(check bool) "it says that there were others" true
    Json.(shown tight |> member "earlier_lines_left_out" |> to_bool);
  let short = ok (compose db kept ~most:(size - 1000)) in
  Alcotest.(check bool) "a source is there whole or not at all" true
    (List.for_all (fun (_, why) -> Option.is_some why) (not_fetched short.sources));
  Alcotest.(check bool) "no part of it" false
    (List.exists (fun row -> Json.member "text" row <> `Null) (list "sources" (shown short)));
  Alcotest.(check int) "the lines fit without it" 2 (List.length (list "recently_aired" (shown short)));
  Alcotest.(check bool) "a script without room is not asked about" true
    (Result.is_error (compose db kept ~most:10));
  let closed = ok (compose db kept ~fetched:(fun _ -> Error "the server answered with HTTP 404")) in
  sources "why there is no text" [ url, Some "the server answered with HTTP 404" ] (not_fetched closed.sources)

(* Nothing ends at the turn of an hour there. *)
let continuous = ok (Config.of_toml {|
station = { timezone = "UTC" }
[[channels]]
id = "main"
name = "Main"
default_host = "rin"
|})

let without_programmes db =
  let day = 24. *. hour in
  let at = (3. *. day) +. during_the_morning in
  heard db 1 "rin" ((2. *. day) -. 60.) "Before yesterday";
  heard db 2 "rin" (2. *. day) "Yesterday";
  heard db 3 "rin" (at -. 360.) "Before the hour";
  let kept = Radio_verdict_cases.script db ~copy:(copy "The last bus leaves at eight") () in
  let question = ok (compose db kept ~ctx:(Radio_assignment_cases.context db continuous at)) in
  texts "since yesterday began" [ "Before the hour"; "Yesterday" ]
    (strings "text" (list "recently_aired" (shown question)))

(* Long work on a script does not keep it from being judged. *)
let rewritten db =
  lines db;
  let rewrite (kept : Script.kept) words =
    let asked = Radio_verdict_cases.ask db ~sources:[ Radio_verdict_cases.held url ] kept in
    let _ = Radio_verdict_cases.settle db asked (Radio_verdict_cases.answer "revise" ~note:"Say on which days") in
    write db (fun w ->
      Script.revise w "first" ~revision:kept.script.sc_revision (ok (Copy.of_string (copy words))) ~at:104.) in
  let kept = Radio_verdict_cases.script db ~copy:(copy "The last bus leaves at eight") () in
  let kept = rewrite (rewrite kept "It leaves at eight on weekdays") "It leaves at eight, but not on holidays" in
  let revisions question = List.map (fun row -> Json.(member "revision" row |> to_int))
      (list "earlier_versions" (shown question)) in
  let left_out question = Json.(shown question |> member "older_versions_left_out" |> to_bool) in
  let check label (question : Verdict.question) expected =
    Alcotest.(check (pair (list int) bool)) label expected (revisions question, left_out question);
    sources "with the source" [ url, None ] (not_fetched question.sources) in
  let whole = ok (compose db kept) in
  check "both versions before it" whole ([ 2; 1 ], false);
  let part name question = bytes (Json.member name (shown question)) in
  let size = bytes (Verdict.widest_request kept whole.text) in
  let no_lines = ok (compose db kept ~most:(size - part "recently_aired" whole)) in
  check "the lines go first" no_lines ([ 2; 1 ], false);
  Alcotest.(check int) "all of them" 0 (List.length (list "recently_aired" (shown no_lines)));
  let size = bytes (Verdict.widest_request kept no_lines.text) in
  let without part = ok (compose db kept ~most:(size - part)) in
  check "then the oldest version" (without 1) ([ 2 ], true);
  check "then the other one" (without (part "earlier_versions" no_lines)) ([], true)

let several db =
  let kept = Radio_verdict_cases.script db ~copy:(copy ~urls:[ url; holidays ] "The last bus leaves at eight") () in
  let fetched address =
    if String.equal address url then Ok page else Ok { Question.title = None; text = String.make 3000 'y' } in
  let whole = ok (compose db kept ~fetched) in
  sources "in the order of the script" [ url, None; holidays, None ] (not_fetched whole.sources);
  let size = bytes (Verdict.widest_request kept whole.text) in
  let tight = ok (compose db kept ~fetched ~most:(size - 1000)) in
  Alcotest.(check (list (pair string bool))) "only the one without room is left out"
    [ url, true; holidays, false ]
    (List.map (fun (address, why) -> address, Option.is_none why) (not_fetched tight.sources));
  let read row = match Json.member "text" row with `Null -> None | text -> Some (Json.to_string text) in
  Alcotest.(check (list (option string))) "the other one is there whole" [ Some page.text; None ]
    (List.map read (list "sources" (shown tight)))

(* The addresses alone can fill the question. The judge has to confirm each of
   them, so none is dropped without a word. *)
let crowded db =
  let urls = List.init 40 (fun n -> Printf.sprintf "%s/%d" url n) in
  let kept = Radio_verdict_cases.script db ~copy:(copy ~urls "The last bus leaves at eight") () in
  let least = ok (compose db kept ~overflow:Question.Leave_to_listing ~most:10) in
  Alcotest.(check (list string)) "each address is there" urls (strings "url" (list "sources" (shown least)));
  Alcotest.(check bool) "without its text" true
    (List.for_all (fun (_, why) -> Option.is_some why) (not_fetched least.sources));
  let size = bytes (Verdict.widest_request kept least.text) in
  Alcotest.(check bool) "nobody is asked when they do not fit" true
    (Result.is_error (compose db kept ~most:(size - 1)));
  let first = ok (compose db kept ~most:(size + String.length page.text)) in
  Alcotest.(check (list bool)) "the first text takes the room that is left" (true :: List.init 39 (Fun.const false))
    (List.map (fun (_, why) -> Option.is_none why) (not_fetched first.sources));
  let short = { page with text = "At eight" } in
  let whole = ok (compose db kept ~fetched:(fun _ -> Ok short)) in
  let size = bytes (Verdict.widest_request kept whole.text) in
  let exact = ok (compose db kept ~fetched:(fun _ -> Ok short) ~most:size) in
  Alcotest.(check bool) "a text shorter than the excuse stays" true
    (List.for_all (fun (_, why) -> Option.is_none why) (not_fetched exact.sources))

(* A guest read the presenter's article with the question, and cannot cite it. *)
let answer db =
  let asking = Radio_verdict_cases.script db ~copy:(copy "Who takes the last bus?") () in
  let asked = Radio_verdict_cases.ask db ~sources:[ Radio_verdict_cases.held url ] asking in
  let _ = Radio_verdict_cases.settle db asked (Radio_verdict_cases.answer "approve" ~sources:[ url ]) in
  Radio_recap_cases.voice db ~thread:"bus" ~panel:false "question" 103.;
  Radio_break_cases.change db
    "UPDATE radio_scripts SET state='queued', voice_segment_id='question' WHERE script_id='first'" [];
  let item = write db (fun w ->
    Radio_store.Panel.ask w ~question:"question" ~guest:"guest" ~prompt:"Private" ~review:true ~at:104.) in
  let id = require "missing review" item.review in
  let words = Copy.Answers {
    words = Some "Nurses, on weekdays"; reflection = None; note = None;
    about = { ask = item.ask.ak_id; in_thread = "bus"; callout = None; aside = None; shared = false; sources = [] } } in
  let kept = write db (fun w ->
    Script.add w ~id ~channel:"main" ~author:"guest" ~programme:"show" ~context:[] words ~at:105.) in
  let question = ok (compose db kept) in
  let json = shown question in
  Alcotest.(check string) "the question as it was spoken" "question"
    Json.(json |> member "panel_question" |> member "text" |> to_string);
  texts "the article behind it" [ page.text ] (strings "text" (list "sources" json));
  Alcotest.(check (list bool)) "which the guest did not cite" [ true ]
    (List.map (fun row -> Json.to_bool (Json.member "given_with_the_question" row)) (list "sources" json));
  let closed = ok (compose db kept ~fetched:(fun _ -> Error "the server answered with HTTP 404")) in
  let asked = write db (fun w -> Verdict.ask w kept closed ~at:106.) in
  let asked, _ = Radio_verdict_cases.settle db asked (Radio_verdict_cases.answer "approve") in
  Alcotest.(check (option string)) "an answer can be approved without that article" (Some "approve")
    (Radio_verdict_cases.ending asked)

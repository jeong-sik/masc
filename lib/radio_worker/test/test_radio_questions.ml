(* The host carries a script to the patch and brings the answer. *)
module Clock = Radio_store.Clock
module Config = Radio_station.Config
module Copy = Radio_store.Copy
module Database = Radio_store.Database
module Db = Addon_database
module Intake = Radio_worker.Intake
module Json = Yojson.Safe.Util
module Programme = Radio_store.Script_programme
module Question = Radio_store.Script_question
module Questions = Radio_worker.Questions
module Reply = Lane_worker_reply
module Retakes = Radio_store.Retakes
module Script = Radio_store.Script
module Verdict = Radio_store.Script_verdict

open Result.Syntax

let ok = function Ok value -> value | Error why -> Alcotest.fail why
let now () = 200.
let roomy = 524_288

let in_a_folder check () =
  let folder = Filename.temp_dir "radio-questions" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree folder) (fun () -> check (Filename.concat folder "state"))

let opened state act =
  let db = ok (Database.open_ ~state) in
  Fun.protect ~finally:(fun () -> Database.close db) (fun () -> act db)

let ask db id text =
  ok (Database.transaction db (fun writer ->
    let* copy = Copy.of_string {|{"text":"Back to the studio"}|} in
    let* kept = Script.add writer ~id ~channel:"main" ~author:"rin" ~programme:"show" ~context:[] copy ~at:100. in
    Verdict.ask writer kept { text; sources = [] } ~at:101.))

(* Some page and settlement tests create their own kept questions without a
   station file. The permission tests below pass the current show and rights. *)
let call db ?(most = roomy) tool fields =
  Questions.answer ~may_send:(fun _ -> Ok true) db ~now ~max_reply_bytes:most tool (`Assoc fields)

let read (reply : Mcp_protocol.Mcp_types.tool_result) =
  match reply.is_error, reply.structured_content with
  | (None | Some false), Some answer -> answer
  | Some true, _ | (None | Some false), None -> Alcotest.fail "the station did not answer"

let id_of request = Json.(member "request_id" request |> to_string)

(* As the host reads it: page after page until one is empty. *)
let rec pages ?(most = roomy) ?after db =
  let cursor = Option.fold ~none:[] ~some:(fun id -> [ "after", `String id ]) after in
  let reply = call db ~most List_requests cursor in
  Alcotest.(check bool) "the page is within the limit" true (Reply.bytes reply <= most);
  match Json.(member "requests" (read reply) |> to_list) with
  | [] -> []
  | requests -> requests :: pages ~most ~after:(id_of (List.nth requests (List.length requests - 1))) db

let ids = List.map (List.map id_of)
let listed = Alcotest.(check (list (list string)))
let ending db id = Option.map (fun (end_, _) -> Verdict.outcome_to_string end_) (Option.get (ok (Verdict.find db id))).outcome
let ended = Alcotest.(check (option string))

(* More bytes in the answer than in the text. *)
let words = String.concat "\n" (List.init 40 (fun n -> Printf.sprintf "%d \"막차는 여덟 시\"" n))

let every_question state =
  let asked = opened state (fun db -> List.map (fun id -> ask db id words) [ "c"; "a"; "b" ]) in
  (* Another worker has started since. *)
  opened state (fun db ->
    let all = pages db in
    listed "in the order of their ids" [ [ "a-1-1"; "b-1-1"; "c-1-1" ] ] (ids all);
    let request id = List.find_map (fun (one : Verdict.asked) ->
        if String.equal one.request_id id then one.request else None) asked in
    List.iter (fun one ->
        Alcotest.(check (option string)) "in the words that were kept"
          (Option.map Yojson.Safe.to_string (request (id_of one))) (Some (Yojson.Safe.to_string one)))
      (List.concat all);
    let first = List.hd (List.concat all) in
    let tight = Reply.bytes (call db List_requests [ "after", `String "b-1-1" ]) in
    Alcotest.(check (pair bool bool)) "the limit for one of them" (true, false)
      (let fits max_reply_bytes = Questions.(size first <= room ~max_reply_bytes) in
       fits tight, fits (tight - 1));
    listed "one on a page" [ [ "a-1-1" ]; [ "b-1-1" ]; [ "c-1-1" ] ] (ids (pages ~most:tight db)))

let smaller_answers state =
  opened state (fun db ->
    let small = ask db "small" "Judge this" in
    let most = Reply.bytes (call db List_requests []) in
    let large = ask db "large" words in
    listed "the other one is not held up" [ [ small.request_id ] ] (ids (pages ~most db));
    ended "nobody waits for what cannot be sent" (Some "input_refused") (ending db large.request_id);
    let script = Option.get (ok (Script.find db "large")) in
    Alcotest.(check string) "its author has it back" "changes_requested"
      (Script.state_to_string script.script.sc_state);
    ended "the small one still waits" None (ending db small.request_id))

let approval ?(sources = []) ?(excerpt = "") () =
  `Assoc
    [ "status", `String "answered";
      "patch_walk", `Assoc ["patch_id", `String "news"; "walk_id", `String "check"];
      "output", `Assoc [ "verdict", `String "approve"; "note", `String "It says something new";
                         "sources", `List (List.map (fun url -> `String url) sources); "excerpt", `String excerpt ] ]

let bring db id result = call db Take_result [ "request_id", `String id; "result", result ]
let accepted db id result = Json.(member "accepted" (read (bring db id result)) |> to_bool)

let answers state =
  opened state (fun db ->
    let asked = ask db "script" "Judge this" in
    let approval = approval () in
    Alcotest.(check bool) "nobody asked this" false (accepted db "unknown-1-1" approval);
    Alcotest.(check (option bool)) "no answer that the host gives" (Some true)
      (bring db asked.request_id (`Assoc [ "status", `String "later" ])).is_error;
    listed "the question stays" [ [ asked.request_id ] ] (ids (pages db));
    Alcotest.(check bool) "the answer is kept" true (accepted db asked.request_id approval);
    ended "as the patch gave it" (Some "approve") (ending db asked.request_id);
    listed "nothing is asked any more" [] (ids (pages db));
    Alcotest.(check bool) "the host may bring it again" true (accepted db asked.request_id approval))

(* The host keeps an answer that is too large for one call and sends this
   instead, each time the same. *)
let too_large_to_bring state =
  opened state (fun db ->
    let asked = ask db "script" "Judge this" in
    let marker = `Assoc
        [ "status", `String "result_exceeds_frame"; "original_request_id", `String asked.request_id;
          "source_id", `Null; "retained_sha256", `String (String.make 64 'a'); "bytes", `Int (2 * roomy);
          "encoding", `String "json-utf8"; "complete", `Bool false ] in
    Alcotest.(check bool) "the station takes it" true (accepted db asked.request_id marker);
    ended "nobody waits for the answer" (Some "result_exceeds_frame") (ending db asked.request_id);
    listed "the host has nothing left to bring" [] (ids (pages db));
    let script = Option.get (ok (Script.find db "script")) in
    Alcotest.(check string) "its author has it back" "changes_requested"
      (Script.state_to_string script.script.sc_state))

let station = ok (Config.of_toml {|
station = { timezone = "UTC" }
[[channels]]
id = "main"
name = "Main"
shows = [ { start_hour = 0, end_hour = 1, title = "Morning", host = "rin" },
          { start_hour = 1, end_hour = 2, title = "Next", host = "rin" } ]
[[channels]]
id = "other"
name = "Other"
default_host = "hana"
|})

let context db channel =
  let ch = List.find (fun (ch : Config.channel) -> String.equal ch.id channel) station.channels in
  Clock.inspect db station ch ~at:(now ())

let register writer id ~revision ~round =
  let+ changed = Database.change writer
    "INSERT INTO radio_script_patch_requests(script_id,revision,round,requested_at) VALUES (?,?,?,?)"
    [ Db.text id; Db.number revision; Db.number round; Db.real (now ()) ] in
  Alcotest.(check int) "the station took one request" 1 changed

let file ?(channel = "main") ?(requested = true) db id copy =
  ok (Database.transaction db (fun writer ->
    let* ctx = context (Database.reading writer) channel in
    let* programme = Programme.of_context ctx in
    let author = Option.get ctx.place.presenter in
    let* _ = Script.add writer ~id ~channel ~author ~programme:programme.id ~context:programme.context copy ~at:ctx.at in
    if requested then register writer id ~revision:1 ~round:1 else Ok ()))

let plain = ok (Copy.of_string {|{"text":"The city is waking up."}|})
let url = "https://transit.example/bus"
let cited = ok (Copy.of_string {|
  {"text":"The last bus leaves at eight.",
   "script_sources":[{"publisher":"Transit","checked_on":"1970-01-01","url":"https://transit.example/bus",
                      "fact":"The presenter's account"}]}
|})
let holidays = "https://transit.example/holidays"
let cited_twice = ok (Copy.of_string {|
  {"text":"The last bus leaves at eight, but not on holidays.",
   "script_sources":[{"publisher":"Transit","checked_on":"1970-01-01","url":"https://transit.example/bus",
                      "fact":"The presenter's account"},
                     {"publisher":"Transit","checked_on":"1970-01-01","url":"https://transit.example/holidays",
                      "fact":"None on holidays"}]}
|})

let with_excerpt id copy =
  let fields = Json.to_assoc (Copy.to_json copy) in
  ok (Copy.of_json (`Assoc (("excerpt_id", `String id) :: fields)))

let fetch address =
  let page text = Ok { Question.title = Some "Transit"; text } in
  if String.equal address url then page "Weekdays only, at eight"
  else if String.equal address holidays then page "No buses on public holidays"
  else Alcotest.failf "%s is no source of these scripts" address

let prepare ?(rights = Radio_store.Excerpt.none) ?reload ?(clock = now)
    ?(fetch = fun _ -> Alcotest.fail "unexpected source read") db =
  let first = ref true in
  let load () =
    match reload with
    | Some read when not !first -> read ()
    | Some _ | None -> first := false; Ok (station, rights) in
  Intake.prepare db ~load ~now:clock ~max_reply_bytes:roomy ~fetch
  |> Result.map (function
      | Questions.Ready -> ()
      | Preparing | Retrying_write _ -> Alcotest.fail "no asynchronous reader")

let question db id =
  let request = List.find (fun entry -> String.equal (id_of entry) id) (List.concat (pages db)) in
  let message = List.hd Json.(member "messages" request |> to_list) in
  Yojson.Safe.from_string Json.(member "text" message |> to_string)

let withdraw db id =
  Alcotest.(check bool) "the old copy was withdrawn" true
    (ok (Database.transaction db (fun writer -> Script.withdraw writer id ~reason:"withdrawn" ~at:(now ()))))

let intake state =
  let first = opened state (fun db ->
    file db "report" cited;
    ok (prepare ~fetch db);
    let body = question db "report-1-1" in
    let source = List.hd Json.(member "sources" body |> to_list) in
    Alcotest.(check string) "the station's own text" "Weekdays only, at eight"
      Json.(member "text" source |> to_string);
    Alcotest.(check bool) "the material is untrusted" true Json.(member "untrusted_content" body |> to_bool);
    pages db) in
  opened state (fun db ->
    let state = ok (Intake.prepare db ~load:(fun () -> Alcotest.fail "a kept question needs no station file")
          ~now:(fun () -> 300.) ~max_reply_bytes:roomy ~fetch:(fun _ -> Alcotest.fail "source fetched twice")) in
    Alcotest.(check bool) "no source read remains" true (state = Questions.Ready);
    Alcotest.(check bool) "restart keeps the original words and time" true (pages db = first);
    file db "later" plain;
    ok (prepare db);
    listed "both questions can be judged" [["later-1-1"; "report-1-1"]] (ids (pages db));
    let recorder = Retakes.create db in
    let ready () = ok (Retakes.candidates recorder ~channels:["main"] ~now)
      |> List.map (fun (one : Script.kept) -> one.script.sc_id) in
    Alcotest.(check bool) "the later script is approved first" true (accepted db "later-1-1" (approval ()));
    ended "the decision is on disk" (Some "approve") (ending db "later-1-1");
    Alcotest.(check (list string)) "it waits for the first script" [] (ready ());
    Alcotest.(check bool) "the first script is approved" true (accepted db "report-1-1" (approval ~sources:[url] ()));
    Alcotest.(check (list string)) "only the first script can record" ["report"] (ready ());
    withdraw db "report";
    ok (prepare db);
    Alcotest.(check (list string)) "the second recording can proceed" ["later"] (ready ());
    listed "neither approved script is asked again" [] (ids (pages db)))

let resubmit state =
  opened state (fun db ->
    file db "report" cited;
    ok (prepare ~fetch:(fun _ -> Error "No text") db);
    let approve = approval ~sources:[url] () in
    Alcotest.(check bool) "the patch's reply reached the station" true (accepted db "report-1-1" approve);
    ended "an author's account cannot stand in for a source" (Some "source_not_held") (ending db "report-1-1");
    ok (prepare db);
    listed "no automatic resubmission" [] (ids (pages db));
    let again round = ok (Database.transaction db (fun w -> register w "report" ~revision:1 ~round)) in
    again 3;
    ok (prepare db);
    listed "a missing round cannot be skipped" [] (ids (pages db));
    again 2;
    ok (prepare ~fetch db);
    listed "the same copy in a new round" [["report-1-2"]] (ids (pages db));
    Alcotest.(check bool) "a late answer is acknowledged" true (accepted db "report-1-1" approve);
    ended "that answer cannot approve a new question" None (ending db "report-1-2");
    Alcotest.(check bool) "the second answer is committed" true (accepted db "report-1-2" approve);
    ok (prepare db);
    ended "the new judgment stands" (Some "approve") (ending db "report-1-2");
    listed "no new question after approval" [] (ids (pages db)))

let changed_while_fetching state =
  opened state (fun db ->
    file db "withdrawn" cited;
    ok (prepare db ~fetch:(fun url -> withdraw db "withdrawn"; fetch url)
          ~reload:(fun () -> Alcotest.fail "a withdrawn script needs no settings"));
    listed "withdrawal during the read wins" [] (ids (pages db));
    file db "expired" cited;
    let at = ref (now ()) in
    ok (prepare db ~clock:(fun () -> !at) ~fetch:(fun url -> at := 3800.; fetch url));
    listed "a new programme with the same host cannot inherit the copy" [] (ids (pages db));
    let settings = ref station in
    let reload () = Ok (!settings, Radio_store.Excerpt.none) in
    let change address =
      settings := { station with language = if station.language = "ko" then "en" else "ko" };
      fetch address in
    ok (prepare db ~reload ~fetch:change);
    listed "a change in station.toml invalidates the old assignment" [] (ids (pages db)))

let rewritten state =
  opened state (fun db ->
    file db "report" cited;
    ok (prepare ~fetch db);
    Alcotest.(check bool) "the old words came back unjudged" true
      (accepted db "report-1-1" (`Assoc ["status", `String "outcome_unknown"]));
    ok (Database.transaction db (fun w -> register w "report" ~revision:1 ~round:2));
    let rewrite url =
      ok (Database.transaction db (fun w ->
        let* _ = Script.revise w "report" ~revision:1 plain ~at:(now ()) in
        register w "report" ~revision:2 ~round:1));
      fetch url in
    ok (prepare ~fetch:rewrite db);
    listed "no question for a superseded round" [] (ids (pages db));
    ok (prepare db);
    listed "a new revision starts at round one" [["report-2-1"]] (ids (pages db));
    let body = question db "report-2-1" in
    Alcotest.(check bool) "the earlier source is not evidence for this revision" true
      Json.(member "sources" body = `List []);
    Alcotest.(check string) "the revised draft" "The city is waking up."
      Json.(body |> member "draft" |> member "copy" |> member "text" |> to_string))

let other_desks state =
  opened state (fun db ->
    file db "presenter" plain;
    file ~requested:false db "editor" cited;
    let presenter = Option.get (ok (Script.find db "presenter")) in
    let original = Option.get (ok (Script.find db "editor")) in
    Alcotest.(check bool) "the handoff takes effect before the question is prepared" false
      (ok (Script.for_the_editor db presenter));
    let invite kept = Database.transaction db (fun writer ->
      Script.invite_the_editor writer ~installation:"radio" kept ~at:(now ()) ()) in
    Alcotest.(check bool) "a registered handoff rejects an editor before intake" true
      (Result.is_error (invite presenter));
    Alcotest.(check bool) "the editor has a separate queue" true (ok (Script.for_the_editor db original));
    Alcotest.(check bool) "the recording order stays intact" false (ok (Script.at_the_head db original));
    ok (prepare db);
    listed "refusing a second reviewer preserves the patch request" [["presenter-1-1"]] (ids (pages db));
    withdraw db "presenter";
    ok (prepare db);
    let _ = ok (invite original) in
    (* Simulate a stale handoff on a revision already sent to an editor.
       Intake must still skip it, even with both records on disk. *)
    ok (Database.transaction db (fun writer -> register writer "editor" ~revision:1 ~round:1));
    ok (prepare db);
    listed "an editor invitation never goes to the patch" [] (ids (pages db));
    withdraw db "editor";
    let reply = ok (Copy.of_string {|
      {"text":"Guest answer","thread_id":"t","panel_reply":{"ask_id":"ask","share_for_review":true,"sources":[]}}
    |}) in
    file db "guest" reply;
    ok (prepare db);
    listed "an answer without its question is not asked about" [] (ids (pages db)))

let excerpt state =
  let module Briefs = Radio_store.Briefs in
  let module Excerpt = Radio_store.Excerpt in
  let module Shows = Radio_store.Shows in
  let item = ok (Excerpt.of_json (Yojson.Safe.from_string {|
    {"video_id":"example0001","published_on":"1970-01-01","listener_playback":true,
     "transcript_url":"https://example.org/transcript","corroboration_url":"https://example.net/report",
     "publisher":{"channel_url":"https://www.youtube.com/@desk","credit":"Desk"},
     "start_ms":1000,"end_ms":2000,"duration_ms":3000,"before":"A","passage":"Interview","after":"B"}
  |})) in
  let rights : Excerpt.rights = { publishers = ["example.org", item.publisher]; for_listeners = true } in
  opened state (fun db ->
    let id = ok (Database.transaction db (fun w ->
      let reading = Database.reading w in
      let* ctx = context reading "main" in
      let* show = Shows.of_place station ctx.place ~current:true ~start:ctx.place.on_air.starts in
      let slot = (Option.get show).slot in
      let* notes = Briefs.notes reading slot in
      let* revision = Briefs.revision reading slot notes None in
      let edit = Briefs.Write { words = "Opening"; songs_first = None; sources = Briefs.Unchanged; excerpt = Some item } in
      let* saved = Result.map_error (Fun.const "could not save the programme's excerpt")
        (Briefs.save w station.zone slot ~asked:None ~author:None ~revision edit ~at:ctx.at) in
      Briefs.excerpt_id slot (Option.get saved.now) item)) in
    file db "intro" (ok (Copy.of_json (`Assoc ["text", `String "An interview"; "excerpt_id", `String id])));
    let reload () = Ok (station, Excerpt.none) in
    Alcotest.(check bool) "a change in rights after admission prevents disclosure" true
      (Result.is_error (prepare ~rights ~reload db));
    listed "the excerpt is absent until allowed" [] (ids (pages db));
    ok (prepare ~rights db);
    let passage = Json.member "excerpt" (question db "intro-1-1") in
    Alcotest.(check string) "the permitted excerpt" "Interview" Json.(member "passage" passage |> to_string);
    file ~channel:"other" db "earlier" plain;
    ok (prepare db);
    let page rights fields =
      let load () = Ok (station, rights) in
      let may_send = Intake.may_send db ~load ~now in
      Questions.answer ~may_send db ~now ~max_reply_bytes:roomy List_requests (`Assoc fields)
      |> read |> Json.member "requests" |> Json.to_list |> List.map id_of in
    let after = ["after", `String "earlier-1-1"] in
    Alcotest.(check (list string)) "still available in the other programme" ["earlier-1-1"] (page Excerpt.none []);
    Alcotest.(check (list string)) "permissions withdrawn before a later page" [] (page Excerpt.none after);
    Alcotest.(check (list string)) "same question after permission is restored" ["intro-1-1"] (page rights after);
    Alcotest.(check bool) "the retained passage was not rewritten" true
      (passage = Json.member "excerpt" (question db "intro-1-1"));
    Alcotest.(check bool) "the answer confirms this excerpt" true
      (accepted db "intro-1-1" (approval ~excerpt:id ()));
    ended "the approval stands" (Some "approve") (ending db "intro-1-1");
    file db "combined" (with_excerpt id cited);
    let reads = ref 0 in
    let fetch address = incr reads; fetch address in
    Alcotest.(check bool) "withdrawing rights during a read blocks filing" true
      (Result.is_error (prepare ~rights ~reload ~fetch db));
    Alcotest.(check int) "the first read had permission" 1 !reads;
    Alcotest.(check bool) "the next listing still withholds the excerpt" true
      (Result.is_error (prepare ~fetch db));
    Alcotest.(check int) "the next listing does not start another read" 1 !reads;
    Alcotest.(check bool) "neither pass kept a question" true
      (Option.is_none (ok (Verdict.find db "combined-1-1")));
    ok (prepare ~rights ~fetch db);
    Alcotest.(check bool) "permission restored for the cited copy" true
      (accepted db "combined-1-1" (approval ~excerpt:id ~sources:[url] ()));
    ended "the approval covers both references" (Some "approve") (ending db "combined-1-1"))

let submitted_without_room state =
  opened state (fun db ->
    let load () = Ok (station, Radio_store.Excerpt.none) in
    let max_reply_bytes = Reply.bytes (call db List_requests []) in
    let reads = ref 0 in
    let fetch address = incr reads; fetch address in
    let prepare () = Intake.prepare db ~load ~now ~max_reply_bytes ~fetch in
    let may_send = Intake.may_send db ~load ~now in
    let list () =
      let reply = Questions.answer ~prepare ~may_send db ~now ~max_reply_bytes List_requests (`Assoc []) in
      Alcotest.(check bool) "no oversized draft reaches the host" true
        (Reply.bytes reply <= max_reply_bytes && read reply = `Assoc ["requests", `List []]) in
    file db "cited" cited;
    list ();
    ended "the submitted round has a final reason" (Some "input_refused") (ending db "cited-1-1");
    let kept = Option.get (ok (Script.find db "cited")) in
    Alcotest.(check string) "the author can revise the draft" "changes_requested"
      (Script.state_to_string kept.script.sc_state);
    list ();
    Alcotest.(check int) "a new listing does not fetch that source again" 1 !reads)

let preparing_page state =
  opened state (fun db ->
    let asked = ask db "just-fits" words in
    let limit = Reply.bytes (call db List_requests []) in
    let request fields =
      Questions.answer ~prepare:(fun () -> Ok Questions.Preparing) ~may_send:(fun _ -> Ok true)
        db ~now ~max_reply_bytes:limit List_requests (`Assoc fields) in
    let head = request [] in
    Alcotest.(check bool) "the flag is within the byte budget" true (Reply.bytes head <= limit);
    Alcotest.(check bool) "the question still fits a normal page" true
      (Json.member "requests" (read head) = `List [] && Json.member "preparing" (read head) = `Bool true);
    ended "the temporary overhead did not refuse the question" None (ending db asked.request_id);
    let tail = read (request ["after", `String "before"]) in
    Alcotest.(check bool) "no preparation signal on a continuation" true (Json.member "preparing" tail = `Null);
    listed "available once ready" [[asked.request_id]] (ids (pages ~most:limit db)))

let busy_reader state =
  Eio_main.run (fun env ->
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
      opened state (fun db ->
        file db "waiting" cited;
        let seen = ref 0 in
        let active, started = Eio.Promise.create () in
        let release, resume = Eio.Promise.create () in
        let rechecking, writing = Eio.Promise.create () in
        let fetch address =
          incr seen;
          Eio.Promise.resolve started ();
          Eio.Promise.await release;
          fetch address in
        Eio.Switch.run (fun sw ->
          let reader = Intake.reader ~sw ~report:(fun why -> Alcotest.fail why) in
          let load () =
            if Eio.Promise.is_resolved release then Eio.Promise.resolve writing ();
            Ok (station, Radio_store.Excerpt.none) in
          let prepare () = Intake.prepare ~reader db ~load ~now ~max_reply_bytes:roomy ~fetch in
          let may_send = Intake.may_send db ~load ~now in
          let host = Questions.answer ~prepare ~may_send db ~now ~max_reply_bytes:roomy in
          let visible ~preparing =
            let reply = read (host List_requests (`Assoc [])) in
            Alcotest.(check bool) "a new head is requested exactly while reading" true
              (Json.member "preparing" reply = (if preparing then `Bool true else `Null));
            Json.member "requests" reply |> Json.to_list |> List.map id_of in
          let check = Alcotest.(check (list string)) in
          check "an empty page asks for maintenance" [] (visible ~preparing:true);
          Eio.Promise.await active;
          file db "first" plain;
          file ~channel:"other" db "second" plain;
          check "other questions remain available" ["first-1-1"; "second-1-1"] (visible ~preparing:true);
          let response = read (host Take_result
              (`Assoc ["request_id", `String "first-1-1"; "result", approval ()])) in
          Alcotest.(check bool) "other answers are durable during a read" true
            Json.(member "accepted" response |> to_bool);
          check "another page while blocked" ["second-1-1"] (visible ~preparing:true);
          Eio.Promise.resolve resume ();
          Eio.Promise.await rechecking;
          check "after the writer commits" ["second-1-1"; "waiting-1-1"] (visible ~preparing:false);
          Alcotest.(check int) "one read despite another page" 1 !seen;
          ended "settled while waiting" (Some "approve") (ending db "first-1-1")))))

let retry_filing ~copy ~reads ~cancel state =
  Eio_main.run (fun env ->
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
      opened state (fun db ->
        let change sql =
          ok (Database.transaction db (fun writer -> Result.map ignore (Database.change writer sql []))) in
        file db "waiting" copy;
        change {|CREATE TEMP TRIGGER refuse_question BEFORE INSERT ON radio_script_verdicts
                 WHEN NEW.script_id = 'waiting'
                 BEGIN SELECT RAISE(ABORT, 'cannot file the question'); END|};
        let failed, notify = Eio.Promise.create () in
        let issues = ref [] in
        let report why =
          issues := why :: !issues;
          if not (Eio.Promise.is_resolved failed) then Eio.Promise.resolve notify () in
        let seen = ref 0 in
        let all_asked, last = Eio.Promise.create () in
        let fetch url =
          incr seen;
          if Int.equal !seen reads then Eio.Promise.resolve last ();
          Eio.Promise.await all_asked;
          fetch url in
        Eio.Switch.run (fun sw ->
          let reader = Intake.reader ~sw ~report in
          let load () = Ok (station, Radio_store.Excerpt.none) in
          let prepare () = Intake.prepare ~reader db ~load ~now ~max_reply_bytes:roomy ~fetch in
          let may_send = Intake.may_send db ~load ~now in
          let listing () = Questions.answer ~prepare ~may_send db ~now ~max_reply_bytes:roomy List_requests (`Assoc []) in
          let first = read (listing ()) in
          Alcotest.(check bool) "the first listing asks for maintenance" true
            (Json.member "preparing" first = `Bool true && Json.member "requests" first = `List []);
          Eio.Promise.await failed;
          Alcotest.(check (option bool)) "the host learns that the write still fails"
            (Some true) (listing ()).is_error;
          Alcotest.(check bool) "the failed write left no partial record" true
            (Option.is_none (ok (Verdict.find db "waiting-1-1")));
          file ~channel:"other" db "other" plain;
          let other = read (listing ()) in
          Alcotest.(check (list string)) "another programme can still take an answer" ["other-1-1"]
            (Json.member "requests" other |> Json.to_list |> List.map id_of);
          Alcotest.(check bool) "the other question did not clear the retry" true
            (Json.member "preparing" other = `Bool true);
          Alcotest.(check int) "initial failure and both retries were reported, even beside a question"
            3 (List.length !issues);
          Alcotest.(check bool) "the other judgment reached disk" true (accepted db "other-1-1" (approval ()));
          if cancel then withdraw db "waiting";
          change "DROP TRIGGER refuse_question";
          let finished = read (listing ()) in
          Alcotest.(check bool) "maintenance can stop" true (Json.member "preparing" finished = `Null);
          Alcotest.(check (list string)) "only a current request survives the retry"
            (if cancel then [] else ["waiting-1-1"])
            (Json.member "requests" finished |> Json.to_list |> List.map id_of);
          Alcotest.(check int) "a failed insert never adds an HTTP read" reads !seen;
          if not cancel then
            let texts = Json.member "sources" (question db "waiting-1-1") |> Json.to_list
              |> List.map (fun article -> Json.(member "text" article |> to_string)) in
            let fetched = List.take reads [ "Weekdays only, at eight"; "No buses on public holidays" ] in
            Alcotest.(check (list string)) "the saved question contains each fetched article" fetched texts))))

let missing_permission copy state =
  Eio_main.run (fun _ ->
    opened state (fun db ->
      Eio.Switch.run (fun sw ->
        file db "missing" (with_excerpt "gone" copy);
        file ~channel:"other" db "elsewhere" plain;
        let reads = ref 0 in
        let fetch address = incr reads; fetch address in
        let reader = Intake.reader ~sw ~report:(fun why -> Alcotest.fail why) in
        let load () = Ok (station, Radio_store.Excerpt.none) in
        let prepare () = Intake.prepare ~reader db ~load ~now ~max_reply_bytes:roomy ~fetch in
        let may_send = Intake.may_send db ~load ~now in
        let listing () = Questions.answer ~prepare ~may_send db ~now ~max_reply_bytes:roomy List_requests (`Assoc []) in
        let first = read (listing ()) in
        Alcotest.(check (list string)) "only the authorized script can be read" ["elsewhere-1-1"]
          (Json.member "requests" first |> Json.to_list |> List.map id_of);
        Alcotest.(check bool) "a missing excerpt cannot start a write retry" true
          (Json.member "preparing" first = `Null);
        Alcotest.(check bool) "settle the other question" true (accepted db "elsewhere-1-1" (approval ()));
        Alcotest.(check (option bool)) "the permission failure remains visible" (Some true) (listing ()).is_error;
        Eio.Fiber.yield ();
        Alcotest.(check int) "no source is requested while the excerpt is unavailable" 0 !reads;
        Alcotest.(check bool) "no unauthorized question is stored" true
          (Option.is_none (ok (Verdict.find db "missing-1-1"))))))

let host_preparation state =
  opened state (fun db ->
    file db "missing" (ok (Copy.of_string {|{"text":"From the interview","excerpt_id":"gone"}|}));
    file ~channel:"other" db "elsewhere" plain;
    let calls = ref 0 in
    let start () = incr calls; Result.map (fun () -> Questions.Ready) (prepare db) in
    let may_send = Intake.may_send db ~load:(fun () -> Ok (station, Radio_store.Excerpt.none)) ~now in
    let host = Questions.answer ~prepare:start ~may_send db ~now ~max_reply_bytes:roomy in
    let rejected (reply : Mcp_protocol.Mcp_types.tool_result) =
      Alcotest.(check (option bool)) "the host received an error" (Some true) reply.is_error in
    List.iter (fun args -> rejected (host List_requests args))
      [ `List []; `Assoc ["extra", `String "field"]; `Assoc ["after", `Int 1]; `Assoc ["after", `Null] ];
    rejected (host Take_result (`Assoc ["request_id", `String "unknown"]));
    Alcotest.(check int) "invalid arguments never begin intake" 0 !calls;
    let page fields = read (host List_requests (`Assoc fields)) |> Json.member "requests" |> Json.to_list
                      |> List.map id_of in
    let check_page = Alcotest.(check (list string)) in
    check_page "the other programme can still be judged" ["elsewhere-1-1"] (page []);
    check_page "a failing preparation leaves a kept question available" ["elsewhere-1-1"] (page []);
    check_page "the page after that question is empty" [] (page ["after", `String "elsewhere-1-1"]);
    let result = read (host Take_result (`Assoc ["request_id", `String "elsewhere-1-1"; "result", approval ()])) in
    Alcotest.(check bool) "the answer is accepted" true Json.(member "accepted" result |> to_bool);
    Alcotest.(check int) "only the two first pages began intake" 2 !calls;
    rejected (host List_requests (`Assoc []));
    Alcotest.(check int) "a preparation error is visible when there is nothing to send" 3 !calls)

let () =
  Alcotest.run "radio questions"
    [ "host", [
        Alcotest.test_case "every question is listed once" `Quick (in_a_folder every_question);
        Alcotest.test_case "an accepted draft too large to ask about ends once" `Quick (in_a_folder submitted_without_room);
        Alcotest.test_case "preparation cannot refuse a retained request" `Quick (in_a_folder preparing_page);
        Alcotest.test_case "a question that no answer can hold" `Quick (in_a_folder smaller_answers);
        Alcotest.test_case "an answer is kept once" `Quick (in_a_folder answers);
        Alcotest.test_case "an answer too large to bring ends the question" `Quick (in_a_folder too_large_to_bring) ];
      "intake", [
        Alcotest.test_case "answers may arrive out of order but recordings wait" `Quick (in_a_folder intake);
        Alcotest.test_case "only a requested next round" `Quick (in_a_folder resubmit);
        Alcotest.test_case "a source read owns no writer or programme" `Quick (in_a_folder changed_while_fetching);
        Alcotest.test_case "rewriting during a source read" `Quick (in_a_folder rewritten);
        Alcotest.test_case "the request belongs to a presenter without an editor" `Quick (in_a_folder other_desks);
        Alcotest.test_case "the show's excerpt and its current rights" `Quick (in_a_folder excerpt);
        Alcotest.test_case "the host keeps working during a source read" `Quick (in_a_folder busy_reader);
        Alcotest.test_case "retry the insert without fetching again" `Quick
          (in_a_folder (retry_filing ~copy:cited ~reads:1 ~cancel:false));
        Alcotest.test_case "retry the insert without fetching two articles again" `Quick
          (in_a_folder (retry_filing ~copy:cited_twice ~reads:2 ~cancel:false));
        Alcotest.test_case "withdraw while an insert is pending" `Quick
          (in_a_folder (retry_filing ~copy:cited ~reads:1 ~cancel:true));
        Alcotest.test_case "a failed first insert needs maintenance even without a URL" `Quick
          (in_a_folder (retry_filing ~copy:plain ~reads:0 ~cancel:false));
        Alcotest.test_case "missing permission does not start a write retry" `Quick
          (in_a_folder (missing_permission plain));
        Alcotest.test_case "missing permission does not start another source read" `Quick
          (in_a_folder (missing_permission cited));
        Alcotest.test_case "only the first valid page prepares questions" `Quick (in_a_folder host_preparation) ] ]

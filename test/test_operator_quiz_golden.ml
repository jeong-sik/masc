[@@@warning "-a"]
(* Scratch: main's quiz and the new one, given the same results by the same host. *)
module N = Operator_quiz
module O = Old_operator_quiz
open Operator_quiz_fake_host
let seen : (string, int) Hashtbl.t = Hashtbl.create 97
let count name = Hashtbl.replace seen name (1 + Option.value ~default:0 (Hashtbl.find_opt seen name))
let finish names =
  Hashtbl.fold (fun k v l -> (k, v) :: l) seen [] |> List.sort compare |> List.iter (fun (k, v) -> Printf.printf "RESULT %s: %d\n" k v);
  List.iter (fun name -> if not (Hashtbl.mem seen name) then Alcotest.failf "never happened: %s" name) names;
  Hashtbl.reset seen
let same what a b = count "COMPARED"; if not (String.equal a b) then Alcotest.failf "DIFFERENT %s\nold: %s\nnew: %s" what a b
let zone = match Iana_zone.load "Asia/Seoul" with Ok z -> z | Error e -> Alcotest.fail e
let result f = function Ok v -> f v | Error e -> "error: " ^ message e
let json = Yojson.Safe.to_string

(* -- Random choices that are the same in every run. -- *)
let state = ref 0l
let next () =
  state := Int32.add !state 0x6D2B79F5l;
  let t = !state in
  let t = Int32.mul (Int32.logxor t (Int32.shift_right_logical t 15)) (Int32.logor t 1l) in
  let t = Int32.logxor t (Int32.add t (Int32.mul (Int32.logxor t (Int32.shift_right_logical t 7)) (Int32.logor t 61l))) in
  Int32.to_int (Int32.logxor t (Int32.shift_right_logical t 14)) land 0x3fffffff
let below n = next () mod n
let of_ list = List.nth list (below (List.length list))
let chance percent = below 100 < percent

type both = { quiz : quiz; old : O.Flow.t; name : string }
let log path = if Sys.file_exists path then read_file path else "none"
let check b =
  same (b.name ^ " listing") (result (fun l -> json (`List l)) (O.Flow.listing b.old)) (result (fun l -> json (`List l)) (N.Flow.listing b.quiz.flow));
  same (b.name ^ " log") (log (O.Flow.log_path b.old)) (log (N.Flow.log_path b.quiz.flow));
  let old = Result.bind (O.Flow.sessions b.old) (fun sessions -> O.Projection.observation ~zone ~now:99. sessions)
  and fresh = Result.bind (N.Flow.sessions b.quiz.flow) (fun sessions -> N.Projection.observation ~zone ~now:99. sessions) in
  same (b.name ^ " rows") (result (fun o -> json (O.Projection.output_to_json o)) old) (result (fun o -> json (N.Projection.output_to_json o)) fresh)

let said what reason = `Assoc [ "status", `String what; "reason", `String reason; "kind", `String reason; "detail", `String reason ]
let bad = "\xed\xa0\x80"
let random_draft quiz payload =
  let records = items (get "material" payload) and known = items (get "items" payload) in
  let record = if records = [] then `Assoc [ "kind", `String "board_post"; "source_id", `String "board"; "pin", `String "p-1"; "text", `String "the ledger records facts" ] else of_ records in
  let text = str (get "text" record) in
  let quote = if chance 90 && String.length text >= 3 then String.sub text 0 3 else "nowhere" in
  let reask = if known <> [] && chance 45 then [ str (get "item_id" (of_ known)) ] else if chance 4 then [ "i-nobody" ] else [] in
  let topic = if chance 8 then bad else if chance 5 then " " else "ledger" in
  match below 20 with
  | 0 -> `Assoc [ "topic", `String "x" ]
  | 1 | 2 | 3 | 4 -> merge (text_draft record quote) [ "reask_of", strings reask; "topic", `String topic ]
  | 5 -> draft ~key:[] ~reask ~topic record quote
  | 6 -> draft ~mode:"multi" ~key:[ "a"; "b" ] ~reask ~topic record quote
  | _ -> draft ~reask ~topic record quote
let author quiz payload =
  match below 20 with
  | 0 -> said "invalid_output" "x" | 1 -> said "outcome_unknown" "x" | 2 -> said "not_allowed" "no" | 3 -> said "result_exceeds_frame" "x"
  | 4 -> said "who_knows" "x" | 5 | 6 | 7 | 8 | 9 -> said "input_refused" "prompt_too_long"
  | _ ->
    let shape_faults = chance 6 in
    let drafts = List.init (below 6) (fun _ -> random_draft quiz payload) in
    let drafts = if shape_faults then drafts else List.filter (fun d -> get "mode" d <> `Null) drafts in
    `Assoc [ "status", `String "answered"; "output", `Assoc [ "questions", `List drafts ]; "slot", `String "s" ]
let grade () = match below 12 with
  | 0 -> said "invalid_output" "x" | 1 -> said "outcome_unknown" "x" | 2 -> said "input_refused" "x" | 3 -> said "not_allowed" "x"
  | 4 -> said "who_knows" "x"
  | n -> `Assoc [ "status", `String "answered"; "slot", `String "s"; "output", `Assoc [ "verdict", `String (of_ [ "correct"; "incorrect"; "void" ]); "rationale", `String (if n = 5 then " " else "r") ] ]
let respond quiz ask =
  match below 12 with
  | 0 -> said "not_allowed" "no asks" | 1 -> said "result_exceeds_frame" "x" | 2 -> said "who_knows" "x"
  | n ->
    let questions = items (get "questions" ask) in
    let answers = List.map (fun question ->
      let chose ids = `Assoc [ "kind", `String "chose"; "choice_ids", strings ids ] in
      let response = match items (get "choices" question) with
        | [] -> if chance 5 then chose [ "a" ] else if chance 20 then `Assoc [ "kind", `String "skipped" ] else `Assoc [ "kind", `String "wrote"; "text", `String "w" ]
        | _ :: _ -> if chance 20 then `Assoc [ "kind", `String "skipped" ] else chose [ of_ [ "a"; "b" ] ] in
      `Assoc [ "question_id", get "question_id" question; "response", response ]) questions in
    let answers = if n = 3 then (match answers with [] -> [] | _ :: rest -> rest) else answers in
    `Assoc [ "status", `String "answered"; "responder", responder; "answered_at", `Float (10. +. (float_of_int (below 9) *. 43200.)); "answers", `List answers ]

let scenario root seed =
  state := Int32.of_int (seed * 7919);
  let dir side = let d = Filename.concat root (Printf.sprintf "%s-%d" side seed) in Sys.mkdir d 0o700; d in
  let limit = of_ [ 700; 1100; 1500; 2100; 3000; max_int; max_int; max_int ] in
  let sizes : (string, int) Hashtbl.t = Hashtbl.create 7 in
  let fits body = String.length (json body) <= limit in
  let host = fake_host ~page_size:(1 + below 3) ?frame:(if chance 25 then Some 260 else None) () in
  let texts = [ "the ledger records facts"; "keepers choose"; "an open question"; "one"; "two two"; "three" ] in
  host.board <- List.init (below 7) (fun i -> post (i + 1) (of_ texts));
  let paths i = List.init (below 3) (fun j -> Printf.sprintf "changelog.d/%d-%d.md" i j) in
  host.commits <- List.init (below 3) (fun i -> commit (i + 1) (paths (i + 1)));
  host.files <- List.concat_map (fun c -> match get "sha" c with
    | `String sha -> List.filter_map (fun p -> if chance 70 then Some ((sha, str p), "text of the file") else None) (items (get "paths" c)) | _ -> []) host.commits;
  let new_state = dir "new" in
  let old = O.Flow.create ~state:(dir "old") ~prompts:{ O.Flow.author = "author prompt"; grade = "grade prompt" } ~fits in
  let quiz = { state = new_state; flow = N.Flow.create ~state:new_state ~prompts ~fits; host } in
  let b = { quiz; old; name = Printf.sprintf "scenario %d" seed } in
  let disputes = ref 0 and composes = ref 0 in
  let compose () =
    incr composes;
    let action_request_id = Printf.sprintf "act-%d" !composes and questions = 1 + below 3 and opened_at = float_of_int !composes in
    let binding = binding_of (of_ [ [ board ]; [ board ]; [ board; repo ]; [ repo ] ]) in
    same (b.name ^ " compose") (result Fun.id (O.Flow.compose b.old ~action_request_id ~questions ~binding ~opened_at))
      (result Fun.id (N.Flow.compose quiz.flow ~action_request_id ~questions ~binding ~opened_at)) in
  let more = ref (100 + seed) in
  let step () =
    let listing = match N.Flow.listing quiz.flow with Ok l -> l | Error _ -> [] in
    if listing = [] || chance 12 then begin
      if chance 60 then begin host.board <- host.board @ [ post !more (of_ texts) ]; incr more end;
      compose ()
    end
    else if chance 12 then begin
      let answered = List.concat_map (fun (s : N.Session.t) -> List.map (fun (p : N.Event.Posed.t) -> p.ask_id, p.question_id) s.posed)
        (match N.Flow.sessions quiz.flow with Ok s -> s | Error _ -> []) in
      if answered <> [] then begin
        let ask_id, question_id = of_ answered in
        incr disputes;
        let action_request_id = Printf.sprintf "d-%d" !disputes and note = if chance 5 then " " else "no" in
        let show = function Ok id -> "ok " ^ id | Error (`Dispute_refused why) -> "refused " ^ why | Error (#Addon_records.Errors.t as e) -> "error " ^ message e in
        let old = show (O.Flow.dispute b.old ~action_request_id ~ask_id ~question_id ~note) in
        count (if String.starts_with ~prefix:"ok" old then "dispute taken" else "dispute refused");
        same (b.name ^ " dispute") old (show (N.Flow.dispute quiz.flow ~action_request_id ~ask_id ~question_id ~note))
      end
    end
    else begin
      let request = of_ listing in
      let kind = str (get "kind" request) in
      let result_json = match kind with
        | "exact_output" when String.equal (str (get "output" request)) "author" -> Some (author quiz (exact_payload request))
        | "exact_output" -> Some (grade ())
        | "ask" -> Some (respond quiz request)
        | _ -> if chance 5 then Some (said "not_allowed" "gone") else default_produce host request in
      match result_json with
      | None -> ()
      | Some value ->
        let request_id = str (get "request_id" request) in
        count ("result for " ^ kind);
        let old = result string_of_bool (O.Flow.deliver b.old ~request_id value) in
        if not (String.equal old "true") then count "result not taken";
        same (b.name ^ " deliver") old (result string_of_bool (N.Flow.deliver quiz.flow ~request_id value))
    end;
    check b in
  compose (); check b;
  for _ = 1 to 28 do step () done;
  let sessions = match O.Flow.sessions b.old with Ok s -> s | Error e -> Alcotest.failf "%s: %s" b.name (message e) in
  List.iter (fun (s : O.Session.t) ->
    count ("session " ^ O.Session.state_name s.state);
    (match O.Session.failure s with
     | Some f -> count ("failed: " ^ str (get "kind" (O.Parts.Failure.to_json f))) | None -> ());
    if List.length s.requests > 1 then count "asked the author again";
    if s.history_scope = Some O.Parts.History_scope.Open_debt_only then count "narrowed to what is owed";
    if List.length s.posed > 1 then count "more than one question";
    List.iter (fun (r : O.Event.Draft_rejected.t) ->
      let has sub = Addon_records.Json.contains r.reason ~sub in
      count (if has "the session asked for" then "draft: too many" else if has "already asked" then "draft: twice"
        else if has "the log cannot keep it" then "draft: unreadable" else "draft: unfit")) s.rejected) sessions
let test_flows () =
  with_dir (fun root -> for seed = 1 to 1200 do scenario root seed done) ();
  finish [ "session writing"; "session asked"; "session answered"; "session failed"; "session superseded"; "asked the author again"; "narrowed to what is owed";
    "more than one question"; "draft: too many"; "draft: twice"; "draft: unreadable"; "draft: unfit"; "dispute taken"; "dispute refused"; "result not taken";
    "failed: no_material"; "failed: no_question_passed"; "failed: author_input_refused"; "failed: author_request_exceeds_frame"; "failed: ask_request_exceeds_frame"; "failed: not_allowed" ]

(* -- Every order of log lines, folded by both. -- *)
let line text = Yojson.Safe.from_string text
let zeros = String.make 64 '0'
let opened s = line (Printf.sprintf {|{"event":"session_opened","session_id":"%s","action_request_id":"act-%s","questions":2,"grants":[{"source_id":"board","kind":"board","paths":[]}],"language":"ko","opened_at":1.0}|} s s)
let read_ s = line (Printf.sprintf {|{"event":"material_read","session_id":"%s","request_id":"r","digest":"%s"}|} s zeros)
let requested s r = line (Printf.sprintf {|{"event":"exact_requested","session_id":"%s","request_id":"%s","output":"author","digest":"%s"}|} s r zeros)
let context s r = line (Printf.sprintf {|{"event":"author_context_recorded","session_id":"%s","request_id":"%s","history_scope":"all"}|} s r)
let rejected s = line (Printf.sprintf {|{"event":"draft_rejected","session_id":"%s","request_id":"a","index":0,"reason":"x"}|} s)
let posed s ask q key = line (Printf.sprintf {|{"event":"posed","session_id":"%s","ask_id":"%s","question_id":"%s","item_id":"i-%s","topic":"t","question":{"question_id":"%s","header":"h"},"key":%s,"sources":[]}|} s ask q q q key)
let choices = {|{"kind":"choices","choice_ids":["a"]}|} and rubric = {|{"kind":"rubric","points":["x"]}|}
let failed s = line (Printf.sprintf {|{"event":"session_failed","session_id":"%s","reason":{"kind":"no_material"}}|} s)
let answer_ ask answers = line (Printf.sprintf {|{"event":"answer_received","ask_id":"%s","answers":[%s],"responder":{"surface":"tui"},"answered_at":2.0}|} ask answers)
let chose q = Printf.sprintf {|{"question_id":"%s","response":{"kind":"chose","choice_ids":["a"]}}|} q
let wrote q = Printf.sprintf {|{"question_id":"%s","response":{"kind":"wrote","text":"w"}}|} q
let lines = [ opened "s1"; opened "s2"; read_ "s1"; requested "s1" "a"; context "s1" "a"; context "s1" "b"; rejected "s1"; rejected "s2";
  posed "s1" "ask-1" "q1" choices; posed "s1" "ask-1" "q2" rubric; posed "s1" "ask-2" "q2" choices; posed "s2" "ask-1" "q1" choices; posed "s2" "ask-2" "q1" rubric;
  failed "s1"; failed "s2"; answer_ "ask-1" (chose "q1"); answer_ "ask-1" (chose "q1" ^ "," ^ wrote "q2"); answer_ "ask-2" (chose "q1"); answer_ "ask-2" (wrote "q1") ]
let test_lines () =
  let old_event j = ok "old event" (O.Event_reader.of_json j) and new_event j = ok "new event" (N.Event_reader.of_json j) in
  let lines = List.map (fun j -> old_event j, new_event j) lines in
  let rec explore depth old fresh =
    let a = O.Session.fold (List.rev old) and b = N.Session.fold (List.rev fresh) in
    let show_old = result (fun sessions -> String.concat ";" (List.map (fun (s : O.Session.t) -> String.concat "," [ s.session_id; O.Session.state_name s.state;
        Option.value ~default:"-" (O.Session.superseded_by s); string_of_int (List.length s.posed); string_of_int (List.length s.requests) ]) sessions)
        ^ result (fun o -> json (O.Projection.output_to_json o)) (O.Projection.observation ~zone ~now:9. sessions)) a in
    let show_new = result (fun sessions -> String.concat ";" (List.map (fun (s : N.Session.t) -> String.concat "," [ s.session_id; N.Session.state_name s.state;
        Option.value ~default:"-" (N.Session.superseded_by s); string_of_int (List.length s.posed); string_of_int (List.length s.requests) ]) sessions)
        ^ result (fun o -> json (N.Projection.output_to_json o)) (N.Projection.observation ~zone ~now:9. sessions)) b in
    same "fold" show_old show_new;
    match a with
    | Error e -> count (let m = message e in if Addon_records.Json.contains m ~sub:"belongs to another" then "log: another's ask"
        else if Addon_records.Json.contains m ~sub:"under two asks" then "log: two asks" else if Addon_records.Json.contains m ~sub:"posed twice" then "log: posed twice"
        else if Addon_records.Json.contains m ~sub:", which is " then "log: too late" else "log: other refusal")
    | Ok _ -> count "log: accepted"; if depth > 0 then List.iter (fun (o, n) -> explore (depth - 1) (o :: old) (n :: fresh)) lines in
  explore 6 [] [];
  finish [ "log: another's ask"; "log: two asks"; "log: posed twice"; "log: too late"; "log: accepted" ]
let () = Alcotest.run "quiz course compared" [ "compared", [
  Alcotest.test_case "lines" `Quick test_lines; Alcotest.test_case "flows" `Quick test_flows ] ]

[@@@warning "-9-26-27-32-33-34-35-37-39-40-41-42-69-70"]
(* Scratch: the same logs, folded and shown by main's code and by the new one. *)
module Q = Operator_quiz
module E = Q.Event
module P = Q.Parts
module OS = Old_quiz_session
module OG = Old_quiz_grading
module OP = Old_quiz_projection
module Source = Addon_records.Source
module Grant = Addon_records.Grant
let message = Addon_records.Errors.message
let ok what = function Ok v -> v | Error e -> Alcotest.failf "%s: %s" what (message e)
let zone = match Iana_zone.load "Asia/Seoul" with Ok z -> z | Error _ -> Alcotest.fail "zone"
let seen : (string, int) Hashtbl.t = Hashtbl.create 97
let count name = Hashtbl.replace seen name (1 + Option.value ~default:0 (Hashtbl.find_opt seen name))
let finish names =
  Hashtbl.fold (fun k v l -> (k, v) :: l) seen [] |> List.sort compare
  |> List.iter (fun (k, v) -> Printf.printf "RESULT %s: %d\n" k v);
  List.iter (fun name -> if not (Hashtbl.mem seen name) then Alcotest.failf "never happened: %s" name) names;
  Hashtbl.reset seen
let same what a b = count "COMPARED"; if not (String.equal a b) then Alcotest.failf "DIFFERENT %s\nold: %s\nnew: %s" what a b
let str s = `String s
let grants = [ ok "grant" (Grant.of_json (`Assoc [ "source_id", str "board"; "kind", str "board"; "paths", `List [] ])) ]
let source pin = ok "source" (Source.of_json (`Assoc [ "kind", str "board_post"; "source_id", str "board"; "pin", str pin;
  "quote", str "the ledger records facts"; "sha256", str (String.make 64 '0') ]))
let digest = String.make 64 '1'
let opened ?(at = 1.0) session_id =
  E.Session_opened { session_id; action_request_id = "act-" ^ session_id; questions = 2; grants; language = "ko"; opened_at = at }
let posed ?(item_id = "i1") session_id question_id key =
  E.Posed { session_id; ask_id = "ask-" ^ session_id; question_id; item_id; topic = "t-" ^ item_id;
    question = [ "question_id", str question_id; "header", str "H" ]; key; sources = [ source ("p-" ^ session_id) ] }
let answered ?(at = 2.0) session_id answers =
  E.Answer_received { ask_id = "ask-" ^ session_id; answers = List.map (fun (question_id, response) -> { P.Answer.question_id; response }) answers;
    responder = [ "surface", str "tui" ]; answered_at = at }
let requested ?(s = "s1") question_id request_id = E.Grading (E.Grade_requested { ask_id = "ask-" ^ s; question_id; request_id; digest })
let judged ?(s = "s1") question_id judgment request_id =
  E.Grading (E.Judged { ask_id = "ask-" ^ s; question_id; judgment; rationale = "r"; request_id })
let could_not question_id request_id = E.Grading (E.Grade_failed { ask_id = "ask-s1"; question_id; request_id; kind = P.Grade_failure.Outcome_unknown; detail = None })
let disputed question_id action_request_id = E.Grading (E.Disputed { ask_id = "ask-s1"; question_id; note = "n"; action_request_id })

let show_result f = function Ok v -> f v | Error e -> "error " ^ message e
let shown_new (sessions : Q.Session.t list) =
  let each (s : Q.Session.t) = String.concat ";" (List.map (fun (p : E.Posed.t) ->
    let q = p.question_id in
    let request = match Q.Session.outstanding_grade s q with Some r -> r.request_id | None -> "-" in
    let stands = match Q.Session.dispute_standing s q with Disputable { posed; answer } -> "disputable " ^ posed.question_id ^ answer.ask_id
      | Not_answered -> "not answered" | Grade_waiting r -> "waits " ^ r in
    let grade = match Q.Session.answer s with None -> "" | Some a -> match Q.Grading.response_to a q with None -> "no response" | Some r ->
      String.concat "," [ show_result Q.Grading.verdict_name (Q.Grading.verdict s p r); show_result string_of_int (Q.Grading.changed_verdicts s p r);
        string_of_bool (Q.Grading.wants_a_grade s q r) ] in
    String.concat "|" [ q; request; stands; grade ]) s.posed) in
  String.concat "\n" (List.map each sessions) ^ "\n" ^ show_result (fun o -> Yojson.Safe.to_string (Q.Projection.output_to_json o)) (Q.Projection.observation ~zone ~now:9. sessions)
let shown_old (sessions : OS.t list) =
  let each (s : OS.t) = String.concat ";" (List.map (fun (p : E.Posed.t) ->
    let q = p.question_id in
    let request = match OS.outstanding_grade s q with Some r -> r.request_id | None -> "-" in
    let stands = match OS.dispute_standing s q with Disputable { posed; answer } -> "disputable " ^ posed.question_id ^ answer.ask_id
      | Not_answered -> "not answered" | Grade_waiting r -> "waits " ^ r in
    let grade = match OS.answer s with None -> "" | Some a -> match OG.response_to a q with None -> "no response" | Some r ->
      let j = OS.judgments_of s q in
      let verdict = show_result OG.verdict_name (OG.verdict p r j) in count ("verdict " ^ verdict);
      String.concat "," [ verdict; show_result string_of_int (OG.changed_verdicts p r j); string_of_bool (OP.needs_grade (OS.grading_of s q) r) ] in
    count (if String.length stands > 5 && String.sub stands 0 5 = "waits" then "stands: waits" else if stands = "not answered" then stands else "stands: disputable");
    String.concat "|" [ q; request; stands; grade ]) s.posed) in
  String.concat "\n" (List.map each sessions) ^ "\n" ^ show_result (fun o -> Yojson.Safe.to_string (OP.output_to_json o)) (OP.observation ~zone ~now:9. sessions)
let compare_logs events =
  let old = OS.fold events and fresh = Q.Session.fold events in
  match old, fresh with
  | Error a, Error b -> count ("refused: " ^ (match String.split_on_char ' ' (message a) with w :: _ -> w | [] -> "")); same "refusal" (message a) (message b); false
  | Ok a, Ok b -> count "accepted"; same "what is shown" (shown_old a) (shown_new b); true
  | Ok _, Error b -> Alcotest.failf "DIFFERENT: only the new one refuses: %s" (message b)
  | Error a, Ok _ -> Alcotest.failf "DIFFERENT: only the old one refuses: %s" (message a)

let judgments = P.Judgment.[ Correct; Incorrect; Void ]
let lines = List.concat_map (fun r -> [ requested "q1" r; could_not "q1" r ] @ List.map (fun j -> judged "q1" j r) judgments) [ "r1"; "r2"; "r3" ]
  @ [ disputed "q1" "d1"; disputed "q1" "d2"; requested "q2" "r1"; requested "q2" "r4"; judged "q2" P.Judgment.Incorrect "r4"; could_not "q2" "r4";
      disputed "q2" "d1"; requested "q9" "r5"; disputed "q9" "d3" ]
let test_lines () =
  let choices = P.Key.Choices [ "a" ] and points = P.Key.Rubric [ "facts" ] in
  let heads = List.map (fun r -> choices, r) P.Response.[ Chose [ "a" ]; Chose [ "b" ]; Wrote "w"; Skipped ]
    @ List.map (fun r -> points, r) P.Response.[ Chose [ "a" ]; Wrote "w"; Skipped ] in
  let rec explore depth events =
    if compare_logs (List.rev events) && depth > 0 then List.iter (fun line -> explore (depth - 1) (line :: events)) lines in
  List.iter (fun (key, response) ->
    explore 5 (List.rev [ opened "s1"; posed "s1" "q1" key; posed ~item_id:"i2" "s1" "q2" points;
      answered "s1" [ "q1", response; "q2", P.Response.Wrote "w" ] ])) heads;
  (* Before there is an answer nothing about a grade is accepted. *)
  explore 1 (List.rev [ opened "s1"; posed "s1" "q1" choices ]);
  finish [ "accepted"; "refused: grade_requested"; "refused: disputed"; "refused: judged"; "refused: grade_failed"; "refused: grade"; "refused: dispute";
    "verdict correct"; "verdict incorrect"; "verdict skipped"; "verdict awaiting_judgment"; "verdict void"; "stands: waits"; "stands: disputable" ]
let test_choices () =
  let rec lists n = if n = 0 then [ [] ] else [] :: List.concat_map (fun c -> List.map (fun l -> c :: l) (lists (n - 1))) [ "a"; "b"; "c" ] in
  let pose key = match posed "s1" "q1" key with E.Posed p -> p | _ -> assert false in
  let keys = List.map (fun ids -> P.Key.Choices ids) (List.filter (( <> ) []) (lists 4)) @ [ P.Key.Rubric [ "x" ] ] in
  List.iter (fun key -> let p = pose key in
    List.iter (fun response ->
      let old = show_result OG.verdict_name (OG.by_key p response) in count old;
      same "by key" old (show_result Q.Grading.verdict_name (Q.Grading.by_key p response)))
      (P.Response.Skipped :: P.Response.Wrote "w" :: List.map (fun ids -> P.Response.Chose ids) (lists 4))) keys;
  finish [ "correct"; "incorrect"; "skipped"; "awaiting_judgment" ]
(* One thing to learn, asked in up to four quizzes. *)
let test_items () =
  let kinds = [ `Right; `Wrong; `Skip; `Waits; `Void; `Open; `Failed ] in
  let rec histories n = if n = 0 then [ [] ] else [] :: List.concat_map (fun k -> List.map (fun h -> k :: h) (histories (n - 1))) kinds in
  let day = 86400. in
  let times = [ (fun i -> 10. +. (float_of_int i *. day)); (fun i -> 10. +. (float_of_int (9 - i) *. day)); (fun _ -> 5.); (fun i -> 10. +. float_of_int i) ] in
  List.iter (fun history -> List.iter (fun time ->
    let events = List.concat (List.mapi (fun i kind ->
      let s = Printf.sprintf "s%d" (i + 1) in let at = time i in
      let head = [ opened ~at:(at -. 1.) s; posed s "q1" (P.Key.Choices [ "a" ]) ] in
      let answer r = answered ~at s [ "q1", r ] and r = "r-" ^ s in
      head @ match kind with
        | `Right -> [ answer (P.Response.Chose [ "a" ]) ] | `Wrong -> [ answer (P.Response.Chose [ "b" ]) ] | `Skip -> [ answer P.Response.Skipped ]
        | `Waits -> [ answer (P.Response.Wrote "w"); requested ~s "q1" r ]
        | `Void -> [ answer (P.Response.Wrote "w"); requested ~s "q1" r; judged ~s "q1" P.Judgment.Void r ]
        | `Open -> [] | `Failed -> [ E.Session_failed { session_id = s; reason = P.Failure.No_question_passed } ]) history) in
    ignore (compare_logs events)) times) (histories 4);
  finish [ "accepted" ]
let () = Alcotest.run "quiz grades compared" [ "compared", [
  Alcotest.test_case "lines" `Quick test_lines; Alcotest.test_case "choices" `Quick test_choices; Alcotest.test_case "items" `Quick test_items ] ]

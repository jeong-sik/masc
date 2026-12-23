[@@@warning "-a"]
module Q = Operator_quiz
module E = Q.Event
module P = Q.Parts
module Source = Addon_records.Source
module Grant = Addon_records.Grant
let message = Addon_records.Errors.message
let ok what = function Ok v -> v | Error e -> Alcotest.failf "%s: %s" what (message e)
let seen : (string, int) Hashtbl.t = Hashtbl.create 97
let count name = Hashtbl.replace seen name (1 + Option.value ~default:0 (Hashtbl.find_opt seen name))
let rand = ref 23l
let next n =
  rand := Int32.add !rand 0x6D2B79F5l; let t = !rand in
  let t = Int32.mul (Int32.logxor t (Int32.shift_right_logical t 15)) (Int32.logor t 1l) in
  let t = Int32.logxor t (Int32.add t (Int32.mul (Int32.logxor t (Int32.shift_right_logical t 7)) (Int32.logor t 61l))) in
  (Int32.to_int (Int32.logxor t (Int32.shift_right_logical t 14)) land 0x3fffffff) mod n
let str s = `String s
let grants = [ ok "grant" (Grant.of_json (`Assoc [ "source_id", str "board"; "kind", str "board"; "paths", `List [] ])) ]
let source = ok "source" (Source.of_json (`Assoc [ "kind", str "board_post"; "source_id", str "board"; "pin", str "p-1"; "quote", str "facts"; "sha256", str (String.make 64 '0') ]))
let zones = List.map (fun name -> match Iana_zone.load name with Ok z -> z | Error _ -> Alcotest.failf "zone %s" name) [ "Asia/Seoul"; "UTC"; "America/Sitka"; "America/New_York" ]
let topics = [| "ledger"; "keepers"; "asks"; "\xea\xb8\xb0\xeb\xa1\x9d"; "radio" |]
let day = 86400.
(* The hour Sitka changed its date, and a week in October. *)
let bases = [| -3225234600.; 1791417600. |]
let session base i =
  let s = Printf.sprintf "s%d" i and at = base +. float_of_int (next 40) *. day /. (float_of_int (1 + next 30)) +. float_of_int (next 86400) in
  let ask = "ask-" ^ s in
  let questions = List.init (1 + next 4) (fun q -> Printf.sprintf "q%d" q, next 7, next 8) in
  let posed (question_id, item, kind) = E.Posed { session_id = s; ask_id = ask; question_id; item_id = "i" ^ string_of_int item; topic = topics.(item mod 5);
    question = [ "question_id", str question_id; "header", str "H" ]; key = (if kind < 4 then P.Key.Choices [ "a" ] else P.Key.Rubric [ "x" ]); sources = [ source ] } in
  let response = function 0 | 1 -> P.Response.Chose [ "a" ] | 2 -> P.Response.Chose [ "b" ] | 3 | 4 -> P.Response.Skipped | _ -> P.Response.Wrote "w" in
  let grades (question_id, _, kind) = if kind < 5 then [] else
    let request_id = "r-" ^ s ^ question_id in
    E.Grading (E.Grade_requested { ask_id = ask; question_id; request_id; digest = String.make 64 '1' })
    :: (match next 5 with
        | 0 -> [] | 1 -> [ E.Grading (E.Grade_failed { ask_id = ask; question_id; request_id; kind = P.Grade_failure.Outcome_unknown; detail = None }) ]
        | n -> [ E.Grading (E.Judged { ask_id = ask; question_id; judgment = P.Judgment.(match n with 2 -> Correct | 3 -> Incorrect | _ -> Void); rationale = "r"; request_id }) ]) in
  E.Session_opened { session_id = s; action_request_id = "act-" ^ s; questions = 4; grants; language = "ko"; opened_at = at -. 1. }
  :: List.map posed questions
  @ (if next 9 = 0 then [] else
     E.Answer_received { ask_id = ask; answers = List.map (fun (question_id, _, kind) -> { P.Answer.question_id; response = response kind }) questions; responder = [ "surface", str "tui" ]; answered_at = at }
     :: List.concat_map grades questions)
let show f = function Ok v -> f v | Error e -> "error " ^ message e
let same what a b = count ("COMPARED " ^ what); if not (String.equal a b) then Alcotest.failf "DIFFERENT %s\nold: %s\nnew: %s" what a b
let test () =
  for story = 1 to 20_000 do
    let base = bases.(next 2) in
    let events = List.concat (List.init (next 9) (session base)) in
    let sessions = ok "fold" (Q.Session.fold events) in
    let zone = List.nth zones (next 4) in
    let old = Old_projection.observation ~zone ~now:9. sessions and fresh = Q.Projection.observation ~zone ~now:9. sessions in
    same "every row" (show (fun o -> Yojson.Safe.to_string (Old_projection.output_to_json o)) old) (show (fun o -> Yojson.Safe.to_string (Q.Projection.output_to_json o)) fresh);
    (match fresh with Error _ -> count "refused" | Ok output -> List.iter (fun (row : Q.Row.t) -> if row.lane = Q.Row.Scorecard then
        (match List.assoc "miss_topics" row.fields with `List l -> count (Printf.sprintf "topics on the %s card: %d" row.subject_id (List.length l)) | _ -> ())) output.rows);
    List.iter (fun item -> let old = show (Option.fold ~none:"asked on no later day" ~some:(fun b -> if b then "learned" else "missed again")) (Old_projection.recovered item zone) in
      count old; same "recovery" old (show (Option.fold ~none:"asked on no later day" ~some:(fun b -> if b then "learned" else "missed again")) (Q.Projection.recovered item zone))) (ok "items" (Q.Grading.items sessions))
  done;
  Hashtbl.fold (fun k v l -> (k, v) :: l) seen [] |> List.sort compare |> List.iter (fun (k, v) -> Printf.printf "RESULT %s: %d\n" k v);
  List.iter (fun name -> if not (Hashtbl.mem seen name) then Alcotest.failf "never happened: %s" name) [ "learned"; "missed again"; "asked on no later day"; "topics on the day card: 0"; "topics on the 7d card: 3"; "topics on the all card: 3" ]
let () = Alcotest.run "scores compared" [ "compared", [ Alcotest.test_case "scores" `Quick test ] ]

[@@@warning "-a"]
(* masc.trpg_table reads the logs that the Python worker wrote. Each case of
   fixtures/trpg_table/campaigns.jsonl is a campaign that its table played:
   every line of the log, the table that Python folded it to, and broken
   copies of the line with what Python made of them. A line is written back
   byte for byte, and each table is the same. *)

module T = Trpg_table
module State = T.State
module Json = Addon_records.Json
module Turns = Trpg_turn_laws

let message = Addon_records.Errors.message
let ok what = function Ok value -> value | Error error -> Alcotest.failf "%s: %s" what (message error)

let parse what text = match Json.of_string text with
  | Ok value -> value
  | Error reason -> Alcotest.failf "%s: %s" what reason

let dumps value = match Json.dumps ~sort_keys:false ~separators:Json.Compact ~allow_nan:false value with
  | Ok text -> text
  | Error problem -> Alcotest.fail (Json.describe problem)

let field value key = match value with
  | `Assoc fields -> Option.value (List.assoc_opt key fields) ~default:`Null
  | _ -> Alcotest.failf "no object holds %s" key

let items = function `List items -> items | _ -> Alcotest.fail "not an array"
let text = function `String text -> text | _ -> Alcotest.fail "not a string"

let str value : Yojson.Safe.t = `String value
let num value : Yojson.Safe.t = `Int value
let list make values : Yojson.Safe.t = `List (List.map make values)
let option make = function Some value -> make value | None -> `Null

(* The parts of a table that Python's [shown] names (scratch generator). *)
let shown (table : State.t) : Yojson.Safe.t =
  let turns = table.turns in
  let member (one : State.character) = `List [
      str one.seat; str one.name; `Bool one.operator; num one.hp; list str one.items; num one.scores.most_hp;
      `Assoc (List.map (fun (id, score) -> id, num score) one.scores.named) ] in
  let result (one : State.result) = `List [
      num one.of_round; num one.goal; num one.danger; list (fun (seat, hp) -> `List [ str seat; num hp ]) one.lost;
      list (fun (seat, item) -> `List [ str seat; str item ]) one.found ] in
  let roll (one : State.declaration) = `List [
      num one.in_round; str one.seat;
      (match one.act with
       | State.Rolled { outcome; _ } -> `List [ num outcome.total; `Bool outcome.success ]
       | State.Held_back -> `Null) ] in
  `Assoc [
    "round", num turns.round; "party", list member table.party;
    "tracks", `List [ num table.goal_track; num table.danger_track; num turns.counted ];
    "decided", option (fun decided -> str (T.Ending.name (T.Ending.of_decision decided))) turns.decided;
    "results", list result table.results;
    "pending", option (fun (asked : State.pending) ->
        `List [ str asked.request_id; num asked.round;
                list (fun (one : State.character) -> num one.hp) asked.party ]) table.pending;
    "stall", option (fun (stall : State.stall) ->
        `List [ str stall.request_id; num stall.round; str stall.reason; option str stall.words ]) table.stall;
    "decision", option (fun (asked : State.asked) -> `List [ str asked.ask_id; str asked.about ]) table.decision;
    "question", option (fun (asked : State.question) -> `List [ str asked.ask_id; num asked.round ]) table.question;
    "told", option (fun (told : T.Event.told) -> `List [ num told.of_round; str told.epilogue ]) table.told;
    "refusals", num table.refusals;
    "drawing", list (fun (asked : State.drawing Trpg_scene_laws.asked) ->
        `List [ str asked.by_name.request_id; num asked.of_round; `Float asked.by_name.asked_at ])
      table.pictures.waited_for;
    "undrawn", option (fun (one : State.undrawn) -> `List [ num one.of_round; str one.reason; `Float one.at ])
      table.undrawn;
    "rolls", list roll table.declarations;
    "at", `Float table.at;
    "tally", T.Tally.to_json (T.Tally.of_table 7 table);
  ]

let same what (expected : Yojson.Safe.t) table =
  let found = match shown table with `Assoc fields -> fields | _ -> [] in
  List.iter (fun (key, value) ->
      Alcotest.(check string) (what ^ " " ^ key) (dumps (field expected key)) (dumps value)) found

(* A log of these lines, read as the worker reads it. *)
let read_line folder text =
  Out_channel.with_open_bin (Filename.concat folder "log.jsonl") (fun channel ->
      Out_channel.output_string channel (text ^ "\n"));
  match T.Log.read (T.Log.create folder) with
  | Ok [ line ] -> Ok line
  | Ok ([] | _ :: _ :: _) -> Alcotest.fail "one line reads as one"
  | Error error -> Error (message error)

let written folder line =
  Sys.remove (Filename.concat folder "log.jsonl");
  ok "write" (T.Log.append (T.Log.create folder) line);
  In_channel.with_open_bin (Filename.concat folder "log.jsonl") In_channel.input_all

let advanced table line = Result.map_error message (State.advance table line)

let seen : (string, int * string) Hashtbl.t = Hashtbl.create 97
let note what example =
  let count, first = Option.value ~default:(0, example) (Hashtbl.find_opt seen what) in
  Hashtbl.replace seen what (count + 1, first)
let plain text = String.map (function '0' .. '9' -> '#' | letter -> letter) text
let cut text = if String.length text > 420 then String.sub text 0 420 else text
let broken folder before what broken =
  let kind = text (field broken "what") and line = text (field broken "line") in
  let made = Result.bind (read_line folder line) (advanced before) in
  match field broken "table", made with
  | `Null, Error _ -> note "BOTH REFUSED" ""
  | `Null, Ok _ -> note ("LOOSER " ^ kind ^ " | " ^ plain (text (field broken "said"))) (what ^ " " ^ cut line)
  | expected, Ok table ->
    let found = match shown table with `Assoc fields -> fields | _ -> [] in
    (match List.find_opt (fun (key, value) -> not (String.equal (dumps (field expected key)) (dumps value))) found with
     | None -> note "BOTH TOOK, SAME TABLE" ""
     | Some (key, value) -> note ("DIFFERENT " ^ kind ^ " | " ^ key) (what ^ " python " ^ cut (dumps (field expected key)) ^ " ocaml " ^ cut (dumps value) ^ " line " ^ cut line))
  | _, Error why -> note ("STRICTER " ^ kind ^ " | " ^ plain (cut why)) (what ^ " " ^ cut line)

let campaign folder number case =
  ignore (List.fold_left (fun (at, before) step ->
      let what = Printf.sprintf "campaign %d line %d" number at in
      let line = text (field step "line") in
      let read = match read_line folder line with Ok read -> read | Error why -> Alcotest.failf "%s: %s" what why in
      Alcotest.(check string) (what ^ " is written back") (line ^ "\n") (written folder read);
      let table = match advanced before read with Ok table -> table | Error why -> Alcotest.failf "%s: %s" what why in
      same what (field step "table") table;
      List.iter (broken folder before what) (items (field step "broken"));
      at + 1, Some table) (1, None) (items (field case "steps")) : int * State.t option)

let design_lines case =
  ignore (List.fold_left (fun designs line ->
      let read = ok "a design" (T.Design.line_of_json (parse "a design" (text line))) in
      Alcotest.(check string) "a design is written back" (text line) (dumps (T.Design.line_to_json read));
      ok "designs" (T.Design.step designs read)) T.Design.none (items (field case "designs")) : T.Design.t)

let with_folder test =
  let folder = Filename.temp_dir "trpg-table" "" in
  Fun.protect ~finally:(fun () ->
      Array.iter (fun name -> Sys.remove (Filename.concat folder name)) (Sys.readdir folder);
      Sys.rmdir folder) (fun () -> test folder)

let python_logs () =
  let cases = In_channel.with_open_bin "fixtures/trpg_table/campaigns.jsonl" In_channel.input_lines in
  with_folder (fun folder ->
      List.iteri (fun number case ->
          let case = parse "a case" case in
          match field case "steps" with
          | `Null -> design_lines case
          | _ -> campaign folder number case) cases)

let results () =
  Hashtbl.fold (fun what (count, example) rest -> (what, count, example) :: rest) seen []
  |> List.sort compare |> List.iter (fun (what, count, example) -> Printf.printf "RESULT %6d %s\nEXAMPLE %s\n" count what example);
  Printf.printf "RESULT cases %d\n%!" (Hashtbl.length seen)

let () = Fun.protect ~finally:results (fun () -> Alcotest.run ~and_exit:false "trpg_table_log" [
    "log", [ Alcotest.test_case "Python's logs read back as they were written, to the same tables" `Quick python_logs ];
  ])

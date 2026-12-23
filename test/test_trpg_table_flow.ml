(* masc.trpg_table does what the Python worker's flow did. Each case of
   fixtures/trpg_table/flow.jsonl is one table: every action that it took, what
   the action wrote or why it wrote nothing, and what the host was asked then.
   The dice of the two differ, so a roll is compared without them, and after
   each action the table goes on from the log that Python wrote. *)

module T = Trpg_table
module Json = Addon_records.Json

let seen : (string, int * string) Hashtbl.t = Hashtbl.create 64
let note what example =
  let count, first = Option.value (Hashtbl.find_opt seen what) ~default:(0, example) in
  Hashtbl.replace seen what (count + 1, first)

let cut text = if String.length text > 700 then String.sub text 0 700 else text
let plain text = String.map (function '0' .. '9' -> '#' | other -> other) (if String.length text > 160 then String.sub text 0 160 else text)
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
let number = function `Int number -> number | _ -> Alcotest.fail "not an integer"
let real = function `Float number -> number | `Int number -> Float.of_int number | _ -> Alcotest.fail "not a number"
let flag = function `Bool flag -> flag | _ -> Alcotest.fail "not a boolean"
let maybe read = function `Null -> None | value -> Some (read value)
let scores value = match value with `Assoc scores -> List.map (fun (id, score) -> id, number score) scores | _ -> []

let prompt name tokens =
  ok name (T.Prompt.read (In_channel.with_open_bin (Filename.concat "../addons/trpg-table/prompts" name) In_channel.input_all) tokens)

let host sent =
  { T.Write.narrate = prompt "narrate.md" T.Narrate.tokens; draw = T.Draw.filled (prompt "draw.md" T.Draw.tokens);
    fits = (fun body -> Option.fold ~none:true ~some:(fun most -> String.length (dumps body) <= most) sent) }

let too_long held _ ~receipt ~seconds:_ = match held with
  | Some most when String.length (dumps (`List (List.map T.Event.to_json receipt))) > most -> Some "the table's rows"
  | Some _ | None -> None

(* -- The files. -- *)

let rec make_folder path =
  if not (Sys.file_exists path) then begin make_folder (Filename.dirname path); Sys.mkdir path 0o700 end

let content path = if Sys.file_exists path then In_channel.with_open_bin path In_channel.input_all else ""
let put path text =
  make_folder (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel text)

let logs folder =
  let campaigns = Filename.concat folder "campaigns" in
  let numbered = if Sys.file_exists campaigns then Array.to_list (Sys.readdir campaigns) else [] in
  List.map (fun name -> Printf.sprintf "campaigns/%s/log.jsonl" name) numbered @ [ "designs/log.jsonl" ]

(* -- A line without its dice. -- *)

let rec without_dice ~newcomer (value : Yojson.Safe.t) : Yojson.Safe.t = match value with
  | `Assoc fields ->
    `Assoc (List.filter_map (fun (key, value) -> match key, value with
        | "dice", `List dice -> Some (key, `Int (List.length dice))
        | "modifier", `Int _ when newcomer -> None
        | "reason", `String _ -> Some (key, `String "said")
        | _, _ -> Some (key, without_dice ~newcomer value)) fields)
  | `List values -> `List (List.map (without_dice ~newcomer) values)
  | other -> other

let events line = match field (parse "a line" line) "events" with `List events -> events | _ -> [ parse "a line" line ]

let comparable line =
  let events = events line in
  let newcomer = List.exists (fun event -> field event "kind" = `String "seat_joined" && field event "operator" = `Bool false) events in
  dumps (`List (List.map (fun event ->
      let event = without_dice ~newcomer event in
      match event with
      | `Assoc fields when newcomer && field event "kind" = `String "seat_joined" ->
        `Assoc (List.map (function ("abilities", scores) -> "abilities", `Int (match scores with `Assoc all -> List.length all | _ -> 0) | other -> other) fields)
      | other -> other) events))

let reasons line = List.filter_map (fun event -> match field event "reason" with
    | `String reason -> Some reason
    | _ -> None) (events line)

let lines text = List.filter (fun line -> line <> "") (String.split_on_char '\n' text)

(* -- One action. -- *)

type outcome = Wrote | Refused of string | Unfit of string | Invalid of string | Broke of string | Taken of bool

let outcome = function
  | Ok outcome -> outcome
  | Error (`Refused why) -> Refused why
  | Error (`Unfit why) -> Unfit why
  | Error (`Invalid_result why) -> Invalid why
  | Error (`Log_error why) | Error (`Io_error why) -> Broke why

let proposal name = match String.split_on_char '-' name with
  | [ campaign; place ] -> { Trpg_scene_laws.for_campaign = int_of_string campaign; place = int_of_string place }
  | _ -> Alcotest.failf "%s is no proposal" name

let act flow step =
  let ( let* ) = Result.bind in
  let args = field step "args" and at = real (field step "at") in
  let get = field args in
  let writes ready = let* ready = ready in let* () = T.Flow.write flow ready in Ok Wrote in
  let next value = ok "then" (T.Ending.next_of_json value "then") in
  outcome (match text (field step "do") with
      | "open" ->
        let words = match get "design" with
          | `String name -> T.Flow.From (proposal name)
          | _ -> T.Flow.Said { premise = text (get "premise"); goal = text (get "goal"); ruleset = text (get "ruleset") } in
        let party = List.map (fun one ->
            { T.Play.seat = text (field one "seat"); name = text (field one "name"); operator = flag (field one "operator");
              abilities = scores (field one "abilities") }) (items (get "party")) in
        writes (T.Flow.opens flow { T.Flow.asked_as = text (get "asked_as"); words; follows = next (get "then");
                                    language = text (get "language"); theme = text (get "theme"); party;
                                    pictures = flag (get "pictures") } ~at)
      | "propose" ->
        let difficulty = ok "difficulty" (T.Ruleset.difficulty_of_json (get "difficulty") "d") in
        writes (Result.map fst (T.Flow.proposes flow ~by:(text (get "by")) ~premise:(text (get "premise")) ~goal:(text (get "goal"))
                                  ~ruleset:(text (get "ruleset")) ~difficulty ~reason:(text (get "reason")) ~at))
      | "note" -> writes (T.Flow.notes flow ~by:(text (get "by")) ~on:(proposal (text (get "on"))) (text (get "note")) ~at)
      | "declare" ->
        writes (T.Flow.declares flow ~seat:(text (get "seat")) ?round:(maybe number (get "round")) ~choice:(number (get "option"))
                  ~intent:(text (get "intent")) ~at ())
      | "resolve" -> writes (T.Flow.closes flow ?round:(maybe number (get "round")) ~at ())
      | "sit" ->
        writes (T.Flow.sits flow { T.Play.seat = text (get "seat"); name = text (get "name"); operator = true;
                                   abilities = scores (get "abilities") } ~at)
      | "then" -> writes (T.Flow.follows flow (next (get "then")) ~at)
      | "end" -> writes (T.Flow.stops flow ~at)
      | "deliver" ->
        let* taken = T.Flow.deliver flow ~request_id:(text (get "request_id")) (get "result") ~at in
        Ok (Taken taken)
      | other -> Alcotest.failf "no action is named %s" other)

let expected step =
  let said key = match field step key with `String why -> Some why | _ -> None in
  match said "refused", said "unfit", said "invalid", said "log_error" with
  | Some why, _, _, _ -> Refused why
  | None, Some why, _, _ -> Unfit why
  | None, None, Some why, _ -> Invalid why
  | None, None, None, Some why -> Broke why
  | None, None, None, None -> (match field step "taken" with `Bool taken -> Taken taken | _ -> Wrote)

let kind = function
  | Wrote -> "wrote" | Refused _ -> "refused" | Unfit _ -> "unfit" | Invalid _ -> "invalid" | Broke _ -> "broke"
  | Taken true -> "taken" | Taken false -> "superseded"
let why = function Refused why | Unfit why | Invalid why | Broke why -> why | Wrote | Taken _ -> ""

let compare_listing what flow step =
  let expected = match field step "listed" with `List listed -> List.map items listed | _ -> Alcotest.fail "Python could not list" in
  let found = match T.Flow.listing flow with
    | Ok found -> found
    | Error (`Refused why | `Unfit why | `Invalid_result why | `Log_error why | `Io_error why) -> note ("LISTING FAILED " ^ plain why) what; [] in
  if List.compare_lengths expected found <> 0 then
    note "LISTING of another length" (Printf.sprintf "%s python %d ocaml %d" what (List.length expected) (List.length found))
  else List.iter2 (fun expected found ->
      let id, digest, words = match expected with [ id; digest; words ] -> text id, text digest, text words | _ -> Alcotest.fail "a listing" in
      let kind = text (field found "kind") ^ " " ^ (match field found "output" with `String output -> output | _ -> "") in
      let made = Result.get_ok (Json.digest found) in
      if text (field found "request_id") <> id then note ("REQUEST of another id " ^ kind) (what ^ " " ^ id ^ " / " ^ dumps (field found "request_id"))
      else if String.equal made digest then note ("SAME REQUEST " ^ kind) ""
      else
        let told = match field found "messages" with `List [ one ] -> text (field one "text") | _ -> dumps found in
        note (Printf.sprintf "OTHER REQUEST %s, its words %s" kind (if String.equal told words then "alike" else "differ"))
          (Printf.sprintf "%s\n  python %s\n  ocaml  %s" what (cut words) (cut told))) expected found

let play folder at case =
  let folder = Filename.concat folder (string_of_int at) in
  let flow = T.Flow.create folder (host (maybe number (field case "sent"))) (too_long (maybe number (field case "held"))) in
  let folder = Filename.concat folder "trpg-table" in
  let known = Hashtbl.create 8 in
  let before name = Option.value (Hashtbl.find_opt known name) ~default:"" in
  List.iteri (fun place step ->
      let action = text (field step "do") in
      let what = Printf.sprintf "table %d action %d (%s)" at place action in
      let wanted = expected step and got = act flow step in
      let python = List.map (fun pair -> match items pair with [ name; text ] -> name, text | _ -> Alcotest.fail "a write")
          (items (field step "wrote")) in
      let python = List.map (fun (name, piece) -> text name, text piece) python in
      if kind wanted <> kind got then
        note (Printf.sprintf "OTHER OUTCOME %s: python %s (%s), ocaml %s (%s)" action (kind wanted) (plain (why wanted)) (kind got) (plain (why got))) what
      else if why wanted <> why got then
        note (Printf.sprintf "SAME %s %s, other words: %s | %s" action (kind got) (plain (why wanted)) (plain (why got))) what
      else note (Printf.sprintf "SAME %s %s" action (kind got)) "";
      let names = List.sort_uniq String.compare (logs folder @ List.map fst python) in
      List.iter (fun name ->
          let path = Filename.concat folder name in
          let now = content path and before = before name in
          let made = if String.starts_with ~prefix:before now then String.sub now (String.length before) (String.length now - String.length before)
            else (note "THE LOG WAS REWRITTEN" what; now) in
          let wanted = Option.value (List.assoc_opt name python) ~default:"" in
          let a = List.map comparable (lines wanted) and b = List.map comparable (lines made) in
          if a <> b then note (Printf.sprintf "OTHER LINES %s, outcome %s" action (kind got))
              (Printf.sprintf "%s %s\n  python %s\n  ocaml  %s" what name (cut (String.concat " ; " a)) (cut (String.concat " ; " b)))
          else if a <> [] then begin
            note ("SAME LINES " ^ action) "";
            let said, says = List.concat_map reasons (lines wanted), List.concat_map reasons (lines made) in
            if said <> says then note (Printf.sprintf "OTHER REASON %s | %s" (plain (String.concat "; " said)) (plain (String.concat "; " says))) what
          end;
          let after = before ^ wanted in
          Hashtbl.replace known name after;
          if not (String.equal after now) then put path after) names;
      compare_listing what flow step) (items (field case "steps"))

let tables () =
  let folder = Filename.temp_dir "trpg-flow" "" in
  In_channel.with_open_bin "fixtures/trpg_table/flow.jsonl" In_channel.input_all
  |> lines |> List.iteri (fun at case -> play folder at (parse "a case" case))

let results () =
  Hashtbl.fold (fun what (count, example) rest -> (what, count, example) :: rest) seen []
  |> List.sort compare |> List.iter (fun (what, count, example) -> Printf.printf "RESULT %6d %s\nEXAMPLE %s\n" count what example);
  Printf.printf "RESULT cases %d\n%!" (Hashtbl.length seen)

let () = Fun.protect ~finally:results (fun () -> Alcotest.run ~and_exit:false "trpg_table_flow" [
    "what the Python flow did", [ Alcotest.test_case "every action, line and request" `Quick tables ];
  ])

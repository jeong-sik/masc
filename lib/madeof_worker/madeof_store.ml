(* The questions of every page and what was answered, in one SQLite file. What
   is next follows from the answers by Madeof_ideas_laws, and the change that
   it makes is written in the transaction that takes an answer in. *)
module Brief = Madeof_brief
module Db = Addon_database
module File = Sqlite_database_file
module Ideas = Madeof_ideas
module Json = Json_decode_fields
module Laws = Madeof_ideas_laws
module Preset = Madeof_preset
module Way = Madeof_way

open Result.Syntax

type t = Db.db

(* A question keeps its words: masc takes one body under one id. A gathering
   keeps the preset that it began with. [kept] and what comes after it are
   written when its ideas are ready. [calls] counts how often its page was asked
   for anew, since masc takes no second answer under one id. *)
let tables = {|
  CREATE TABLE IF NOT EXISTS gatherings (
    seq INTEGER PRIMARY KEY,
    name TEXT NOT NULL UNIQUE,
    who TEXT NOT NULL,
    at REAL NOT NULL,
    brief TEXT NOT NULL,
    preset TEXT NOT NULL,
    calls INTEGER NOT NULL DEFAULT 1,
    kept TEXT,
    ready_at REAL,
    came INTEGER,
    ranked INTEGER,
    first_name TEXT,
    first_opening TEXT,
    CHECK ((kept IS NULL) = (ready_at IS NULL) AND (kept IS NULL) = (came IS NULL)
      AND (kept IS NULL) = (ranked IS NULL))
  ) STRICT;
  CREATE TABLE IF NOT EXISTS questions (
    id TEXT PRIMARY KEY,
    gathering TEXT NOT NULL REFERENCES gatherings(name),
    call INTEGER NOT NULL,
    part TEXT NOT NULL,
    attempt INTEGER NOT NULL,
    body TEXT NOT NULL,
    said TEXT,
    answered_by TEXT,
    missed TEXT,
    final INTEGER NOT NULL DEFAULT 0,
    at REAL,
    UNIQUE (gathering, call, part, attempt),
    CHECK (said IS NULL OR missed IS NULL)
  ) STRICT;
  CREATE INDEX IF NOT EXISTS waiting ON questions(id) WHERE said IS NULL AND missed IS NULL;
|}

let only_for_us = 0o600

let with_open ~state use =
  Db.caught @@ fun () ->
  let path = Filename.concat state "madeof.sqlite3" in
  let* expected = File.inspect ~follow:false path in
  let* opened_as = File.path_for_open ~path expected in
  if Option.is_none expected then
    Unix.close (Unix.openfile opened_as [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL; Unix.O_CLOEXEC ] only_for_us);
  Db.using (Sqlite3.db_open ~mode:`NO_CREATE opened_as) @@ fun db ->
  let* (_ : File.t) = File.verify ~path ~opened_as ~expected in
  let* () = Sqlite_file.configure_lock_wait db in
  let* () = Result.map_error Sqlite_file.journal_error_to_string (Sqlite_file.set_journal db Sqlite_file.Wal) in
  let* () = Db.run db "PRAGMA synchronous=FULL" in
  let* () = Db.within db "BEGIN IMMEDIATE" (fun db -> Db.run db tables) in
  Ok (use db)

let read db act = Db.caught (fun () -> Db.within db "BEGIN" act)
let write db act = Db.caught (fun () -> Db.within db "BEGIN IMMEDIATE" act)

let first db sql values of_row = Result.map (fun rows -> List.nth_opt rows 0) (Db.rows db sql values of_row)

let one_row db sql values =
  let* changed = Db.change db sql values in
  if changed = 1 then Ok () else Error "a record changed while it was written"

let json_of text = match Yojson.Safe.from_string text with
  | json -> Ok json
  | exception Yojson.Json_error why -> Error why

let json_at shape what row column = Result.bind (Db.text_at row column) (fun text ->
    Result.bind (json_of text) (Argument_shape.read shape what))

(* -- A gathering. -- *)

type gathering = { seq : int; name : string; calls : int; brief : Brief.t; preset : Preset.t }

let gathering db name =
  first db "SELECT seq, name, brief, preset, calls FROM gatherings WHERE name = ?" [ Db.text name ] (fun row ->
      let* seq = Db.number_at row 0 in
      let* name = Db.text_at row 1 in
      let* brief = json_at Brief.shape "a kept brief" row 2 in
      let* preset = json_at Preset.shape "a kept preset" row 3 in
      let+ calls = Db.number_at row 4 in
      { seq; name; calls; brief; preset })

let ways { name; brief; preset; _ } =
  Way.deal ~gathering:name (Option.map (fun ({ name; _ } : Preset.kind) -> name) brief.kind) preset.ways

type question = { id : string; call : int; part : Laws.part; by : string option; answer : Ideas.answer option }

let part_at row column =
  let* name = Db.text_at row column in
  Option.to_result (Ideas.part_of_name name) ~none:("a kept question is of no part: " ^ name)

let questions db { name; brief; _ } =
  Db.rows db "SELECT id, part, answered_by, said, missed, final, call FROM questions WHERE gathering = ? \
              ORDER BY call, part, attempt" [ Db.text name ] (fun row ->
      let* id = Db.text_at row 0 in
      let* part = part_at row 1 in
      let* by = Db.text_or_null_at row 2 in
      let* said = Db.text_or_null_at row 3 in
      let* missed = Db.text_or_null_at row 4 in
      let* final = Db.number_at row 5 in
      let* call = Db.number_at row 6 in
      let+ answer = match said, missed with
        | Some said, _ ->
          Result.map Option.some (Result.bind (json_of said) (Ideas.read brief.sheet ~gathering:name part))
        | None, Some why -> Ok (Some (Ideas.missed part why (if final <> 0 then Nobody_to_ask else Not_usable)))
        | None, None -> Ok None in
      { id; call; part; by; answer })

let state_of { calls; _ } questions =
  let answers_of call =
    List.filter_map (fun question -> if question.call = call then question.answer else None) questions in
  Laws.recorded (List.init calls (fun before -> answers_of (before + 1)))

(* -- What is asked. -- *)

(* How many of the last pages an idea is told of, so that it opens in another way. *)
let most_recent = 5

let recent db { seq; _ } =
  Db.rows db "SELECT json_extract(brief, '$.question'), first_opening FROM gatherings \
              WHERE seq < ? AND first_opening IS NOT NULL ORDER BY seq DESC LIMIT ?"
    [ Db.number seq; Db.number most_recent ] (fun row ->
      let* question = Db.text_at row 0 in
      let+ opening = Db.text_at row 1 in
      (`Assoc [ "question", `String question; "opening", `String opening ] : Yojson.Safe.t))

let texts words : Yojson.Safe.t = `List (List.map (fun words -> `String words) words)

let body ({ name; brief; preset; _ } as gathering) ~id ~recent state { Laws.about; again; _ } : Yojson.Safe.t =
  let of_way told slot = Option.to_list (Option.map (fun way -> "way", told way) (List.assoc_opt slot (ways gathering))) in
  let refused = Option.to_list (Option.map (fun why -> "last_answer_was_not_usable", `String why) again) in
  let system, told = match about with
    | Laws.Idea slot ->
      let angle = Option.map (fun angle -> "angle", `String angle) (List.assoc_opt slot preset.angles) in
      preset.think, Brief.staging brief @ Option.to_list angle @ of_way Way.to_json slot @ [ "recent", `List recent ]
    | Ranking round ->
      let ideas = List.filter_map (fun (label, slot) ->
          let way = of_way (fun { Way.name; _ } -> `String name) slot in
          Option.map (fun { Ideas.sent; _ } -> `Assoc (("idea", `String label) :: way @ sent)) (Ideas.idea state slot))
          (Ideas.reading_order ~gathering:name round) in
      preset.judge, [ "standard", texts preset.standard; "ideas", `List ideas ] in
  let told = `Assoc (Brief.about brief @ told @ refused @ [ Brief.facts brief ]) in
  `Assoc [
    "kind", `String "exact_output"; "request_id", `String id; "output", `String (Ideas.output about);
    "system", `String system; "unconfigured", `String "refuse";
    "messages", `List [ `Assoc [ "role", `String "user"; "text", `String (Yojson.Safe.pretty_to_string told) ] ] ]

let question_id { name; calls; _ } { Laws.about; attempt; _ } =
  Printf.sprintf "%s-%d-%s-%d" name calls (Ideas.part_name about) attempt

let put db gathering recent state (ask : string Laws.ask) =
  let id = question_id gathering ask in
  one_row db "INSERT INTO questions (id, gathering, call, part, attempt, body) VALUES (?, ?, ?, ?, ?, ?)"
    [ Db.text id; Db.text gathering.name; Db.number gathering.calls; Db.text (Ideas.part_name ask.about); Db.number ask.attempt;
      Db.text (Yojson.Safe.to_string (body gathering ~id ~recent state ask)) ]

let finish db ~now gathering state kept =
  let best = Option.bind (List.nth_opt kept 0) (Ideas.idea state) in
  let of_best part = Db.text_or_null (Option.map part best) in
  one_row db "UPDATE gatherings SET kept = ?, ready_at = ?, came = ?, ranked = ?, first_name = ?, first_opening = ? \
              WHERE name = ? AND kept IS NULL"
    [ Db.text (Yojson.Safe.to_string (texts (List.map (fun slot -> Ideas.part_name (Laws.Idea slot)) kept)));
      Db.real now; Db.number (List.length (Laws.came_to state)); Db.number (Bool.to_int (Laws.is_ranked state));
      of_best (fun { Ideas.name; _ } -> name); of_best (fun { Ideas.opening; _ } -> opening); Db.text gathering.name ]

let go_on db ~now gathering =
  let* questions = questions db gathering in
  let state = state_of gathering questions in
  match Ideas.next state with
  | Keep kept -> finish db ~now gathering state kept
  | Ask asks ->
    let is_new ask =
      let id = question_id gathering ask in
      not (List.exists (fun question -> String.equal question.id id) questions) in
    (match List.filter is_new asks with
     | [] -> Ok ()
     | fresh ->
       let* recent = recent db gathering in
       Masc_result_list.iter (put db gathering recent state) fresh)

(* -- What a Keeper asks of it. -- *)

(* Long enough that no two pages share it. *)
let name_length = 16

let name_of ~who brief (preset : Preset.t) =
  let told = Yojson.Safe.to_string (`List [ `String who; Brief.to_json brief; preset.sent ]) in
  String.sub Digestif.SHA256.(to_hex (digest_string told)) 0 name_length

let begin_it db ~now ~name =
  let* begun = gathering db name in
  let* begun = Option.to_result begun ~none:"a page was not kept" in
  go_on db ~now begun

(* The same page under the same preset is the same gathering. *)
let gather db ~now ~who brief (preset : Preset.t) =
  let name = name_of ~who brief preset in
  write db (fun db ->
      let* standing = first db "SELECT ranked FROM gatherings WHERE name = ?" [ Db.text name ] (fun row ->
          let+ ranked = Db.number_or_null_at row 0 in
          match ranked with
          | None -> Laws.Gathering
          | Some ranked -> Ready (ranked <> 0)) in
      let+ () = match Laws.when_called (Option.value standing ~default:Laws.Unknown) with
        | Begin_it ->
          let* () = one_row db "INSERT INTO gatherings (name, who, at, brief, preset) VALUES (?, ?, ?, ?, ?)"
              [ Db.text name; Db.text who; Db.real now; Db.text (Yojson.Safe.to_string (Brief.to_json brief));
                Db.text (Yojson.Safe.to_string preset.sent) ] in
          begin_it db ~now ~name
        | Ask_for_the_rest ->
          let* () = one_row db "UPDATE gatherings SET calls = calls + 1, kept = NULL, ready_at = NULL, came = NULL, \
                                ranked = NULL, first_name = NULL, first_opening = NULL WHERE name = ?" [ Db.text name ] in
          begin_it db ~now ~name
        | Leave_it -> Ok () in
      name)

type view = { gathering : gathering; questions : question list; state : Ideas.t }

let view db name = read db (fun db ->
    let* found = gathering db name in
    match found with
    | None -> Ok None
    | Some gathering ->
      let+ questions = questions db gathering in
      Some { gathering; questions; state = state_of gathering questions })

(* -- What the host is asked, and what it answers. -- *)

let most_on_a_page = 16

let waiting db ~after = read db (fun db ->
    Db.rows db "SELECT body FROM questions WHERE said IS NULL AND missed IS NULL AND id > ? ORDER BY id LIMIT ?"
      [ Db.text (Option.value after ~default:""); Db.number most_on_a_page ]
      (fun row -> Result.bind (Db.text_at row 0) json_of))

type outcome =
  | Came of Yojson.Safe.t * string
  | Did_not of { why : string; how : Laws.miss }

let answered_by result =
  let* slot = Json.optional_string_field result "slot" in
  match slot with
  | Some slot -> Ok slot
  | None ->
    let* walk = Json.required_object_field result "patch_walk" in
    let* patch = Json.required_string_field walk "patch_id" in
    let+ walk = Json.required_string_field walk "walk_id" in
    Printf.sprintf "walk:%s/%s" patch walk

let outcome result =
  let* status = Json.required_string_field result "status" in
  match status with
  | "answered" ->
    let* output = Json.required_object_field result "output" in
    let+ by = answered_by result in
    Came (output, by)
  | "invalid_output" ->
    let+ why = Json.required_string_field result "detail" in
    Did_not { why; how = Not_usable }
  | "not_allowed" -> Ok (Did_not { why = "nobody is connected to answer this question"; how = Nobody_to_ask })
  | other -> Ok (Did_not { why = "the question ended as " ^ other; how = Not_usable })

let settle db ~now ~id result =
  write db (fun db ->
      let* found = first db "SELECT gathering, part, said IS NULL AND missed IS NULL FROM questions WHERE id = ?"
          [ Db.text id ] (fun row ->
              let* name = Db.text_at row 0 in
              let* part = part_at row 1 in
              let+ waits = Db.number_at row 2 in
              name, part, waits <> 0) in
      match found with
      | None -> Ok false
      | Some (_, _, false) -> Ok true  (* The host says it again when it missed that we have it. *)
      | Some (name, part, true) ->
        let* known = gathering db name in
        let* gathering = Option.to_result known ~none:"a question belongs to no page" in
        let* outcome = outcome result in
        let said, by, missed, final = match outcome with
          | Did_not { why; how = Nobody_to_ask } -> None, None, Some why, true
          | Did_not { why; how = Not_usable } -> None, None, Some why, false
          | Came (output, by) ->
            (match Ideas.read gathering.brief.sheet ~gathering:name part output with
             | Ok (_ : Ideas.answer) -> Some (Yojson.Safe.to_string output), Some by, None, false
             | Error why -> None, Some by, Some why, false) in
        let* () = one_row db
            "UPDATE questions SET said = ?, answered_by = ?, missed = ?, final = ?, at = ? WHERE id = ?"
            [ Db.text_or_null said; Db.text_or_null by; Db.text_or_null missed; Db.number (Bool.to_int final);
              Db.real now; Db.text id ] in
        let+ () = go_on db ~now gathering in
        true)

(* -- What is ready. -- *)

type ready = {
  name : string;
  calls : int;
  who : string;
  question : string;
  at : float;
  came : int;
  ranked : bool;
  first : string option;
}

let most_rows = 100

let ready db = read db (fun db ->
    Db.rows db "SELECT name, who, json_extract(brief, '$.question'), ready_at, came, first_name, calls, ranked \
                FROM gatherings \
                WHERE kept IS NOT NULL ORDER BY ready_at DESC, seq DESC LIMIT ?" [ Db.number most_rows ] (fun row ->
        let* name = Db.text_at row 0 in
        let* who = Db.text_at row 1 in
        let* question = Db.text_at row 2 in
        let* at = Db.real_at row 3 in
        let* came = Db.number_at row 4 in
        let* first = Db.text_or_null_at row 5 in
        let* calls = Db.number_at row 6 in
        let+ ranked = Db.number_at row 7 in
        { name; calls; who; question; at; came; ranked = ranked <> 0; first }))

module Column = Radio_store_column
module Copy = Radio_store_copy
module Database = Radio_store_database
module Db = Addon_database
module Fields = Radio_store_fields
module Json = Addon_records.Json
module Laws = Radio_scripts_laws
module Script = Radio_store_script

open Result.Syntax

let output = "script_verdict"

type source = { url : string; not_fetched : string option }
type question = { text : string; sources : source list }

type cause =
  | Fault of Laws.fault
  | Invalid_output
  | Input_refused
  | Output_limit_reached
  | Outcome_unknown
  | Not_allowed
  | Request_id_reused

type outcome = Ruled of Laws.decision | Unjudged of cause | Dropped

type asked = {
  request_id : string;
  script : string;
  revision : int;
  round : int;
  request : Yojson.Safe.t option;
  sources : source list;
  asked_at : float;
  outcome : (outcome * float) option;
}

let fault_to_string = function
  | Laws.No_note -> "no_note"
  | Laws.Source_not_held -> "source_not_held"
  | Laws.Source_not_confirmed -> "source_not_confirmed"
  | Laws.Excerpt_not_confirmed -> "excerpt_not_confirmed"
  | Laws.No_song_to_change -> "no_song_to_change"

(* The last six are the words of the host for a request that ended without an
   answer. *)
let cause_to_string = function
  | Fault fault -> fault_to_string fault
  | Invalid_output -> "invalid_output"
  | Input_refused -> "input_refused"
  | Output_limit_reached -> "output_limit_reached"
  | Outcome_unknown -> "outcome_unknown"
  | Not_allowed -> "not_allowed"
  | Request_id_reused -> "request_id_reused"

let ended_without_an_answer =
  [ Invalid_output; Input_refused; Output_limit_reached; Outcome_unknown; Not_allowed; Request_id_reused ]

let outcome_to_string = function
  | Ruled decision -> Script.decision_to_string decision
  | Unjudged cause -> cause_to_string cause
  | Dropped -> Script.dropped_question

let outcomes =
  Dropped
  :: List.map (fun decision -> Ruled decision) Laws.[ Approve; Revise; Reselect ]
  @ List.map (fun fault -> Unjudged (Fault fault))
      Laws.[ No_note; Source_not_held; Source_not_confirmed; Excerpt_not_confirmed; No_song_to_change ]
  @ List.map (fun cause -> Unjudged cause) ended_without_an_answer

let outcome_of_string text =
  Option.to_result ~none:(Printf.sprintf "%S is no end of a question" text)
    (List.find_opt (fun outcome -> String.equal (outcome_to_string outcome) text) outcomes)

(* -- Rows. -- *)

let written json =
  Result.map_error Json.describe
    (Json.dumps ~ensure_ascii:false ~sort_keys:false ~separators:Json.Compact ~allow_nan:false json)

let sources_json sources =
  let one source =
    `Assoc [ "url", `String source.url;
             "not_fetched", Option.fold ~none:`Null ~some:(fun why -> `String why) source.not_fetched ] in
  `List (List.map one sources)

let sources_of =
  Fields.as_list
    (Fields.as_object
       (fun fields ->
          let* url = Fields.need Fields.as_text "url" fields in
          let+ not_fetched = Fields.may Fields.as_text "not_fetched" fields in
          { url; not_fetched }))
    "the sources of a question"

let columns = "request_id, script_id, revision, round, request_json, sources_json, asked_at, outcome, settled_at"

let read row =
  let* request_id = Db.text_at row 0 in
  let* script = Db.text_at row 1 in
  let* revision = Db.number_at row 2 in
  let* round = Db.number_at row 3 in
  let* kept = Db.text_or_null_at row 4 in
  let* request = match kept with
    | None -> Ok None
    | Some text -> Result.map Option.some (Json.of_string text) in
  let* sources = Result.bind (Result.bind (Db.text_at row 5) Json.of_string) sources_of in
  let* asked_at = Db.real_at row 6 in
  let* ended = Db.text_or_null_at row 7 in
  let* settled_at = Column.real_or_null_at row 8 in
  let+ outcome = match ended, settled_at with
    | None, None -> Ok None
    | Some text, Some at -> Result.map (fun outcome -> Some (outcome, at)) (outcome_of_string text)
    | Some _, None | None, Some _ -> Error "the end of a question to a patch is not whole" in
  { request_id; script; revision; round; request; sources; asked_at; outcome }

let found db where values =
  Database.rows db (Printf.sprintf "SELECT %s FROM radio_script_verdicts WHERE %s" columns where) values read

let find db request_id =
  let+ rows = found db "request_id = ?" [ Db.text request_id ] in
  List.nth_opt rows 0

let of_script db id ~revision =
  found db "script_id = ? AND revision = ? ORDER BY round DESC" [ Db.text id; Db.number revision ]

let open_ db = found db "settled_at IS NULL ORDER BY rowid" []

let on_its_way db (kept : Script.kept) =
  let+ rounds = of_script db kept.script.sc_id ~revision:kept.script.sc_revision in
  match rounds with
  | { outcome = None | Some (Ruled Laws.Approve, _); _ } :: _ -> true
  | { outcome = Some ((Ruled (Laws.Revise | Laws.Reselect) | Unjudged _ | Dropped), _); _ } :: _ | [] -> false

(* -- The question. -- *)

let request ~request_id text =
  `Assoc
    [ "kind", `String "exact_output"; "request_id", `String request_id; "output", `String output;
      "messages", `List [ `Assoc [ "role", `String "user"; "text", `String text ] ] ]

let changed what result =
  let* rows = result in
  if Int.equal rows 1 then Ok () else Error what

let accounts_for copy sources =
  match Copy.source copy with
  | None -> true
  | Some cited -> List.exists (fun source -> String.equal source.url cited) sources

let name (kept : Script.kept) ~round = Printf.sprintf "%s-%d-%d" kept.script.sc_id kept.script.sc_revision round
let widest_request kept text = request ~request_id:(name kept ~round:max_int) text

type recording_consent = Invitation of string | Patch of string

let same_consent one other = match one, other with
  | Invitation a, Invitation b | Patch a, Patch b -> String.equal a b
  | Invitation _, Patch _ | Patch _, Invitation _ -> false

(* A requested round already takes the place of the preceding one, even
   before the station has gathered the sources and sent its question. *)
let recording_consent db (kept : Script.kept) =
  match kept.version.review with
  | Some review when Laws.to_record kept.script ->
    let+ latest = Database.rows db
        "SELECT round, request_id, outcome, settled_at FROM radio_script_patch_rounds \
         WHERE script_id = ? AND revision = ? ORDER BY round DESC LIMIT 1"
        [ Db.text kept.script.sc_id; Db.number kept.script.sc_revision ] (fun row ->
          let* round = Db.number_at row 0 in
          let* request = Db.text_or_null_at row 1 in
          let* outcome = Db.text_or_null_at row 2 in
          let+ settled = Column.real_or_null_at row 3 in
          round, request, outcome, settled) in
    let writer = Option.map (fun (story : Copy.story) -> story.author) (Copy.story kept.version.copy) in
    (match kept.version.event, latest with
     | Some event, [] when not (Json.is_blank event) && Laws.independent kept.script.sc_author writer review.by ->
       Some (Invitation event)
     | None, [ (round, Some id, Some outcome, Some at) ]
       (* [settle] writes the verdict and the review at the same instant. *)
       when Script.is_presenters kept && round > 0 && String.equal id (name kept ~round)
            && String.equal outcome (outcome_to_string (Ruled Laws.Approve))
            && Float.equal at review.decided_at ->
       Some (Patch id)
     | Some _, _ | None, [] | None, _ :: _ -> None)
  | None | Some _ -> Ok None

let add db (kept : Script.kept) ~round ({ text; sources } : question) ~at =
  let script = kept.script.sc_id and revision = kept.script.sc_revision in
  let request_id = name kept ~round in
  let request = request ~request_id text in
  let* () =
    if accounts_for kept.version.copy sources then Ok ()
    else Error "The question says nothing of the source that the script cites" in
  let* words = written request in
  let* listed = written (sources_json sources) in
  let* () = Script.recall_notices db kept ~at in
  let+ () =
    changed "The question to the patch was not kept"
      (Database.change db
         "INSERT INTO radio_script_verdicts(request_id, script_id, revision, round, request_json, sources_json, \
          asked_at) VALUES(?, ?, ?, ?, ?, ?, ?)"
         [ Db.text request_id; Db.text script; Db.number revision; Db.number round; Db.text words; Db.text listed;
           Db.real at ]) in
  { request_id; script; revision; round; request = Some request; sources; asked_at = at; outcome = None }

(* The answer of a guest may be taken back, and its words with it. This table
   does not forget them yet. *)
let ask db (kept : Script.kept) question ~at =
  if not (Script.is_presenters kept) then Error "Only a presenter's script is judged through the patch"
  else if not (Laws.awaits_ruling kept.script) then Error "Nobody has to judge this script now"
  else
    let* rounds = of_script (Database.reading db) kept.script.sc_id ~revision:kept.script.sc_revision in
    match rounds with
    | ({ outcome = None; _ } as asked) :: _ -> Ok asked
    | last :: _ -> add db kept ~round:(last.round + 1) question ~at
    | [] -> add db kept ~round:1 question ~at

let ask_again db kept question ~at =
  let* kept = Script.asked_again db kept in
  ask db kept question ~at

(* -- The answer. -- *)

type answer = {
  decision : Laws.decision;
  note : string option;
  confirmed : string list;
  excerpt : string option;
}

let some_words text = if Json.is_blank text then None else Some (Json.stripped text)

let answer_of =
  Fields.as_object
    (fun fields ->
       let* () = Fields.only [ "verdict"; "note"; "sources"; "excerpt" ] fields in
       let* name = Fields.need Fields.as_text "verdict" fields in
       let* decision = Option.to_result (Script.decision_of_string name) ~none:"no such verdict" in
       let* note = Fields.need Fields.as_text "note" fields in
       let* confirmed = Fields.need (Fields.as_list Fields.as_text) "sources" fields in
       let+ excerpt = Fields.may Fields.as_text "excerpt" fields in
       { decision; note = some_words note; confirmed; excerpt = Option.bind excerpt some_words })
    "the answer of the patch"

let evidence (asked : asked) copy =
  { Laws.ev_cited = List.map (fun source -> source.url) asked.sources;
    ev_held =
      List.filter_map (fun source -> if Option.is_none source.not_fetched then Some source.url else None)
        asked.sources;
    ev_excerpt = Copy.excerpt copy;
    ev_song = Option.is_some (Copy.song copy);
    ev_request = Option.is_some (Copy.request copy) }

let verdict decision feedback =
  match decision with
  | Laws.Approve -> Script.Accepts { feedback = Some feedback }
  | Laws.Revise -> Script.Wants_changes { other_song = false; feedback; suggestion = None }
  | Laws.Reselect -> Script.Wants_changes { other_song = true; feedback; suggestion = None }

let answering_walk fields =
  let* () = Fields.only [ "status"; "output"; "patch_walk"; "usage" ] fields in
  Fields.need (Fields.as_object (fun walk ->
    let* () = Fields.only [ "patch_id"; "walk_id" ] walk in
    let* patch = Fields.need Fields.as_text "patch_id" walk in
    let* id = Fields.need Fields.as_text "walk_id" walk in
    if Json.is_blank patch || Json.is_blank id then Error "A script answer must name its patch and walk"
    else Ok ())) "patch_walk" fields

(* What the result comes to: the decision with its reason, or why there is
   none. *)
let judged asked copy result =
  let* fields = Fields.as_object Result.ok "the result of the question" result in
  let* status = Fields.need Fields.as_text "status" fields in
  if String.equal status "answered" then
    let* () = answering_walk fields in
    let* given = Fields.need (fun _ value -> Ok value) "output" fields in
    match answer_of given with
    | Error _ -> Ok (Error Invalid_output)
    | Ok { note = None; _ } -> Ok (Error (Fault Laws.No_note))
    | Ok { decision; note = Some note; confirmed; excerpt } ->
      let ruling = { Laws.ru_decision = decision; ru_note = true; ru_sources = confirmed; ru_excerpt = excerpt } in
      (match Laws.fault_of (evidence asked copy) ruling with
       | Some fault -> Ok (Error (Fault fault))
       | None -> Ok (Ok (decision, note)))
  else
    match List.find_opt (fun cause -> String.equal (cause_to_string cause) status) ended_without_an_answer with
    | Some cause -> Ok (Error cause)
    | None -> Error (Printf.sprintf "%S is no end of a request" status)

let close db (asked : asked) outcome result ~at =
  let* written = written result in
  let+ () =
    changed "The question to the patch has ended already"
      (Database.change db
         "UPDATE radio_script_verdicts SET outcome = ?, result_json = ?, settled_at = ?, request_json = NULL \
          WHERE request_id = ? AND settled_at IS NULL"
         [ Db.text (outcome_to_string outcome); Db.text written; Db.real at; Db.text asked.request_id ]) in
  { asked with request = None; outcome = Some (outcome, at) }

let settle db ~request_id result ~at =
  let reading = Database.reading db in
  let* known = find reading request_id in
  match known with
  | None -> Ok None
  | Some asked ->
    let* script = Script.find reading asked.script in
    let* kept = Option.to_result script ~none:"The script of this question is missing" in
    let* rounds = of_script reading asked.script ~revision:asked.revision in
    let latest = List.fold_left (fun latest (one : asked) -> Int.max latest one.round) 0 rounds in
    match asked.outcome with
    | Some _ -> Ok (Some (asked, kept))
    | None when not (Laws.still_asked latest asked.revision asked.round kept.script) ->
      let+ asked = close db asked Dropped result ~at in
      Some (asked, kept)
    | None ->
      let* judged = judged asked kept.version.copy result in
      match judged with
      | Ok (decision, note) ->
        let* asked = close db asked (Ruled decision) result ~at in
        let* kept = Script.ruled db kept (verdict decision note) ~by:output ~at in
        let+ () = match decision with
          | Laws.Approve -> Ok ()
          | Laws.Revise | Laws.Reselect -> Script.tell_the_author db kept ~queued:false ~at in
        Some (asked, kept)
      | Error cause ->
        let* asked = close db asked (Unjudged cause) result ~at in
        let* kept = Script.unanswered db kept in
        let+ () = Script.tell_the_author db kept ~queued:false ~at in
        Some (asked, kept)

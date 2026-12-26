module Fields = Json_decode_fields
module Laws = Radio_heard_laws
module Records = Radio_heard_records

open Result.Syntax

type question =
  | Listen
  | Episodes of { since : int }
  | Words of Records.key
  | Decide of { key : Records.key; by : string; verdict : Records.verdict }

type asked = { id : int option; question : (question, string) result }

type answer =
  | Listened of { heard : Records.key list; not_heard : (string * string) list }
  | Noted of Records.entry list
  | Words_were of string option
  | Decided of (unit, Records.refusal) result
  | Failed of string

(* -- Questions. -- *)

let with_only json op names =
  Result.map ignore (Fields.object_fields ~context:op ~required:([ "id"; "op" ] @ names) json)

let key json =
  let* programme = Fields.required_string_field json "programme" in
  let+ episode = Fields.required_string_field json "episode" in
  { Records.programme; episode }

let decision json verdict =
  let* key = key json in
  let* by = Fields.required_nonempty_string_field json "by" in
  let+ verdict = verdict in
  Decide { key; by; verdict }

let question json =
  let* op = Fields.required_string_field json "op" in
  let only = with_only json op in
  match op with
  | "listen" ->
    let+ () = only [] in
    Listen
  | "episodes" ->
    let* () = only [ "since" ] in
    let+ since = Fields.required_int_field json "since" in
    Episodes { since }
  | "words" ->
    let* () = only [ "programme"; "episode" ] in
    let+ key = key json in
    Words key
  | "write" ->
    let* () = only [ "programme"; "episode"; "by"; "piece"; "passage" ] in
    decision json
      (let* piece = Fields.required_nonempty_string_field json "piece" in
       let+ passage = Fields.required_nonempty_string_field json "passage" in
       Records.Writes { piece; passage })
  | "pass" ->
    let* () = only [ "programme"; "episode"; "by"; "why" ] in
    decision json
      (let+ why = Fields.required_nonempty_string_field json "why" in
       Records.Passes { why })
  | op -> Error (Printf.sprintf "there is no op %S" op)

let asked line =
  match Addon_records.Json.of_string line with
  | Error reason -> { id = None; question = Error reason }
  | Ok json ->
    let id = Fields.required_int_field json "id" in
    { id = Result.to_option id; question = Result.bind id (fun (_ : int) -> question json) }

(* -- Answers. -- *)

let text value = `String value
let optional value = Option.fold ~none:`Null ~some:text value
let of_key (key : Records.key) = [ "programme", text key.programme; "episode", text key.episode ]

let standing = function
  | Records.Under_way -> [ "standing", text "under_way" ]
  | Unsent why -> [ "standing", text "unsent"; "why", text why ]
  | Missed -> [ "standing", text "missed" ]
  | Without_words why -> [ "standing", text "without_words"; "why", text why ]
  | Unanswered why -> [ "standing", text "unanswered"; "why", text why ]
  | Undecided { until } -> [ "standing", text "undecided"; "until", `Int until ]
  | Lapsed -> [ "standing", text "lapsed" ]
  | Passed_over { by; at; why } ->
    [ "standing", text "passed_over"; "by", text by; "at", `Int at; "why", text why ]
  | Written { by; at; piece } -> [ "standing", text "written"; "by", text by; "at", `Int at; "piece", text piece ]

let source = function Laws.Podcast -> "podcast" | Laws.Live -> "live"

let entry (entry : Records.entry) =
  let about = entry.about in
  `Assoc
    (of_key entry.key
     @ [ "source", text (source about.source); "publisher", text about.publisher; "title", text about.title;
         "episode_title", optional about.episode_title;
         "aired_at", Option.fold ~none:`Null ~some:(fun at -> `Int at) about.aired_at;
         "page", text about.page; "noted_at", `Int entry.noted_at ]
     @ standing entry.standing)

let fields = function
  | Listened { heard; not_heard } ->
    let unheard (programme, why) = `Assoc [ "programme", text programme; "why", text why ] in
    [ "heard", `List (List.map (fun key -> `Assoc (of_key key)) heard);
      "not_heard", `List (List.map unheard not_heard) ]
  | Noted entries -> [ "episodes", `List (List.map entry entries) ]
  | Words_were words -> [ "words", optional words ]
  | Decided (Ok ()) -> [ "decided", `Bool true ]
  | Decided (Error (Trouble reason)) | Failed reason -> [ "error", text reason ]
  | Decided (Error Decided_before) -> [ "decided", `Bool false; "because", text "decided_before" ]
  | Decided (Error No_words_to_decide_on) -> [ "decided", `Bool false; "because", text "no_words" ]
  | Decided (Error Not_in_the_transcript) -> [ "decided", `Bool false; "because", text "not_in_the_transcript" ]

let line ~id answer =
  let id = Option.fold ~none:`Null ~some:(fun id -> `Int id) id in
  Yojson.Safe.to_string (`Assoc (("id", id) :: fields answer))

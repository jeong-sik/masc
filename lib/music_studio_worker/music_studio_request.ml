module Laws = Studio_arrangement_laws
module Shape = Argument_shape
open Shape

type source =
  | Part of string
  | Bars_of of string
  | Track of int

type selection = {
  project_id : string;
  request_id : string;
  expected_revision : string;
  source : source;
  start_tick : int;
  end_tick : int;
  keeper : string;
  instruction : string;
}

type part = { name : string; program : int option; percussion : bool option }
type note = { tick : int; duration : int; pitch : int; velocity : int }
type phrase = { new_part : part; notes : note list }
type t = { asked : selection; now : (phrase, string) Laws.progress; channel : int option }

let longest_name = 192
let name = at_most longest_name
let highest_midi_byte = 127
let midi_byte = whole ~least:0 ~most:highest_midi_byte
let velocity = whole ~least:1 ~most:highest_midi_byte

let selection =
  let+ project_id = need "project_id" text
  and+ request_id = need "request_id" name
  and+ expected_revision = need "expected_revision" text
  and+ source = that (function
      | (Some id, None), (None | Some false) -> Ok (Part id)
      | (Some id, None), Some true -> Ok (Bars_of id)
      | (None, Some index), (None | Some false) -> Ok (Track index)
      | (None, Some _), Some true -> Error "Only the bars of a MIDI part can be replaced"
      | (Some _, Some _ | None, None), (None | Some _) -> Error "Choose a MIDI part or an audio track as the source")
      (let+ part = may "part_id" text and+ track = may "track_index" count and+ replace = may "replace" flag in
       (part, track), replace)
  and+ start_tick = need "start_tick" count
  and+ end_tick = need "end_tick" count
  and+ keeper = need "keeper" name
  and+ instruction = need "instruction" text in
  { project_id; request_id; expected_revision; source; start_tick; end_tick; keeper; instruction }

let part =
  closed (
    let+ name = need "name" name
    and+ program = may "program" midi_byte
    and+ percussion = may "percussion" flag in
    { name; program; percussion })

let note =
  closed (
    let+ tick = need "tick" count
    and+ duration = need "duration" (whole ~least:1 ~most:largest)
    and+ pitch = need "pitch" midi_byte
    and+ velocity = need "velocity" velocity in
    { tick; duration; pitch; velocity })

let notes = many ~least:1 note

let phrase =
  let+ new_part = need "new_part" part
  and+ notes = need "notes" notes in
  { new_part; notes }

let range asked = asked.start_tick, asked.end_tick
let lengths what = List.map (fun note -> note.tick, note.duration) what.notes

let given key wrap = function Some value -> [ key, wrap value ] | None -> []

let source_fields asked : (string * Yojson.Safe.t) list = match asked.source with
  | Part id | Bars_of id -> [ "part_id", `String id ]
  | Track index -> [ "track_index", `Int index ]

let range_fields asked : (string * Yojson.Safe.t) list =
  [ "start_tick", `Int asked.start_tick; "end_tick", `Int asked.end_tick ]

let replaced_fields asked : (string * Yojson.Safe.t) list = match asked.source with
  | Bars_of _ -> [ "replaces", `Assoc (source_fields asked @ range_fields asked) ]
  | Part _ | Track _ -> []

let purpose_fields asked : (string * Yojson.Safe.t) list = match asked.source with
  | Bars_of _ -> [ "replace", `Bool true ]
  | Part _ | Track _ -> []

let note_json note : Yojson.Safe.t =
  `Assoc [ "tick", `Int note.tick; "duration", `Int note.duration; "pitch", `Int note.pitch; "velocity", `Int note.velocity ]

let phrase_fields { new_part = { name; program; percussion }; notes } : (string * Yojson.Safe.t) list = [
  "new_part", `Assoc (("name", `String name)
                      :: given "program" (fun value -> `Int value) program
                      @ given "percussion" (fun value -> `Bool value) percussion);
  "notes", `List (List.map note_json notes) ]

let requested = "requested"
let proposed = "proposed"
let applying = "applying"
let applied = "applied"
let discarded = "discarded"

let fields { asked; now; channel } =
  let state, more = match now with
    | Laws.Requested -> requested, []
    | Laws.Proposed what -> proposed, phrase_fields what
    | Laws.Applying what -> applying, phrase_fields what
    | Laws.Applied (what, revision) -> applied, phrase_fields what @ [ "applied_revision", `String revision ]
    | Laws.Let_go what -> discarded, Option.fold ~none:[] ~some:phrase_fields what in
  [ "project_id", `String asked.project_id; "request_id", `String asked.request_id;
    "expected_revision", `String asked.expected_revision ]
  @ source_fields asked @ purpose_fields asked @ range_fields asked
  @ [ "keeper", `String asked.keeper; "instruction", `String asked.instruction; "state", `String state ]
  @ more
  @ given "channel" (fun value -> `Int value) channel

let kept =
  closed (that (fun ((asked, (state, revision)), ((new_part, notes), channel)) ->
      let what = match new_part, notes with
        | Some new_part, Some notes -> Ok (Some { new_part; notes })
        | None, None -> Ok None
        | Some _, None | None, Some _ -> Error "half a phrase is kept" in
      Result.bind what (fun what ->
          let now = match what, revision with
            | None, None when state = requested -> Ok Laws.Requested
            | Some what, None when state = proposed -> Ok (Laws.Proposed what)
            | Some what, None when state = applying -> Ok (Laws.Applying what)
            | Some what, Some revision when state = applied -> Ok (Laws.Applied (what, revision))
            | what, None when state = discarded -> Ok (Laws.Let_go what)
            | (Some _ | None), (Some _ | None) -> Error "the state of a request is not one that is kept" in
          Result.map (fun now -> { asked; now; channel }) now))
      (let+ asked = selection
       and+ state = need "state" text
       and+ revision = may "applied_revision" text
       and+ new_part = may "new_part" part
       and+ notes = may "notes" notes
       and+ channel = may "channel" count in
       (asked, (state, revision)), ((new_part, notes), channel)))

let of_text text = match Yojson.Safe.from_string text with
  | document -> read kept "request" document
  | exception Yojson.Json_error why -> Error why
